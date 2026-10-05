import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/services/note/risk_denial_guard.dart';

void main() {
  group('RiskDenialGuard', () {
    test('flags a self-harm denial the conversation never raised', () {
      // The guard has NO positive in the 80-note corpus, so this is the only
      // proof it can fire at all. Built by deleting the one question that
      // made the real case faithful.
      final flags = RiskDenialGuard.check(
        note:
            '## History of Present Illness\n'
            '* Patient reports feeling well.\n'
            '* Patient denies any suicidal or homicidal ideation.\n',
        transcript:
            'DOCTOR: How have you been?\n'
            'PATIENT: Good, I finished my English certification.\n'
            'DOCTOR: Any hallucinations or hearing voices?\n'
            'PATIENT: No, nothing like that.\n',
      );
      expect(flags, hasLength(1));
      expect(flags.single.topic, 'self-harm');
      expect(flags.single.section, 'History of Present Illness');
      expect(flags.single.context, contains('denies any suicidal'));
    });

    test('stays silent when the doctor asked in lay words', () {
      // VERBATIM from adm_anthropic_distemist_test_2205_en, the case I twice
      // reported as an invented risk assessment. It is faithful: the question
      // uses none of suicid, homicid, ideation, harm or kill, which is why a
      // word check on those five called it invented.
      final flags = RiskDenialGuard.check(
        note:
            '## History of Present Illness\n'
            '* Patient denies any suicidal or homicidal ideation.\n',
        transcript:
            'DOCTOR: Any thoughts of hurting yourself or others?\n'
            'PATIENT: No, nothing like that.\n',
      );
      expect(flags, isEmpty);
    });

    test('stays silent on every other lay phrasing we know of', () {
      const note = '## Review of Systems\n* Denies suicidal ideation.\n';
      for (final asked in [
        'any thoughts of harming yourself?',
        'have you wanted to die?',
        'thoughts of death?',
        'did you ever feel better off dead?',
        'we made a safety plan',
        'thinking of killing yourself?',
        'thoughts of ending your life?',
        'any self harm?',
        'any self-harm?',
      ]) {
        expect(
          RiskDenialGuard.check(note: note, transcript: 'DOCTOR: $asked'),
          isEmpty,
          reason: 'should not flag when the doctor asked: $asked',
        );
      }
    });

    test('a mention that is not a denial is not flagged', () {
      // Paranoid ideation reported as a symptom is not a negative.
      final flags = RiskDenialGuard.check(
        note:
            '## History of Present Illness\n'
            '* Patient reports paranoid ideation and hallucinations.\n',
        transcript: 'DOCTOR: How are you?\nPATIENT: Fine.\n',
      );
      expect(flags, isEmpty);
    });

    test('"no" does not match inside another word', () {
      final flags = RiskDenialGuard.check(
        note:
            '## Physical Exam\n'
            '* A thyroid nodule is present; ideation is normal.\n',
        transcript: 'DOCTOR: How are you?\nPATIENT: Fine.\n',
      );
      expect(flags, isEmpty);
    });
  });
}
