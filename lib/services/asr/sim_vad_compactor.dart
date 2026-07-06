import 'dart:typed_data';

import 'package:flutter/foundation.dart';

/// One detected speech region, in samples of the ORIGINAL audio timeline.
@immutable
class SpeechSegment {
  /// Creates a segment.
  const SpeechSegment({required this.startSample, required this.endSample});

  /// Inclusive start sample.
  final int startSample;

  /// Exclusive end sample.
  final int endSample;

  /// Segment length in samples.
  int get lengthSamples => endSample - startSample;

  @override
  bool operator ==(Object other) =>
      other is SpeechSegment &&
      other.startSample == startSample &&
      other.endSample == endSample;

  @override
  int get hashCode => Object.hash(startSample, endSample);

  @override
  String toString() => 'SpeechSegment($startSample..$endSample)';
}

/// Speech-only audio (silence gaps removed) plus the segment map back to
/// the original timeline.
@immutable
class CompactedAudio {
  /// Creates the result.
  const CompactedAudio({required this.samples, required this.segments});

  /// Concatenated speech chunks, original sample rate.
  final Float32List samples;

  /// The regions of the original audio that [samples] was built from,
  /// in order. Needed to map transcript timestamps back to real time.
  final List<SpeechSegment> segments;
}

/// Per-window speech-probability source: silero probabilities for
/// consecutive 512-sample windows covering [audio] (zero-padded tail).
/// Production wires the `vad` package's silero v5; tests inject fixtures.
typedef SpeechProbsFn = Future<List<double>> Function(Float32List audio);

/// Exact Dart port of faster-whisper's `get_speech_timestamps` +
/// `collect_chunks` (faster_whisper/vad.py, v1.2.1) — the VAD compaction
/// half of the validated sim-transcription recipe (SPEC Stage 8).
///
/// WHY THE EXACT ALGORITHM MATTERS: compaction anchors whisper's decode
/// windows to speech onsets. Window phase was measured at up to 17pp WER
/// on code-sim audio, and whisper.cpp's own silero integration diverges
/// (it removed 1 sample where fw removed 4.9s on the same file). Parity
/// with fw's hysteresis is therefore load-bearing, and is pinned by a
/// fixture test that feeds fw's own probabilities through this port and
/// expects fw's segments sample-for-sample.
class SimVadCompactor {
  /// Creates a compactor with fw's default options (the validated recipe).
  SimVadCompactor({
    required this.probsFn,
    this.threshold = 0.5,
    double? negThreshold,
    this.minSpeechDurationMs = 0,
    this.maxSpeechDurationS = double.infinity,
    this.minSilenceDurationMs = 2000,
    this.speechPadMs = 400,
    this.sampleRate = 16000,
  }) : negThreshold = negThreshold ?? _clampNeg(threshold);

  static double _clampNeg(double threshold) {
    final v = threshold - 0.15;
    return v > 0.01 ? v : 0.01;
  }

  /// Silero probability source (one value per 512-sample window).
  final SpeechProbsFn probsFn;

  /// Enter-speech probability threshold.
  final double threshold;

  /// Exit-speech threshold (fw default: threshold − 0.15, floored at 0.01).
  final double negThreshold;

  /// Final chunks shorter than this are dropped.
  final int minSpeechDurationMs;

  /// Chunks longer than this are split at the last long-enough silence.
  final double maxSpeechDurationS;

  /// Silence required (below [negThreshold]) before a chunk ends.
  final int minSilenceDurationMs;

  /// Padding added to each side of final chunks.
  final int speechPadMs;

  /// Audio sample rate.
  final int sampleRate;

  static const int _windowSizeSamples = 512;

  /// fw `get_speech_timestamps`: speech regions of [audio], in samples.
  Future<List<SpeechSegment>> speechTimestamps(Float32List audio) async {
    final probs = await probsFn(audio);
    return speechTimestampsFromProbs(probs, audio.length);
  }

