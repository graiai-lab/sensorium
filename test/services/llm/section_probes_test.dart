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
          reason:
              '${p.section} must ask for its exact heading, or the output '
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

  group('extractionProbes', () {
    test('asks for no structure at all', () {
      // The point is to remove composition as a variable. Any heading or
      // section ask would put it back.
      final p = extractionProbes.single.instruction;
      expect(p.contains('##'), isFalse);
      for (final word in const [
        'Reason for Visit',
        'Interval History',
        'Assessment and Plan',
        'section',
      ]) {
        expect(p.contains(word), isFalse, reason: 'mentions $word');
      }
      expect(p.contains('bullet'), isTrue);
      expect(p.contains('Do not organise'), isTrue);
    });

    test('is reachable and does not collide', () {
      expect(probeFor('Everything', 'v0'), isNotNull);
      final base = baselineProbes.map((p) => p.section).toSet();
      expect(base.contains('Everything'), isFalse);
      expect(
        allProbes.length,
        baselineProbes.length +
            combinedProbes.length +
            multipassProbes.length +
            multipassRestProbes.length +
            multipassConciseProbes.length +
            groupedProbes.length +
            tenSectionProbes.length +
            extractionProbes.length +
            admissionProbes.length,
      );
    });
  });

  group('combinedProbes', () {
    test('asks for exactly the three sections, by heading', () {
      for (final p in combinedProbes) {
        for (final h in const [
          '## Reason for Visit',
          '## Interval History',
          '## Assessment and Plan',
        ]) {
          expect(p.instruction.contains(h), isTrue, reason: 'missing $h');
        }
      }
    });

    test('asks for NOTHING but those three', () {
      // If a fourth heading crept in, a difference against the single-section
      // reads could not be attributed to the combination.
      for (final p in combinedProbes) {
        for (final h in const [
          '## Past Medical History',
          '## Medications',
          '## Social History',
          '## Review of Systems',
          '## Physical Exam',
          '## Data',
        ]) {
          expect(p.instruction.contains(h), isFalse, reason: 'extra $h');
        }
      }
    });

    test('the prose family carries each v0 ask verbatim', () {
      // One variable: the sections are combined, the section wording is not
      // new, and it stays unchanged as constraints are added. v3 is excluded
      // because its variable IS the form - see the v3 tests below.
      for (final p in combinedProbes.where((p) => p.variant != 'v3')) {
        expect(p.instruction.contains('in one or two sentences'), isTrue);
        expect(p.instruction.contains('as one paragraph'), isTrue);
      }
      for (final p in combinedProbes) {
        expect(p.instruction.contains('Output nothing else.'), isTrue);
      }
    });

    test('v3 asks for bullets and cannot also ask for prose', () {
      // The bullet arm's variable is the output FORM. The prose length
      // qualifiers specify prose, so they cannot survive the change; asserting
      // their ABSENCE is what keeps the arm one variable rather than two.
      final v3 = probeFor('Three Sections', 'v3')!.instruction;
      expect(v3.contains('One fact per bullet point.'), isTrue);
      expect(v3.contains('in one or two sentences'), isFalse);
      expect(v3.contains('as one paragraph'), isFalse);
      // The bullet wording is the extraction probe's, not new text.
      final dump = probeFor('Everything', 'v0')!.instruction;
      expect(dump.contains('One fact per bullet point.'), isTrue);
    });

    test('v3 keeps v2 constraints and the three headings, in order', () {
      // Everything except the form is held fixed, so a difference in the
      // result is attributable to bullets.
      final v3 = probeFor('Three Sections', 'v3')!.instruction;
      const contract =
          'Anything said in the conversation may go in the '
          'note. Anything else may not.';
      const gap = 'If nothing is mentioned just return [NOT MENTIONED].';
      for (final s in const [contract, gap]) {
        expect(v3.contains(s), isTrue, reason: 'v3 dropped: $s');
      }
      final rfv = v3.indexOf('"## Reason for Visit"');
      final hpi = v3.indexOf('"## Interval History"');
      final ap = v3.indexOf('"## Assessment and Plan"');
      expect(rfv, greaterThan(-1));
      expect(hpi, greaterThan(rfv));
      expect(ap, greaterThan(hpi));
    });

    test('the ten multipass turns are identical but for the section', () {
      // The arm's whole claim is that only the section name varies across
      // turns. If the furniture drifted, a per-section difference could not
      // be attributed to the section.
      // m1..m10 are the ten turns of the arm. The other variants in these
      // lists (m1b, m1c, h1, h1n, h1e, m8b) each declare ONE change from a
      // turn and are excluded here by design.
      final ten = RegExp(r'^m(10|[1-9])$');
      final all = [
        ...multipassProbes,
        ...multipassRestProbes,
      ].where((p) => ten.hasMatch(p.variant)).toList();
      expect(all.length, 10);
      for (final p in all) {
        for (final clause in const [
          'One fact per bullet point.',
          'Anything said in the conversation may go in the note.',
          'Anything else may not.',
          'If nothing is mentioned just return [NOT MENTIONED].',
          'Output nothing else.',
        ]) {
          expect(
            p.instruction.contains(clause),
            isTrue,
            reason: '${p.variant} is missing: $clause',
          );
        }
        expect(
          p.instruction.contains('"## ${p.section}"'),
          isTrue,
          reason: '${p.variant} does not name its own section',
        );
      }
      // Turn 1 opens; every later turn says "Now" and "the same note", which
      // exist because the model can see its own previous turns.
      for (final p in all.skip(1)) {
        expect(
          p.instruction.startsWith('Now write'),
          isTrue,
          reason: '${p.variant} does not continue the note',
        );
        expect(
          p.instruction.contains('of the same note'),
          isTrue,
          reason: '${p.variant} does not refer to the same note',
        );
      }
    });

    test('Data is the one turn that deviates, and says so', () {
      // Without the gloss the model files vital signs under Data, which the
      // reference counts under exam. Recorded here so the deviation cannot
      // be forgotten and read later as a section-count effect.
      final data = probeFor('Data', 'm10')!;
      expect(
        data.instruction.contains('meaning results that came back'),
        isTrue,
      );
      expect(data.why.contains('deviates'), isTrue);
      for (final p in [...multipassProbes, ...multipassRestProbes]) {
        if (p.variant == 'm10') continue;
        expect(
          p.instruction.contains('meaning results'),
          isFalse,
          reason: '${p.variant} picked up a gloss of its own',
        );
      }
    });

    test('every reference section the scorer reads has a turn', () {
      // ALL_SECTIONS in anchor_recall.py, minus 'notes' which holds the
      // author's remarks rather than note content.
      const refSections = {
        'Reason for Visit',
        'Interval History',
        'Past Medical History',
        'Medications',
        'Social History',
        'Family History',
        'Review of Systems',
        'Physical Exam',
        'Data',
        'Assessment and Plan',
      };
      final asked = [
        ...multipassProbes,
        ...multipassRestProbes,
      ].map((p) => p.section).toSet();
      expect(asked, refSections);
    });

    test('combined section/variant pairs are unique', () {
      final keys = combinedProbes.map((p) => '${p.section}/${p.variant}');
      expect(keys.toSet().length, combinedProbes.length);
    });

    test('stays short', () {
      // Three asks in one, so 40 does not apply. Each variant adds ONE
      // published constraint, so the ceiling rises with them; 80 still
      // forbids drifting toward the 11,735-character shipped prompt.
      for (final p in combinedProbes) {
        expect(
          p.instructionWords,
          lessThan(80),
          reason: '${p.section}/${p.variant} is ${p.instructionWords} words',
        );
      }
    });

    test('does not collide with a baseline section name', () {
      final base = baselineProbes.map((p) => p.section).toSet();
      for (final p in combinedProbes) {
        expect(base.contains(p.section), isFalse);
      }
      // multipassProbes DO reuse the baseline section names, deliberately:
      // they ask for the same sections one turn at a time. The variant is
      // what separates them, which is why every lookup is keyed on the pair.
      final pairs = allProbes.map((p) => '${p.section}/${p.variant}');
      expect(
        pairs.toSet().length,
        allProbes.length,
        reason: 'a section/variant pair is duplicated',
      );
      expect(
        allProbes.length,
        baselineProbes.length +
            combinedProbes.length +
            multipassProbes.length +
            multipassRestProbes.length +
            multipassConciseProbes.length +
            groupedProbes.length +
            tenSectionProbes.length +
            extractionProbes.length +
            admissionProbes.length,
      );
    });

    test('v1 is v0 plus exactly one sentence pair', () {
      // The arm is only attributable if nothing else moved.
      final v0 = probeFor('Three Sections', 'v0')!.instruction;
      final v1 = probeFor('Three Sections', 'v1')!.instruction;
      const added =
          'Anything said in the conversation may go in the note. '
          'Anything else may not. ';
      expect(
        v1,
        v0.replaceFirst('Output nothing else.', '${added}Output nothing else.'),
      );
      expect(v1.length - v0.length, added.length);
    });

    test('the added sentences are the NOTE-SPEC contract, verbatim', () {
      // NOTE-SPEC.md section 1: "Anything said in the conversation may go in
      // the note. Anything else may not." Using the spec's own words keeps
      // this from being a rule invented to pass a case.
      final v1 = probeFor('Three Sections', 'v1')!.instruction;
      expect(
        v1.contains(
          'Anything said in the conversation may go in the '
          'note. Anything else may not.',
        ),
        isTrue,
      );
    });

    test('v2 is v1 plus exactly one sentence', () {
      final v1 = probeFor('Three Sections', 'v1')!.instruction;
      final v2 = probeFor('Three Sections', 'v2')!.instruction;
      const added = 'If nothing is mentioned just return [NOT MENTIONED]. ';
      expect(
        v2,
        v1.replaceFirst('Output nothing else.', '${added}Output nothing else.'),
      );
      expect(v2.length - v1.length, added.length);
    });

    test('every variant keeps the v0 section asks untouched', () {
      // The arms differ by added constraints only. If a section ask drifted,
      // no result could be attributed to the constraint.
      final v0 = probeFor('Three Sections', 'v0')!.instruction;
      final head = v0.substring(0, v0.indexOf('Output nothing else.'));
      for (final p in combinedProbes.where((p) => p.variant != 'v3')) {
        expect(
          p.instruction.startsWith(head),
          isTrue,
          reason: '${p.variant} changed the section asks',
        );
      }
    });

    test('probeFor reaches the combined probes too', () {
      expect(probeFor('Three Sections', 'v0'), isNotNull);
      expect(probeFor('Three Sections', 'v1'), isNotNull);
      expect(probeFor('Three Sections', 'v2'), isNotNull);
      expect(probeFor('Three Sections', 'v3'), isNotNull);
    });
  });
}
