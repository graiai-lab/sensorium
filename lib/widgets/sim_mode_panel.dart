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
    required this.isGeneratingFeedback,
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

  /// Debrief feedback (empty until Stage 9 runs; grows as Gemma streams).
  final String feedback;

  /// Whether the Gemma debrief is currently being generated — drives the
  /// "generating" banner so the user can see work is happening even before
  /// the first token arrives (Gemma can take ~a minute to load).
  final bool isGeneratingFeedback;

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
              style: TextStyle(color: Theme.of(context).colorScheme.error),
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
        if (isGeneratingFeedback || feedback.isNotEmpty) ...[
          const Divider(height: 1),
          Container(
            width: double.infinity,
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              children: [
                if (isGeneratingFeedback) ...[
                  const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: 10),
                ] else
                  const Icon(Icons.school, size: 18),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    isGeneratingFeedback
                        ? (feedback.isEmpty
                              ? 'Generating debrief with Gemma… loading the '
                                    'model can take up to a minute before text '
                                    'appears.'
                              : 'Generating debrief with Gemma…')
                        : 'Debrief feedback',
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: feedback.isEmpty
                ? const Center(
                    child: Padding(
                      padding: EdgeInsets.all(24),
                      child: Text(
                        'Gemma is loading and reading the transcript…',
                        textAlign: TextAlign.center,
                        style: TextStyle(fontStyle: FontStyle.italic),
                      ),
                    ),
                  )
                : SingleChildScrollView(
                    padding: const EdgeInsets.all(12),
                    child: SelectableText(feedback),
                  ),
          ),
        ],
      ],
    );
  }
}
