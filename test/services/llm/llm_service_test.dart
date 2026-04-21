import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/services/llm/llm_service.dart';

void main() {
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
}
