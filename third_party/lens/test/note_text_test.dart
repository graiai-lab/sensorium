import 'dart:convert';
import 'dart:io';

import 'package:lens/src/bio_decoder.dart';
import 'package:lens/src/note_text.dart';
import 'package:test/test.dart';

/// The strip must equal the training cleaner's output exactly, and its map
/// must point every kept code unit at the same code unit of the note.
///
/// Expected text comes from annotate/clean_notes.py clean_markdown itself
/// (tool/markdown_strip_fixture.py): edge cases and 20 generator notes.
void main() {
  final fixture =
      jsonDecode(
            File(
              '${Directory.current.path}/test/fixtures/markdown_strip.json',
            ).readAsStringSync(),
          )
          as Map<String, dynamic>;
  final cases = (fixture['cases'] as List).cast<Map<String, dynamic>>();

  test('fixture has the edge cases and the generator notes', () {
    final names = cases.map((c) => c['name'] as String).toList();
    expect(names, contains('bold_makes_heading'));
    expect(names.where((n) => n.startsWith('note:')).length, 20);
  });

  for (final c in cases) {
    final name = c['name'] as String;
    final input = c['input'] as String;
    test('$name: same text as clean_markdown, map back is exact', () {
      final s = stripMarkdown(input);
      expect(s.text, c['stripped']);
      var last = -1;
      final kept = <int>{};
      for (var i = 0; i < s.text.length; i++) {
        final at = s.toOriginal(i, i + 1).start;
        expect(at, greaterThan(last));
        expect(input.codeUnitAt(at), s.text.codeUnitAt(i));
        kept.add(at);
        last = at;
      }
      for (var j = 0; j < input.length; j++) {
        if (!kept.contains(j)) expect('*# '.contains(input[j]), isTrue);
      }
    });
  }

  test('a span keeps markdown inside it and drops it at the ends', () {
    const note = '**Assessment:** community **pneumonia**\n## Plan';
    final s = stripMarkdown(note);
    expect(s.text, 'Assessment: community pneumonia\nPlan');
    AnnotatedEntity at(String t, int start) => AnnotatedEntity(
      text: t,
      type: 'PROBLEM',
      subtype: 'HIGH',
      startChar: start,
      endChar: start + t.length,
    );
    final word = s.entityToOriginal(at('pneumonia', s.text.indexOf('pneu')));
    expect(word.text, 'pneumonia');
    expect(note.substring(word.startChar, word.endChar), 'pneumonia');
    final wide = s.entityToOriginal(at('Assessment: community', 0));
    expect(wide.text, 'Assessment:** community');
    expect(wide.startChar, 2);
    final plan = s.entityToOriginal(at('Plan', s.text.indexOf('Plan')));
    expect((plan.startChar, plan.text), (note.indexOf('Plan'), 'Plan'));
    expect(
      (wide.type, wide.subtype),
      ('PROBLEM', 'HIGH'),
    );
  });

  test('a span starting at the space before a bold word', () {
    // BPE offsets put a word's leading space in its span; the decoder trims
    // the text but not the offsets
    const note = 'Problem: **Infectious Disease**';
    final s = stripMarkdown(note);
    final start = s.text.indexOf(' Infectious');
    final e = s.entityToOriginal(
      AnnotatedEntity(
        text: 'Infectious Disease',
        type: 'PROBLEM',
        subtype: 'MODERATE',
        startChar: start,
        endChar: s.text.length,
      ),
    );
    expect(e.text, 'Infectious Disease');
    expect((e.startChar, e.endChar), (note.indexOf(' **'), note.length - 2));
  });

  test('a whitespace-only span keeps empty text', () {
    final s = stripMarkdown('a **  ** b');
    final e = s.entityToOriginal(
      AnnotatedEntity(
        text: '',
        type: 'RISK',
        subtype: 'LOW',
        startChar: 1,
        endChar: 3,
      ),
    );
    expect(e.text, '');
  });

  test('a span outside the stripped text is refused', () {
    final s = stripMarkdown('## a');
    expect(() => s.toOriginal(0, 2), throwsRangeError);
    expect(() => s.toOriginal(1, 1), throwsRangeError);
  });
}
