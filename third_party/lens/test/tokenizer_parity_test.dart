import 'dart:convert';
import 'dart:io';

import 'package:lens/src/tokenizer.dart';
import 'package:test/test.dart';

/// Exact-equality parity against the reference tokenizer.
///
/// The other tokenizer tests assert structural properties — `[CLS]` first,
/// `[SEP]` last, newlines survive — and every one of them passed while the
/// tokenizer was emitting a different token stream from the one the model was
/// trained on. Only 1 of 37 real clinical notes tokenized identically, because
/// the 23 whitespace `added_tokens` were never matched. Structural assertions
/// cannot catch that. Exact id equality can.
///
/// Fixture ids come from HuggingFace reading the same tokenizer.json the
/// device loads.
void main() {
  final tokenizerPath = File(
    '${Directory.current.path}/../server/models/tokenizer.json',
  );
  final fixtureFile = File(
    '${Directory.current.path}/test/fixtures/tokenizer_parity.json',
  );

  group('tokenizer parity with the reference implementation', () {
    late BpeTokenizer tokenizer;
    late List<dynamic> cases;

    setUpAll(() {
      if (!tokenizerPath.existsSync()) {
        throw StateError('tokenizer.json not found at ${tokenizerPath.path}');
      }
      tokenizer = BpeTokenizer.fromFile(tokenizerPath.path);
      cases =
          (jsonDecode(fixtureFile.readAsStringSync())
                  as Map<String, dynamic>)['cases']
              as List<dynamic>;
    });

    test('fixture is non-empty', () {
      expect(cases, isNotEmpty);
    });

    test('every note tokenizes to exactly the reference ids', () {
      for (final entry in cases) {
        final c = entry as Map<String, dynamic>;
        final name = c['name'] as String;
        final expected = (c['ids'] as List).cast<int>();
        final actual = tokenizer.encode(c['text'] as String).inputIds;

        expect(
          actual.length,
          expected.length,
          reason: '$name: token count differs',
        );

        var firstDiff = -1;
        for (var i = 0; i < expected.length; i++) {
          if (actual[i] != expected[i]) {
            firstDiff = i;
            break;
          }
        }
        expect(
          firstDiff,
          -1,
          reason:
              '$name: first divergence at token $firstDiff '
              '(expected ${firstDiff >= 0 ? expected[firstDiff] : ""}, '
              'got ${firstDiff >= 0 ? actual[firstDiff] : ""})',
        );
      }
    });

    test('whitespace runs resolve to their added_tokens ids', () {
      // "*   Assessment:" must give the three-space token (50275) followed by
      // 'Ass' + 'essment', NOT 'ĠĠ' + 'ĠAssessment'. This is the exact shape
      // that broke every indented markdown bullet.
      final ids = tokenizer.encode('*   Assessment:').inputIds;
      expect(ids.contains(50275), isTrue, reason: 'three-space token missing');

      // Two spaces is a different id again, and longest-match must win.
      expect(
        tokenizer.encode('*  Clivus').inputIds.contains(50276),
        isTrue,
        reason: 'two-space token missing',
      );
      expect(
        tokenizer.encode('*  Clivus').inputIds.contains(50275),
        isFalse,
        reason: 'two spaces must not match the three-space token',
      );
    });

    test('offsets stay inside the source text', () {
      for (final entry in cases) {
        final c = entry as Map<String, dynamic>;
        final text = c['text'] as String;
        final encoded = tokenizer.encode(text);
        for (final offset in encoded.offsets) {
          if (offset == null) continue;
          expect(offset.$1, lessThanOrEqualTo(offset.$2));
          expect(offset.$2, lessThanOrEqualTo(text.length));
        }
      }
    });
  });
}
