// On-device decisive test for the Gemma note number-corruption bug.
//
// Background (memory/gemma_note_number_corruption.md): the live demo note's
// Assessment section corrupted lab numbers on-device (152/94 -> 1520/94,
// 142 -> 1422). Desktop CPU reproduced the EXACT prompt+model cleanly (2/2);
// desktop GPU (AMD RADV) emits garbage and is not a valid repro of the phone's
// Adreno GPU. The missing data point is the on-device backend on the exact
// prompt. This test supplies it deterministically — no spoken demo, no
// note-merge confound — by feeding the exact device prompt through the SAME
// inference calls llm_service.dart makes, with the backend parameterized.
//
// Run on the connected device, once per backend:
//   flutter test integration_test/gemma_number_test.dart -d <device> \
//       --dart-define=BACKEND=gpu
//   flutter test integration_test/gemma_number_test.dart -d <device> \
//       --dart-define=BACKEND=cpu
//
// The generated note is written to the app documents dir as
// gemma_number_test_<backend>.md so it can be pulled and inspected via adb.

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_edge_ai/flutter_edge_ai.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';

import '_live_prompt.g.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  const backendName = String.fromEnvironment('BACKEND', defaultValue: 'cpu');
  const backend = backendName == 'gpu'
      ? PreferredBackend.gpu
      : backendName == 'npu'
      ? PreferredBackend.npu
      : PreferredBackend.cpu;

  testWidgets(
    'note generation preserves lab numbers on $backendName backend',
    (tester) async {
      // Mirror main.dart: flutter_gemma must be initialized before use.
      await FlutterEdgeAi.initialize();

      // Mirror ModelManager.downloadModel(): locate the local model file
      // (adb-pushed into the app documents dir) and install-from-file. This is
      // idempotent — it skips the copy if already installed and just sets the
      // model active — so it works whether or not the registry/active-spec
      // prefs survived the test-APK install.
      final appDir = await getApplicationDocumentsDirectory();
      final localModels = appDir
          .listSync()
          .whereType<File>()
          .where((f) => f.path.endsWith('.litertlm'))
          .toList();
      expect(
        localModels,
        isNotEmpty,
        reason: 'No .litertlm model file in ${appDir.path}; push one first.',
      );
      debugPrint('MODEL_FILE=${localModels.first.path}');
      await FlutterEdgeAi.installModel(
        modelType: ModelType.gemmaIt,
      ).fromFile(localModels.first.path).install();

      // Mirror llm_service.dart loadModel(): 8192 ctx, parameterized backend.
      final model = await FlutterEdgeAi.getActiveModel(
        maxTokens: 8192,
        preferredBackend: backend,
      );

      // Mirror llm_service.dart generateStream(): temp 0.1, gemmaIt (greedy).
      final chat = await model.createChat(
        temperature: 0.1,
        // flutter_edge_ai 2.2+ takes unset sampling from the model file;
        // these are flutter_gemma 1.x's defaults, which every number here used.
        topK: 1,
        randomSeed: 1,
        modelType: ModelType.gemmaIt,
      );
      await chat.addQueryChunk(Message.text(text: livePrompt, isUser: true));

      // Time generation only (model load excluded) to inform the
      // GPU->CPU backend decision on latency.
      final sw = Stopwatch()..start();
      final buffer = StringBuffer();
      var tokens = 0;
      await for (final response in chat.generateChatResponseAsync()) {
        if (response is TextResponse) {
          buffer.write(response.token);
          tokens++;
        }
      }
      sw.stop();
      final note = buffer.toString();
      final secs = sw.elapsedMilliseconds / 1000.0;
      final tps = (tokens / secs).toStringAsFixed(1);
      // debugPrint (not stdout) is relayed by flutter test from device to host.
      debugPrint(
        'GENTIME backend=$backendName '
        'secs=${secs.toStringAsFixed(1)} tokens=$tokens tok_per_s=$tps '
        'note_bytes=${note.length}',
      );

      // Keep an app-local copy of the note (pull via adb before teardown).
      final dir = await getApplicationDocumentsDirectory();
      final outFile = File('${dir.path}/gemma_number_test_$backendName.md');
      await outFile.writeAsString(note, flush: true);

      // The spoken values were "152 over 94" (BP) and "142" (LDL). A faithful
      // note must restate them verbatim; the on-device bug appended a digit.
      final has152 = note.contains('152/94') || note.contains('152 over 94');
      final has142 = RegExp(r'(?<!\d)142(?!\d)').hasMatch(note);
      final hasCorrupt1520 = note.contains('1520');
      final hasCorrupt1422 = note.contains('1422');
      debugPrint(
        'CHECK backend=$backendName has152=$has152 has142=$has142 '
        'corrupt1520=$hasCorrupt1520 corrupt1422=$hasCorrupt1422',
      );

      expect(hasCorrupt1520, isFalse, reason: 'BP 152/94 corrupted to 1520/9x');
      expect(hasCorrupt1422, isFalse, reason: 'LDL 142 corrupted to 142x');
      expect(has152, isTrue, reason: 'BP 152/94 missing from note');
      expect(has142, isTrue, reason: 'LDL 142 missing from note');
    },
    timeout: const Timeout(Duration(minutes: 6)),
  );
}
