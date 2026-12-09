// Runs the app's own Parakeet guard on audio the ossicles harness pipes in,
// so the harness decodes the samples conversation mode would
// (run_matrix.py --segments --preprocess rms-dither).
//
// Each request on stdin is a little-endian uint32 sample count n followed by
// n little-endian float32 samples; each reply on stdout has the same framing
// and holds rmsDitherPreprocess of those samples, with the arguments
// ConversationAsrService passes (none: the defaults). stdin closing ends the
// program.
//
// Run from the sensorium root: dart run tool/parakeet_guard_pipe.dart
import 'dart:io';
import 'dart:typed_data';

import 'package:sensorium/services/asr/parakeet_preprocess.dart';

Future<void> main() async {
  if (Endian.host != Endian.little) {
    stderr.writeln('needs a little-endian host');
    exit(2);
  }
  final pending = BytesBuilder(copy: false);
  // Bytes of the request at the head of [pending], once its count is read.
  int? need;
  await for (final chunk in stdin) {
    pending.add(chunk);
    while (true) {
      if (need == null) {
        if (pending.length < 4) break;
        final head = pending.takeBytes();
        need = 4 + 4 * ByteData.sublistView(head).getUint32(0, Endian.little);
        pending.add(head);
      }
      if (pending.length < need) break;
      final bytes = pending.takeBytes();
      final samples = Float32List((need - 4) ~/ 4);
      samples.buffer.asUint8List().setRange(0, need - 4, bytes, 4);
      pending.add(Uint8List.sublistView(bytes, need));
      need = null;

      final out = rmsDitherPreprocess(samples);
      stdout
        ..add(
          (ByteData(
            4,
          )..setUint32(0, out.length, Endian.little)).buffer.asUint8List(),
        )
        ..add(out.buffer.asUint8List(out.offsetInBytes, out.lengthInBytes));
    }
    await stdout.flush();
  }
}
