import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/services/note/number_consistency_guard.dart';

void main() {
  group('NumberConsistencyGuard.check', () {
    List<String> flagged(String transcript, String note) =>
        NumberConsistencyGuard.check(transcript, note)
            .map((f) => '${f.noteValue}->${f.suggested}')
        .toList();

    test('catches the demo Assessment corruptions (152->1520, 142->1422)', () {
      const transcript = 'your blood pressure isn t got 152 over 94 today your '
          'ldl came now i m back at 142 which is still too high';
      const note = '## History of Present Illness\n'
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
        flagged('the doctor would make sure refill it and give 30 days and '
            'then do eight refills', '## Plan\n300 day supply and 8 refills.'),
        contains('300->30'),
      );
      // ibuprofen 600 -> 60000
      expect(
        flagged('he reports taking ibuprofen 600 which is now gone',
            '## Plan\nContinue ibuprofen 60000 as needed.'),
        contains('60000->600'),
      );
      // year 2000 -> 20000
      expect(
        flagged('had it removed in 2000',
            '## Assessment\nCholecystectomy in 20000.'),
        contains('20000->2000'),
      );
    });

    test('catches corruption even when the number was spoken as words', () {
      // "ten milligrams" (word) still corrupts to 1010 in the digit output
      expect(
        flagged('leave the escitalopram at ten milligrams',
            '## Plan\nContinue Escitalopram 1010 mg.'),
        contains('1010->10'),
      );
      // "seventy five micrograms" -> 7550
      expect(
        flagged('keep the levothyroxine at seventy five micrograms',
            '## Plan\nContinue Levothyroxine 7550 mcg.'),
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
          'rosuvastatin to twenty at night', '## Plan\nRosuvastatin 202 mg.'),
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
        const transcript = 'lisinopril 20 milligrams hydrochlorothiazide 25 '
            'milligrams rosuvastatin 10 milligrams blood pressure 128 over 80';
        const note = '## Medications\n'
            'Lisinopril 20 mg. Hydrochlorothiazide 25 mg. Rosuvastatin 10 mg.\n'
            '## Assessment\nHypertension, BP 128/80.';
        expect(NumberConsistencyGuard.check(transcript, note), isEmpty);
      });

      test('a grounded larger dose is NOT flagged as a dup of a smaller one',
          () {
        // 1000 IS a real dose (spoken "one thousand"); must not be flagged
        // as a duplication of 10 even though "1000" starts with "10".
        const transcript = 'metformin one thousand milligrams twice a day and '
            'empagliflozin ten milligrams daily';
        const note =
            '## Medications\nMetformin 1000 mg BID. Empagliflozin 10 mg.';
        expect(NumberConsistencyGuard.check(transcript, note), isEmpty);
      });

      test('decimal reformatting (10 -> 10.0) is not flagged', () {
        expect(
          NumberConsistencyGuard.check(
            'rosuvastatin ten milligrams', '## Plan\nRosuvastatin 10.0 mg.'),
          isEmpty,
        );
      });

      test('digit-form and word-form of the same value both ground it', () {
        expect(
          NumberConsistencyGuard.check(
            'blood pressure 152 over 94', '## Assessment\nBP 152/94.'),
          isEmpty,
        );
      });
    });
  });
}
