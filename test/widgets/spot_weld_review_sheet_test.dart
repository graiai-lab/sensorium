import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/services/note_editing/diff.dart';
import 'package:sensorium/services/note_editing/spot_weld_scanner.dart';
import 'package:sensorium/services/note_editing/spot_weld_service.dart';
import 'package:sensorium/theme.dart';
import 'package:sensorium/widgets/spot_weld_review_sheet.dart';

void main() {
  const prior =
      'CC: chest pain\nMeds:\n- Continue miralax 17 g daily\n'
      '- Continue Zosyn 4.5 g q8h\nPlan:\n- Monitor overnight';
  const edited =
      'CC: chest pain\nMeds:\n- Continue miralax 17 g BID\n'
      '- Discontinue Zosyn.\n- Start meropenem.\nPlan:\n- Monitor overnight\n'
      '- Consult ID.';

  SpotWeldEditResult result({List<ScannerFinding> findings = const []}) =>
      SpotWeldEditResult(
        priorNote: prior,
        dictation:
            'increase miralax to BID, change Zosyn to meropenem, '
            'consult ID',
        editedNote: edited,
        hunks: computeDiffHunks(prior, edited),
        findings: findings,
      );

  Future<String?> pumpAndClose(
    WidgetTester tester,
    SpotWeldEditResult r,
    Future<void> Function(WidgetTester tester) interact,
  ) async {
    String? applied;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () async {
                  applied = await showModalBottomSheet<String>(
                    context: context,
                    builder: (_) => SpotWeldReviewSheet(result: r),
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await interact(tester);
    await tester.pumpAndSettle();
    return applied;
  }

  group('SpotWeldReviewSheet', () {
    testWidgets('accept-all apply reconstructs the edited note', (
      tester,
    ) async {
      final applied = await pumpAndClose(tester, result(), (t) async {
        await t.tap(find.textContaining('Apply'));
      });
      expect(applied, edited);
    });

    testWidgets('reject-all apply returns the prior note', (tester) async {
      final r = result();
      final applied = await pumpAndClose(tester, r, (t) async {
        for (var i = 0; i < r.hunks.length; i++) {
          final sw = find.byType(Switch).at(i);
          await t.ensureVisible(sw);
          await t.tap(sw);
          await t.pump();
        }
        await t.tap(find.textContaining('Apply'));
      });
      expect(applied, prior);
    });

    testWidgets('discard returns null', (tester) async {
      final applied = await pumpAndClose(tester, result(), (t) async {
        await t.tap(find.text('Discard'));
      });
      expect(applied, isNull);
    });

    testWidgets('findings top-list: linked finding scrolls+highlights', (
      tester,
    ) async {
      final r = result(
        findings: const [
          ScannerFinding(
            type: 'dose_sanity',
            severity: 'warning',
            message: 'Frequency change without new dose',
            evidence: 'miralax 17 g BID',
          ),
        ],
      );
      await pumpAndClose(tester, r, (t) async {
        expect(find.byIcon(Icons.chevron_right), findsOneWidget);
        await t.tap(find.text('Frequency change without new dose'));
        await t.pumpAndSettle();
        // Highlighted hunk renders the warning border.
        final highlighted = t
            .widgetList<Card>(find.byType(Card))
            .where(
              (c) =>
                  c.shape is RoundedRectangleBorder &&
                  (c.shape! as RoundedRectangleBorder).side.color ==
                      SensoriumColors.light.warning,
            );
        expect(highlighted, hasLength(1));
        await t.tap(find.text('Discard'));
      });
    });

    testWidgets('unlinked finding renders without a chevron', (tester) async {
      final r = result(
        findings: const [
          ScannerFinding(
            type: 'dropped_dictation',
            severity: 'warning',
            message: 'Dictation chunk not reflected',
            evidence: 'transfuse one unit',
          ),
        ],
      );
      await pumpAndClose(tester, r, (t) async {
        expect(find.byIcon(Icons.chevron_right), findsNothing);
        await t.tap(find.text('Discard'));
      });
    });
  });

  group('applyAcceptedHunks', () {
    test('subset application mixes edited and prior hunks', () {
      final hunks = computeDiffHunks(prior, edited);
      // The adjacent med-line edits collapse into one hunk; the appended
      // consult line is a separate hunk.
      expect(hunks.length, greaterThanOrEqualTo(2));
      // Accept only the first hunk (the med block).
      final applied = applyAcceptedHunks(prior, hunks, {0});
      expect(applied, contains('miralax 17 g BID'));
      expect(applied, contains('meropenem'));
      expect(applied, isNot(contains('Consult ID')));
    });

    test('all accepted equals edited, none accepted equals prior', () {
      final hunks = computeDiffHunks(prior, edited);
      final all = {for (var i = 0; i < hunks.length; i++) i};
      expect(applyAcceptedHunks(prior, hunks, all), edited);
      expect(applyAcceptedHunks(prior, hunks, const {}), prior);
    });
  });
}
