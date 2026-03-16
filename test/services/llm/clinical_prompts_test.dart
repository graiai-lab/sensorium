import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/services/llm/clinical_prompts.dart';

void main() {
  group('ClinicalPrompts.updateSoapFromEntities', () {
    test('generates initial SOAP prompt when no previous note', () {
      const entities = '''
Patient Reports:
- headache
- Denies chest pain

Clinical Data:
- EEG

Conditions:
- seizures''';

      final prompt = ClinicalPrompts.updateSoapFromEntities(entities, '');

      expect(prompt, contains('ENTITIES:'));
      expect(prompt, contains(entities));
      expect(prompt, contains('SUBJECTIVE'));
      expect(prompt, contains('OBJECTIVE'));
      expect(prompt, contains('ASSESSMENT'));
      expect(prompt, contains('PLAN'));
      expect(prompt, contains('SOAP Note:'));
      // Should NOT reference a previous note
      expect(prompt, isNot(contains('PREVIOUS NOTE')));
    });

    test('generates update prompt when previous note exists', () {
      const entities = '''
Patient Reports:
- fatigue''';
      const previousNote = '''
SUBJECTIVE: Patient reports feeling better.
OBJECTIVE: Vitals stable.
ASSESSMENT: 1. Pneumonia - improving.
PLAN: 1. Continue antibiotics.''';

      final prompt =
          ClinicalPrompts.updateSoapFromEntities(entities, previousNote);

      expect(prompt, contains('PREVIOUS NOTE:'));
      expect(prompt, contains(previousNote));
      expect(prompt, contains('NEW ENTITIES:'));
      expect(prompt, contains(entities));
      expect(prompt, contains('Updated SOAP Note:'));
    });

    test('includes hospital day when provided', () {
      final prompt = ClinicalPrompts.updateSoapFromEntities(
        'Patient Reports:\n- headache',
        '',
        hospitalDay: 3,
      );

      expect(prompt, contains('Hospital Day #3'));
    });

    test('omits hospital day when not provided', () {
      final prompt = ClinicalPrompts.updateSoapFromEntities(
        'Patient Reports:\n- headache',
        '',
      );

      expect(prompt, isNot(contains('Hospital Day')));
    });

    test('instructs model not to invent information', () {
      final prompt = ClinicalPrompts.updateSoapFromEntities('entities', '');

      expect(prompt, contains('not invent'));
    });
  });

  group('ClinicalPrompts.updateSoap (transcript-based)', () {
    test('includes previous note and conversation', () {
      const previousNote = 'SUBJECTIVE: Patient stable.';
      const conversation = 'DOCTOR: How are you?\nPATIENT: Better today.';

      final prompt = ClinicalPrompts.updateSoap(previousNote, conversation);

      expect(prompt, contains("PREVIOUS DAY'S SOAP NOTE:"));
      expect(prompt, contains(previousNote));
      expect(prompt, contains('ROUNDING CONVERSATION:'));
      expect(prompt, contains(conversation));
    });

    test('instructs not to infer diagnoses from medications', () {
      final prompt = ClinicalPrompts.updateSoap('note', 'conversation');

      expect(prompt, contains('Do not infer diagnoses from medications'));
    });
  });

  group('ClinicalPrompts.initialSoap', () {
    test('includes admission note and conversation', () {
      const admission = 'HPI: 65yo M with chest pain.';
      const conversation = 'DOCTOR: Any new symptoms?';

      final prompt = ClinicalPrompts.initialSoap(admission, conversation);

      expect(prompt, contains('ADMISSION NOTE:'));
      expect(prompt, contains(admission));
      expect(prompt, contains('ROUNDING CONVERSATION:'));
      expect(prompt, contains(conversation));
    });
  });

  group('ClinicalPrompts.editSoap', () {
    test('includes note and edit instruction', () {
      const note = 'SUBJECTIVE: Patient reports pain.';
      const command = 'Change pain to 3/10';

      final prompt = ClinicalPrompts.editSoap(note, command);

      expect(prompt, contains('SOAP NOTE:'));
      expect(prompt, contains(note));
      expect(prompt, contains('INSTRUCTION: $command'));
    });
  });
}
