import 'dart:async';

import 'package:flutter/material.dart';
import 'package:sensorium/models/transcription_segment.dart';

/// Speaker color palette — distinct muted colors for up to 6 speakers.
/// Kept available for any future speaker-ID-aware UI; current transcript
/// display uses [alternatingSegmentColor] instead.
const List<MaterialColor> _speakerColors = [
  Colors.blue,
  Colors.green,
  Colors.amber,
  Colors.purple,
  Colors.teal,
  Colors.pink,
];

Color speakerColor(int speakerId) =>
    _speakerColors[speakerId % _speakerColors.length];

/// Two-color alternation for VAD-segment display. Since we intentionally
/// don't display speaker IDs (diarization was unreliable and not used by
/// the pipeline anyway), this just flips between two easy-to-distinguish
/// colors so adjacent turns are visually separable.
const List<MaterialColor> _alternatingColors = [
  Colors.blue,
  Colors.green,
];

Color alternatingSegmentColor(int index) =>
    _alternatingColors[index % _alternatingColors.length];

/// Displays the live transcript from ASR processing.
///
/// Renders segments with optional speaker labels and a shimmer effect
/// on segments waiting for ROVER fusion.
class TranscriptPanel extends StatelessWidget {
  final List<TranscriptionSegment> segments;
  final Map<int, String> speakerNames;
  final bool isRecording;
  final ValueChanged<int>? onSpeakerTap;

  /// Legacy constructor for flat string (backward compat).
  TranscriptPanel({
    super.key,
    String transcript = '',
    this.isRecording = false,
  })  : segments = transcript.isEmpty
            ? []
            : [
                TranscriptionSegment(
                  startTime: Duration.zero,
                  endTime: Duration.zero,
                  initialText: transcript,
                )
                  ..completeStream1()
                  ..setFusedText(transcript, 1)
                  ..finalize(),
              ],
        speakerNames = const {},
        onSpeakerTap = null;

  /// Segment-based constructor.
  const TranscriptPanel.fromSegments({
    super.key,
    required this.segments,
    this.speakerNames = const {},
    this.isRecording = false,
    this.onSpeakerTap,
  });

  @override
  Widget build(BuildContext context) {
    if (segments.isEmpty) {
      return Text(
        'Transcript will appear here...',
        style: TextStyle(
          fontSize: 13,
          height: 1.5,
          color: Colors.grey.shade400,
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < segments.length; i++)
          _buildSegment(context, segments[i], i),
      ],
    );
  }

  /// Render a segment with color picked by VAD-segment index (alternates
  /// between colors in the palette). Speaker-ID labels are intentionally
  /// not shown — TitanNet-based diarization proved unreliable on
  /// conversational medical audio and speaker IDs never reach the note
  /// pipeline anyway. The color-per-segment convention honestly shows
  /// turn-taking without claiming speaker identity.
  Widget _buildSegment(
    BuildContext context,
    TranscriptionSegment segment,
    int index,
  ) {
    final text = segment.displayText;
    if (text.isEmpty) return const SizedBox.shrink();

    final color = alternatingSegmentColor(index);

    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: _FusionShimmer(
        isPending: segment.isFusionPending,
        child: Text(
          text,
          style: TextStyle(
            fontSize: 13,
            height: 1.5,
            color: color.withValues(alpha: 0.9),
          ),
        ),
      ),
    );
  }
}

/// Subtle background shimmer for segments waiting on ROVER fusion.
class _FusionShimmer extends StatefulWidget {
  final bool isPending;
  final Widget child;

  const _FusionShimmer({required this.isPending, required this.child});

  @override
  State<_FusionShimmer> createState() => _FusionShimmerState();
}

class _FusionShimmerState extends State<_FusionShimmer>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1200),
    );
    if (widget.isPending) unawaited(_controller.repeat(reverse: true));
  }

  @override
  void didUpdateWidget(_FusionShimmer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isPending && !_controller.isAnimating) {
      unawaited(_controller.repeat(reverse: true));
    } else if (!widget.isPending && _controller.isAnimating) {
      _controller
        ..stop()
        ..value = 0;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.isPending) return widget.child;

    return AnimatedBuilder(
      animation: _controller,
      builder: (context, child) => Container(
        decoration: BoxDecoration(
          color: Colors.blue.withValues(alpha: _controller.value * 0.06),
          borderRadius: BorderRadius.circular(4),
        ),
        child: child,
      ),
      child: widget.child,
    );
  }
}
