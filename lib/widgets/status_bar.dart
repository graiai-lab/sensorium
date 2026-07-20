import 'package:flutter/material.dart';
import 'package:sensorium/models/mdm_result.dart';
import 'package:sensorium/theme.dart';

/// Compact status bar showing MDM level, entity count, and duration.
///
/// Sits at the bottom of EncounterScreen. Tap to expand MDM detail.
class StatusBar extends StatelessWidget {
  final MdmResult? mdmResult;
  final bool isAnalyzingMdm;
  final int entityCount;
  final Duration duration;
  final bool isRecording;
  final VoidCallback? onTap;

  const StatusBar({
    super.key,
    this.mdmResult,
    this.isAnalyzingMdm = false,
    this.entityCount = 0,
    this.duration = Duration.zero,
    this.isRecording = false,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(
          horizontal: 16,
          vertical: 8,
        ),
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerHighest,
          border: Border(
            top: BorderSide(color: theme.dividerColor),
          ),
        ),
        child: Row(
          children: [
            // MDM badge
            _buildMdmBadge(theme),

            const SizedBox(width: 16),

            // Entity count
            if (entityCount > 0) ...[
              Icon(
                Icons.label_outline,
                size: 14,
                color: theme.colorScheme.onSurfaceVariant,
              ),
              const SizedBox(width: 4),
              Text(
                '$entityCount entities',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(width: 16),
            ],

            const Spacer(),

            // Duration
            if (isRecording)
              Icon(
                Icons.fiber_manual_record,
                size: 10,
                color: theme.colorScheme.error,
              ),
            if (isRecording) const SizedBox(width: 4),
            Text(
              _formatDuration(duration),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMdmBadge(ThemeData theme) {
    if (isAnalyzingMdm) {
      return SizedBox(
        width: 14,
        height: 14,
        child: CircularProgressIndicator(
          strokeWidth: 2,
          color: theme.colorScheme.primary,
        ),
      );
    }

    if (mdmResult == null) {
      return Text(
        'MDM: --',
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      );
    }

    final level = mdmResult!.overallLevel;
    final color = _mdmColor(theme.sensorium, level);
    final label = _mdmLabel(level);

    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: 8,
        vertical: 2,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Text(
        label,
        style: theme.textTheme.labelSmall?.copyWith(
          color: color,
          fontWeight: FontWeight.bold,
        ),
      ),
    );
  }

  static Color _mdmColor(SensoriumColors colors, MdmLevel level) {
    return switch (level) {
      MdmLevel.straightforward => colors.mdmStraightforward,
      MdmLevel.low => colors.mdmLow,
      MdmLevel.moderate => colors.mdmModerate,
      MdmLevel.high => colors.mdmHigh,
    };
  }

  static String _mdmLabel(MdmLevel level) {
    return switch (level) {
      MdmLevel.straightforward => 'Straightforward',
      MdmLevel.low => 'Low',
      MdmLevel.moderate => 'Moderate',
      MdmLevel.high => 'High',
    };
  }

  static String _formatDuration(Duration d) {
    final minutes = d.inMinutes;
    final seconds = d.inSeconds % 60;
    return '$minutes:${seconds.toString().padLeft(2, '0')}';
  }
}
