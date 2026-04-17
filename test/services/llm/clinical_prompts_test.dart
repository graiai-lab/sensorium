import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/services/llm/clinical_prompts.dart';

void main() {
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
