// Tokenize the parity notes with the SHIPPED Dart tokenizer.
//
// Run from lens/dart:
//   dart run ../results/mdm_decode_study/tokenizer_parity_dart.dart
//
// Reads parity_notes.jsonl, writes parity_dart_ids.jsonl (one object per line,
// flushed every iteration).
import 'dart:convert';
import 'dart:io';

import 'package:lens/src/tokenizer.dart';

const _studyDir = '/home/grey/dev/graiai/lens/results/mdm_decode_study';
const _tokenizerPath =
    '/home/grey/dev/graiai/lens/server/models/tokenizer.json';

void main(List<String> args) {
  final inName = args.isNotEmpty ? args[0] : 'parity_notes.jsonl';
  final outName = args.length > 1 ? args[1] : 'parity_dart_ids.jsonl';
  final tokenizer = BpeTokenizer.fromFile(_tokenizerPath);
  final notes = File('$_studyDir/$inName').readAsLinesSync();
  final out = File('$_studyDir/$outName').openSync(
    mode: FileMode.write,
  );

  for (final line in notes) {
    if (line.trim().isEmpty) continue;
    final obj = jsonDecode(line) as Map<String, dynamic>;
    final text = obj['text'] as String;
    final sw = Stopwatch()..start();
    final enc = tokenizer.encode(text, maxLength: 8192);
    sw.stop();
    final record = jsonEncode({
      'file': obj['file'],
      'ids': enc.inputIds,
      'offsets': enc.offsets
          .map((o) => o == null ? null : [o.$1, o.$2])
          .toList(),
      'ms': sw.elapsedMilliseconds,
    });
    out
      ..writeStringSync('$record\n')
      ..flushSync();
    stdout.writeln(
      '${obj['file']}: ${enc.inputIds.length} tokens '
      '(${sw.elapsedMilliseconds} ms)',
    );
  }
  out.closeSync();
}
