import 'package:flutter/material.dart';
import 'package:sensorium/services/asr/sim_asr_service.dart';

/// Sim-mode output area (SPEC Stage 8/9): transcription status + progress,
/// the transcript, and — once generated — the debrief feedback.
///
/// Purely presentational (state in, callbacks out) so it is widget-testable
/// without the screen's plugin-backed services (flutter_gemma cannot be
/// pumped in widget tests — same reason MdmPanel is a standalone widget).
class SimModePanel extends StatelessWidget {
  /// Creates the panel.
  const SimModePanel({
    required this.status,
    required this.progressFraction,
    required this.segmentsDone,
    required this.errorMessage,
    required this.transcript,
    required this.feedback,
    required this.onCancel,
    super.key,
  });

  /// Current transcription pipeline state.
  final SimAsrStatus status;

  /// Fraction of the compacted audio transcribed (0..1).
  final double progressFraction;

  /// Whisper segments finalized so far.
  final int segmentsDone;

  /// Failure description when [status] is [SimAsrStatus.error].
  final String errorMessage;

  /// Transcript so far (may be partial while transcribing).
  final String transcript;

  /// Debrief feedback (empty until Stage 9 runs).
  final String feedback;

  /// Cancels the in-flight transcription.
  final VoidCallback onCancel;

  bool get _busy =>
      status == SimAsrStatus.compacting ||
      status == SimAsrStatus.loadingModel ||
      status == SimAsrStatus.transcribing;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_busy)
          Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(switch (status) {
                        SimAsrStatus.compacting => 'Removing silence…',
                        SimAsrStatus.loadingModel =>
                          'Loading whisper model…',
                        _ =>
                          'Transcribing… '
                              '${(progressFraction * 100).round()}% '
                              '($segmentsDone segments)',
                      }),
                    ),
                    TextButton(
                      onPressed: onCancel,
                      child: const Text('Cancel'),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                LinearProgressIndicator(
                  value: status == SimAsrStatus.transcribing
                      ? progressFraction
                      : null,
                ),
              ],
            ),
          ),
        if (status == SimAsrStatus.error)
          Padding(
            padding: const EdgeInsets.all(12),
            child: Text(
              errorMessage,
              style: const TextStyle(color: Colors.red),
            ),
          ),
        if (status == SimAsrStatus.cancelled)
          const Padding(
            padding: EdgeInsets.all(12),
            child: Text(
              'Transcription cancelled — partial transcript below.',
              style: TextStyle(fontStyle: FontStyle.italic),
            ),
          ),
        Expanded(
          child: transcript.isEmpty
              ? const Center(
                  child: Text(
                    'Record a sim session, then stop to transcribe.',
                  ),
                )
              : SingleChildScrollView(
                  padding: const EdgeInsets.all(12),
                  child: SelectableText(transcript),
                ),
        ),
        if (feedback.isNotEmpty) ...[
          const Divider(height: 1),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(12),
              child: SelectableText(feedback),
            ),
          ),
        ],
      ],
    );
  }
}
