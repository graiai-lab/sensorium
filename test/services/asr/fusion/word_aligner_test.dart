import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/services/asr/fusion/word_aligner.dart';

AlignType _mapTag(String tag) {
  switch (tag) {
    case 'equal':
      return AlignType.equal;
    case 'replace':
      return AlignType.substitute;
    case 'insert':
      return AlignType.insert;
    case 'delete':
      return AlignType.delete;
    default:
      throw ArgumentError('unknown opcode tag: $tag');
  }
}

List<String> _split(String s) =>
    s.split(' ').where((w) => w.isNotEmpty).toList();

void main() {
  group('alignWords', () {
    test('reproduces jiwer/rapidfuzz opcodes on the exported fixtures', () {
      final file = File('test/services/asr/fusion/aligner_cases.jsonl');
      final lines = file
          .readAsLinesSync()
          .where((l) => l.trim().isNotEmpty)
          .toList();
      expect(lines, isNotEmpty);

      for (final line in lines) {
        final rec = jsonDecode(line) as Map<String, dynamic>;
        final ref = _split(rec['ref'] as String);
        final hyp = _split(rec['hyp'] as String);
        final expected = (rec['ops'] as List).cast<List<dynamic>>();

        final got = alignWords(ref, hyp);

        expect(
          got.length,
          expected.length,
          reason: 'chunk count for "${rec['ref']}" / "${rec['hyp']}"',
        );
        for (var i = 0; i < expected.length; i++) {
          final e = expected[i];
          final c = got[i];
          final label = '"${rec['ref']}" / "${rec['hyp']}" chunk $i';
          expect(c.type, _mapTag(e[0] as String), reason: 'type $label');
          expect(c.refStart, e[1] as int, reason: 'refStart $label');
          expect(c.refEnd, e[2] as int, reason: 'refEnd $label');
          expect(c.hypStart, e[3] as int, reason: 'hypStart $label');
          expect(c.hypEnd, e[4] as int, reason: 'hypEnd $label');
        }
      }
    });

    test('empty inputs produce no chunks', () {
      expect(alignWords(const [], const []), isEmpty);
    });
  });
}
