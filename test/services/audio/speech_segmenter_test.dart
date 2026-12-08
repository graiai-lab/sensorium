import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/services/audio/speech_segmenter.dart';

/// Each sample's value is its position in the recording, so a committed
/// piece shows exactly which audio it holds.
class _Rig {
  _Rig() {
    seg = SpeechSegmenter(onSegment: commits.add);
  }

  late final SpeechSegmenter seg;
  final List<CommittedSegment> commits = [];
  int _next = 0;

  /// [n] samples, sent as mic chunks of up to 1536 (one VAD frame).
  void feed(int n) {
    for (var left = n; left > 0;) {
      final k = min(left, 1536);
      seg.addAudio(List<double>.generate(k, (i) => (_next + i).toDouble()));
      _next += k;
      left -= k;
    }
  }
}

/// [c] holds the recording from c.start to c.end, sample for sample.
void _expectRecording(CommittedSegment c) {
  expect(c.audio.length, c.end - c.start);
  for (var i = 0; i < c.audio.length; i++) {
    if (c.audio[i] != c.start + i) {
      fail('sample $i is ${c.audio[i]}, not ${c.start + i}');
    }
  }
}

void main() {
  group('SpeechSegmenter lead-in', () {
    test('is the 500 ms just before speech start', () {
      final r = _Rig()..feed(20000);
      r.seg.speechStart();
      r
        ..feed(16000)
        ..seg.speechEnd();
      expect(r.commits, hasLength(1));
      final c = r.commits.single;
      expect(c.start, 20000 - SpeechSegmenter.leadInSamples);
      expect(c.speechStart, 20000);
      expect(c.end, 36000);
      expect(c.reason, SegmentReason.end);
      _expectRecording(c);
    });

    test('never repeats audio already sent', () {
      // Speech restarts 3000 samples (190 ms) after a commit: the lead-in
      // is those 3000 samples, not the onset of the previous utterance.
      final r = _Rig()..feed(1000);
      r.seg.speechStart();
      r
        ..feed(16000)
        ..seg.speechEnd()
        ..feed(3000);
      r.seg.speechStart();
      r
        ..feed(16000)
        ..seg.speechEnd();
      expect(r.commits, hasLength(2));
      expect(r.commits[0].end, 17000);
      expect(r.commits[1].start, 17000);
      expect(r.commits[1].speechStart, 20000);
      r.commits.forEach(_expectRecording);
    });

    test('is whatever there is at the start of a recording', () {
      final r = _Rig()..feed(3000);
      r.seg.speechStart();
      r
        ..feed(16000)
        ..seg.speechEnd();
      expect(r.commits.single.start, 0);
      _expectRecording(r.commits.single);
    });

    test('starts afresh after a piece dropped as too short', () {
      final r = _Rig();
      r.seg.speechStart();
      r
        ..feed(5000)
        ..seg.speechEnd()
        ..feed(1000);
      r.seg.speechStart();
      r
        ..feed(16000)
        ..seg.speechEnd();
      expect(r.seg.droppedShort, 1);
      expect(r.commits.single.start, 5000);
      _expectRecording(r.commits.single);
    });
  });

  group('SpeechSegmenter misfire', () {
    test('drops the utterance without a commit', () {
      final r = _Rig()..feed(20000);
      r.seg.speechStart();
      r
        ..feed(14000)
        ..seg.misfire();
      expect(r.commits, isEmpty);
      expect(r.seg.inUtterance, isFalse);
      expect(r.seg.droppedShort, 0);
    });

    test("keeps the utterance's last 500 ms as lead-in", () {
      final r = _Rig()..feed(20000);
      r.seg.speechStart();
      r
        ..feed(4000)
        ..seg.misfire()
        ..feed(2000);
      r.seg.speechStart();
      r
        ..feed(16000)
        ..seg.speechEnd();
      expect(r.commits.single.start, 26000 - SpeechSegmenter.leadInSamples);
      expect(r.commits.single.speechStart, 26000);
      _expectRecording(r.commits.single);
    });

    test('after a cut at the cap never brings back sent audio', () {
      final r = _Rig();
      r.seg.speechStart();
      r.feed(SpeechSegmenter.maxSegmentSamples);
      final cut = r.commits.single.end;
      r
        ..feed(1000)
        ..seg.misfire()
        ..feed(1000);
      r.seg.speechStart();
      r
        ..feed(16000)
        ..seg.speechEnd();
      expect(r.commits, hasLength(2));
      expect(r.commits[1].start, cut);
      r.commits.forEach(_expectRecording);
    });
  });

  group('SpeechSegmenter length limits', () {
    test('drops a piece one sample under 0.5 s and counts it', () {
      final r = _Rig();
      r.seg.speechStart();
      r
        ..feed(SpeechSegmenter.minSegmentSamples - 1)
        ..seg.speechEnd();
      expect(r.commits, isEmpty);
      expect(r.seg.droppedShort, 1);
    });

    test('commits a piece of exactly 0.5 s', () {
      final r = _Rig();
      r.seg.speechStart();
      r
        ..feed(SpeechSegmenter.minSegmentSamples)
        ..seg.speechEnd();
      expect(r.commits.single.audio.length, SpeechSegmenter.minSegmentSamples);
    });

    test('cuts at 20 s mid-speech and carries on from the cut', () {
      final r = _Rig()..feed(10000);
      r.seg.speechStart();
      r.feed(SpeechSegmenter.maxSegmentSamples + 5000);
      expect(r.commits, hasLength(1));
      final first = r.commits.single;
      expect(first.reason, SegmentReason.cap);
      expect(r.seg.capCuts, 1);
      // The cut falls at the end of the mic chunk that reached 20 s.
      expect(
        first.audio.length,
        inInclusiveRange(
          SpeechSegmenter.maxSegmentSamples,
          SpeechSegmenter.maxSegmentSamples + 1535,
        ),
      );
      expect(r.seg.inUtterance, isTrue);
      r.seg.speechEnd();
      expect(r.commits, hasLength(2));
      final second = r.commits[1];
      expect(second.start, first.end);
      expect(second.speechStart, first.end);
      expect(second.end, r.seg.position);
      r.commits.forEach(_expectRecording);
    });
  });

  group('SpeechSegmenter stop', () {
    test('commits an open utterance of 0.5 s or more', () {
      final r = _Rig()..feed(20000);
      r.seg.speechStart();
      r
        ..feed(1000)
        ..seg.stop();
      final c = r.commits.single;
      expect(c.reason, SegmentReason.stop);
      expect(c.start, 12000);
      _expectRecording(c);
    });

    test('drops a shorter open utterance without counting it', () {
      final r = _Rig();
      r.seg.speechStart();
      r
        ..feed(4000)
        ..seg.stop();
      expect(r.commits, isEmpty);
      expect(r.seg.droppedShort, 0);
    });

    test('sends no lead-in when no utterance is open', () {
      final r = _Rig()..feed(20000);
      r.seg.stop();
      expect(r.commits, isEmpty);
    });
  });

  group('SpeechSegmenter events out of turn', () {
    test('an end or misfire with no start commits nothing', () {
      final r = _Rig()..feed(20000);
      r.seg
        ..speechEnd()
        ..misfire();
      expect(r.commits, isEmpty);
      expect(r.seg.droppedShort, 0);
    });

    test('a second start keeps the utterance already open', () {
      final r = _Rig()..feed(20000);
      r.seg.speechStart();
      r.feed(4000);
      r.seg.speechStart();
      r
        ..feed(4000)
        ..seg.speechEnd();
      expect(r.commits.single.start, 12000);
      expect(r.commits.single.speechStart, 20000);
    });
  });

  test('reset starts a new recording', () {
    final r = _Rig()..feed(20000);
    r.seg
      ..speechStart()
      ..reset();
    expect(r.seg.inUtterance, isFalse);
    expect(r.seg.position, 0);
    expect(r.seg.pendingLength, 0);
  });

  test('snapshot is the audio the utterance would commit now', () {
    final r = _Rig()..feed(20000);
    r.seg.speechStart();
    r.feed(3000);
    final snap = r.seg.snapshot();
    expect(snap.length, r.seg.pendingLength);
    expect(snap.first, 12000);
    expect(snap.last, 22999);
  });

  test('random VAD sequences: every piece is the recording, in order, '
      'never overlapping, lead-in at most 500 ms', () {
    var caps = 0;
    var dropped = 0;
    for (var seed = 0; seed < 10; seed++) {
      final rng = Random(seed);
      final r = _Rig();
      for (var step = 0; step < 60; step++) {
        // Mostly short stretches, sometimes long enough to reach the cap.
        r.feed(
          rng.nextInt(8) == 0
              ? 200000 + rng.nextInt(200000)
              : rng.nextInt(20000),
        );
        // The VAD alternates: start, then end or misfire.
        final roll = rng.nextInt(10);
        if (!r.seg.inUtterance) {
          r.seg.speechStart();
        } else if (roll < 2) {
          r.seg.misfire();
        } else if (roll < 6) {
          r.seg.speechEnd();
        }
      }
      r.seg.stop();
      caps += r.seg.capCuts;
      dropped += r.seg.droppedShort;
      var lastEnd = 0;
      for (final c in r.commits) {
        _expectRecording(c);
        expect(c.start, greaterThanOrEqualTo(lastEnd), reason: 'seed $seed');
        expect(
          c.speechStart - c.start,
          inInclusiveRange(0, SpeechSegmenter.leadInSamples),
          reason: 'seed $seed',
        );
        expect(
          c.audio.length,
          greaterThanOrEqualTo(SpeechSegmenter.minSegmentSamples),
        );
        lastEnd = c.end;
      }
      expect(r.commits, isNotEmpty, reason: 'seed $seed');
    }
    // The sequences reached the cap and the short-piece floor.
    expect(caps, greaterThan(0));
    expect(dropped, greaterThan(0));
  });
}
