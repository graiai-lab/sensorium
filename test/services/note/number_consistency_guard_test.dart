import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/services/note/number_consistency_guard.dart';

void main() {
  group('NumberConsistencyGuard.check', () {
    List<String> flagged(String transcript, String note) =>
        NumberConsistencyGuard.check(
          transcript,
          note,
        ).map((f) => '${f.noteValue}->${f.suggested}').toList();

    test('catches the demo Assessment corruptions (152->1520, 142->1422)', () {
      const transcript =
          'your blood pressure isn t got 152 over 94 today your '
          'ldl came now i m back at 142 which is still too high';
      const note =
          '## History of Present Illness\n'
          "Today's blood pressure was 152/94 mmHg.\n"
          '## Assessment\n'
          '1. Hypertension - BP 1520/94 mmHg.\n'
          '2. Hyperlipidemia - LDL 1422 mg/dL.';
      final f = flagged(transcript, note);
      expect(f, contains('1520->152'));
      expect(f, contains('1422->142'));
    });

    test('catches real dose x10/x100 magnitude errors', () {
      // "give 30 days ... eight refills" -> "300 day supply"
      expect(
        flagged(
          'the doctor would make sure refill it and give 30 days and '
              'then do eight refills',
          '## Plan\n300 day supply and 8 refills.',
        ),
        contains('300->30'),
      );
      // ibuprofen 600 -> 60000
      expect(
        flagged(
          'he reports taking ibuprofen 600 which is now gone',
          '## Plan\nContinue ibuprofen 60000 as needed.',
        ),
        contains('60000->600'),
      );
      // year 2000 -> 20000
      expect(
        flagged(
          'had it removed in 2000',
          '## Assessment\nCholecystectomy in 20000.',
        ),
        contains('20000->2000'),
      );
    });

    test('catches corruption even when the number was spoken as words', () {
      // "ten milligrams" (word) still corrupts to 1010 in the digit output
      expect(
        flagged(
          'leave the escitalopram at ten milligrams',
          '## Plan\nContinue Escitalopram 1010 mg.',
        ),
        contains('1010->10'),
      );
      // "seventy five micrograms" -> 7550
      expect(
        flagged(
          'keep the levothyroxine at seventy five micrograms',
          '## Plan\nContinue Levothyroxine 7550 mcg.',
        ),
        contains('7550->75'),
      );
    });

    test('catches whole-number and first-digit duplication', () {
      expect(
        flagged('take twenty milligrams', '## Plan\nIncrease to 2020 mg.'),
        contains('2020->20'),
      );
      expect(
        flagged(
          'rosuvastatin to twenty at night',
          '## Plan\nRosuvastatin 202 mg.',
        ),
        contains('202->20'),
      );
    });

    test('flags the corruption in a Plan/Assessment restatement section', () {
      final flags = NumberConsistencyGuard.check(
        'blood pressure 152 over 94',
        '## Assessment\nHypertension, BP 1520/94.',
      );
      expect(flags, hasLength(1));
      expect(flags.single.section, 'Assessment');
      expect(flags.single.suggested, '152');
    });

    group('no false positives on legitimate numbers', () {
      test('a fully clean note flags nothing', () {
        const transcript =
            'lisinopril 20 milligrams hydrochlorothiazide 25 '
            'milligrams rosuvastatin 10 milligrams blood pressure 128 over 80';
        const note =
            '## Medications\n'
            'Lisinopril 20 mg. Hydrochlorothiazide 25 mg. Rosuvastatin 10 mg.\n'
            '## Assessment\nHypertension, BP 128/80.';
        expect(NumberConsistencyGuard.check(transcript, note), isEmpty);
      });

      test(
        'a grounded larger dose is NOT flagged as a dup of a smaller one',
        () {
          // 1000 IS a real dose (spoken "one thousand"); must not be flagged
          // as a duplication of 10 even though "1000" starts with "10".
          const transcript =
              'metformin one thousand milligrams twice a day and '
              'empagliflozin ten milligrams daily';
          const note =
              '## Medications\nMetformin 1000 mg BID. Empagliflozin 10 mg.';
          expect(NumberConsistencyGuard.check(transcript, note), isEmpty);
        },
      );

      test('decimal reformatting (10 -> 10.0) is not flagged', () {
        expect(
          NumberConsistencyGuard.check(
            'rosuvastatin ten milligrams',
            '## Plan\nRosuvastatin 10.0 mg.',
          ),
          isEmpty,
        );
      });

      test('digit-form and word-form of the same value both ground it', () {
        expect(
          NumberConsistencyGuard.check(
            'blood pressure 152 over 94',
            '## Assessment\nBP 152/94.',
          ),
          isEmpty,
        );
      });
    });
  });

  group('NumberConsistencyGuard.untraceable', () {
    // Every case below is taken from a real ACI-Bench dialogue or VA
    // transcript read against the note the eight-turn arm wrote,
    // 2026-09-08 (thalamus reports/digit_acibench_readout.md). A number
    // the transcript never states, in digits or words, is flagged; a
    // spoken form written as a numeral is not.
    List<String> flagged(String transcript, String note) =>
        NumberConsistencyGuard.untraceable(
          transcript,
          note,
        ).map((f) => f.noteValue).toList();

    test('a blood pressure the doctor only called "a little high"', () {
      const transcript =
          'your blood pressure is a little high as i listen '
          'to your heart';
      const note = '## Physical Exam\n* Vitals: Blood pressure 180/80.';
      expect(flagged(transcript, note), containsAll(<String>['180', '80']));
    });

    test('a year the patient said as "twenty twenty" written as 2022', () {
      const transcript =
          "it was actually about two years ago so it's the "
          'spring of twenty twenty';
      const note =
          '## Past Medical History\n'
          '* Total knee replacement, right knee, Spring 2022.';
      expect(flagged(transcript, note), contains('2022'));
      expect(flagged(transcript, '* Spring 2020.'), isEmpty);
    });

    test('a value said as "two ten" written as 200', () {
      const transcript =
          'your cholesterol level and it was elevated at two ten';
      expect(flagged(transcript, '* Cholesterol 200 mg/dL.'), contains('200'));
      expect(flagged(transcript, '* Cholesterol 210 mg/dL.'), isEmpty);
    });

    test('a fever the patient called "two hundred" written as 100', () {
      const transcript =
          "how high was your fever like two hundred that's "
          'not a fever';
      expect(flagged(transcript, '* Fever of 100°F.'), contains('100'));
    });

    test('a redacted dose written as a number', () {
      const transcript = 'taking uh for the prostate too they have @@@ mg';
      expect(
        flagged(transcript, '* Prostate medication 300mg.'),
        contains('300'),
      );
    });

    group('spoken forms are traceable, not flagged', () {
      test('ASR decimals: "ninety eight . one", "six point eight"', () {
        const transcript =
            'your temperature is ninety eight . one and your '
            'a1c was six point eight';
        expect(flagged(transcript, '* Temp 98.1°F. A1c 6.8%.'), isEmpty);
      });

      test('hundreds and thousands: fifteen hundred, one thousand, '
          'a hundred and eighty, a hundred percent', () {
        const transcript =
            'robaxin fifteen hundred milligrams metformin to '
            'one thousand milligrams i see like a hundred and eighty over '
            'your oxygen saturation is a hundred percent';
        expect(
          flagged(
            transcript,
            '* Robaxin 1500 mg. Metformin 1000 mg. '
            'BP 180. SpO2 100%.',
          ),
          isEmpty,
        );
      });

      test(
        'halves: seven and a half, a mile and a half, a year and a half',
        () {
          const transcript =
              'methotrexate seven and a half milligrams we go '
              'like a mile and a half or two miles in the last year and a half';
          expect(
            flagged(
              transcript,
              '* Methotrexate 7.5 mg. Walks 1.5 to 2 miles. '
              'Cough 1.5 years ago.',
            ),
            isEmpty,
          );
        },
      );

      test('digit by digit and leading-point decimals', () {
        const transcript =
            'call nine one one cup to disc is . two a stone '
            'measuring point five centimeters';
        expect(
          flagged(transcript, '* Call 911. Cup to disc 0.2. Stone 0.5 cm.'),
          isEmpty,
        );
      });

      test('decades said as plurals: the one twenties, the seventies', () {
        const transcript =
            'the upper number is usually around in the one '
            'twenties or low one thirties and the lower number in the '
            'seventies';
        expect(
          flagged(transcript, '* Readings around 120s/low 130s and 70s.'),
          isEmpty,
        );
      });

      test('years: twenty twenty two, nineteen ninety eight, "in \'93"', () {
        const transcript =
            'that was twenty twenty two and before that '
            "nineteen ninety eight and the surgery back in '93";
        expect(flagged(transcript, '* 2022. 1998. Surgery 1993.'), isEmpty);
      });

      test('"7.0" said as "seven", and 4.0 said as 4', () {
        const transcript = 'a1c was seven last time and you take 4 of them';
        expect(flagged(transcript, '* A1c 7.0%. Takes 4.0 tablets.'), isEmpty);
      });
    });

    group('not measurements, never flagged', () {
      test('names glued to numbers: COVID-19, B12, H1N1', () {
        expect(
          flagged(
            'had covid and takes b twelve',
            '* COVID-19 test. B12 low. H1N1 season.',
          ),
          isEmpty,
        );
      });

      test('clock times and list numbering', () {
        expect(
          flagged(
            "take it around four o'clock",
            '1. Second dose at 4:00 PM.\n2. Then rest.',
          ),
          isEmpty,
        );
      });

      test('redaction marks in the note', () {
        expect(flagged('nothing here', '* Seen on @@/@@/@@.'), isEmpty);
      });
    });
  });
}
