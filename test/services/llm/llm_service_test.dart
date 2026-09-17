import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/services/llm/llm_service.dart';

void main() {
  group('repetition guard fixtures (shared with thalamus guards.py)', () {
    final cases =
        (jsonDecode(
                  File(
                    'test/fixtures/repetition_guard/cases.json',
                  ).readAsStringSync(),
                )
                as List)
            .cast<Map<String, dynamic>>();

    test('the fixture file carries every case', () {
      expect(cases.length, greaterThanOrEqualTo(15));
    });

    for (final c in cases) {
      test(c['name'] as String, () {
        final text = c['text'] as String;
        expect(LlmService.hasRepetition(text), c['looped']);
        expect(LlmService.trimRepetition(text), c['trimmed']);
      });
    }
  });

  group('LlmService.trimRepetition', () {
    test('returns original text when no repetition', () {
      const text =
          'SUBJECTIVE: Patient reports headache.\n'
          'OBJECTIVE: Vitals stable.\n'
          'ASSESSMENT: 1. Migraine.\n'
          'PLAN: 1. Ibuprofen PRN.';

      expect(LlmService.trimRepetition(text), equals(text));
    });

    test('trims text when tail repeats earlier content', () {
      const original =
          'SUBJECTIVE: Patient reports headache and nausea. '
          'She states the headache started yesterday. ';
      // Simulate repetition: the model repeats the same sentence
      const repeated =
          '${original}She states the headache started '
          'yesterday. She states the headache started '
          'yesterday. ';

      final trimmed = LlmService.trimRepetition(repeated);

      // Should be shorter than the repeated version
      expect(trimmed.length, lessThan(repeated.length));
      // Should still contain the original content
      expect(trimmed, contains('Patient reports headache'));
    });

    test('handles short text without crashing', () {
      expect(LlmService.trimRepetition('short'), equals('short'));
      expect(LlmService.trimRepetition(''), equals(''));
      expect(LlmService.trimRepetition('a'), equals('a'));
    });

    test('handles text shorter than minimum window', () {
      // Window sizes go from 100 down to 30, so text < 60 chars can't repeat
      const text = 'This is a short sentence that cannot repeat.';
      expect(LlmService.trimRepetition(text), equals(text));
    });

    test('detects repetition at various window sizes', () {
      // Build text with a 40-char repeated block
      final block = 'Assessment: Chronic kidney disease. ' * 5; // ~180 chars
      final repeated = block + block; // doubled

      final trimmed = LlmService.trimRepetition(repeated);
      expect(trimmed.length, lessThan(repeated.length));
    });
  });

  group('LlmService repetition guard vs legitimate clinical repetition', () {
    // The EXACT raw output from the 2026-07-20 demo take: the model
    // restated the medication list under a second "## Medications" header
    // ~430 chars after the first. The old guard treated any 60-char tail
    // found ANYWHERE earlier as a loop — it aborted generation and
    // trimmed the note to 551 chars (CC+HPI only), which also gutted the
    // MDM analysis to 0 entities. Distant restatement is normal clinical
    // text; only ADJACENT (back-to-back) repetition is a degenerate loop.
    const take3Raw = '''
## Chief Complaint (CC)
Follow-up for elevated blood pressure, high LDL cholesterol, and management of chronic headaches.

## History of Present Illness (HPI)
The patient reports experiencing morning headaches and headaches a couple of times a week, but denies chest pain, dizziness, blurry vision, or shortness of breath associated with the headaches. He reports feeling "a little run down" on some days. The patient admits to non-adherence with Lisinopril, taking it only four or five days a week, often forgetting doses on weekends.

## Medications
Lisinopril 20 mg once daily, Hydrochlorothiazide 25 mg once daily, Rosuvastatin 10 mg nightly (to be increased to 20 mg nightly), Levothyroxine 75 mcg daily, Escitalopram 10 mg daily.

## Review of Systems (ROS)
Headaches: Present in the morning and a couple of times a week.
Neurological: Denies dizziness.
Vision: Reports vision is fine.
General: Reports feeling "a little run down" on some days.

## Past Medical History (PMH)
Not documented

## Medications
Lisinopril 20 mg once daily, Hydrochlorothiazide 25 mg once''';

    test('distant med-list restatement is NOT flagged as repetition', () {
      expect(LlmService.hasRepetition(take3Raw), isFalse);
    });

    test('distant med-list restatement is NOT trimmed', () {
      expect(LlmService.trimRepetition(take3Raw), equals(take3Raw));
    });

    test('adjacent sentence loop IS flagged', () {
      const looped =
          'PLAN: Recheck blood pressure in six weeks. '
          'She states the headache started yesterday. '
          'She states the headache started yesterday. '
          'She states the headache started yesterday. ';
      expect(LlmService.hasRepetition(looped), isTrue);
    });

    test('short-period degenerate loop IS flagged', () {
      final looped = 'ASSESSMENT: stable. ${"a, " * 80}';
      expect(LlmService.hasRepetition(looped), isTrue);
    });
  });
}
