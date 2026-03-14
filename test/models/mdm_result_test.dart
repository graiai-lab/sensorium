import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/models/mdm_result.dart';

void main() {
  group('MdmEntity.typeFromBioLabel', () {
    test('maps model DATA labels correctly', () {
      // The model outputs DATA_CAT1/CAT2/CAT3, not DATA_REVIEW/ORDER/INDEPENDENT
      expect(
        MdmEntity.typeFromBioLabel('B-DATA_CAT1'),
        equals(MdmEntityType.dataCat1),
      );
      expect(
        MdmEntity.typeFromBioLabel('B-DATA_CAT2'),
        equals(MdmEntityType.dataCat2),
      );
      expect(
        MdmEntity.typeFromBioLabel('B-DATA_CAT3'),
        equals(MdmEntityType.dataCat3),
      );
    });

    test('maps PROBLEM labels correctly', () {
      expect(
        MdmEntity.typeFromBioLabel('B-PROBLEM_MINIMAL'),
        equals(MdmEntityType.problemMinimal),
      );
      expect(
        MdmEntity.typeFromBioLabel('B-PROBLEM_LOW'),
        equals(MdmEntityType.problemLow),
      );
      expect(
        MdmEntity.typeFromBioLabel('B-PROBLEM_MODERATE'),
        equals(MdmEntityType.problemModerate),
      );
      expect(
        MdmEntity.typeFromBioLabel('B-PROBLEM_HIGH'),
        equals(MdmEntityType.problemHigh),
      );
    });

    test('maps RISK labels correctly', () {
      expect(
        MdmEntity.typeFromBioLabel('B-RISK_LOW'),
        equals(MdmEntityType.riskLow),
      );
      expect(
        MdmEntity.typeFromBioLabel('B-RISK_MODERATE'),
        equals(MdmEntityType.riskModerate),
      );
      expect(
        MdmEntity.typeFromBioLabel('B-RISK_HIGH'),
        equals(MdmEntityType.riskHigh),
      );
    });

    test('strips I- prefix same as B-', () {
      expect(
        MdmEntity.typeFromBioLabel('I-PROBLEM_HIGH'),
        equals(MdmEntityType.problemHigh),
      );
      expect(
        MdmEntity.typeFromBioLabel('I-DATA_CAT2'),
        equals(MdmEntityType.dataCat2),
      );
    });

    test('DATA entities have correct category', () {
      final e1 = MdmEntity(
        text: 'CBC',
        type: MdmEntityType.dataCat1,
        startOffset: 0,
        endOffset: 3,
      );
      final e2 = MdmEntity(
        text: 'reviewed imaging',
        type: MdmEntityType.dataCat2,
        startOffset: 0,
        endOffset: 16,
      );
      final e3 = MdmEntity(
        text: 'external records',
        type: MdmEntityType.dataCat3,
        startOffset: 0,
        endOffset: 16,
      );
      expect(e1.category, equals('DATA'));
      expect(e2.category, equals('DATA'));
      expect(e3.category, equals('DATA'));
    });
  });

  group('MdmResult.fromEntities', () {
    test('computes overall as median of three categories (2 of 3 rule)', () {
      final entities = [
        MdmEntity(
          text: 'pneumonia',
          type: MdmEntityType.problemHigh,
          startOffset: 0,
          endOffset: 9,
        ),
        MdmEntity(
          text: 'CBC ordered',
          type: MdmEntityType.dataCat1,
          startOffset: 10,
          endOffset: 21,
        ),
        MdmEntity(
          text: 'hospitalization',
          type: MdmEntityType.riskModerate,
          startOffset: 22,
          endOffset: 37,
        ),
      ];

      final result = MdmResult.fromEntities(entities);
      expect(result.problemLevel, equals(MdmLevel.high));
      expect(result.dataLevel, equals(MdmLevel.low));
      expect(result.riskLevel, equals(MdmLevel.moderate));
      // median of [low, moderate, high] = moderate
      expect(result.overallLevel, equals(MdmLevel.moderate));
    });

    test('returns straightforward when no entities', () {
      final result = MdmResult.fromEntities([]);
      expect(result.problemLevel, equals(MdmLevel.straightforward));
      expect(result.dataLevel, equals(MdmLevel.straightforward));
      expect(result.riskLevel, equals(MdmLevel.straightforward));
      expect(result.overallLevel, equals(MdmLevel.straightforward));
    });

    test('takes highest severity within each category', () {
      final entities = [
        MdmEntity(
          text: 'headache',
          type: MdmEntityType.problemMinimal,
          startOffset: 0,
          endOffset: 8,
        ),
        MdmEntity(
          text: 'sepsis',
          type: MdmEntityType.problemHigh,
          startOffset: 9,
          endOffset: 15,
        ),
      ];

      final result = MdmResult.fromEntities(entities);
      // HIGH wins over MINIMAL
      expect(result.problemLevel, equals(MdmLevel.high));
    });

    test('two high categories produce high overall', () {
      final entities = [
        MdmEntity(
          text: 'sepsis',
          type: MdmEntityType.problemHigh,
          startOffset: 0,
          endOffset: 6,
        ),
        MdmEntity(
          text: 'surgery',
          type: MdmEntityType.riskHigh,
          startOffset: 7,
          endOffset: 14,
        ),
      ];

      final result = MdmResult.fromEntities(entities);
      // problem=high, data=straightforward, risk=high
      // median of [straightforward, high, high] = high
      expect(result.overallLevel, equals(MdmLevel.high));
    });

    test('dataCat1 maps to low data level', () {
      final entities = [
        MdmEntity(
          text: 'ordered labs',
          type: MdmEntityType.dataCat1,
          startOffset: 0,
          endOffset: 12,
        ),
      ];

      final result = MdmResult.fromEntities(entities);
      expect(result.dataLevel, equals(MdmLevel.low));
    });

    test('dataCat2 maps to moderate data level', () {
      final entities = [
        MdmEntity(
          text: 'independent interpretation of imaging',
          type: MdmEntityType.dataCat2,
          startOffset: 0,
          endOffset: 37,
        ),
      ];

      final result = MdmResult.fromEntities(entities);
      expect(result.dataLevel, equals(MdmLevel.moderate));
    });

    test('dataCat3 maps to high data level', () {
      final entities = [
        MdmEntity(
          text: 'reviewed external records',
          type: MdmEntityType.dataCat3,
          startOffset: 0,
          endOffset: 24,
        ),
      ];

      final result = MdmResult.fromEntities(entities);
      expect(result.dataLevel, equals(MdmLevel.high));
    });
  });
}
