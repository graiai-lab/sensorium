import 'package:sensorium/models/mdm_result.dart';

/// Educational MDM billing feedback derived from an MdmResult.
///
/// Identifies the weakest documentation areas and provides actionable
/// suggestions. NEVER suggests changing the note — only shows what
/// billing level the documentation supports.
class MdmFeedback {
  /// Overall billing level name (Straightforward/Low/Moderate/High).
  final String overallLevel;

  /// Summary for each category: "{Level} ({N} entities)"
  final String problemSummary;
  final String dataSummary;
  final String riskSummary;

  /// Categories that are below the overall level.
  final List<String> weakestCategories;

  /// Actionable suggestions for improving weak categories.
  final List<String> suggestions;

  const MdmFeedback({
    required this.overallLevel,
    required this.problemSummary,
    required this.dataSummary,
    required this.riskSummary,
    required this.weakestCategories,
    required this.suggestions,
  });

  factory MdmFeedback.fromResult(MdmResult result) {
    final problemCount =
        result.entities.where((e) => e.category == 'PROBLEM').length;
    final dataCount =
        result.entities.where((e) => e.category == 'DATA').length;
    final riskCount =
        result.entities.where((e) => e.category == 'RISK').length;

    final problemSummary =
        '${result.problemLevel.name} ($problemCount entities)';
    final dataSummary = '${result.dataLevel.name} ($dataCount entities)';
    final riskSummary = '${result.riskLevel.name} ($riskCount entities)';

    // Find categories below the overall level
    final overallIndex = result.overallLevel.index;
    final weak = <String>[];
    if (result.problemLevel.index < overallIndex) weak.add('PROBLEM');
    if (result.dataLevel.index < overallIndex) weak.add('DATA');
    if (result.riskLevel.index < overallIndex) weak.add('RISK');

    // Special case: all at the same level (including all straightforward)
    // → if overall is straightforward, all three are weak
    if (weak.isEmpty && overallIndex == 0) {
      weak.addAll(['PROBLEM', 'DATA', 'RISK']);
    }

    // Generate suggestions for weak categories
    final suggestions = <String>[];
    for (final cat in weak) {
      switch (cat) {
        case 'PROBLEM':
          suggestions.add(
            'PROBLEM: Document the conditions being addressed '
            'and their severity or status.',
          );
        case 'DATA':
          suggestions.add(
            'DATA: Document tests ordered or reviewed, independent '
            'interpretation of imaging, or review of external records.',
          );
        case 'RISK':
          suggestions.add(
            'RISK: Document management decisions such as drug therapy '
            'requiring monitoring, or decisions about hospitalization.',
          );
      }
    }

    return MdmFeedback(
      overallLevel: result.levelName,
      problemSummary: problemSummary,
      dataSummary: dataSummary,
      riskSummary: riskSummary,
      weakestCategories: weak,
      suggestions: suggestions,
    );
  }
}
