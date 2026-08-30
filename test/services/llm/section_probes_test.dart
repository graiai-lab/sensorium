import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/services/llm/section_probes.dart';

void main() {
  group('SectionProbe', () {
    test('transcript comes first, instruction last', () {
      const p = SectionProbe(
        section: 'X',
        variant: 'v0',
        instruction: 'DO THE THING',
      );
      final built = p.build('TRANSCRIPT');
      expect(built.indexOf('TRANSCRIPT'), lessThan(built.indexOf('DO THE')));
      expect(built.trimRight().endsWith('DO THE THING'), isTrue);
    });

    test('nothing but the transcript and the instruction is in the prompt', () {
      const p = SectionProbe(
        section: 'X',
        variant: 'v0',
        instruction: 'DO THE THING',
      );
      // The whole point of the probe is attribution: if anything else were
      // being sent, the output could not be ascribed to the instruction.
      expect(p.build('T').replaceAll(RegExp(r'\s'), ''), 'TDOTHETHING');
    });
  });

  group('baselineProbes', () {
    test('covers every section the note palette can emit', () {
      const expected = {
        'Reason for Visit',
        'Interval History',
        'Past Medical History',
        'Medications',
        'Social History',
        'Review of Systems',
        'Physical Exam',
        'Data',
        'Assessment and Plan',
      };
      expect(baselineProbes.map((p) => p.section).toSet(), expected);
    });

    test('section/variant pairs are unique', () {
      final keys = baselineProbes.map((p) => '${p.section}/${p.variant}');
      expect(keys.toSet().length, baselineProbes.length);
    });

    // The experiment is how FEW words work. The shipped prompt is 11,735
    // characters of boilerplate; a baseline probe that drifts toward that is
    // no longer testing anything. 40 words is generous for "write this one
    // section and nothing else".
    test('every baseline instruction stays under 40 words', () {
      for (final p in baselineProbes) {
        expect(
          p.instructionWords,
          lessThan(40),
          reason: '${p.section}/${p.variant} is ${p.instructionWords} words',
        );
      }
    });

    test('every baseline instruction names its own section heading', () {
      for (final p in baselineProbes) {
        expect(
          p.instruction.contains('## ${p.section}'),
          isTrue,
          reason: '${p.section} must ask for its exact heading, or the output '
              'cannot be checked for it',
        );
      }
    });

    test('probeFor finds and misses correctly', () {
      expect(probeFor('Physical Exam', 'v0')?.section, 'Physical Exam');
      expect(probeFor('Physical Exam', 'v99'), isNull);
      expect(probeFor('Nonexistent', 'v0'), isNull);
    });
  });
}