  /// The hysteresis pass, separated from the model so parity tests can
  /// feed fw's own probabilities. Direct port — variable names and branch
  /// order intentionally mirror faster_whisper/vad.py.
  @visibleForTesting
  List<SpeechSegment> speechTimestampsFromProbs(
    List<double> speechProbs,
    int audioLengthSamples,
  ) {
    const window = _windowSizeSamples;
    final minSpeechSamples = sampleRate * minSpeechDurationMs / 1000;
    final speechPadSamples = sampleRate * speechPadMs / 1000;
    final maxSpeechSamples = maxSpeechDurationS.isFinite
        ? sampleRate * maxSpeechDurationS - window - 2 * speechPadSamples
        : double.infinity;
    final minSilenceSamples = sampleRate * minSilenceDurationMs / 1000;
    final minSilenceSamplesAtMaxSpeech = sampleRate * 98 / 1000;

    var triggered = false;
    final speeches = <List<int>>[]; // [start, end] pairs, mutable for padding
    var currentStart = -1;

    var tempEnd = 0;
    var prevEnd = 0;
    var nextStart = 0;

    for (var i = 0; i < speechProbs.length; i++) {
      final speechProb = speechProbs[i];

      if (speechProb >= threshold && tempEnd != 0) {
        tempEnd = 0;
        if (nextStart < prevEnd) {
          nextStart = window * i;
        }
      }

      if (speechProb >= threshold && !triggered) {
        triggered = true;
        currentStart = window * i;
        continue;
      }

      if (triggered && (window * i) - currentStart > maxSpeechSamples) {
        if (prevEnd != 0) {
          speeches.add([currentStart, prevEnd]);
          if (nextStart < prevEnd) {
            triggered = false;
            currentStart = -1;
          } else {
            currentStart = nextStart;
          }
          prevEnd = nextStart = tempEnd = 0;
        } else {
          speeches.add([currentStart, window * i]);
          currentStart = -1;
          prevEnd = nextStart = tempEnd = 0;
          triggered = false;
          continue;
        }
      }

      if (speechProb < negThreshold && triggered) {
        if (tempEnd == 0) {
          tempEnd = window * i;
        }
        if ((window * i) - tempEnd > minSilenceSamplesAtMaxSpeech) {
          prevEnd = tempEnd;
        }
        if ((window * i) - tempEnd < minSilenceSamples) {
          continue;
        } else {
          if (tempEnd - currentStart > minSpeechSamples) {
            speeches.add([currentStart, tempEnd]);
          }
          currentStart = -1;
          prevEnd = nextStart = tempEnd = 0;
          triggered = false;
          continue;
        }
      }
    }

    if (triggered &&
        currentStart >= 0 &&
        audioLengthSamples - currentStart > minSpeechSamples) {
      speeches.add([currentStart, audioLengthSamples]);
    }

    for (var i = 0; i < speeches.length; i++) {
      final speech = speeches[i];
      if (i == 0) {
        speech[0] = (speech[0] - speechPadSamples).toInt().clamp(
          0,
          audioLengthSamples,
        );
      }
      if (i != speeches.length - 1) {
        final next = speeches[i + 1];
        final silenceDuration = next[0] - speech[1];
        if (silenceDuration < 2 * speechPadSamples) {
          speech[1] += silenceDuration ~/ 2;
          next[0] = (next[0] - silenceDuration ~/ 2).clamp(
            0,
            audioLengthSamples,
          );
        } else {
          speech[1] = (speech[1] + speechPadSamples).toInt().clamp(
            0,
            audioLengthSamples,
          );
          next[0] = (next[0] - speechPadSamples).toInt().clamp(
            0,
            audioLengthSamples,
          );
        }
      } else {
        speech[1] = (speech[1] + speechPadSamples).toInt().clamp(
          0,
          audioLengthSamples,
        );
      }
    }

    return [
      for (final s in speeches)
        SpeechSegment(startSample: s[0], endSample: s[1]),
    ];
  }

  /// fw `collect_chunks` (single-chunk form): concatenate the speech
  /// regions, dropping the silence between them.
  CompactedAudio collect(Float32List audio, List<SpeechSegment> segments) {
    final total = segments.fold<int>(0, (sum, s) => sum + s.lengthSamples);
    final out = Float32List(total);
    var offset = 0;
    for (final s in segments) {
      out.setRange(offset, offset + s.lengthSamples, audio, s.startSample);
      offset += s.lengthSamples;
    }
    return CompactedAudio(samples: out, segments: segments);
  }

  /// Convenience: [speechTimestamps] + [collect].
  Future<CompactedAudio> compact(Float32List audio) async {
    final segments = await speechTimestamps(audio);
    return collect(audio, segments);
  }
}
