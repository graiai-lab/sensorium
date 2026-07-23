import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/models/mdm_result.dart';
import 'package:sensorium/screens/encounter_viewer_screen.dart';
import 'package:sensorium/theme.dart';

void main() {
  Widget wrap(Widget child) => MaterialApp(
    theme: sensoriumTheme(Brightness.light),
    home: child,
  );

  testWidgets('shows note tab content and switches to transcript', (
    tester,
  ) async {
    await tester.pumpWidget(
      wrap(
        EncounterViewerScreen(
          title: 'Conversation',
          note: '## Chief Complaint (CC)\nFollow-up.',
          transcript: 'Good morning. Come on in.',
          startTime: DateTime(2026, 7, 23, 14, 30),
        ),
      ),
    );

    expect(find.text('Conversation'), findsOneWidget);
    expect(find.text('2026-07-23 14:30'), findsOneWidget);
    expect(find.textContaining('Chief Complaint'), findsOneWidget);

    await tester.tap(find.text('Transcript'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Good morning'), findsOneWidget);
  });

  testWidgets('MDM tab shows saved analysis when present', (tester) async {
    const entity = MdmEntity(
      text: 'hypertension',
      type: MdmEntityType.problemModerate,
      startOffset: 0,
      endOffset: 12,
    );
    await tester.pumpWidget(
      wrap(
        EncounterViewerScreen(
          title: 'Conversation',
          note: 'note',
          transcript: 't',
          mdmResult: MdmResult.fromEntities(const [entity]),
        ),
      ),
    );

    await tester.tap(find.text('MDM'));
    await tester.pumpAndSettle();
    // MdmPanel renders category summaries, not raw entity text.
    expect(find.text('Problems'), findsOneWidget);
    expect(find.textContaining('No MDM analysis'), findsNothing);
  });

  testWidgets('MDM tab explains when no analysis was saved', (tester) async {
    await tester.pumpWidget(
      wrap(
        const EncounterViewerScreen(
          title: 'Dictation',
          note: 'note',
          transcript: '',
        ),
      ),
    );

    await tester.tap(find.text('MDM'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('No MDM analysis was saved'),
      findsOneWidget,
    );

    await tester.tap(find.text('Transcript'));
    await tester.pumpAndSettle();
    expect(find.textContaining('No transcript was saved'), findsOneWidget);
  });
}
