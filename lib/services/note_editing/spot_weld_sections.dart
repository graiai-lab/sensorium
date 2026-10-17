/// Spot-weld by section: the note type's own note-writing turns, asked as
/// edits of the note the app holds.
///
/// Grey, 2026-10-17: lean as close to the note-writing prompts as we can,
/// since we know those work, then fix what the runs show. So the edit is
/// the multipass note, re-run with three changes and no others:
///
///  1. The first turn carries the existing note and the dictation where
///     note writing carries the transcript ([editContext]).
///  2. Each ask is the note type's own ask with the edit wording swapped in
///     ([editInstruction]): start from that section of the existing note
///     and keep its lines; anything in the note or the dictation may go in,
///     where note writing says anything said in the conversation may.
///  3. A section of the existing note that no turn writes is kept as it was
///     ([assembleEdit]), so a heading the clinician added is never lost.
///
/// Pure Dart (no Flutter), so the Linux tools assemble with this same code.
library;

import 'package:sensorium/services/llm/multipass_render.dart';
import 'package:sensorium/services/llm/note_renderer.dart';

/// One turn of a note type's file: the section, its variant id, the ask.
typedef EditTurn = ({String section, String variant, String instruction});

const String _saidRule =
    'Anything said in the conversation may go in the note.';
const String _editSaidRule =
    'Anything in the existing note or the dictation may go in the note.';
const String _emptyRule =
    'If nothing is mentioned just return [NOT MENTIONED].';
const String _editEmptyRule =
    'If neither the existing note nor the dictation has anything for this '
    'section, just return [NOT MENTIONED].';
const String _groupedEmptyRule =
    'If nothing is mentioned for a section just return [NOT MENTIONED] '
    'under its heading.';
const String _editGroupedEmptyRule =
    'If neither the existing note nor the dictation has anything for a '
    'section, just return [NOT MENTIONED] under its heading.';
const String _firstTurnNote = 'section of a clinical note for this visit.';
const String _editFirstTurnNote = 'section of the edited note.';
const String _keepOne =
    'Start from this section of the existing note: keep its lines as '
    'written, and add or change only what the dictation says for this '
    'section.';
const String _keepMany =
    'Start from these sections of the existing note: keep their lines as '
    'written, and add or change only what the dictation says for them.';

final RegExp _quotedHeading = RegExp('"## ([^"]+)"');

/// The headings [instruction] asks for, in order: each `"## X"` it quotes.
List<String> turnHeadings(String instruction) => [
  for (final m in _quotedHeading.allMatches(instruction)) m.group(1)!,
];

/// The note-writing ask [instruction] as an edit ask.
///
/// Throws [StateError] when the ask lacks a sentence the edit wording
/// replaces: an ask that still said "anything said in the conversation"
/// would point the model at a conversation it was never given.
String editInstruction(String instruction) {
  var s = instruction;
  if (!s.contains(_saidRule)) {
    throw StateError('ask has no "$_saidRule": $instruction');
  }
  s = s.replaceFirst(_saidRule, _editSaidRule);
  if (s.contains(_groupedEmptyRule)) {
    s = s.replaceFirst(_groupedEmptyRule, _editGroupedEmptyRule);
  } else if (s.contains(_emptyRule)) {
    s = s.replaceFirst(_emptyRule, _editEmptyRule);
  } else {
    throw StateError('ask has no [NOT MENTIONED] rule: $instruction');
  }
  s = s.replaceFirst(_firstTurnNote, _editFirstTurnNote);
  final headings = turnHeadings(s);
  if (headings.isEmpty) {
    throw StateError('ask names no "## " heading: $instruction');
  }
  // After the first sentence, the one naming the section(s).
  final end = s.indexOf('. ') + 1;
  if (end <= 0) throw StateError('ask is one sentence: $instruction');
  final keep = headings.length > 1 ? _keepMany : _keepOne;
  return '${s.substring(0, end)} $keep${s.substring(end)}';
}

/// Every turn of a note type, asked as an edit.
List<EditTurn> editTurns(List<EditTurn> noteTurns) => [
  for (final t in noteTurns)
    (
      section: t.section,
      variant: '${t.variant}-edit',
      instruction: editInstruction(t.instruction),
    ),
];

/// What the first turn carries before its ask, where note writing carries
/// the transcript.
String editContext({required String priorNote, required String dictation}) =>
    'The existing note:\n${priorNote.trim()}\n\n'
    "The clinician's dictation, with changes for the note:\n"
    '${dictation.trim()}';

final RegExp _h2 = RegExp(r'^##\s+(.+?)\s*$');

/// [note] as (heading, block) pairs; the block keeps its heading line. Text
/// before the first heading has heading ''.
List<(String, String)> _blocks(String note) {
  final out = <(String, String)>[];
  var head = '';
  var buf = <String>[];
  for (final line in note.split('\n')) {
    final m = _h2.firstMatch(line);
    if (m != null) {
      if (buf.join('\n').trim().isNotEmpty) out.add((head, buf.join('\n')));
      head = m.group(1)!;
      buf = [line];
    } else {
      buf.add(line);
    }
  }
  if (buf.join('\n').trim().isNotEmpty) out.add((head, buf.join('\n')));
  return out;
}

/// The edited note from each turn's answer.
///
/// [sections] maps each turn's section to what the model answered. They
/// are assembled exactly as a written note is (sumChunks over the one
/// conversation, then renderMultipass in turn order); every section of
/// [priorNote] that no turn writes is added back unchanged; and the whole
/// is rendered in the note type's [displayOrder], as the app does before it
/// saves a note.
String assembleEdit({
  required String priorNote,
  required Map<String, String> sections,
  required List<EditTurn> turns,
  required List<String> displayOrder,
  required Set<String> grouped,
}) {
  final order = <String>[];
  for (final t in turns) {
    if (!order.contains(t.section)) order.add(t.section);
  }
  final written = renderMultipass(
    sumChunks([sections], grouped: grouped),
    order,
    grouped: grouped,
  );
  final covered = {
    for (final t in turns) ...turnHeadings(t.instruction),
    for (final t in turns) t.section,
  };
  final kept = [
    for (final (head, block) in _blocks(priorNote))
      if (!covered.contains(head)) block.trim(),
  ];
  final note = [written, ...kept].where((b) => b.isNotEmpty).join('\n\n');
  return renderNote(note, order: displayOrder).trim();
}
