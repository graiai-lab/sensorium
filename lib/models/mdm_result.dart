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

  factory MdmEntity.fromJson(Map<String, dynamic> json) {
    return MdmEntity(
      text: json['text'] as String,
      type: MdmEntityType.values.byName(json['type'] as String),
      startOffset: json['startOffset'] as int,
      endOffset: json['endOffset'] as int,
      confidence: ((json['confidence'] as num?) ?? 1.0).toDouble(),
    );
  }

  String get category {
    if (type.name.startsWith('problem')) return 'PROBLEM';
    if (type.name.startsWith('data')) return 'DATA';
    return 'RISK';
  }

  Map<String, dynamic> toJson() => {
    'text': text,
    'type': type.name,
    'startOffset': startOffset,
    'endOffset': endOffset,
    'confidence': confidence,
  };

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

  factory MdmResult.fromJson(Map<String, dynamic> json) {
    return MdmResult(
      entities: ((json['entities'] as List<dynamic>?) ?? [])
          .map((e) => MdmEntity.fromJson(e as Map<String, dynamic>))
          .toList(),
      problemLevel: MdmLevel.values.byName(json['problemLevel'] as String),
      dataLevel: MdmLevel.values.byName(json['dataLevel'] as String),
      riskLevel: MdmLevel.values.byName(json['riskLevel'] as String),
      overallLevel: MdmLevel.values.byName(json['overallLevel'] as String),
    );
  }

  Map<String, dynamic> toJson() => {
    'entities': entities.map((e) => e.toJson()).toList(),
    'problemLevel': problemLevel.name,
    'dataLevel': dataLevel.name,
    'riskLevel': riskLevel.name,
    'overallLevel': overallLevel.name,
  };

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

  /// Problems level per CMS/AMA 2021+ guidelines — count/combination based,
  /// NOT the single most-severe problem. Confirmed against detailed_mdm.md and
  /// an external coding review (see MDM_LEVEL_LOGIC_REVIEW.md).
  ///
  /// - High: 1+ chronic illness with severe exacerbation, OR a problem posing a
  ///   threat to life/bodily function (PROBLEM_HIGH).
  /// - Moderate: 1+ chronic illness with exacerbation / undiagnosed new problem
  ///   / acute illness with systemic symptoms (PROBLEM_MODERATE), OR
  ///   **2+ stable chronic illnesses** (2+ PROBLEM_LOW).
  /// - Low: 1 stable chronic illness / acute uncomplicated (1 PROBLEM_LOW), OR
  ///   2+ self-limited/minor problems (2+ PROBLEM_MINIMAL).
  /// - Straightforward: a single self-limited/minor problem.
  ///
  /// The "2+ stable chronic = Moderate" count rule is the key correction over
  /// the old max-severity logic, which undercoded multi-chronic patients to Low
  /// and made the overall level hostage to one problem's severity tag.
  static MdmLevel _determineProblemLevel(List<MdmEntity> problems) {
    final high = problems
        .where((e) => e.type == MdmEntityType.problemHigh)
        .length;
    final moderate = problems
        .where((e) => e.type == MdmEntityType.problemModerate)
        .length;
    final low = problems
        .where((e) => e.type == MdmEntityType.problemLow)
        .length;
    final minimal = problems
        .where((e) => e.type == MdmEntityType.problemMinimal)
        .length;

    if (high >= 1) return MdmLevel.high;
    if (moderate >= 1 || low >= 2) return MdmLevel.moderate;
    if (low >= 1 || minimal >= 2) return MdmLevel.low;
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
