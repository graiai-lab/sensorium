// The /asr-bench run on this computer: the app's own recognizer builders
// (buildParakeetHandle with its guard, buildMedasrHandle, buildQwen3Handle)
// and fuseAllText, on the pieces of a tool/build_asr_bench.py bundle, with
// the desktop's sherpa-onnx libraries. Its rows have the phone's form, so
// ossicles harness/phone_bench_report.py compares them with the harness the
// same way: if these equal the harness and the phone's do not, the
// difference is the phone's platform, not the app's settings.
//
// Run from the sensorium root:
//   ASR_BENCH_DIR=<dir>/asr_bench ASR_BENCH_OUT=<file>.jsonl \
//     flutter test tool/asr_bench_host_test.dart
//
// The builders are @visibleForTesting; this is a test run by hand, kept in
// tool/ like app_fusion_test.dart so the gate does not run it.
// ignore_for_file: invalid_use_of_visible_for_testing_member
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/services/asr/conversation_asr_service.dart';
import 'package:sensorium/services/asr/dictation_asr_service.dart';
import 'package:sensorium/services/asr/fusion/drug_vocab.dart';
import 'package:sensorium/services/asr/fusion/transcript_fusion.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

const String _models = '/home/grey/dev/graiai/ossicles/assets/models';
const String _pu =
    '$_models/sherpa-onnx-nemo-parakeet-unified-en-0.6b-int8-non-streaming';
const String _medasr = '$_models/sherpa-onnx-medasr-ctc-en-int8-2025-12-25';
const String _qwen3 = '$_models/sherpa-onnx-qwen3-asr-0.6B-int8-2026-03-25';

void main() {
  test('decode the bench pieces with the app builders on this host', () {
    final env = Platform.environment;
    if (!env.containsKey('ASR_BENCH_OUT')) {
      markTestSkipped('ASR_BENCH_OUT not set: nothing to decode');
      return;
    }
    final dir = env['ASR_BENCH_DIR'] ?? (throw StateError('set ASR_BENCH_DIR'));
    // Under flutter test sherpa cannot find its own library and falls back
    // to the loader's search path, where an older build may sit
    // (/usr/local/lib here, 2026-12-10). Point it at the one pub resolved;
    // the builders' own initBindings() calls then keep that path.
    final config =
        jsonDecode(File('.dart_tool/package_config.json').readAsStringSync())
            as Map<String, dynamic>;
    final linux = (config['packages'] as List)
        .cast<Map<String, dynamic>>()
        .firstWhere((p) => p['name'] == 'sherpa_onnx_linux');
    final libDir =
        '${Uri.parse(linux['rootUri'] as String).toFilePath()}/linux/x64';
    sherpa.initBindings(libDir);
    final handles = {
      'parakeet': buildParakeetHandle(
        const ParakeetInitPayload(
          encoderPath: '$_pu/encoder.int8.onnx',
          decoderPath: '$_pu/decoder.int8.onnx',
          joinerPath: '$_pu/joiner.int8.onnx',
          tokensPath: '$_pu/tokens.txt',
          provider: 'cpu',
        ),
      ),
      'medasr': buildMedasrHandle(
        const MedasrInitPayload(
          modelPath: '$_medasr/model.int8.onnx',
          tokensPath: '$_medasr/tokens.txt',
        ),
      ),
      'qwen3-asr': buildQwen3Handle(
        const Qwen3InitPayload(
          convFrontendPath: '$_qwen3/conv_frontend.onnx',
          encoderPath: '$_qwen3/encoder.int8.onnx',
          decoderPath: '$_qwen3/decoder.int8.onnx',
          tokenizerDir: '$_qwen3/tokenizer',
        ),
      ),
    };
    final vocab = DrugVocab.parse(
      File(DrugVocab.assetPath).readAsStringSync(),
    );
    final out = File(env['ASR_BENCH_OUT']!).openSync(mode: FileMode.write);
    for (final line in File('$dir/manifest.jsonl').readAsLinesSync()) {
      if (line.trim().isEmpty) continue;
      final piece = jsonDecode(line) as Map<String, dynamic>;
      final bytes = File('$dir/${piece['path']}').readAsBytesSync();
      final samples = Float32List.view(Uint8List.fromList(bytes).buffer);
      final raw = <String, String>{};
      final ms = <String, int>{};
      for (final entry in handles.entries) {
        final watch = Stopwatch()..start();
        raw[entry.key] = entry.value.decode(samples);
        ms[entry.key] = watch.elapsedMilliseconds;
      }
      final audioMs = samples.length * 1000 ~/ 16000;
      out
        ..writeStringSync(
          '${jsonEncode({
            'id': piece['id'],
            'kind': 'piece',
            'file_id': piece['file_id'],
            'seg': piece['seg'],
            'audioMs': audioMs,
            'wallMs': ms.values.fold<int>(0, (a, b) => a + b),
            'decodeMs': ms,
            'raw': raw,
            'fused': fuseAllText(
              raw['parakeet']!,
              raw['medasr']!,
              raw['qwen3-asr']!,
              vocab,
            ),
            'rssKb': 0,
            'hwmKb': 0,
          })}\n',
        )
        ..flushSync();
    }
    out.closeSync();
    for (final h in handles.values) {
      h.dispose();
    }
  });
}
