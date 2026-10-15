import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/models/note_type.dart';
import 'package:sensorium/services/llm/note_renderer.dart';

/// A note type's file as the app bundles it.
Map<String, dynamic> _spec(String id) =>
    jsonDecode(File('assets/note_types/$id.json').readAsStringSync())
        as Map<String, dynamic>;

List<String> _order(String id) =>
    (_spec(id)['displayOrder']! as List).cast<String>();

/// The headings a note type's turns produce, grouped turns expanded to the
/// sub-headings their ask names.
List<String> _produced(String id) {
  final spec = _spec(id);
  final grouped = ((spec['grouped'] as List?) ?? const []).cast<String>();
  return [
    for (final t in (spec['turns']! as List).cast<Map<String, dynamic>>())
      if (grouped.contains(t['section']))
        ...RegExp(
          '"## ([^"]+)"',
        ).allMatches(t['instruction'] as String).map((m) => m.group(1)!)
      else
        t['section'] as String,
  ];
}

final List<String> _followUp = _order('outpatientFollowup');

List<String> _headings(String note) => [
  for (final m in RegExp(r'^## (.+)$', multiLine: true).allMatches(note))
    m.group(1)!,
];

void main() {
  group("section order is the note type's own, for every type", () {
    for (final type in NoteType.values) {
      test('${type.name}: every heading its turns write is in its order', () {
        final order = _order(type.name);
        for (final s in _produced(type.name)) {
          expect(order, contains(s), reason: '${type.name} writes ## $s');
        }
      });

      test('${type.name}: a note in turn order comes out in display order', () {
        final produced = _produced(type.name);
        final note = [
          for (final s in produced) '## $s\n* fact about $s.',
        ].join('\n\n');
        final out = renderNote(note, order: _order(type.name));
        final want = [
          for (final s in _order(type.name))
            if (produced.contains(s)) s,
        ];
        expect(_headings(out), want);
      });
    }

    test('admission: history and reason are not pushed to the bottom', () {
      // take12 (2026-10-15): the follow-up list sorted HPI second-last and
      // Reason for Admission last, and put A&P first.
      const note = '''
## History of Present Illness
* Jaw pain for 24 hours.

## Assessment and Plan
* Admit to telemetry.

## Reason for Admission
* Suspected NSTEMI.''';
      final out = renderNote(note, order: _order('admissionHp'));
      expect(_headings(out), [
        'Reason for Admission',
        'Assessment and Plan',
        'History of Present Illness',
      ]);
    });

    test('an abbreviated heading ranks with its bare form', () {
      const note = '''
## Medications
* aspirin

## Past Medical History (PMH)
* hypertension''';
      final out = renderNote(note, order: _followUp);
      expect(_headings(out), ['Past Medical History (PMH)', 'Medications']);
    });
  });

  group('renderNote', () {
    test('drops labels emitted with no value', () {
      const note = '''
## Physical Exam
**Vitals:** BP 132/80
**Musculoskeletal:**
**Neurologic:**''';
      final out = renderNote(note, order: _followUp);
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
      final out = renderNote(note, order: _followUp);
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
      final out = renderNote(note, order: _followUp);
      expect(out, isNot(contains('Not documented')));
      expect(out, isNot(contains('## Family History')));
      expect(out, isNot(contains('## Data')));
    });

    test('strips vitals that carry no measured value', () {
      const note = '''
## Physical Exam
**Vitals:** BP 132/80, HR not documented, RR not documented, Wt not documented''';
      expect(
        renderNote(note, order: _followUp),
        contains('**Vitals:** BP 132/80'),
      );
      expect(
        renderNote(note, order: _followUp),
        isNot(contains('not documented')),
      );
    });

    test('drops the vitals line when nothing was measured', () {
      const note = '''
## Physical Exam
**Vitals:** T not documented, BP not documented
**Respiratory:** Scattered wheeze.''';
      final out = renderNote(note, order: _followUp);
      expect(out, isNot(contains('Vitals')));
      expect(out, contains('**Respiratory:** Scattered wheeze.'));
    });

    test('puts follow-up sections in the follow-up display order', () {
      const note = '''
## Interval History
Cough for ten days.

## Assessment and Plan
1. **Respiratory**

## Reason for Visit
Follow-up.''';
      final out = renderNote(note, order: _followUp);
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
      final out = renderNote(note, order: _followUp);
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
      final out = renderNote(note, order: _followUp);
      expect(out, contains('   - Hypertension -- stable.'));
      expect(out, contains('     - Continue lisinopril.'));
    });

    test(
      'never invents or rewrites text: output lines come from the input',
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
        for (final line in renderNote(note, order: _followUp).split('\n')) {
          final t = line.trim();
          if (t.isEmpty) continue;
          expect(
            inputLines.contains(t),
            isTrue,
            reason: 'rendered line not present in the input: $t',
          );
        }
      },
    );

    test('leaves a clean note untouched', () {
      const note = '''
## Reason for Visit
Follow-up for hypertension.

## Assessment and Plan
1. **Cardiovascular**
   - Hypertension -- stable.''';
      expect(renderNote(note, order: _followUp).trim(), note.trim());
    });

    test('multipass headings take their canonical places', () {
      const note = '''
## Interval History
* a

## Past Medical History
* htn

## Medications
* x

## Social History
* smokes

## Family History
* dm

## Review of Systems
* none

## Physical Exam
**Vitals:** BP 120/80

## Data
* a1c 7

## Assessment and Plan
* plan

## Reason for Visit
* follow-up''';
      final out = renderNote(note, order: _followUp);
      final headings = RegExp(
        r'^## (.+)$',
        multiLine: true,
      ).allMatches(out).map((m) => m.group(1)).toList();
      expect(headings, [
        'Reason for Visit',
        'Assessment and Plan',
        'Interval History',
        'Past Medical History',
        'Medications',
        'Social History',
        'Family History',
        'Review of Systems',
        'Physical Exam',
        'Data',
      ]);
    });

    test('a [NOT MENTIONED] section is dropped, a bullet of it too', () {
      const note = '''
## Interval History
* a

## Data
[NOT MENTIONED]

## Physical Exam
* [NOT MENTIONED]

## Medications
* lisinopril 10 mg
* [NOT MENTIONED]''';
      final out = renderNote(note, order: _followUp);
      expect(out, isNot(contains('## Data')));
      expect(out, isNot(contains('## Physical Exam')));
      expect(out, isNot(contains('NOT MENTIONED')));
      expect(out, contains('## Medications\n* lisinopril 10 mg'));
    });
  });
}
