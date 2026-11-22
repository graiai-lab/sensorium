import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/services/asr/isolated_whisper_transcriber.dart';
import 'package:sensorium/services/asr/silero_ort_vad.dart';
import 'package:sensorium/services/asr/sim_vad_compactor.dart';

/// Real-inference integration test for the whisper.cpp fork stack:
/// vendored Linux libs + shim + the actual large-v3 q8 model, through the
/// worker isolate. No mocking (repo rule). Skipped when the model or the
/// vendored libs are absent (CI-less desktop-dev gate, mirroring the
/// on-device-only Gemma tests).
void main() {
  nativeVadParityMain();
  const modelPath =
      '/home/grey/dev/graiai/whisper.cpp/models/ggml-large-v3-q8_0.bin';
  final libDir =
      '${Directory.current.path}/third_party/whisper_native/linux/x64';
  const wavPath = 'assets/test_audio/figshare_osce_30s.wav';
  const refPath = 'assets/test_audio/figshare_osce_30s.ref.txt';

  final available =
      Platform.isLinux &&
      File(modelPath).existsSync() &&
      File('$libDir/libsensorium_whisper_shim.so').existsSync();

  test(
    'transcribes the 30s OSCE fixture with the real q8 model',
    skip: available
        ? false
        : 'needs the q8 model + vendored linux libs (run '
              'third_party/build_whisper.sh)',
    timeout: const Timeout(Duration(minutes: 5)),
    () async {
      final samples = _readWav16kMono(File(wavPath).readAsBytesSync());
      expect(samples.length, greaterThan(16000 * 25), reason: '~30s of audio');

      final t = IsolatedWhisperTranscriber(
        initPayload: WhisperTranscriberInitPayload(
          modelPath: modelPath,
          libDir: libDir,
        ),
      );
      await t.spawn();

      final events = <SegmentEvent>[];
      final result = await t.transcribe(samples, onSegment: events.add);
      await t.dispose();

      expect(result.cancelled, isFalse);
      expect(result.text.trim(), isNotEmpty);
      expect(events, isNotEmpty);

      // Grounding check: phrases from the fixture's OPENING lines (provably
      // inside the 30s clip — the ref file's tail extends past the audio).
      // Observed q8 transcript on this clip is near-verbatim (2026-07-06).
      final ref = File(refPath).readAsStringSync().toLowerCase();
      expect(ref, contains('chest pain'), reason: 'fixture sanity');
      final hyp = result.text.toLowerCase();
      expect(hyp, contains('chest pain'));
      expect(hyp, contains('brought you in'));
      expect(hyp, contains('gender'));
    },
  );
}

/// ORT-silero → fw-hysteresis parity on the calyx sim1 recording: the
/// silero shim (fw's own silero_vad_v6.onnx through the sherpa-bundled
/// ONNX Runtime) must reproduce faster-whisper's fixture probabilities
/// near-bit-exactly, and through the sample-exact Dart hysteresis, fw's
/// segment boundaries. Measured 2026-07-06: max |Δprob| 5e-7, zero
/// hysteresis-threshold flips. Requires the shim, the ORT lib, the v6
/// asset, and the sim1 wav.
void nativeVadParityMain() {
  final libDir =
      '${Directory.current.path}/third_party/whisper_native/linux/x64';
  const sim1Path = '/home/grey/dev/graiai/calyx/data/sim/work/sim1.wav';
  const ortLib = '/usr/local/lib/libonnxruntime.so';
  final vadModel = '${Directory.current.path}/assets/vad/silero_vad_v6.onnx';
  final available =
      Platform.isLinux &&
      File(sim1Path).existsSync() &&
      File(ortLib).existsSync() &&
      File('$libDir/libsensorium_silero_shim.so').existsSync();

  test(
    'ORT silero v6 + fw hysteresis reproduces fw probs and segments on sim1',
    skip: available ? false : 'needs silero shim + system ORT + sim1.wav',
    timeout: const Timeout(Duration(minutes: 2)),
    () async {
      final samples = _readWav16kMono(File(sim1Path).readAsBytesSync());
      final probs = await SileroOrtVad.probsWithModel(
        samples,
        vadModel,
        libDir: libDir,
        ortLibPath: ortLib,
      );
      expect(probs.length, 19688, reason: 'window-count parity with fw');

      // Prob-level parity vs the fw-generated fixture (6-decimal dump).
      final fixtureProbs = [
        for (final l in File(
          '/home/grey/dev/graiai/calyx/results/sim_vad_fixture/sim1_probs.txt',
        ).readAsLinesSync())
          if (l.trim().isNotEmpty && !l.startsWith('#')) double.parse(l),
      ];
      expect(fixtureProbs.length, probs.length);
      var maxDiff = 0.0;
      for (var i = 0; i < probs.length; i++) {
        final d = (probs[i] - fixtureProbs[i]).abs();
        if (d > maxDiff) maxDiff = d;
      }
      expect(
        maxDiff,
        lessThan(1e-3),
        reason: 'near-bit prob parity with faster-whisper',
      );

      final compactor = SimVadCompactor(probsFn: (_) async => probs);
      final segments = compactor.speechTimestampsFromProbs(
        probs,
        samples.length,
      );

      // fw's segments on the same audio (calyx results/sim_vad_fixture):
      // 0..2791168, 2820864..2839808, 2856960..9250304(≈), 9264128..10080000
      final expected = [
        for (final l in File(
          '/home/grey/dev/graiai/calyx/results/sim_vad_fixture/sim1_expected_segments.tsv',
        ).readAsLinesSync().skip(1))
          if (l.trim().isNotEmpty)
            (
              int.parse(l.split('\t')[0]),
              int.parse(l.split('\t')[1]),
            ),
      ];
      expect(
        segments.length,
        expected.length,
        reason: 'same segment count as fw',
      );
      const tolSamples = 512; // ±1 VAD window
      for (var i = 0; i < expected.length; i++) {
        expect(
          (segments[i].startSample - expected[i].$1).abs(),
          lessThanOrEqualTo(tolSamples),
          reason: 'segment $i start within 1 window of fw',
        );
        expect(
          (segments[i].endSample - expected[i].$2).abs(),
          lessThanOrEqualTo(tolSamples),
          reason: 'segment $i end within 1 window of fw',
        );
      }
    },
  );
}

/// Minimal RIFF/WAV reader for the 16kHz mono PCM16 test fixtures:
/// walks chunks to find `data`, converts int16 → float32 in [-1, 1].
Float32List _readWav16kMono(Uint8List bytes) {
  final bd = ByteData.sublistView(bytes);
  var offset = 12; // skip RIFF header
  while (offset + 8 <= bytes.length) {
    final id = String.fromCharCodes(bytes.sublist(offset, offset + 4));
    final size = bd.getUint32(offset + 4, Endian.little);
    if (id == 'data') {
      final n = size ~/ 2;
      final out = Float32List(n);
      for (var i = 0; i < n; i++) {
        out[i] = bd.getInt16(offset + 8 + i * 2, Endian.little) / 32768.0;
      }
      return out;
    }
    offset += 8 + size + (size.isOdd ? 1 : 0);
  }
  throw const FormatException('no data chunk found in WAV');
}
