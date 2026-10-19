@Tags(['integration'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:lens/lens.dart';
import 'package:test/test.dart';

/// Exact parity between the Dart FFI path and the reference implementation.
///
/// `mdm_integration_test.dart` asserts that three named problems come back:
/// it would pass with a decode that is quietly worse. `tokenizer_parity_test`
/// pins only the token ids. Neither compares what the model actually emits
/// through our inference and decode against the reference that the phase-2
/// numbers were measured with.
///
/// The fixture is written by `tool/mdm_parity_fixture.py`: ONNX emissions from
/// the same file this test loads, CRF Viterbi with `crf_transitions.json`,
/// `[SEP]` excluded as in training, IOB2 spans trimmed to characters. That
/// reference matched pytorch-crf on 499/500 notes and ONNX matched PyTorch to
/// 3.5e-5 at real note length (results/mdm_decode_study).
///
/// A failure means the Dart inference or decode has drifted from the path the
/// model was validated on — for example a decode falling back to argmax, or
/// `[SEP]` creeping back into the CRF sequence.
///
/// Run with:  dart test --tags integration test/mdm_parity_test.dart
/// Regenerate the fixture:  ../venv/bin/python tool/mdm_parity_fixture.py
const _root = '/home/grey/dev/graiai/lens';
// LENS_MODEL_DIR / LENS_PARITY_FIXTURE check another export (tool/mdm_parity_fixture.py).
final String _modelDir =
    Platform.environment['LENS_MODEL_DIR'] ?? '$_root/server/models';
final _modelPath = '$_modelDir/mdm-ner.onnx';
final _tokenizerPath = '$_modelDir/tokenizer.json';
const _ortLibPath = '/usr/local/lib/libonnxruntime.so';

void main() {
  late List<dynamic> cases;
  late LensEntityExtractor extractor;

  setUpAll(() async {
    final fixture = File(
      Platform.environment['LENS_PARITY_FIXTURE'] ??
          '${Directory.current.path}/test/fixtures/mdm_parity.json',
    );
    if (!fixture.existsSync()) {
      throw StateError('fixture missing: run tool/mdm_parity_fixture.py');
    }
    cases =
        (jsonDecode(fixture.readAsStringSync())
                as Map<String, dynamic>)['cases']
            as List<dynamic>;
    extractor = await LensEntityExtractor.create(
      modelPath: _modelPath,
      tokenizerPath: _tokenizerPath,
      ortLibPath: _ortLibPath,
    );
  });

  tearDownAll(() => extractor.dispose());

  test('fixture covers real notes', () {
    expect(cases.length, greaterThanOrEqualTo(18));
    expect(
      cases.every((c) => ((c as Map)['entities'] as List).isNotEmpty),
      isTrue,
      reason:
          'a case with no entities would pass this test while the model '
          'returned nothing at all',
    );
  });

  // 18 cases: the six short notes plus twelve from the decode study spanning
  // 242 to 4,184 tokens. Six short ones caught only 3 of 6 argmax mutations.
  for (var i = 0; i < 18; i++) {
    test('case $i matches the reference exactly', () {
      final c = cases[i] as Map<String, dynamic>;
      final want =
          ((c['entities'] as List)
                  .map((e) => '${(e as List)[0]}\u0001${e[1]}')
                  .toList()
                ..sort())
              .join('\n');
      final got =
          (extractor
                  .extract(c['text'] as String)
                  .map((e) => '${e.text}\u0001${e.type}_${e.subtype}')
                  .toList()
                ..sort())
              .join('\n');
      expect(got, want, reason: 'case ${c['name']} (${c['tokens']} tokens)');
    });
  }
}
