import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/widgets/note_editor.dart';

void main() {
  Widget wrapInApp(Widget child) {
    return MaterialApp(home: Scaffold(body: child));
  }

  /// Pumps a NoteEditor and returns the state handle + a mutable record
  /// of the last onChanged payload.
  Future<(NoteEditorState, ValueNotifier<String?>, GlobalKey<NoteEditorState>)>
  pumpEditor(
    WidgetTester tester, {
    String initial = '',
  }) async {
    final key = GlobalKey<NoteEditorState>();
    final lastChanged = ValueNotifier<String?>(null);
    await tester.pumpWidget(
      wrapInApp(
        NoteEditor(
          key: key,
          initialText: initial,
          onChanged: (s) => lastChanged.value = s,
        ),
      ),
    );
    return (key.currentState!, lastChanged, key);
  }

  group('NoteEditor tentative/commit/clear', () {
    testWidgets('setTentative inserts text with composing range '
        'and does not fire onChanged', (tester) async {
      final (state, lastChanged, _) = await pumpEditor(tester);

      state.setTentative('hello');
      await tester.pump();

      // The controller text holds the tentative content.
      final textField = tester.widget<TextField>(find.byType(TextField));
      expect(textField.controller!.text, 'hello');
      expect(
        textField.controller!.value.composing,
        const TextRange(start: 0, end: 5),
      );
      // Tentative should NOT be considered committed content.
      expect(lastChanged.value, isNull);
    });

    testWidgets('consecutive setTentative calls replace prior tentative', (
      tester,
    ) async {
      final (state, _, _) = await pumpEditor(tester);

      state.setTentative('first preview');
      await tester.pump();
      state.setTentative('second longer preview');
      await tester.pump();

      final textField = tester.widget<TextField>(find.byType(TextField));
      expect(textField.controller!.text, 'second longer preview');
      expect(
        textField.controller!.value.composing,
        const TextRange(start: 0, end: 21),
      );
    });

    testWidgets('commitTentative replaces tentative with final text, '
        'clears composing, and fires onChanged', (tester) async {
      final (state, lastChanged, _) = await pumpEditor(tester);

      state.setTentative('chest pain');
      await tester.pump();
      state.commitTentative('chest pain radiating to left arm');
      await tester.pump();

      final textField = tester.widget<TextField>(find.byType(TextField));
      expect(textField.controller!.text, 'chest pain radiating to left arm');
      expect(textField.controller!.value.composing, TextRange.empty);
      expect(lastChanged.value, 'chest pain radiating to left arm');
    });

    testWidgets('commitTentative without prior tentative inserts at cursor '
        'and fires onChanged', (tester) async {
      final (state, lastChanged, _) = await pumpEditor(tester);

      state.commitTentative('first committed text');
      await tester.pump();

      final textField = tester.widget<TextField>(find.byType(TextField));
      expect(textField.controller!.text, 'first committed text');
      expect(textField.controller!.value.composing, TextRange.empty);
      expect(lastChanged.value, 'first committed text');
    });

    testWidgets(
      'clearTentative removes tentative text without firing onChanged',
      (tester) async {
        final (state, lastChanged, _) = await pumpEditor(
          tester,
          initial: 'note',
        );

        state.setTentative(' preview tail');
        await tester.pump();
        state.clearTentative();
        await tester.pump();

        final textField = tester.widget<TextField>(find.byType(TextField));
        expect(textField.controller!.text, 'note');
        expect(textField.controller!.value.composing, TextRange.empty);
        // onChanged must not fire — tentative was never committed content.
        expect(lastChanged.value, isNull);
      },
    );

    testWidgets('clearTentative is a no-op when no tentative is active', (
      tester,
    ) async {
      final (state, lastChanged, _) = await pumpEditor(tester, initial: 'note');

      state.clearTentative();
      await tester.pump();

      final textField = tester.widget<TextField>(find.byType(TextField));
      expect(textField.controller!.text, 'note');
      expect(lastChanged.value, isNull);
    });

    testWidgets('commit after commit appends (tentative markers cleared)', (
      tester,
    ) async {
      final (state, lastChanged, _) = await pumpEditor(tester);

      state.commitTentative('first.');
      await tester.pump();
      state.commitTentative(' second.');
      await tester.pump();

      final textField = tester.widget<TextField>(find.byType(TextField));
      expect(textField.controller!.text, 'first. second.');
      expect(lastChanged.value, 'first. second.');
    });

    testWidgets(
      'setTentative after commit inserts at cursor (post-commit position)',
      (tester) async {
        final (state, _, _) = await pumpEditor(tester);

        state.commitTentative('committed.');
        await tester.pump();
        state.setTentative(' preview');
        await tester.pump();

        final textField = tester.widget<TextField>(find.byType(TextField));
        expect(textField.controller!.text, 'committed. preview');
        expect(
          textField.controller!.value.composing,
          const TextRange(start: 10, end: 18),
        );
      },
    );

    testWidgets(
      'initialText updates from parent do not clobber tentative content',
      (tester) async {
        final key = GlobalKey<NoteEditorState>();
        var parentText = 'base';
        Widget build() => MaterialApp(
          home: Scaffold(
            body: NoteEditor(
              key: key,
              initialText: parentText,
              onChanged: (s) => parentText = s,
            ),
          ),
        );

        await tester.pumpWidget(build());
        key.currentState!.setTentative(' preview');
        await tester.pump();

        // Parent rebuilds with same initialText ('base'); didUpdateWidget
        // should NOT strip the tentative preview from the controller.
        await tester.pumpWidget(build());
        final textField = tester.widget<TextField>(find.byType(TextField));
        expect(textField.controller!.text, 'base preview');
      },
    );
  });

  group('NoteEditor shrinkWrap (conversation layout)', () {
    testWidgets(
      'shrinkWrap editor grows with content inside a ListView '
      '(no nested scrolling: full note is laid out)',
      (tester) async {
        final longNote = List.generate(
          80,
          (i) => 'Assessment line $i with some clinical content.',
        ).join('\n');
        await tester.pumpWidget(
          wrapInApp(
            ListView(
              children: [
                NoteEditor(
                  shrinkWrap: true,
                  initialText: longNote,
                  onChanged: (_) {},
                ),
              ],
            ),
          ),
        );

        // The TextField must NOT be in expands mode (that requires a
        // bounded height and scrolls internally — the nested-scroll trap).
        final textField = tester.widget<TextField>(find.byType(TextField));
        expect(textField.expands, isFalse);
        expect(textField.maxLines, isNull);

        // The editor lays out at content height: far taller than the old
        // fixed 400px box, extending beyond the viewport for the outer
        // ListView to scroll.
        final editorHeight = tester.getSize(find.byType(NoteEditor)).height;
        expect(editorHeight, greaterThan(600));
      },
    );

    testWidgets('default (dictation) editor still fills bounded parent '
        'with internal scrolling', (tester) async {
      await tester.pumpWidget(
        wrapInApp(
          Column(
            children: [
              Expanded(
                child: NoteEditor(
                  initialText: 'short',
                  onChanged: (_) {},
                ),
              ),
            ],
          ),
        ),
      );
      final textField = tester.widget<TextField>(find.byType(TextField));
      expect(textField.expands, isTrue);
    });
  });
}
