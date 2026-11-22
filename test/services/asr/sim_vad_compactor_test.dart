import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/services/asr/sim_vad_compactor.dart';

void main() {
  SimVadCompactor fwDefaults({SpeechProbsFn? probsFn}) => SimVadCompactor(
    probsFn: probsFn ?? (audio) async => const [],
  );

  // Fixtures: faster-whisper's own silero probabilities on a recording, plus
  // the segments its get_speech_timestamps made from them (written by
  // tool/dump_vad_probs_fixture.py). Same probs + same algorithm must give
  // EXACTLY the same segments; any drift is a porting bug.
  (int, List<double>, List<SpeechSegment>) loadFixture(String dir, String n) {
    final probLines = File('$dir/${n}_probs.txt').readAsLinesSync();
    final audioLen = int.parse(
      RegExp(r'audio_len=(\d+)').firstMatch(probLines.first)!.group(1)!,
    );
    final probs = [
      for (final l in probLines.skip(1))
        if (l.trim().isNotEmpty) double.parse(l),
    ];
    final expected = [
      for (final l in File(
        '$dir/${n}_expected_segments.tsv',
      ).readAsLinesSync().skip(1))
        if (l.trim().isNotEmpty)
          SpeechSegment(
            startSample: int.parse(l.split('\t')[0]),
            endSample: int.parse(l.split('\t')[1]),
          ),
    ];
    return (audioLen, probs, expected);
  }

  group('SimVadCompactor parity vs faster-whisper (open OSCE fixture)', () {
    // Three CC0 OSCE clips joined by 5 s, 3 s and 1 s of silence
    // (tool/make_vad_gap_clip.py): the 5 s and 3 s gaps split segments, the
    // 1 s gap is merged across.
    test('reproduces fw segments sample-for-sample from fw probabilities', () {
      final (audioLen, probs, expected) = loadFixture(
        'test/fixtures/sim_vad',
        'osce_gaps',
      );
      expect(probs.length, 3407, reason: 'fixture sanity');
      expect(expected, hasLength(3), reason: 'fixture sanity');

      final got = fwDefaults().speechTimestampsFromProbs(probs, audioLen);

      expect(got, expected);
    });
  });

  group('SimVadCompactor parity vs faster-whisper (calyx sim1 fixture)', () {
    // Made from an Emory simulation recording, so it lives in the private
    // calyx repo, not here.
    const calyxDir = '/home/grey/dev/graiai/calyx/results/sim_vad_fixture';
    final available = File('$calyxDir/sim1_probs.txt').existsSync();

    test(
      'reproduces fw segments sample-for-sample from fw probabilities',
      skip: available ? false : 'needs the private calyx sim1 fixture',
      () {
        final (audioLen, probs, expected) = loadFixture(calyxDir, 'sim1');
        expect(probs.length, 19688, reason: 'fixture sanity');
        expect(expected, hasLength(4), reason: 'fixture sanity');

        final got = fwDefaults().speechTimestampsFromProbs(probs, audioLen);

        expect(got, expected);

        // And the compacted duration matches the measured 625.1s.
        final kept = got.fold<int>(0, (sum, s) => sum + s.lengthSamples);
        expect((kept / 16000).round(), 625);
      },
    );
  });

  group('SimVadCompactor hysteresis behaviors (synthetic probabilities)', () {
    // Probability sequences use 512-sample windows: 1s of audio ≈ 31.25
    // windows. Helpers build runs of speech (0.9) and silence (0.1).
    List<double> runs(List<(double, int)> spec) => [
      for (final (p, n) in spec) ...List.filled(n, p),
    ];

    test('leading silence is removed (start snaps to speech onset - pad)', () {
      // 4s silence, then speech to the end.
      final probs = runs([(0.1, 125), (0.9, 125)]);
      final segs = fwDefaults().speechTimestampsFromProbs(probs, 250 * 512);
      expect(segs, hasLength(1));
      // Speech starts at window 125 → sample 64000, minus 400ms pad (6400).
      expect(segs.single.startSample, 125 * 512 - 6400);
      expect(segs.single.endSample, 250 * 512);
    });

    test('short dips below negThreshold do not split a segment', () {
      // 1s dip (< 2000ms min_silence) inside speech.
      final probs = runs([(0.9, 60), (0.1, 31), (0.9, 60)]);
      final segs = fwDefaults().speechTimestampsFromProbs(probs, 151 * 512);
      expect(segs, hasLength(1));
    });

    test('silence >= min_silence splits, cut at silence start', () {
      // 3s gap (>= 2000ms) splits into two segments; gap is wide enough
      // (>2*pad) that both sides get the full 400ms pad.
      final probs = runs([(0.9, 62), (0.1, 94), (0.9, 62)]);
      final segs = fwDefaults().speechTimestampsFromProbs(probs, 218 * 512);
      expect(segs, hasLength(2));
      // First segment ends at temp_end (window 62) + pad.
      expect(segs[0].endSample, 62 * 512 + 6400);
      // Second starts at window 156 minus pad.
      expect(segs[1].startSample, 156 * 512 - 6400);
    });

    test('narrow gap between segments is split evenly (pad halving)', () {
      // A gap just over min_silence (2.05s ≈ 64 windows) is < 2*pad after
      // the cut? No — pad halving applies when inter-segment silence is
      // < 2*400ms = 12800 samples. Force it: min_silence 500ms compactor.
      final c = SimVadCompactor(
        probsFn: (a) async => const [],
        minSilenceDurationMs: 500,
      );
      // 0.6s gap = ~19 windows → 9728 samples < 12800 → halved.
      final probs = runs([(0.9, 62), (0.1, 19), (0.9, 62)]);
      final segs = c.speechTimestampsFromProbs(probs, 143 * 512);
      expect(segs, hasLength(2));
      const gap = 81 * 512 - 62 * 512; // next start window 81, cut at 62
      expect(segs[0].endSample, 62 * 512 + gap ~/ 2);
      expect(segs[1].startSample, 81 * 512 - gap ~/ 2);
      // No silence lost between them beyond the halve split.
      expect(segs[1].startSample - segs[0].endSample, lessThanOrEqualTo(1));
    });

    test('segments shorter than min_speech are dropped', () {
      final c = SimVadCompactor(
        probsFn: (a) async => const [],
        minSpeechDurationMs: 1000,
      );
      // 0.5s of speech surrounded by long silence.
      final probs = runs([(0.1, 94), (0.9, 15), (0.1, 94)]);
      final segs = c.speechTimestampsFromProbs(probs, 203 * 512);
      expect(segs, isEmpty);
    });

    test('speech running to the end of audio is kept and padded to len', () {
      final probs = runs([(0.1, 31), (0.9, 31)]);
      const audioLen = 62 * 512 + 100; // ragged tail
      final segs = fwDefaults().speechTimestampsFromProbs(probs, audioLen);
      expect(segs, hasLength(1));
      expect(segs.single.endSample, audioLen);
    });

    test('collect concatenates exactly the segment samples', () {
      final audio = Float32List.fromList(
        List.generate(100, (i) => i.toDouble()),
      );
      final c = fwDefaults();
      final out = c.collect(audio, const [
        SpeechSegment(startSample: 10, endSample: 20),
        SpeechSegment(startSample: 50, endSample: 55),
      ]);
      expect(out.samples, hasLength(15));
      expect(out.samples.first, 10.0);
      expect(out.samples[10], 50.0);
      expect(out.segments, hasLength(2));
    });
  });
}
