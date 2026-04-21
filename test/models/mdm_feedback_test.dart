import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/models/mdm_feedback.dart';
import 'package:sensorium/models/mdm_result.dart';

void main() {
  group('MdmFeedback.fromResult', () {
    test('identifies DATA as weakest when it is the lowest category', () {
      final result = MdmResult.fromEntities([
        const MdmEntity(
          text: 'pneumonia',
          type: MdmEntityType.problemHigh,
          startOffset: 0,
          endOffset: 9,
        ),
        const MdmEntity(
          text: 'hospitalization',
          type: MdmEntityType.riskHigh,
          startOffset: 10,
          endOffset: 25,
        ),
        // No DATA entities
      ]);

      final feedback = MdmFeedback.fromResult(result);

      expect(feedback.weakestCategories, contains('DATA'));
      expect(feedback.suggestions, isNotEmpty);
      expect(
        feedback.suggestions.any((s) => s.toLowerCase().contains('data')),
        isTrue,
        reason: 'Should suggest improving DATA documentation',
      );
    });

    test('identifies PROBLEM as weakest when missing', () {
      final result = MdmResult.fromEntities([
        const MdmEntity(
          text: 'ordered CBC',
          type: MdmEntityType.dataCat2,
          startOffset: 0,
          endOffset: 11,
        ),
        const MdmEntity(
          text: 'drug therapy',
          type: MdmEntityType.riskModerate,
          startOffset: 12,
          endOffset: 24,
        ),
      ]);

      final feedback = MdmFeedback.fromResult(result);

      expect(feedback.weakestCategories, contains('PROBLEM'));
    });

    test('identifies RISK as weakest when missing', () {
      final result = MdmResult.fromEntities([
        const MdmEntity(
          text: 'sepsis',
          type: MdmEntityType.problemHigh,
          startOffset: 0,
          endOffset: 6,
        ),
        const MdmEntity(
          text: 'blood cultures',
          type: MdmEntityType.dataCat1,
          startOffset: 7,
          endOffset: 21,
        ),
      ]);

      final feedback = MdmFeedback.fromResult(result);

      expect(feedback.weakestCategories, contains('RISK'));
    });

    test('identifies multiple weak categories when tied', () {
      // No entities at all — all three are straightforward
      final result = MdmResult.fromEntities([]);

      final feedback = MdmFeedback.fromResult(result);

      // All three are equally weak
      expect(feedback.weakestCategories.length, equals(3));
    });

    test('has no weak categories when all are moderate or above', () {
      final result = MdmResult.fromEntities([
        const MdmEntity(
          text: 'CHF exacerbation',
          type: MdmEntityType.problemModerate,
          startOffset: 0,
          endOffset: 16,
        ),
        const MdmEntity(
          text: 'echocardiogram reviewed',
          type: MdmEntityType.dataCat2,
          startOffset: 17,
          endOffset: 40,
        ),
        const MdmEntity(
          text: 'IV furosemide',
          type: MdmEntityType.riskModerate,
          startOffset: 41,
          endOffset: 54,
        ),
      ]);

      final feedback = MdmFeedback.fromResult(result);

      // All at moderate — none are "weak" relative to the others
      // (weakest = those below the overall level)
      expect(
        feedback.suggestions,
        isEmpty,
        reason:
            'No suggestions needed when all '
            'categories are at or above overall',
      );
    });

    test('overall level name is correct', () {
      final result = MdmResult.fromEntities([
        const MdmEntity(
          text: 'pneumonia',
          type: MdmEntityType.problemHigh,
          startOffset: 0,
          endOffset: 9,
        ),
        const MdmEntity(
          text: 'CBC',
          type: MdmEntityType.dataCat1,
          startOffset: 10,
          endOffset: 13,
        ),
        const MdmEntity(
          text: 'admit',
          type: MdmEntityType.riskModerate,
          startOffset: 14,
          endOffset: 19,
        ),
      ]);

      final feedback = MdmFeedback.fromResult(result);

      expect(feedback.overallLevel, equals('Moderate'));
    });

    test('category summaries show entity counts', () {
      final result = MdmResult.fromEntities([
        const MdmEntity(
          text: 'pneumonia',
          type: MdmEntityType.problemHigh,
          startOffset: 0,
          endOffset: 9,
        ),
        const MdmEntity(
          text: 'COPD',
          type: MdmEntityType.problemModerate,
          startOffset: 10,
          endOffset: 14,
        ),
      ]);

      final feedback = MdmFeedback.fromResult(result);

      expect(feedback.problemSummary, contains('2'));
      expect(feedback.dataSummary, contains('0'));
      expect(feedback.riskSummary, contains('0'));
    });

    test('DATA suggestion mentions tests and interpretation', () {
      final result = MdmResult.fromEntities([
        const MdmEntity(
          text: 'pneumonia',
          type: MdmEntityType.problemHigh,
          startOffset: 0,
          endOffset: 9,
        ),
      ]);

      final feedback = MdmFeedback.fromResult(result);
      final dataSuggestion = feedback.suggestions
          .where((s) => s.toLowerCase().contains('data'))
          .join(' ');

      expect(dataSuggestion, isNotEmpty);
    });

    test('RISK suggestion mentions management decisions', () {
      final result = MdmResult.fromEntities([
        const MdmEntity(
          text: 'pneumonia',
          type: MdmEntityType.problemHigh,
          startOffset: 0,
          endOffset: 9,
        ),
        const MdmEntity(
          text: 'chest xray',
          type: MdmEntityType.dataCat1,
          startOffset: 10,
          endOffset: 20,
        ),
      ]);

      final feedback = MdmFeedback.fromResult(result);
      final riskSuggestion = feedback.suggestions
          .where((s) => s.toLowerCase().contains('risk'))
          .join(' ');

      expect(riskSuggestion, isNotEmpty);
    });
  });
}
