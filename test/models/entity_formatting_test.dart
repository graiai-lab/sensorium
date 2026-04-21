import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/models/clinical_entity.dart';
import 'package:sensorium/models/encounter.dart';

void main() {
  group('Encounter.formattedEntities', () {
    test('returns placeholder when no entities', () {
      final encounter = Encounter(mode: EncounterMode.conversation);
      expect(encounter.formattedEntities, equals('No entities extracted.'));
    });

    test('puts symptoms in Patient Reports section', () {
      final encounter = Encounter(mode: EncounterMode.conversation)
        ..entities = [
          const ClinicalEntity(
            text: 'headache',
            type: ClinicalEntityType.symptom,
            assertion: 'present',
            startOffset: 0,
            endOffset: 8,
          ),
        ];
      final result = encounter.formattedEntities;
      expect(result, contains('Patient Reports:'));
      expect(result, contains('- headache'));
    });

    test('puts absent symptoms as "Denies" in Patient Reports', () {
      final encounter = Encounter(mode: EncounterMode.conversation)
        ..entities = [
          const ClinicalEntity(
            text: 'chest pain',
            type: ClinicalEntityType.symptom,
            assertion: 'absent',
            startOffset: 0,
            endOffset: 10,
          ),
        ];
      final result = encounter.formattedEntities;
      expect(result, contains('Patient Reports:'));
      expect(result, contains('- Denies chest pain'));
    });

    test('puts historical assertions as "(history of)"', () {
      final encounter = Encounter(mode: EncounterMode.conversation)
        ..entities = [
          const ClinicalEntity(
            text: 'stroke',
            type: ClinicalEntityType.condition,
            assertion: 'historical',
            startOffset: 0,
            endOffset: 6,
          ),
        ];
      final result = encounter.formattedEntities;
      expect(result, contains('(history of) stroke'));
    });

    test('puts findings in Clinical Data section', () {
      final encounter = Encounter(mode: EncounterMode.conversation)
        ..entities = [
          const ClinicalEntity(
            text: 'lungs clear bilaterally',
            type: ClinicalEntityType.finding,
            assertion: 'present',
            startOffset: 0,
            endOffset: 23,
          ),
        ];
      final result = encounter.formattedEntities;
      expect(result, contains('Clinical Data:'));
      expect(result, contains('- lungs clear bilaterally'));
    });

    test('puts tests in Clinical Data section', () {
      final encounter = Encounter(mode: EncounterMode.conversation)
        ..entities = [
          const ClinicalEntity(
            text: 'EEG',
            type: ClinicalEntityType.test,
            assertion: 'present',
            startOffset: 0,
            endOffset: 3,
          ),
        ];
      final result = encounter.formattedEntities;
      expect(result, contains('Clinical Data:'));
      expect(result, contains('- EEG'));
    });

    test('puts conditions in Conditions section', () {
      final encounter = Encounter(mode: EncounterMode.conversation)
        ..entities = [
          const ClinicalEntity(
            text: 'pneumonia',
            type: ClinicalEntityType.condition,
            assertion: 'present',
            startOffset: 0,
            endOffset: 9,
          ),
        ];
      final result = encounter.formattedEntities;
      expect(result, contains('Conditions:'));
      expect(result, contains('- pneumonia'));
    });

    test('excludes absent conditions from Conditions section', () {
      final encounter = Encounter(mode: EncounterMode.conversation)
        ..entities = [
          const ClinicalEntity(
            text: 'diabetes',
            type: ClinicalEntityType.condition,
            assertion: 'absent',
            startOffset: 0,
            endOffset: 8,
          ),
        ];
      final result = encounter.formattedEntities;
      expect(result, isNot(contains('Conditions:')));
    });

    test('puts plan items in Plans/Actions section', () {
      final encounter = Encounter(mode: EncounterMode.conversation)
        ..entities = [
          const ClinicalEntity(
            text: 'increase Carbatrol to 300mg BID',
            type: ClinicalEntityType.planItem,
            assertion: 'present',
            startOffset: 0,
            endOffset: 31,
          ),
        ];
      final result = encounter.formattedEntities;
      expect(result, contains('Plans/Actions:'));
      expect(result, contains('- increase Carbatrol to 300mg BID'));
    });

    test('puts allergies in Patient Reports section', () {
      final encounter = Encounter(mode: EncounterMode.conversation)
        ..entities = [
          const ClinicalEntity(
            text: 'penicillin',
            type: ClinicalEntityType.allergy,
            assertion: 'present',
            startOffset: 0,
            endOffset: 10,
          ),
        ];
      final result = encounter.formattedEntities;
      expect(result, contains('Patient Reports:'));
      expect(result, contains('Allergy: penicillin'));
    });

    test('puts family history in Patient Reports section', () {
      final encounter = Encounter(mode: EncounterMode.conversation)
        ..entities = [
          const ClinicalEntity(
            text: 'diabetes',
            type: ClinicalEntityType.familyHistory,
            assertion: 'family',
            startOffset: 0,
            endOffset: 8,
          ),
        ];
      final result = encounter.formattedEntities;
      expect(result, contains('Patient Reports:'));
      expect(result, contains('Family Hx: diabetes'));
    });

    test('puts medications in Clinical Data section', () {
      final encounter = Encounter(mode: EncounterMode.conversation)
        ..entities = [
          const ClinicalEntity(
            text: 'lisinopril 20mg',
            type: ClinicalEntityType.medication,
            assertion: 'present',
            startOffset: 0,
            endOffset: 15,
          ),
        ];
      final result = encounter.formattedEntities;
      expect(result, contains('Clinical Data:'));
      expect(result, contains('Medication: lisinopril 20mg'));
    });

    test('puts social history in Patient Reports section', () {
      final encounter = Encounter(mode: EncounterMode.conversation)
        ..entities = [
          const ClinicalEntity(
            text: 'non-smoker',
            type: ClinicalEntityType.socialHistory,
            assertion: 'present',
            startOffset: 0,
            endOffset: 10,
          ),
        ];
      final result = encounter.formattedEntities;
      expect(result, contains('Patient Reports:'));
      expect(result, contains('- non-smoker'));
    });

    test('groups multiple entity types into correct sections', () {
      final encounter = Encounter(mode: EncounterMode.conversation)
        ..entities = [
          const ClinicalEntity(
            text: 'fatigue',
            type: ClinicalEntityType.symptom,
            assertion: 'present',
            startOffset: 0,
            endOffset: 7,
          ),
          const ClinicalEntity(
            text: 'CBC',
            type: ClinicalEntityType.test,
            assertion: 'present',
            startOffset: 10,
            endOffset: 13,
          ),
          const ClinicalEntity(
            text: 'anemia',
            type: ClinicalEntityType.condition,
            assertion: 'present',
            startOffset: 20,
            endOffset: 26,
          ),
          const ClinicalEntity(
            text: 'start iron supplements',
            type: ClinicalEntityType.planItem,
            assertion: 'present',
            startOffset: 30,
            endOffset: 52,
          ),
        ];
      final result = encounter.formattedEntities;

      // All four sections should appear
      expect(result, contains('Patient Reports:'));
      expect(result, contains('Clinical Data:'));
      expect(result, contains('Conditions:'));
      expect(result, contains('Plans/Actions:'));

      // Items in correct sections
      expect(result, contains('- fatigue'));
      expect(result, contains('- CBC'));
      expect(result, contains('- anemia'));
      expect(result, contains('- start iron supplements'));
    });
  });
}
