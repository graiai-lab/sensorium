import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/services/note/section_dedup_guard.dart';

void main() {
  group('SectionDedupGuard', () {
    test('leaves a note without duplicates untouched', () {
      const note =
          '## Chief Complaint (CC)\nFollow-up.\n\n'
          '## Medications\nLisinopril 20 mg.\n\n'
          '## Plan\nContinue.';
      final r = SectionDedupGuard.apply(note);
      expect(r.note, note);
      expect(r.changed, isFalse);
      expect(r.collapsed, isEmpty);
      expect(r.conflicts, isEmpty);
    });

    test('drops a verbatim-identical duplicate section (take-4 shape)', () {
      const meds =
          'Lisinopril 20 mg once daily, '
          'Hydrochlorothiazide 25 mg once daily.';
      const note =
          '## Chief Complaint (CC)\nFollow-up.\n\n'
          '## History of Present Illness (HPI)\nHeadaches.\n\n'
          '## Medications\n$meds\n\n'
          '## Past Medical History (PMH)\nNot documented\n\n'
          '## Medications\n$meds\n\n'
          '## Assessment\n1. HTN.';
      final r = SectionDedupGuard.apply(note);
      expect(r.collapsed, ['Medications']);
      expect(r.conflicts, isEmpty);
      expect(RegExp('## Medications').allMatches(r.note).length, 1);
      // The surviving copy is the FIRST occurrence, in its original place.
      expect(
        r.note.indexOf('## Medications'),
        lessThan(r.note.indexOf('## Past Medical History')),
      );
      // Every other section survives.
      for (final h in [
        '## Chief Complaint (CC)',
        '## History of Present Illness (HPI)',
        '## Past Medical History (PMH)',
        '## Assessment',
      ]) {
        expect(r.note.contains(h), isTrue, reason: h);
      }
    });

    test('NEVER merges or drops unequal duplicates — flags them instead', () {
      const note =
          '## Medications\nLisinopril 20 mg.\n\n'
          '## Plan\nContinue.\n\n'
          '## Medications\nLisinopril 20 mg.\nRosuvastatin 10 mg.';
      final r = SectionDedupGuard.apply(note);
      expect(r.note, note, reason: 'note must be byte-identical');
      expect(r.changed, isFalse);
      expect(r.conflicts, ['Medications']);
    });

    test('whitespace-only differences still count as identical', () {
      const note =
          '## Medications\nLisinopril 20 mg.\n\n\n'
          '## Medications\nLisinopril 20 mg.\n';
      final r = SectionDedupGuard.apply(note);
      expect(r.collapsed, ['Medications']);
      expect(RegExp('## Medications').allMatches(r.note).length, 1);
    });

    test('triplicate: identical copies drop, differing copy conflicts', () {
      const note =
          '## Plan\nRecheck in six weeks.\n\n'
          '## Plan\nRecheck in six weeks.\n\n'
          '## Plan\nRecheck in six weeks. Add a third agent.';
      final r = SectionDedupGuard.apply(note);
      expect(r.collapsed, ['Plan']);
      expect(r.conflicts, ['Plan']);
      expect(RegExp('## Plan').allMatches(r.note).length, 2);
    });

    test('headings that differ in suffix are distinct sections', () {
      const note =
          '## Past Medical History (PMH)\nHTN.\n\n'
          '## Past Medical History\nHTN.';
      final r = SectionDedupGuard.apply(note);
      expect(r.changed, isFalse);
      expect(r.conflicts, isEmpty);
    });

    test('preamble text before the first heading is preserved', () {
      const note =
          'Preamble line.\n\n'
          '## Medications\nLisinopril.\n\n'
          '## Medications\nLisinopril.';
      final r = SectionDedupGuard.apply(note);
      expect(r.note.startsWith('Preamble line.'), isTrue);
      expect(r.collapsed, ['Medications']);
    });

    test('empty note is a no-op', () {
      final r = SectionDedupGuard.apply('');
      expect(r.note, '');
      expect(r.changed, isFalse);
    });
  });
}
