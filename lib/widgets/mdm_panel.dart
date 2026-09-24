import 'package:flutter/material.dart';
import 'package:sensorium/models/mdm_feedback.dart';
import 'package:sensorium/models/mdm_result.dart';
import 'package:sensorium/theme.dart';

/// Educational MDM billing feedback panel (read-only).
///
/// Shows what MDM billing level the documentation supports.
/// NEVER suggests note changes — purely informational/educational.
class MdmPanel extends StatelessWidget {
  final MdmResult? result;
  final bool isAnalyzing;

  const MdmPanel({
    super.key,
    this.result,
    this.isAnalyzing = false,
  });

  @override
  Widget build(BuildContext context) {
    if (isAnalyzing) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(),
            SizedBox(height: 8),
            Text('Analyzing note for MDM level...'),
          ],
        ),
      );
    }

    if (result == null) {
      return Center(
        child: Text(
          'Tap "Analyze MDM" to see billing level feedback',
          style: TextStyle(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      );
    }

    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Overall level badge
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: _levelColor(
                context,
                result!.overallLevel,
              ).withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: _levelColor(
                  context,
                  result!.overallLevel,
                ).withValues(alpha: 0.4),
              ),
            ),
            child: Column(
              children: [
                Text(
                  'Documentation Supports',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const SizedBox(height: 4),
                Text(
                  '${result!.levelName} MDM',
                  style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                    fontWeight: FontWeight.bold,
                    color: _levelColor(context, result!.overallLevel),
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Based on 2 of 3 elements (problem, data, risk)',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),

          // Component breakdown
          _buildComponentRow(
            context,
            'Problems',
            result!.problemLevel,
            result!.entities.where((e) => e.category == 'PROBLEM').length,
          ),
          const SizedBox(height: 8),
          _buildComponentRow(
            context,
            'Data',
            result!.dataLevel,
            result!.entities.where((e) => e.category == 'DATA').length,
          ),
          const SizedBox(height: 8),
          _buildComponentRow(
            context,
            'Risk',
            result!.riskLevel,
            result!.entities.where((e) => e.category == 'RISK').length,
          ),
          // Feedback suggestions for weak categories
          ..._buildFeedbackSuggestions(context),

          const SizedBox(height: 16),

          // Educational disclaimer
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Theme.of(context).sensorium.warningContainer,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              'Educational feedback only. This analysis shows what '
              'billing level the current documentation supports. '
              'It does not suggest changes to the clinical note.',
              style: TextStyle(
                fontSize: 12,
                height: 1.4,
                color: Theme.of(context).sensorium.onWarningContainer,
              ),
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _buildFeedbackSuggestions(BuildContext context) {
    if (result == null) return [];
    final feedback = MdmFeedback.fromResult(result!);
    if (feedback.suggestions.isEmpty) return [];

    return [
      const SizedBox(height: 12),
      ...feedback.suggestions.map(
        (suggestion) => Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                Icons.lightbulb_outline,
                size: 16,
                color: Theme.of(context).sensorium.warning,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  suggestion,
                  style: TextStyle(
                    fontSize: 12,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                    height: 1.4,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    ];
  }

  Widget _buildComponentRow(
    BuildContext context,
    String label,
    MdmLevel level,
    int entityCount,
  ) {
    return Row(
      children: [
        SizedBox(
          width: 80,
          child: Text(
            label,
            style: const TextStyle(
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
        Expanded(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              color: _levelColor(context, level).withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(6),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  _levelLabel(level),
                  style: TextStyle(
                    color: _levelColor(context, level),
                    fontWeight: FontWeight.w500,
                  ),
                ),
                Text(
                  '$entityCount entities',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  String _levelLabel(MdmLevel level) {
    switch (level) {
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

  Color _levelColor(BuildContext context, MdmLevel level) {
    final colors = Theme.of(context).sensorium;
    switch (level) {
      case MdmLevel.straightforward:
        return colors.mdmStraightforward;
      case MdmLevel.low:
        return colors.mdmLow;
      case MdmLevel.moderate:
        return colors.mdmModerate;
      case MdmLevel.high:
        return colors.mdmHigh;
    }
  }
}
