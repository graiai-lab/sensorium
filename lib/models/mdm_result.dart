/// MDM entity types with severity/category levels.
enum MdmEntityType {
  // PROBLEM entities by severity
  problemMinimal,
  problemLow,
  problemModerate,
  problemHigh,
  // DATA entities by category (matches model labels: CAT1, CAT2, CAT3)
  dataCat1,
  dataCat2,
  dataCat3,
  // RISK entities by level
  riskLow,
  riskModerate,
  riskHigh,
}

/// A single MDM entity extracted from a clinical note.
class MdmEntity {
  final String text;
  final MdmEntityType type;
  final int startOffset;
  final int endOffset;
  final double confidence;

  const MdmEntity({
    required this.text,
    required this.type,
    required this.startOffset,
    required this.endOffset,
    this.confidence = 1.0,
  });

  String get category {
    if (type.name.startsWith('problem')) return 'PROBLEM';
    if (type.name.startsWith('data')) return 'DATA';
    return 'RISK';
  }

  String get typeLabel => type.name;

  static MdmEntityType typeFromBioLabel(String label) {
    // Strip B- or I- prefix
    final clean = label.replaceFirst(RegExp('^[BI]-'), '');
    switch (clean) {
      case 'PROBLEM_MINIMAL':
        return MdmEntityType.problemMinimal;
      case 'PROBLEM_LOW':
        return MdmEntityType.problemLow;
      case 'PROBLEM_MODERATE':
        return MdmEntityType.problemModerate;
      case 'PROBLEM_HIGH':
        return MdmEntityType.problemHigh;
      case 'DATA_CAT1':
        return MdmEntityType.dataCat1;
      case 'DATA_CAT2':
        return MdmEntityType.dataCat2;
      case 'DATA_CAT3':
        return MdmEntityType.dataCat3;
      case 'RISK_LOW':
        return MdmEntityType.riskLow;
      case 'RISK_MODERATE':
        return MdmEntityType.riskModerate;
      case 'RISK_HIGH':
        return MdmEntityType.riskHigh;
      default:
        return MdmEntityType.problemMinimal;
    }
  }
}

/// MDM billing levels per CMS 2021 guidelines.
enum MdmLevel {
  straightforward,
  low,
  moderate,
  high,
}

/// Complete MDM analysis result.
class MdmResult {
  final List<MdmEntity> entities;
  final MdmLevel problemLevel;
  final MdmLevel dataLevel;
  final MdmLevel riskLevel;
  final MdmLevel overallLevel;

  const MdmResult({
    required this.entities,
    required this.problemLevel,
    required this.dataLevel,
    required this.riskLevel,
    required this.overallLevel,
  });

  String get levelName {
    switch (overallLevel) {
      case MdmLevel.straightforward:
        return 'Straightforward';
      case MdmLevel.low:
        return 'Low';
      case MdmLevel.moderate:
        return 'Moderate';
      case MdmLevel.high:
        return 'High';
    }
  }

  /// Determine MDM level from entity counts.
  /// Per CMS: overall = median of (problem, data, risk) -- need 2 of 3.
  factory MdmResult.fromEntities(List<MdmEntity> entities) {
    final problems = entities.where((e) => e.category == 'PROBLEM').toList();
    final data = entities.where((e) => e.category == 'DATA').toList();
    final risks = entities.where((e) => e.category == 'RISK').toList();

    final problemLevel = _determineProblemLevel(problems);
    final dataLevel = _determineDataLevel(data);
    final riskLevel = _determineRiskLevel(risks);

    // Overall = 2 of 3 (middle value when sorted)
    final levels = [problemLevel, dataLevel, riskLevel]
      ..sort((a, b) => a.index.compareTo(b.index));
    final overallLevel = levels[1]; // median

    return MdmResult(
      entities: entities,
      problemLevel: problemLevel,
      dataLevel: dataLevel,
      riskLevel: riskLevel,
      overallLevel: overallLevel,
    );
  }

  static MdmLevel _determineProblemLevel(List<MdmEntity> problems) {
    if (problems.any((e) => e.type == MdmEntityType.problemHigh)) {
      return MdmLevel.high;
    }
    if (problems.any((e) => e.type == MdmEntityType.problemModerate)) {
      return MdmLevel.moderate;
    }
    if (problems.any((e) => e.type == MdmEntityType.problemLow)) {
      return MdmLevel.low;
    }
    return MdmLevel.straightforward;
  }

  static MdmLevel _determineDataLevel(List<MdmEntity> data) {
    if (data.any((e) => e.type == MdmEntityType.dataCat3)) {
      return MdmLevel.high;
    }
    if (data.any((e) => e.type == MdmEntityType.dataCat2)) {
      return MdmLevel.moderate;
    }
    if (data.any((e) => e.type == MdmEntityType.dataCat1)) {
      return MdmLevel.low;
    }
    return MdmLevel.straightforward;
  }

  static MdmLevel _determineRiskLevel(List<MdmEntity> risks) {
    if (risks.any((e) => e.type == MdmEntityType.riskHigh)) {
      return MdmLevel.high;
    }
    if (risks.any((e) => e.type == MdmEntityType.riskModerate)) {
      return MdmLevel.moderate;
    }
    if (risks.any((e) => e.type == MdmEntityType.riskLow)) {
      return MdmLevel.low;
    }
    return MdmLevel.straightforward;
  }
}
