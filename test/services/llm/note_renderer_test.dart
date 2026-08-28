import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/services/llm/note_renderer.dart';

void main() {
  group('renderNote', () {
    test('drops labels emitted with no value', () {
      const note = '''
## Physical Exam
**Vitals:** BP 132/80
**Musculoskeletal:**
**Neurologic:**''';
      final out = renderNote(note);
      expect(out, contains('**Vitals:** BP 132/80'));
      expect(out, isNot(contains('**Musculoskeletal:**')));
      expect(out, isNot(contains('**Neurologic:**')));
    });

    test('drops a section whose every label was empty', () {
      const note = '''
## Reason for Visit
Follow-up.

## Physical Exam
**Musculoskeletal:**
**Neurologic:**''';
      final out = renderNote(note);
      expect(out, contains('## Reason for Visit'));
      expect(out, isNot(contains('## Physical Exam')));
    });

    test('drops placeholder-only content, bold label or plain', () {
      const note = '''
## Family History (FH)
Not documented

## Data
Labs: Not documented

## Reason for Visit
Follow-up.''';
      final out = renderNote(note);
      expect(out, isNot(contains('Not documented')));
      expect(out, isNot(contains('## Family History')));
      expect(out, isNot(contains('## Data')));
    });

    test('strips vitals that carry no measured value', () {
      const note = '''
## Physical Exam
**Vitals:** BP 132/80, HR not documented, RR not documented, Wt not documented''';
      expect(
        renderNote(note),
        contains('**Vitals:** BP 132/80'),
      );
      expect(renderNote(note), isNot(contains('not documented')));
    });

    test('drops the vitals line when nothing was measured', () {
      const note = '''
## Physical Exam
**Vitals:** T not documented, BP not documented
**Respiratory:** Scattered wheeze.''';
      final out = renderNote(note);
      expect(out, isNot(contains('Vitals')));
      expect(out, contains('**Respiratory:** Scattered wheeze.'));
    });

    test('puts sections in the canonical order', () {
      const note = '''
## Interval History
Cough for ten days.

## Assessment and Plan
1. **Respiratory**

## Reason for Visit
Follow-up.''';
      final out = renderNote(note);
      expect(
        out.indexOf('## Reason for Visit'),
        lessThan(out.indexOf('## Assessment and Plan')),
      );
      expect(
        out.indexOf('## Assessment and Plan'),
        lessThan(out.indexOf('## Interval History')),
      );
    });

    test('removes a repeated identical line, keeping the first', () {
      const note = '''
## Assessment and Plan
- Patient was advised to fast starting at midnight the night before labs.
- Order placed for cholesterol check.
- Patient was advised to fast starting at midnight the night before labs.''';
      final out = renderNote(note);
      expect('advising'.allMatches(out).length, 0);
      expect(
        RegExp('advised to fast').allMatches(out).length,
        1,
        reason: 'the duplicate should be dropped, the first kept',
      );
    });

    test('preserves the indentation of nested plan bullets', () {
      const note = '''
## Assessment and Plan
1. **Cardiovascular**
   - Hypertension -- stable.
     - Continue lisinopril.''';
      final out = renderNote(note);
      expect(out, contains('   - Hypertension -- stable.'));
      expect(out, contains('     - Continue lisinopril.'));
    });

    test('never invents or rewrites text: output lines come from the input',
        () {
      const note = '''
## Physical Exam
**Vitals:**
**Respiratory:** Scattered wheeze on auscultation, no crackles.

## Reason for Visit
Follow-up for COPD.''';
      final inputLines = note
          .split('\n')
          .map((l) => l.trim())
          .where((l) => l.isNotEmpty)
          .toSet();
      for (final line in renderNote(note).split('\n')) {
        final t = line.trim();
        if (t.isEmpty) continue;
        expect(
          inputLines.contains(t),
          isTrue,
          reason: 'rendered line not present in the input: $t',
        );
      }
    });

    test('leaves a clean note untouched', () {
      const note = '''
## Reason for Visit
Follow-up for hypertension.

## Assessment and Plan
1. **Cardiovascular**
   - Hypertension -- stable.''';
      expect(renderNote(note).trim(), note.trim());
    });
  });
}
