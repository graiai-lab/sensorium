import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/services/asr/medasr_post_processor.dart';

void main() {
  const processor = MedasrPostProcessor();

  group('MedasrPostProcessor', () {
    group('punctuation tokens', () {
      test('replaces {comma}', () {
        expect(
          processor.process('coronary artery disease {comma} CABG'),
          'Coronary artery disease, CABG',
        );
      });

      test('replaces {period}', () {
        expect(
          processor.process('chest pain {period}'),
          'Chest pain.',
        );
      });

      test('strips MedASR auto-appended trailing period', () {
        // MedASR auto-adds a period at end of each segment because it was
        // trained on punctuated clinical text. Dictation needs clinician
        // control over punctuation, so these auto-periods are removed.
        expect(
          processor.process('48-year-old female.'),
          '48-year-old female',
        );
      });

      test('strips auto-period even with trailing whitespace', () {
        expect(
          processor.process('past medical history of GERD. '),
          'Past medical history of GERD',
        );
      });

      test('preserves decimal points mid-string', () {
        expect(
          processor.process('metformin 2.5 grams daily'),
          'Metformin 2.5 grams daily',
        );
      });

      test('preserves mid-string period, strips trailing', () {
        expect(
          processor.process('Dr. Smith saw the patient.'),
          'Dr. Smith saw the patient',
        );
      });

      test('trailing {period} token still produces sentence-end period', () {
        // The user explicitly said "period" — that must survive even though
        // we strip MedASR's auto-periods. {period} is processed AFTER the
        // auto-period strip, so it wins.
        expect(
          processor.process('chest pain resolved {period}'),
          'Chest pain resolved.',
        );
      });

      test('auto-period before trailing {period} stripped, token honored', () {
        // Belt and suspenders: if MedASR emits BOTH its auto-period AND the
        // user's spoken {period} token, we keep only the user's.
        expect(
          processor.process('patient reports nausea. {period}'),
          'Patient reports nausea.',
        );
      });

      test('replaces {colon}', () {
        expect(
          processor.process('CHIEF COMPLAINT {colon}'),
          'CHIEF COMPLAINT:',
        );
      });

      test('replaces {hyphen}', () {
        expect(
          processor.process('56 {hyphen} year old'),
          '56-year old',
        );
      });

      test('replaces {newline}', () {
        expect(
          processor.process('line one {newline} line two'),
          'Line one\nline two',
        );
      });

      test('replaces {new line} (space variant emitted by MedASR)', () {
        // MedASR occasionally emits the token with a space inside the
        // braces. Observed on-device 2026-04-22 — must be handled the
        // same way as {newline}.
        expect(
          processor.process('line one {new line} line two'),
          'Line one\nline two',
        );
      });

      test('replaces {new_line} (underscore variant)', () {
        expect(
          processor.process('line one {new_line} line two'),
          'Line one\nline two',
        );
      });

      test('handles multiple tokens in one segment', () {
        expect(
          processor.process(
            'CABG {comma} diabetes {comma} hypertension {period}',
          ),
          'CABG, diabetes, hypertension.',
        );
      });
    });

    group('bracket stripping', () {
      test('strips complete section headers', () {
        expect(
          processor.process('[CHIEF COMPLAINT] {colon} chest pain'),
          'CHIEF COMPLAINT: chest pain',
        );
      });

      test('strips orphaned closing bracket', () {
        expect(
          processor.process('] history of present illness'),
          'History of present illness',
        );
      });

      test('strips orphaned opening bracket', () {
        expect(
          processor.process('chest pain [E'),
          'Chest pain E',
        );
      });

      test('strips fragment brackets', () {
        expect(
          processor.process('[atientName] he describes'),
          'AtientName he describes',
        );
      });
    });

    group('remaining token cleanup', () {
      test('strips unknown curly-brace tokens', () {
        expect(
          processor.process('some text {unknown_token} more text'),
          'Some text more text',
        );
      });
    });

    group('filler removal', () {
      test('removes standalone uh', () {
        expect(
          processor.process('uh coronary stents'),
          'Coronary stents',
        );
      });

      test('removes standalone um', () {
        expect(
          processor.process('um chest pain'),
          'Chest pain',
        );
      });

      test('does not remove uh/um inside words', () {
        expect(
          processor.process('uhm is not removed'),
          'Uhm is not removed',
        );
      });
    });

    group('unintelligible removal', () {
      test('removes "echo intelligible"', () {
        expect(
          processor.process('echo intelligible'),
          '',
        );
      });

      test('removes "unintelligible"', () {
        expect(
          processor.process('some text unintelligible more text'),
          'Some text more text',
        );
      });

      test('removes "inaudible"', () {
        expect(
          processor.process('chest pain inaudible and more'),
          'Chest pain and more',
        );
      });

      test('case insensitive unintelligible', () {
        expect(
          processor.process('Echo Intelligible'),
          '',
        );
      });
    });

    group('capitalization', () {
      test('capitalizes first letter at note start', () {
        expect(
          processor.process('chest pain'),
          'Chest pain',
        );
      });

      test('capitalizes after period in previous text', () {
        expect(
          processor.process(
            'he presents with chest pain',
            previousText: 'Chief complaint: Chest pain.',
          ),
          'He presents with chest pain',
        );
      });

      test('does not capitalize mid-sentence', () {
        expect(
          processor.process(
            'with chest pain',
            previousText: 'He presents',
          ),
          'with chest pain',
        );
      });

      test('capitalizes after sentence-end within segment', () {
        expect(
          processor.process('chest pain. he also reports'),
          'Chest pain. He also reports',
        );
      });

      test('capitalizes after question mark', () {
        expect(
          processor.process(
            'yes it does',
            previousText: 'Does it hurt?',
          ),
          'Yes it does',
        );
      });

      test('capitalizes after newline in previous text', () {
        expect(
          processor.process(
            'assessment',
            previousText: 'Chief complaint: Chest pain.\n',
          ),
          'Assessment',
        );
      });
    });

    group('whitespace cleanup', () {
      test('collapses multiple spaces', () {
        expect(
          processor.process('too   many    spaces'),
          'Too many spaces',
        );
      });

      test('trims leading/trailing whitespace', () {
        expect(
          processor.process('  padded text  '),
          'Padded text',
        );
      });

      test('preserves single newlines', () {
        expect(
          processor.process('line one {newline} line two'),
          'Line one\nline two',
        );
      });
    });

    group('empty/edge cases', () {
      test('returns empty for empty input', () {
        expect(processor.process(''), '');
      });

      test('returns empty for filler-only segment', () {
        expect(processor.process('uh um'), '');
      });

      test('returns empty for newline-only segment', () {
        expect(processor.process('{newline} {newline}'), '');
      });

      test('handles segment that is just punctuation tokens', () {
        expect(processor.process('{period}'), '.');
      });
    });

    group('real MedASR output', () {
      test('full chief complaint segment', () {
        expect(
          processor.process(
            '[CHIEF COMPLAINT] {colon} Chest pain.'
            ' {newline} {newline} [HPI]',
          ),
          'CHIEF COMPLAINT: Chest pain.\n\nHPI',
        );
      });

      test('medical history with commas', () {
        // Input ends with "{comma}." — the trailing "." is MedASR's
        // auto-appended sentence terminator and gets stripped. Only the
        // {comma} token survives, leaving a dangling "," at the end (the
        // model's fault for emitting a token at segment end; clinician
        // can correct by speaking "period" or just dictating more text).
        expect(
          processor.process(
            '56-year-old male with past medical history of '
            'coronary artery disease {comma} CABG {comma} '
            'diabetes {comma} hypertension {comma} '
            'hyperlipidemia {comma}.',
          ),
          '56-year-old male with past medical history of '
          'coronary artery disease, CABG, '
          'diabetes, hypertension, '
          'hyperlipidemia,',
        );
      });

      test('segment with fillers and period token', () {
        expect(
          processor.process(
            'uh coronary stents {comma} CABG {comma} '
            'diabetes {comma} hypertension {period}',
          ),
          'Coronary stents, CABG, '
          'diabetes, hypertension.',
        );
      });
    });
  });
}
