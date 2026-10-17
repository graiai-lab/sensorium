import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/models/note_type.dart';
import 'package:sensorium/services/llm/note_renderer.dart';
import 'package:sensorium/services/llm/note_type_spec.dart';
import 'package:sensorium/services/note_editing/spot_weld_sections.dart';

/// What a turn would answer if the model gave back the existing note's own
/// text for it: the bullets for a plain section, every asked sub-section
/// with its heading for a grouped one, [NOT MENTIONED] when the note has
/// none of it.
Map<String, String> echoAnswers(String note, List<EditTurn> turns) {
  final blocks = <String, String>{};
  String? head;
  final buf = <String>[];
  void flush() {
    if (head != null) blocks[head] = buf.join('\n').trim();
    buf.clear();
  }

  for (final line in note.split('\n')) {
    final m = RegExp(r'^##\s+(.+?)\s*$').firstMatch(line);
    if (m != null) {
      flush();
      head = m.group(1);
    } else {
      buf.add(line);
    }
  }
  flush();
  final out = <String, String>{};
  for (final t in turns) {
    final heads = turnHeadings(t.instruction);
    if (heads.length > 1) {
      final parts = [
        for (final h in heads)
          if (blocks.containsKey(h)) '## $h\n${blocks[h]}',
      ];
      out[t.section] = parts.isEmpty ? '[NOT MENTIONED]' : parts.join('\n\n');
    } else {
      out[t.section] = blocks[t.section] ?? '[NOT MENTIONED]';
    }
  }
  return out;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(NoteTypeSpec.debugClearCache);

  test('every ask of every note type converts to an edit ask', () async {
    for (final type in NoteType.values) {
      final spec = await NoteTypeSpec.load(type);
      for (final t in editTurns(spec.turns)) {
        final reason = '${type.name} ${t.section}';
        expect(
          t.instruction,
          isNot(contains('said in the conversation')),
          reason: reason,
        );
        expect(
          t.instruction,
          isNot(contains('for this visit')),
          reason: reason,
        );
        expect(
          t.instruction,
          contains(
            'Anything in the existing note or the dictation may go in the '
            'note.',
          ),
          reason: reason,
        );
        expect(t.instruction, contains('Start from th'), reason: reason);
        expect(t.instruction, contains('[NOT MENTIONED]'), reason: reason);
      }
    }
  });

  test(
    'an edit ask keeps every other sentence of the note-writing ask',
    () async {
      // Lean as close to the note-writing asks as we can (Grey, 2026-10-17):
      // only the conversation rule, the empty rule and "for this visit" are
      // replaced; the rest of each ask is carried over word for word.
      const grouped =
          'If nothing is mentioned for a section just return [NOT MENTIONED] '
          'under its heading.';
      const replaced = {
        'Anything said in the conversation may go in the note.',
        'If nothing is mentioned just return [NOT MENTIONED].',
        grouped,
      };
      for (final type in NoteType.values) {
        final spec = await NoteTypeSpec.load(type);
        for (final t in spec.turns) {
          final edit = editInstruction(t.instruction);
          final sentences = t.instruction
              .replaceFirst(
                'section of a clinical note for this visit.',
                'section of the edited note.',
              )
              .split(RegExp(r'(?<=\.)\s+'));
          for (final s in sentences.where((s) => !replaced.contains(s))) {
            expect(edit, contains(s), reason: '${type.name} ${t.section}: $s');
          }
        }
      }
    },
  );

  test('the keep sentence follows the sentence naming the section', () {
    const ask =
        'Now write the "## Medications" section of the same note. One fact '
        'per bullet point. Anything said in the conversation may go in the '
        'note. Anything else may not. If nothing is mentioned just return '
        '[NOT MENTIONED]. Output nothing else.';
    expect(
      editInstruction(ask),
      startsWith(
        'Now write the "## Medications" section of the same note. Start '
        'from this section of the existing note: keep its lines as written, '
        'and add or change only what the dictation says for this section. '
        'One fact per bullet point.',
      ),
    );
  });

  test('an ask without the conversation rule is refused', () {
    expect(
      () => editInstruction(
        'Now write the "## Data" section of the same note. If nothing is '
        'mentioned just return [NOT MENTIONED].',
      ),
      throwsStateError,
    );
  });

  test('echoed answers rebuild a note of every note type unchanged', () async {
    for (final type in NoteType.values) {
      final spec = await NoteTypeSpec.load(type);
      final turns = editTurns(spec.turns);
      final note = renderNote(
        [
          for (final s in spec.displayOrder) '## $s\n* A fact about $s.',
        ].join('\n\n'),
        order: spec.displayOrder,
      ).trim();
      final edited = assembleEdit(
        priorNote: note,
        sections: echoAnswers(note, turns),
        turns: turns,
        displayOrder: spec.displayOrder,
        grouped: spec.grouped,
      );
      expect(edited, note, reason: type.name);
    }
  });

  test('echoed answers rebuild all 170 spot-weld priors unchanged', () async {
    // The priors are rendered notes of five note types (consult has none).
    final rows = File('test/fixtures/spot_weld_adds/cases.jsonl')
        .readAsLinesSync()
        .where((l) => l.trim().isNotEmpty)
        .map((l) => jsonDecode(l) as Map<String, dynamic>)
        .toList();
    expect(rows, hasLength(170));
    final types = <String>{};
    for (final r in rows) {
      final spec = await NoteTypeSpec.loadId(r['noteType'] as String);
      types.add(spec.noteType);
      final turns = editTurns(spec.turns);
      final prior = r['prior'] as String;
      final edited = assembleEdit(
        priorNote: prior,
        sections: echoAnswers(prior, turns),
        turns: turns,
        displayOrder: spec.displayOrder,
        grouped: spec.grouped,
      );
      // The one difference: a section's first line comes back without its
      // indent. Assembly trims each section as note writing does
      // (sumSection), and 38 sections in 37 of these priors open on an
      // indented sub-bullet. The scorer compares stripped lines.
      final firstLineFlush = prior.replaceAllMapped(
        RegExp(r'^(## .+\n) +', multiLine: true),
        (m) => m.group(1)!,
      );
      expect(edited, firstLineFlush, reason: r['id'] as String);
    }
    expect(types, hasLength(5));
  });

  test('a section of the existing note that no turn writes is kept', () async {
    final spec = await NoteTypeSpec.load(NoteType.inpatientSoap);
    final turns = editTurns(spec.turns);
    const prior =
        '## Assessment and Plan\n* Continue lisinopril.\n\n'
        '## Hospital Course\n* Admitted on Monday.';
    final edited = assembleEdit(
      priorNote: prior,
      sections: {
        for (final t in turns) t.section: '[NOT MENTIONED]',
        'Assessment and Plan': '* Continue lisinopril.\n* Start aspirin.',
      },
      turns: turns,
      displayOrder: spec.displayOrder,
      grouped: spec.grouped,
    );
    expect(edited, contains('## Hospital Course\n* Admitted on Monday.'));
    expect(edited, contains('* Start aspirin.'));
  });

  test('the first turn carries the note and the dictation', () {
    final c = editContext(
      priorNote: '  ## Data\n* Hgb 8.4.\n',
      dictation: ' Hgb 7.9 today. ',
    );
    expect(
      c,
      'The existing note:\n## Data\n* Hgb 8.4.\n\n'
      "The clinician's dictation, with changes for the note:\n"
      'Hgb 7.9 today.',
    );
  });
}
