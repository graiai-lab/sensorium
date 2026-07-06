import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/services/asr/isolated_whisper_transcriber.dart';

/// Real-inference integration test for the whisper.cpp fork stack:
/// vendored Linux libs + shim + the actual large-v3 q8 model, through the
/// worker isolate. No mocking (repo rule). Skipped when the model or the
/// vendored libs are absent (CI-less desktop-dev gate, mirroring the
/// on-device-only Gemma tests).
void main() {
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
