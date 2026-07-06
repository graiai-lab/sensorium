import 'dart:typed_data';

/// Thrown when an imported audio file is not the format sim mode accepts.
/// The [message] is user-facing.
class WavFormatException implements Exception {
  /// Creates the exception.
  WavFormatException(this.message);

  /// User-facing description of what's wrong with the file.
  final String message;

  @override
  String toString() => 'WavFormatException: $message';
}

/// Minimal RIFF/WAV reader for sim-mode imports (SPEC Stage 8).
///
/// v1 deliberately accepts ONLY 16kHz mono PCM16 — the format the whole
/// ASR stack runs on and the format of the sim recordings — and rejects
/// everything else with a clear message instead of silently resampling.
abstract final class WavReader {
  /// Parse [bytes] and return normalized float32 samples in [-1, 1].
  ///
  /// Throws [WavFormatException] for non-WAV data, compressed encodings,
  /// wrong sample rate, or multi-channel audio.
  static Float32List read16kMonoPcm(Uint8List bytes) {
    if (bytes.length < 44 ||
        String.fromCharCodes(bytes.sublist(0, 4)) != 'RIFF' ||
        String.fromCharCodes(bytes.sublist(8, 12)) != 'WAVE') {
      throw WavFormatException('Not a WAV file');
    }
    final bd = ByteData.sublistView(bytes);

    var sampleRate = 0;
    var channels = 0;
    var bitsPerSample = 0;
    var audioFormat = 0;
    var fmtSeen = false;

    var offset = 12;
    while (offset + 8 <= bytes.length) {
      final id = String.fromCharCodes(bytes.sublist(offset, offset + 4));
      final size = bd.getUint32(offset + 4, Endian.little);
      if (id == 'fmt ') {
        if (size < 16 || offset + 8 + 16 > bytes.length) {
          throw WavFormatException('Malformed WAV fmt chunk');
        }
        audioFormat = bd.getUint16(offset + 8, Endian.little);
        channels = bd.getUint16(offset + 10, Endian.little);
        sampleRate = bd.getUint32(offset + 12, Endian.little);
        bitsPerSample = bd.getUint16(offset + 22, Endian.little);
        fmtSeen = true;
      } else if (id == 'data') {
        if (!fmtSeen) {
          throw WavFormatException('Malformed WAV: data before fmt');
        }
        if (audioFormat != 1 || bitsPerSample != 16) {
          throw WavFormatException(
            'Only 16-bit PCM WAV is supported '
            '(this file: format $audioFormat, $bitsPerSample-bit)',
          );
        }
        if (sampleRate != 16000) {
          throw WavFormatException(
            'Only 16kHz WAV is supported (this file: ${sampleRate}Hz). '
            'Convert with: ffmpeg -i in -ar 16000 -ac 1 out.wav',
          );
        }
        if (channels != 1) {
          throw WavFormatException(
            'Only mono WAV is supported (this file: $channels channels). '
            'Convert with: ffmpeg -i in -ar 16000 -ac 1 out.wav',
          );
        }
        final dataLen = size.clamp(0, bytes.length - offset - 8);
        final n = dataLen ~/ 2;
        if (n == 0) {
          throw WavFormatException('WAV contains no audio data');
        }
        final out = Float32List(n);
        for (var i = 0; i < n; i++) {
          out[i] = bd.getInt16(offset + 8 + i * 2, Endian.little) / 32768.0;
        }
        return out;
      }
      offset += 8 + size + (size.isOdd ? 1 : 0);
    }
    throw WavFormatException('WAV has no data chunk');
  }
}
