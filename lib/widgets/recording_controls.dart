import 'package:flutter/material.dart';
import 'package:sensorium/models/encounter.dart';
import 'package:sensorium/theme.dart';

/// Compact recording controls: mode toggle + record button.
class RecordingControls extends StatelessWidget {
  final EncounterMode mode;
  final bool isRecording;
  final bool isProcessing;
  final VoidCallback onToggleMode;
  final VoidCallback onToggleRecording;

  const RecordingControls({
    super.key,
    required this.mode,
    required this.isRecording,
    this.isProcessing = false,
    required this.onToggleMode,
    required this.onToggleRecording,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        // Mode toggle — compact, no icons
        SegmentedButton<EncounterMode>(
          segments: const [
            ButtonSegment(
              value: EncounterMode.conversation,
              label: Text('Conv', style: TextStyle(fontSize: 12)),
            ),
            ButtonSegment(
              value: EncounterMode.dictation,
              label: Text('Dict', style: TextStyle(fontSize: 12)),
            ),
          ],
          selected: {mode},
          onSelectionChanged: isRecording ? null : (selected) => onToggleMode(),
          style: const ButtonStyle(
            visualDensity: VisualDensity.compact,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
        ),
        const SizedBox(width: 12),

        // Record/Stop button
        FilledButton.icon(
          onPressed: isProcessing ? null : onToggleRecording,
          icon: Icon(
            isRecording ? Icons.stop : Icons.fiber_manual_record,
            size: 18,
          ),
          label: Text(
            isRecording ? 'Stop' : 'Rec',
            style: const TextStyle(fontSize: 13),
          ),
          style: FilledButton.styleFrom(
            backgroundColor: isRecording
                ? Theme.of(context).colorScheme.error
                : Theme.of(context).sensorium.success,
            foregroundColor: isRecording
                ? Theme.of(context).colorScheme.onError
                : Theme.of(context).sensorium.onSuccess,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            minimumSize: Size.zero,
          ),
        ),

        if (isProcessing) ...[
          const SizedBox(width: 8),
          const SizedBox(
            width: 14,
            height: 14,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ],

        const Spacer(),
      ],
    );
  }
}
