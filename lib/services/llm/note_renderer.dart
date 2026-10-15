/// Deterministic clean-up of a generated clinical note.
///
/// Deletes provably contentless text and moves whole sections. It NEVER
/// rewrites clinical text: a sentence that goes in comes out byte-identical or
/// does not come out at all. A post-pass that could reword clinical content
/// would be a second generator, with a second chance to be wrong.
///
/// WHY THIS EXISTS
/// Section order cannot be prompted into this model. Five interventions were
/// measured on the dev 40 — rule text, rule emphasis, a worked example
/// demonstrating the order, deleting the competing rules, and official
/// sampling — and section-order compliance stayed at 0% in every one, across
/// 560 notes. This pass takes it to 100%.
///
/// Measured on `exemplar_dev` (40 notes) in the harness:
///   section order            0%  -> 100%
///   A&P in its stated place  0%  -> 100%
///   empty labels        48 (36%) -> 0
///   vitals line w/ placeholder  18% -> 0%
///   placeholder-as-content   17  -> 0
///   duplicate lines           4  -> 0
///
/// WHAT IT CANNOT FIX — and a clean result here does NOT mean a good note:
/// a fact filed under the wrong problem, an Assessment and Plan carrying half
/// the note, an invented plan bullet, or content that never made it in. One
/// dev case scores perfectly after this pass *because* its Physical Exam is
/// deleted — a full neurological exam was performed in that encounter and
/// never captured. Deletion hides that.
///
/// Dart port of `thalamus/harness/render_note.py`.
library;

/// A heading compared without a trailing abbreviation, so `Past Medical
/// History (PMH)` (the merge prompt's palette) ranks with `Past Medical
/// History` (the multipass heading).
final RegExp _abbrev = RegExp(r'\s*\([A-Za-z&]+\)\s*$');
String _bare(String name) => name.replaceFirst(_abbrev, '').trim();

final RegExp _heading = RegExp(r'^##\s+(.+?)\s*$');
final RegExp _boldLabel = RegExp(r'^(\s*[-*]?\s*)(\*\*.+?:\*\*)(.*)$');
final RegExp _plainLabel = RegExp(r'^[A-Z][A-Za-z /()]{0,30}:\s*');
final RegExp _leadingBullet = RegExp(r'^[-*\s]*');
final RegExp _emptyValue = RegExp(r'^[\s.\-–—?:;,]*$');
// `not mentioned` is what a multipass turn answers when the visit had
// nothing for its section (`[NOT MENTIONED]`, see multipass_note.dart);
// a section that is only that is dropped here, the same as any other
// placeholder-only section.
final RegExp _placeholder = RegExp(
  r'\b(?:not documented|none discussed|none reported|not assessed|'
  'not applicable|not performed|not specified|not mentioned|'
  r'unremarkable|n/a)\b',
  caseSensitive: false,
);
final RegExp _vitalsLabel = RegExp(r'^\*\*Vitals:\*\*', caseSensitive: false);
final RegExp _danglingUnit = RegExp(r'^[A-Za-z0-9]+\s*[-–—?]$');

/// True when the whole line is a placeholder once any label is removed.
bool _isPlaceholderOnly(String text) {
  var t = text.trim().replaceFirst(_leadingBullet, '');
  t = t.replaceFirst(RegExp(r'^\*\*.+?:\*\*\s*'), '');
  t = t.replaceFirst(_plainLabel, '');
  t = t.replaceAll(RegExp(r'\.$'), '').trim();
  // `[NOT MENTIONED]` arrives bracketed.
  t = t.replaceAll(RegExp(r'^\[|\]$'), '').trim();
  if (t.isEmpty) return false;
  final m = _placeholder.firstMatch(t);
  return m != null && m.start == 0 && m.end == t.length;
}

