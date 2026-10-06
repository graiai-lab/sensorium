@Tags(['integration'])
library;

import 'dart:isolate';

import 'package:lens/lens.dart';
import 'package:test/test.dart';

/// Two extractors share one native ONNX Runtime environment (liblens_ort.so
/// keeps it process-wide). Disposing one must not free the other's session
/// or the environment under it.
///
/// Regression, 2026-09-21: `dispose()` called `lens_ort_cleanup()`, which
/// released EVERY session and the environment. `dart test` runs test files
/// in parallel isolates of one process, so the first file to finish freed
/// the model another file was still running: segfault in libonnxruntime, 3
/// of 3 parallel runs.
const _root = '/home/grey/dev/graiai/lens';
const _modelPath = '$_root/server/models/mdm-ner.onnx';
const _tokenizerPath = '$_root/server/models/tokenizer.json';
const _ortLibPath = '/usr/local/lib/libonnxruntime.so';

const _note = '''
## Assessment
1. Hyperlipidemia: LDL 142 mg/dL despite Rosuvastatin.
2. Elevated Blood Pressure: BP 152/94 today.

## Plan
1. Rosuvastatin increased to 20 mg at night.''';

Future<LensEntityExtractor> _create() => LensEntityExtractor.create(
  modelPath: _modelPath,
  tokenizerPath: _tokenizerPath,
  ortLibPath: _ortLibPath,
);

List<String> _keys(LensEntityExtractor e) => e
    .extract(_note)
    .map((x) => '${x.type}:${x.subtype}:${x.startChar}-${x.endChar}')
    .toList();

void main() {
  test('disposing one extractor leaves another working', () async {
    final a = await _create();
    final b = await _create();
    addTearDown(b.dispose);

    final before = _keys(b);
    expect(before, isNotEmpty);

    a.dispose();
    expect(_keys(b), before);
  });

  test('extractors in parallel isolates survive each other', () async {
    // Each isolate loads its own extractor, extracts, disposes, repeatedly.
    // Before the fix one isolate's dispose freed the others' sessions.
    Future<List<String>> worker(int rounds) => Isolate.run(() async {
      late List<String> last;
      for (var i = 0; i < rounds; i++) {
        final e = await _create();
        last = _keys(e);
        e.dispose();
      }
      return last;
    });

    final results = await Future.wait([worker(3), worker(3), worker(3)]);
    expect(results[0], isNotEmpty);
    expect(results[1], results[0]);
    expect(results[2], results[0]);
  });
}
