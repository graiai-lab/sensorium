import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/services/audio/wav_reader.dart';

/// Build a minimal RIFF/WAV byte blob for tests.
Uint8List wav({
  int sampleRate = 16000,
  int channels = 1,
  int bitsPerSample = 16,
  int audioFormat = 1,
  List<int> samples = const [0, 16384, -16384],
}) {
  final dataLen = samples.length * 2;
  final bytes = Uint8List(44 + dataLen);
  final bd = ByteData.sublistView(bytes);
  void putStr(int off, String s) =>
      bytes.setRange(off, off + s.length, s.codeUnits);
  putStr(0, 'RIFF');
  bd.setUint32(4, 36 + dataLen, Endian.little);
  putStr(8, 'WAVE');
  putStr(12, 'fmt ');
  bd
    ..setUint32(16, 16, Endian.little)
    ..setUint16(20, audioFormat, Endian.little)
    ..setUint16(22, channels, Endian.little)
    ..setUint32(24, sampleRate, Endian.little)
    ..setUint32(28, sampleRate * channels * bitsPerSample ~/ 8, Endian.little)
    ..setUint16(32, channels * bitsPerSample ~/ 8, Endian.little)
    ..setUint16(34, bitsPerSample, Endian.little);
  putStr(36, 'data');
  bd.setUint32(40, dataLen, Endian.little);
  for (var i = 0; i < samples.length; i++) {
    bd.setInt16(44 + i * 2, samples[i], Endian.little);
  }
  return bytes;
}

void main() {
  group('WavReader.read16kMonoPcm', () {
    test('reads valid 16kHz mono PCM16 and normalizes', () {
      final out = WavReader.read16kMonoPcm(wav());
      expect(out, hasLength(3));
      expect(out[0], 0.0);
      expect(out[1], closeTo(0.5, 0.001));
      expect(out[2], closeTo(-0.5, 0.001));
    });

    test('rejects non-WAV bytes', () {
      expect(
        () => WavReader.read16kMonoPcm(Uint8List.fromList([1, 2, 3])),
        throwsA(
          isA<WavFormatException>().having(
            (e) => e.message,
            'message',
            contains('Not a WAV'),
          ),
        ),
      );
    });

    test('rejects wrong sample rate with conversion hint', () {
      expect(
        () => WavReader.read16kMonoPcm(wav(sampleRate: 44100)),
        throwsA(
          isA<WavFormatException>().having(
            (e) => e.message,
            'message',
            allOf(contains('44100Hz'), contains('ffmpeg')),
          ),
        ),
      );
    });

    test('rejects stereo', () {
      expect(
        () => WavReader.read16kMonoPcm(wav(channels: 2)),
        throwsA(
          isA<WavFormatException>().having(
            (e) => e.message,
            'message',
            contains('2 channels'),
          ),
        ),
      );
    });

    test('rejects non-PCM encodings', () {
      expect(
        () => WavReader.read16kMonoPcm(wav(audioFormat: 3)),
        throwsA(
          isA<WavFormatException>().having(
            (e) => e.message,
            'message',
            contains('16-bit PCM'),
          ),
        ),
      );
    });

    test('rejects empty data chunk', () {
      expect(
        () => WavReader.read16kMonoPcm(wav(samples: const [])),
        throwsA(
          isA<WavFormatException>().having(
            (e) => e.message,
            'message',
            contains('no audio data'),
          ),
        ),
      );
    });
  });
}
