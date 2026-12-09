// Fuses each piece of a phone-style cut the way ConversationAsrService does,
// from three ossicles result files decoded on that cut (run_matrix
// --segments): Parakeet, MedASR and paraformer-en. Each piece goes through
// the app's own fuseAllText with the bundled drug vocabulary, and the pieces
// are joined as _updateTranscript joins them. Nothing here is a copy of app
// logic except that four-line join, which is checked against the service's
// source before anything runs.
//
// Run from the sensorium root:
//   FUSE_PARAKEET=<json> FUSE_MEDASR=<json> FUSE_PARAFORMER=<json> \
//   FUSE_OUT=<jsonl> flutter test tool/app_fusion_test.dart
// (ossicles harness/run_matrix.py --fuse-app runs this and writes the result
// file that harness/report.py scores.)
//
// Writes one JSON line per file, flushed as written:
//   file_id, hypothesis (the joined transcript), segment_fused (each piece's
//   fused text), changed_segments (pieces whose words differ from
//   Parakeet's).
// The three inputs must hold the same files with the same number of pieces;
// if not, it writes nothing and fails.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/services/asr/fusion/drug_vocab.dart';
import 'package:sensorium/services/asr/fusion/transcript_fusion.dart';

const _service = 'lib/services/asr/conversation_asr_service.dart';

/// ConversationAsrService._updateTranscript, whole, as it reads there: a
/// change anywhere in it (a trim after the loop, say) fails the check.
const _appJoin = '''
  void _updateTranscript() {
    final buffer = StringBuffer();
    for (final segment in _segments) {
      if (buffer.isNotEmpty) buffer.write(' ');
      buffer.write(segment.displayText);
    }
    _transcript = buffer.toString();
  }
''';

/// ConversationAsrService._updateTranscript over plain texts.
String joinLikeTheApp(List<String> texts) {
  final buffer = StringBuffer();
  for (final text in texts) {
    if (buffer.isNotEmpty) buffer.write(' ');
    buffer.write(text);
  }
  return buffer.toString();
}

/// file_id -> each piece's text, from an ossicles segments result file.
Map<String, List<String>> readPieces(String path) {
  final data =
      jsonDecode(File(path).readAsStringSync()) as Map<String, dynamic>;
  final rows = (data['results'] as List<dynamic>).cast<Map<String, dynamic>>();
  return {
    for (final row in rows)
      row['file_id'] as String: (row['segment_hypotheses'] as List<dynamic>)
          .cast<String>(),
  };
}

/// Why three inputs cannot be fused piece by piece; empty when they can.
List<String> mismatches(
  Map<String, List<String>> parakeet,
  Map<String, List<String>> medasr,
  Map<String, List<String>> paraformer,
) {
  final problems = <String>[];
  for (final entry in {'medasr': medasr, 'paraformer': paraformer}.entries) {
    final other = entry.value;
    final missing = parakeet.keys.where((id) => !other.containsKey(id));
    final extra = other.keys.where((id) => !parakeet.containsKey(id));
    if (missing.isNotEmpty) {
      problems.add('${entry.key} lacks ${missing.join(',')}');
    }
    if (extra.isNotEmpty) {
      problems.add('${entry.key} has extra ${extra.join(',')}');
    }
    for (final id in parakeet.keys.where(other.containsKey)) {
      if (parakeet[id]!.length != other[id]!.length) {
        problems.add(
          '$id: parakeet ${parakeet[id]!.length} pieces, '
          '${entry.key} ${other[id]!.length}',
        );
      }
    }
  }
  return problems;
}

String _words(String text) => tokenize(text).map((t) => t.text).join(' ');

void main() {
  test('the join matches ConversationAsrService', () {
    expect(File(_service).readAsStringSync(), contains(_appJoin));
    expect(joinLikeTheApp(['', 'a', '', 'b']), 'a  b');
  });

  test('mismatched inputs are refused', () {
    expect(
      mismatches(
        {
          'x': ['a', 'b'],
        },
        {
          'x': ['a'],
        },
        {
          'x': ['a', 'b'],
          'y': ['c'],
        },
      ),
      ['x: parakeet 2 pieces, medasr 1', 'paraformer has extra y'],
    );
    expect(
      mismatches(
        {
          'x': ['a'],
          'y': ['b'],
        },
        {
          'x': ['a'],
        },
        {
          'x': ['a'],
          'y': ['b'],
        },
      ),
      ['medasr lacks y'],
    );
  });

  test('fuse a cut the way conversation mode does', () {
    final env = Platform.environment;
    String need(String key) => env[key] ?? (throw StateError('set $key'));
    if (!env.containsKey('FUSE_OUT')) {
      markTestSkipped('FUSE_OUT not set: nothing to fuse');
      return;
    }
    final parakeet = readPieces(need('FUSE_PARAKEET'));
    final medasr = readPieces(need('FUSE_MEDASR'));
    final paraformer = readPieces(need('FUSE_PARAFORMER'));
    final problems = mismatches(parakeet, medasr, paraformer);
    expect(problems, isEmpty, reason: problems.join('\n'));

    final vocab = DrugVocab.parse(
      File(DrugVocab.assetPath).readAsStringSync(),
    );
    final out = File(need('FUSE_OUT')).openSync(mode: FileMode.write);
    for (final id in parakeet.keys) {
      final fused = <String>[];
      var changed = 0;
      for (var i = 0; i < parakeet[id]!.length; i++) {
        final text = fuseAllText(
          parakeet[id]![i],
          medasr[id]![i],
          paraformer[id]![i],
          vocab,
        );
        if (text != _words(parakeet[id]![i])) changed++;
        fused.add(text);
      }
      out
        ..writeStringSync(
          '${jsonEncode({
            'file_id': id,
            'hypothesis': joinLikeTheApp(fused),
            'segment_fused': fused,
            'changed_segments': changed,
          })}\n',
        )
        ..flushSync();
    }
    out.closeSync();
  });
}
