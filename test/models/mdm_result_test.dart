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
      const e1 = MdmEntity(
        text: 'CBC',
        type: MdmEntityType.dataCat1,
        startOffset: 0,
        endOffset: 3,
      );
      const e2 = MdmEntity(
        text: 'reviewed imaging',
        type: MdmEntityType.dataCat2,
        startOffset: 0,
        endOffset: 16,
      );
      const e3 = MdmEntity(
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
        const MdmEntity(
          text: 'pneumonia',
          type: MdmEntityType.problemHigh,
          startOffset: 0,
          endOffset: 9,
        ),
        const MdmEntity(
          text: 'CBC ordered',
          type: MdmEntityType.dataCat1,
          startOffset: 10,
          endOffset: 21,
        ),
        const MdmEntity(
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
        const MdmEntity(
          text: 'headache',
          type: MdmEntityType.problemMinimal,
          startOffset: 0,
          endOffset: 8,
        ),
        const MdmEntity(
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
        const MdmEntity(
          text: 'sepsis',
          type: MdmEntityType.problemHigh,
          startOffset: 0,
          endOffset: 6,
        ),
        const MdmEntity(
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
        const MdmEntity(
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
        const MdmEntity(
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
        const MdmEntity(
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

  group('MdmResult problem level — CMS 2021 count/combination rules', () {
    // Problems is count-based, not max-severity. Rules confirmed against
    // detailed_mdm.md + external coding review (MDM_LEVEL_LOGIC_REVIEW.md).
    MdmEntity problem(MdmEntityType type) =>
        MdmEntity(text: 'p', type: type, startOffset: 0, endOffset: 1);

    test('2+ stable chronic illnesses (2+ PROBLEM_LOW) = Moderate', () {
      final r = MdmResult.fromEntities([
        problem(MdmEntityType.problemLow),
        problem(MdmEntityType.problemLow),
      ]);
      expect(r.problemLevel, MdmLevel.moderate);
    });

    test('1 stable chronic illness (1 PROBLEM_LOW) = Low', () {
      final r = MdmResult.fromEntities([problem(MdmEntityType.problemLow)]);
      expect(r.problemLevel, MdmLevel.low);
    });

    test('any PROBLEM_MODERATE = Moderate', () {
      final r = MdmResult.fromEntities([
        problem(MdmEntityType.problemModerate),
      ]);
      expect(r.problemLevel, MdmLevel.moderate);
    });

    test('2+ self-limited/minor problems (2+ PROBLEM_MINIMAL) = Low', () {
      final r = MdmResult.fromEntities([
        problem(MdmEntityType.problemMinimal),
        problem(MdmEntityType.problemMinimal),
      ]);
      expect(r.problemLevel, MdmLevel.low);
    });

    test('a single self-limited/minor problem (PROBLEM_MINIMAL) = '
        'Straightforward', () {
      final r = MdmResult.fromEntities([problem(MdmEntityType.problemMinimal)]);
      expect(r.problemLevel, MdmLevel.straightforward);
    });

    test(
      'any PROBLEM_HIGH = High even alongside lower problems (regression)',
      () {
        final r = MdmResult.fromEntities([
          problem(MdmEntityType.problemLow),
          problem(MdmEntityType.problemHigh),
        ]);
        expect(r.problemLevel, MdmLevel.high);
      },
    );

    test('multi-chronic follow-up is a STABLE Moderate (demo case)', () {
      // 4 stable chronic illnesses + reviewed labs + prescription drug mgmt.
      // Old max-severity logic undercoded this to Low (and flipped when one
      // problem happened to be tagged MODERATE); count rule makes it Moderate
      // every run: Problems Moderate (2+ stable chronic) + Risk Moderate = 2/3.
      final entities = <MdmEntity>[
        for (var i = 0; i < 4; i++) problem(MdmEntityType.problemLow),
        for (var i = 0; i < 3; i++)
          const MdmEntity(
            text: 'lab',
            type: MdmEntityType.dataCat1,
            startOffset: 0,
            endOffset: 3,
          ),
        for (var i = 0; i < 4; i++)
          const MdmEntity(
            text: 'continue med',
            type: MdmEntityType.riskModerate,
            startOffset: 0,
            endOffset: 12,
          ),
      ];
      final r = MdmResult.fromEntities(entities);
      expect(r.problemLevel, MdmLevel.moderate);
      expect(r.dataLevel, MdmLevel.low);
      expect(r.riskLevel, MdmLevel.moderate);
      expect(r.overallLevel, MdmLevel.moderate);
    });
  });

  group('MdmResult JSON serialization', () {
    test('round-trips entities and all pillar levels', () {
      const entities = [
        MdmEntity(
          text: 'uncontrolled diabetes',
          type: MdmEntityType.problemModerate,
          startOffset: 5,
          endOffset: 26,
          confidence: 0.9,
        ),
        MdmEntity(
          text: 'CBC ordered',
          type: MdmEntityType.dataCat1,
          startOffset: 30,
          endOffset: 41,
        ),
        MdmEntity(
          text: 'prescription management',
          type: MdmEntityType.riskModerate,
          startOffset: 50,
          endOffset: 73,
        ),
      ];
      final result = MdmResult.fromEntities(entities);

      final restored = MdmResult.fromJson(result.toJson());

      expect(restored.entities, hasLength(3));
      expect(restored.entities[0].text, 'uncontrolled diabetes');
      expect(restored.entities[0].type, MdmEntityType.problemModerate);
      expect(restored.entities[0].startOffset, 5);
      expect(restored.entities[0].endOffset, 26);
      expect(restored.entities[0].confidence, closeTo(0.9, 1e-9));
      expect(restored.problemLevel, result.problemLevel);
      expect(restored.dataLevel, result.dataLevel);
      expect(restored.riskLevel, result.riskLevel);
      expect(restored.overallLevel, result.overallLevel);
    });
  });
}
