/// Entity types for conversation NER.
enum ClinicalEntityType {
  symptom,
  medication,
  condition,
  finding,
  allergy,
  familyHistory,
  procedure,
  test,
  planItem,
  socialHistory,
  unknown,
}

/// A single clinical entity extracted from a transcript.
class ClinicalEntity {
  final String text;
  final ClinicalEntityType type;
  final String? assertion; // present, absent, possible, historical, etc.
  final int startOffset;
  final int endOffset;
  final double confidence;

  const ClinicalEntity({
    required this.text,
    required this.type,
    this.assertion,
    required this.startOffset,
    required this.endOffset,
    this.confidence = 1.0,
  });

  String get typeLabel {
    switch (type) {
      case ClinicalEntityType.symptom:
        return 'SYMPTOM';
      case ClinicalEntityType.medication:
        return 'MEDICATION';
      case ClinicalEntityType.condition:
        return 'CONDITION';
      case ClinicalEntityType.finding:
        return 'FINDING';
      case ClinicalEntityType.allergy:
        return 'ALLERGY';
      case ClinicalEntityType.familyHistory:
        return 'FAMILY_HISTORY';
      case ClinicalEntityType.procedure:
        return 'PROCEDURE';
      case ClinicalEntityType.test:
        return 'TEST';
      case ClinicalEntityType.planItem:
        return 'PLAN_ITEM';
      case ClinicalEntityType.socialHistory:
        return 'SOCIAL_HISTORY';
      case ClinicalEntityType.unknown:
        return 'UNKNOWN';
    }
  }

  static ClinicalEntityType typeFromLabel(String label) {
    switch (label.toUpperCase()) {
      case 'SYMPTOM':
        return ClinicalEntityType.symptom;
      case 'MEDICATION':
        return ClinicalEntityType.medication;
      case 'CONDITION':
        return ClinicalEntityType.condition;
      case 'FINDING':
        return ClinicalEntityType.finding;
      case 'ALLERGY':
        return ClinicalEntityType.allergy;
      case 'FAMILY_HISTORY':
        return ClinicalEntityType.familyHistory;
      case 'PROCEDURE':
        return ClinicalEntityType.procedure;
      case 'TEST':
        return ClinicalEntityType.test;
      case 'PLAN_ITEM':
        return ClinicalEntityType.planItem;
      case 'SOCIAL_HISTORY':
        return ClinicalEntityType.socialHistory;
      default:
        return ClinicalEntityType.unknown;
    }
  }

  Map<String, dynamic> toJson() => {
        'text': text,
        'type': typeLabel,
        'assertion': assertion,
        'start': startOffset,
        'end': endOffset,
        'confidence': confidence,
      };

  @override
  String toString() =>
      '$typeLabel: "$text"'
      '${assertion != null ? ' ($assertion)' : ''}';
}
