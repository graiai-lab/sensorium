import 'package:flutter/material.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/widgets/note_editor.dart';

void main() {
  Widget wrapInApp(Widget child) {
    return MaterialApp(
      localizationsDelegates: const [FlutterQuillLocalizations.delegate],
      home: Scaffold(body: child),
    );
  }

  /// The editor's visible text (Quill ends every document with a newline).
  String shown(NoteEditorState s) {
    final t = s.controller.document.toPlainText();
    return t.substring(0, t.length - 1);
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
    testWidgets('setTentative inserts text marked as tentative '
        'and does not fire onChanged', (tester) async {
      final (state, lastChanged, _) = await pumpEditor(tester);

      state.setTentative('hello');
      await tester.pump();

      expect(shown(state), 'hello');
      expect(state.tentativeRange, const TextRange(start: 0, end: 5));
      // Tentative should NOT be considered committed content.
      expect(lastChanged.value, isNull);
      expect(state.markdown, '');
    });

    testWidgets('consecutive setTentative calls replace prior tentative', (
      tester,
    ) async {
      final (state, _, _) = await pumpEditor(tester);

      state.setTentative('first preview');
      await tester.pump();
      state.setTentative('second longer preview');
      await tester.pump();

      expect(shown(state), 'second longer preview');
      expect(state.tentativeRange, const TextRange(start: 0, end: 21));
    });

    testWidgets('commitTentative replaces tentative with final text, '
        'clears the mark, and fires onChanged', (tester) async {
      final (state, lastChanged, _) = await pumpEditor(tester);

      state.setTentative('chest pain');
      await tester.pump();
      state.commitTentative('chest pain radiating to left arm');
      await tester.pump();

      expect(shown(state), 'chest pain radiating to left arm');
      expect(state.tentativeRange, isNull);
      expect(lastChanged.value, 'chest pain radiating to left arm');
    });

    testWidgets('commitTentative without prior tentative inserts at cursor '
        'and fires onChanged', (tester) async {
      final (state, lastChanged, _) = await pumpEditor(tester);

      state.commitTentative('first committed text');
      await tester.pump();

      expect(shown(state), 'first committed text');
      expect(state.tentativeRange, isNull);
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

        expect(shown(state), 'note');
        expect(state.tentativeRange, isNull);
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

      expect(shown(state), 'note');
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

      expect(shown(state), 'first. second.');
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

        expect(shown(state), 'committed. preview');
        expect(state.tentativeRange, const TextRange(start: 10, end: 18));
      },
    );

    testWidgets(
      'initialText updates from parent do not clobber tentative content',
      (tester) async {
        final key = GlobalKey<NoteEditorState>();
        var parentText = 'base';
        Widget build() => wrapInApp(
          NoteEditor(
            key: key,
            initialText: parentText,
            onChanged: (s) => parentText = s,
          ),
        );

        await tester.pumpWidget(build());
        // Cursor at the end, as dictation leaves it.
        key.currentState!.controller.updateSelection(
          const TextSelection.collapsed(offset: 4),
          ChangeSource.local,
        );
        key.currentState!.setTentative(' preview');
        await tester.pump();

        // Parent rebuilds with same initialText ('base'); didUpdateWidget
        // should NOT strip the tentative preview from the document.
        await tester.pumpWidget(build());
        expect(shown(key.currentState!), 'base preview');
      },
    );
  });

  group('NoteEditor shows the note formatted, hands back markdown', () {
    const note = '## Plan\n* **Assessment:** chest pain\n    * Admit.';

    testWidgets('no markdown markers are shown', (tester) async {
      final (state, _, _) = await pumpEditor(tester, initial: note);
      expect(shown(state), 'Plan\nAssessment: chest pain\nAdmit.');
      expect(state.markdown, note);
    });

    testWidgets('dictated text after a bold label is plain, and onChanged '
        'carries the whole note as markdown', (tester) async {
      final (state, lastChanged, _) = await pumpEditor(tester, initial: note);
      // After "Assessment:" (Plan\n = 5, "Assessment:" = 11).
      state.controller.updateSelection(
        const TextSelection.collapsed(offset: 16),
        ChangeSource.local,
      );
      state.insertAtCursor(' worse');
      await tester.pump();
      expect(
        lastChanged.value,
        '## Plan\n* **Assessment:** worse chest pain\n    * Admit.',
      );
    });

    // On a phone, Quill asks for focus (and the keyboard) on every change
    // the controller reports unless `ignoreFocusOnTextChange` is set, and
    // focus stops the editor taking the parent's text: take 15 opened the
    // keyboard and froze on the note's first heading. flutter_test treats
    // the keyboard as already shown, so the request itself never happens in
    // a test; what can be checked is the flag on every such change.
    List<bool> flagsDuring(NoteEditorState s, void Function() act) {
      final flags = <bool>[];
      void listen() => flags.add(s.controller.ignoreFocusOnTextChange);
      s.controller.addListener(listen);
      act();
      s.controller.removeListener(listen);
      return flags;
    }

    testWidgets('a streaming note never asks for focus', (tester) async {
      final key = GlobalKey<NoteEditorState>();
      var text = '';
      Widget build() => wrapInApp(
        NoteEditor(key: key, initialText: text, onChanged: (_) {}),
      );
      await tester.pumpWidget(build());
      final flags = <bool>[];
      void listen() =>
          flags.add(key.currentState!.controller.ignoreFocusOnTextChange);
      key.currentState!.controller.addListener(listen);
      for (final next in [
        '## History of Present Illness\n*',
        '## History of Present Illness\n* Jaw pain.',
        '## Reason for Admission\n* Jaw pain.',
      ]) {
        text = next;
        await tester.pumpWidget(build());
        expect(key.currentState!.markdown, next);
      }
      key.currentState!.controller.removeListener(listen);
      expect(flags, isNotEmpty);
      expect(flags, everyElement(isTrue));
    });

    testWidgets('dictation inserts never ask for focus either', (
      tester,
    ) async {
      final (state, _, _) = await pumpEditor(tester, initial: 'note');
      final flags = flagsDuring(state, () {
        state
          ..setTentative(' preview')
          ..commitTentative(' final')
          ..insertAtCursor(' more')
          ..setTentative(' again')
          ..clearTentative();
      });
      expect(flags, isNotEmpty);
      expect(flags, everyElement(isTrue));
    });

    testWidgets('a new note from the parent replaces the shown note', (
      tester,
    ) async {
      final key = GlobalKey<NoteEditorState>();
      var text = '## A\n* one';
      String? changed;
      Widget build() => wrapInApp(
        NoteEditor(
          key: key,
          initialText: text,
          onChanged: (s) => changed = s,
        ),
      );
      await tester.pumpWidget(build());
      text = '## A\n* one\n* two';
      await tester.pumpWidget(build());
      expect(shown(key.currentState!), 'A\none\ntwo');
      // Loading the parent's text is not an edit.
      expect(changed, isNull);
    });
  });

  group('NoteEditor reveals a section inside the page scroll', () {
    // The admission note in display order; each section long enough that
    // the note is several screens tall.
    final sections = ['Reason for Admission', 'Assessment and Plan', 'Data'];
    final note = [
      for (final h in sections)
        '## $h\n${List.generate(30, (i) => '* $h line $i').join('\n')}',
    ].join('\n\n');

    Future<(NoteEditorState, ScrollController)> pumpInPage(
      WidgetTester tester,
    ) async {
      final key = GlobalKey<NoteEditorState>();
      final scroll = ScrollController();
      await tester.pumpWidget(
        wrapInApp(
          ListView(
            controller: scroll,
            children: [
              // The transcript above the note (short enough that the lazy
              // list builds the note, as it has by the time one streams).
              const SizedBox(height: 300),
              NoteEditor(
                key: key,
                shrinkWrap: true,
                initialText: note,
                onChanged: (_) {},
              ),
            ],
          ),
        ),
      );
      return (key.currentState!, scroll);
    }

    bool onScreen(WidgetTester tester, String text) {
      final view = tester.view.physicalSize / tester.view.devicePixelRatio;
      // Quill paints each line as a RichText; find.text does not see it.
      final r = tester.getRect(
        find
            .byWidgetPredicate(
              (w) => w is RichText && w.text.toPlainText().contains(text),
            )
            .first,
      );
      return r.top >= 0 && r.bottom <= view.height;
    }

    testWidgets('the end of the section being written is brought on screen', (
      tester,
    ) async {
      final (state, _) = await pumpInPage(tester);
      expect(onScreen(tester, 'Data line 29'), isFalse);
      state.revealSection('Data');
      await tester.pumpAndSettle();
      expect(onScreen(tester, 'Data line 29'), isTrue);

      state.revealSection('Reason for Admission');
      await tester.pumpAndSettle();
      expect(onScreen(tester, 'Reason for Admission line 29'), isTrue);
    });

    testWidgets('revealTop brings the first section on screen', (
      tester,
    ) async {
      final (state, scroll) = await pumpInPage(tester);
      scroll.jumpTo(scroll.position.maxScrollExtent);
      await tester.pump();
      expect(onScreen(tester, 'Reason for Admission line 0'), isFalse);
      state.revealTop();
      await tester.pumpAndSettle();
      expect(onScreen(tester, 'Reason for Admission'), isTrue);
    });

    testWidgets('an unknown section is a no-op', (tester) async {
      final (state, scroll) = await pumpInPage(tester);
      state.revealSection('Plan of Care');
      await tester.pumpAndSettle();
      expect(scroll.offset, 0);
    });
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

        // Not scrollable itself (that requires a bounded height and
        // scrolls internally — the nested-scroll trap).
        final editor = tester.widget<QuillEditor>(find.byType(QuillEditor));
        expect(editor.config.scrollable, isFalse);
        expect(editor.config.expands, isFalse);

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
      final editor = tester.widget<QuillEditor>(find.byType(QuillEditor));
      expect(editor.config.expands, isTrue);
      expect(editor.config.scrollable, isTrue);
    });
  });
}