/// Drops vitals that carry no measured value. The prompt bans placeholders in
/// this line outright; the dominant form in practice is the words, not
/// punctuation.
String cleanVitalsValue(String value) {
  final kept = value
      .split(',')
      .map((p) => p.trim())
      .where(
        (p) =>
            p.isNotEmpty &&
            !_placeholder.hasMatch(p) &&
            !p.endsWith('?') &&
            !p.contains('/?') &&
            !p.contains('[]') &&
            !_danglingUnit.hasMatch(p),
      )
      .toList();
  return kept.join(', ');
}

String _trimNewlines(String s) {
  var out = s;
  while (out.startsWith('\n')) {
    out = out.substring(1);
  }
  while (out.endsWith('\n')) {
    out = out.substring(0, out.length - 1);
  }
  return out;
}

class _Section {
  _Section(this.name);
  final String name;
  final List<String> body = [];
}

/// Clean [note] and put its sections in [order], the note type's own
/// display order (`displayOrder` in `assets/note_types/<id>.json`, read by
/// NoteTypeSpec). A section not in [order] keeps its place after the
/// listed ones.
///
/// [order] is required: the fixed list this replaced was written for the
/// follow-up note, so every other type's History of Present Illness, Reason
/// for Admission, ED Course and Medical Decision Making sank to the bottom
/// (40 of 40 phone admission notes opened with Assessment and Plan,
/// phone_admission40_gpu_a511ea8, measured 2026-10-15).
String renderNote(String note, {required List<String> order}) {
  final head = StringBuffer();
  final sections = <_Section>[];
  _Section? current;

  for (final line in note.split('\n')) {
    final m = _heading.firstMatch(line);
    if (m != null) {
      current = _Section(m.group(1)!.trim());
      sections.add(current);
    } else if (current == null) {
      head.writeln(line);
    } else {
      current.body.add(line);
    }
  }

  final seen = <String>{};
  final kept = <_Section>[];
  for (final s in sections) {
    final body = <String>[];
    for (final line in s.body) {
      final t = line.trim();
      if (t.isEmpty) {
        body.add(line);
        continue;
      }

      final lm = _boldLabel.firstMatch(line);
      if (lm != null && _vitalsLabel.hasMatch(lm.group(2)!)) {
        final v = cleanVitalsValue(lm.group(3)!);
        if (v.replaceAll(RegExp(r'[\s.]'), '').isEmpty) continue;
        body.add('${lm.group(1)}${lm.group(2)} $v');
        continue;
      }
      if (lm != null && _emptyValue.hasMatch(lm.group(3)!)) continue;
      if (lm != null && _isPlaceholderOnly(lm.group(3)!)) continue;
      if (_isPlaceholderOnly(t)) continue;

      final key = t
          .toLowerCase()
          .replaceFirst(RegExp(r'^[-*0-9.\s]+'), '')
          .split(RegExp(r'\s+'))
          .join(' ');
      if (key.length > 25 && !seen.add(key)) continue;

      body.add(line);
    }
    if (body.any((l) => l.trim().isNotEmpty)) {
      kept
        ..add(_Section(s.name))
        ..last.body.addAll(body);
    }
  }

  final wanted = [for (final s in order) _bare(s)];
  int rank(String name) {
    final i = wanted.indexOf(_bare(name));
    return i < 0 ? wanted.length : i;
  }

  final indexed = List.generate(kept.length, (i) => i)
    ..sort((a, b) {
      final c = rank(kept[a].name).compareTo(rank(kept[b].name));
      return c != 0 ? c : a.compareTo(b);
    });

  final out = indexed
      .map(
        // Strip only NEWLINES, never spaces: trim() would eat the leading
        // indentation of a nested plan bullet and silently reflow the note.
        (i) =>
            '## ${kept[i].name}\n'
            '${_trimNewlines(kept[i].body.join('\n'))}',
      )
      .join('\n\n');

  final preamble = head.toString().trim();
  final joiner = preamble.isEmpty ? '' : '\n';
  return '$preamble$joiner$out'.trim();
}
