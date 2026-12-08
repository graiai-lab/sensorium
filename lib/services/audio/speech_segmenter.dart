import 'dart:typed_data';

/// Why a segment was committed.
enum SegmentReason {
  /// The VAD declared end of speech.
  end,

  /// The segment reached [SpeechSegmenter.maxSegmentSamples] mid-speech.
  cap,

  /// Recording stopped mid-speech.
  stop,
}

/// One committed piece of the recording.
class CommittedSegment {
  /// A committed piece; [audio] is the recording from [start] to [end].
  const CommittedSegment({
    required this.audio,
    required this.start,
    required this.speechStart,
    required this.end,
    required this.reason,
  });

  /// The recording from [start] (inclusive) to [end] (exclusive).
  final Float32List audio;

  /// Recording position of the first sample of [audio], lead-in included.
  final int start;

  /// Where this piece's speech begins: the speech-start event, or for a
  /// piece that follows a cut at the cap, the cut. The conversation
  /// timeline is stamped from here, not from [start].
  final int speechStart;

  /// Recording position just past the last sample of [audio].
  final int end;

  /// Why it was committed.
  final SegmentReason reason;
}

/// Cuts a live recording into the pieces sent to ASR, from VAD events.
///
/// Every sample from the mic goes through [addAudio]; the VAD only says
/// where speech starts and ends. A piece is the lead-in (up to
/// [leadInSamples] of the audio just before speech start) followed by
/// everything until speech end. Audio is never sent twice: each commit
/// starts the next lead-in afresh, so a speech start less than
/// [leadInSamples] after the last commit gets only the audio since then.
/// A VAD misfire (a start that never had enough speech frames) drops the
/// utterance without a commit; its last [leadInSamples] stay as lead-in,
/// since none of it was sent.
///
/// The ezDI phone-VAD benchmark cut (`tool/dictation_vad_segments_test.dart`)
/// runs this class, so the benchmark and the app cut audio the same way.
class SpeechSegmenter {
  /// A segmenter that hands each committed piece to [onSegment].
  SpeechSegmenter({required this.onSegment});

  /// 500 ms of lead-in before speech start, at 16 kHz.
  static const int leadInSamples = 8000;

  /// Pieces are cut at 20 s of audio to bound decode time.
  static const int maxSegmentSamples = 320000;

  /// MedASR's subsampler fails below 0.5 s; shorter pieces are dropped.
  static const int minSegmentSamples = 8000;

  /// Receives each committed piece.
  final void Function(CommittedSegment segment) onSegment;

  // The audio not yet sent, contiguous and ending at _position: the
  // lead-in, then the utterance when in one.
  final List<double> _pending = [];
  int _position = 0;
  int _speechStart = 0;
  bool _inUtterance = false;

  /// Commits whose audio was under [minSegmentSamples] and was dropped.
  int droppedShort = 0;

  /// Commits made at [maxSegmentSamples].
  int capCuts = 0;

  /// Whether the VAD has an utterance open.
  bool get inUtterance => _inUtterance;

  /// Samples of audio not yet sent: the lead-in, plus the utterance so far
  /// when in one.
  int get pendingLength => _pending.length;

  /// Samples received since the start (or the last [reset]).
  int get position => _position;

  /// A copy of the audio the current utterance would commit now.
  Float32List snapshot() => Float32List.fromList(_pending);

  /// Every sample from the mic, in order.
  void addAudio(List<double> samples) {
    _position += samples.length;
    _pending.addAll(samples);
    if (_inUtterance) {
      if (_pending.length >= maxSegmentSamples) {
        capCuts++;
        _commit(SegmentReason.cap);
        // Still in the utterance; the next piece starts at the cut.
        _speechStart = _position;
      }
    } else {
      _trimToLeadIn();
    }
  }

  /// The VAD's speech-start event. The lead-in is already pending.
  void speechStart() {
    if (_inUtterance) return;
    _inUtterance = true;
    _speechStart = _position;
  }

  /// The VAD's speech-end event: commit the utterance.
  void speechEnd() {
    if (!_inUtterance) return;
    _inUtterance = false;
    _commit(SegmentReason.end);
  }

  /// The VAD's misfire event: drop the utterance, keep its tail as
  /// lead-in.
  void misfire() {
    if (!_inUtterance) return;
    _inUtterance = false;
    _trimToLeadIn();
  }

  /// Recording stopped: commit an open utterance of at least
  /// [minSegmentSamples]. A shorter one is not counted in [droppedShort].
  void stop() {
    if (_inUtterance && _pending.length >= minSegmentSamples) {
      _commit(SegmentReason.stop);
    }
    _inUtterance = false;
  }

  /// Back to the state of a new recording.
  void reset() {
    _pending.clear();
    _position = 0;
    _speechStart = 0;
    _inUtterance = false;
    droppedShort = 0;
    capCuts = 0;
  }

  void _trimToLeadIn() {
    final excess = _pending.length - leadInSamples;
    if (excess > 0) _pending.removeRange(0, excess);
  }

  void _commit(SegmentReason reason) {
    final length = _pending.length;
    if (length < minSegmentSamples) {
      droppedShort++;
    } else {
      onSegment(
        CommittedSegment(
          audio: Float32List.fromList(_pending),
          start: _position - length,
          speechStart: _speechStart,
          end: _position,
          reason: reason,
        ),
      );
    }
    _pending.clear();
  }
}
