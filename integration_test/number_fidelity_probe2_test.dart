// Thorough on-device number-fidelity benchmark across backends.
//
// Generates a clinical note for each controlled dialogue (known ground-truth
// numbers) and classifies every critical number as correct / appended-digit
// corruption / missing. Run identically per backend; the ONLY variable is
// PreferredBackend. Backs the upstream GPU number-corruption bug report.
//
//   flutter test integration_test/number_fidelity_test.dart -d <dev> \
//       --dart-define=BACKEND=gpu   (then cpu, then npu)
//
// Results are emitted via debugPrint (relayed to host): one RESULT line per
// case plus the full note text for manual review.

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_edge_ai/flutter_edge_ai.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sensorium/models/note_type.dart';
import 'package:sensorium/services/llm/note_type_spec.dart';

import '_number_fidelity_probe2.g.dart';

// All number tokens in [s] as canonical strings (decimal point preserved).
List<String> _numberTokens(String s) =>
    RegExp(r'\d+(?:\.\d+)?').allMatches(s).map((m) => m[0]!).toList();

// Digits only (drop decimal point), for prefix/append comparison.
String _digits(String s) => s.replaceAll('.', '');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  const backendName = String.fromEnvironment('BACKEND', defaultValue: 'cpu');
  const backend = backendName == 'gpu'
      ? PreferredBackend.gpu
      : backendName == 'npu'
      ? PreferredBackend.npu
      : PreferredBackend.cpu;

  testWidgets('number fidelity across cases on $backendName backend', (
    tester,
  ) async {
    await FlutterEdgeAi.initialize();

    final appDir = await getApplicationDocumentsDirectory();
    final localModels = appDir
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.litertlm'))
        .toList();
    expect(localModels, isNotEmpty, reason: 'No .litertlm in ${appDir.path}');
    await FlutterEdgeAi.installModel(
      modelType: ModelType.gemmaIt,
    ).fromFile(localModels.first.path).install();

    InferenceModel model;
    try {
      model = await FlutterEdgeAi.getActiveModel(
        maxTokens: 8192,
        preferredBackend: backend,
      );
    } on Object catch (e) {
      // Captures e.g. an NPU backend that the runtime cannot honor.
      debugPrint('MODEL_LOAD_FAILED backend=$backendName error=$e');
      rethrow;
    }
    debugPrint(
      'MODEL_LOADED backend=$backendName cases='
      '${kNumberFidelityCases.length}',
    );

    InferenceChat? active;
    var totalCorrect = 0;
    var totalCorrupt = 0;
    var totalMissing = 0;

    for (final c in kNumberFidelityCases) {
      // Mirror llm_service.generateStream: close the prior chat before the
      // next generation (NOT after), which is the app's real lifecycle.
      if (active != null) {
        try {
          await active.session.close();
        } on Object catch (_) {}
        active = null;
      }
      // ClinicalPrompts.outpatientFollowup went on 2026-10-06 with the
      // single-call path. This probe only needs ONE long prompt that
      // restates the transcript's numbers, so it uses the first
      // multipass ask, which is what the app now sends first.
      final spec = await NoteTypeSpec.load(NoteType.outpatientFollowup);
      final prompt =
          '${spec.turns.first.instruction}\n\n'
          '<transcript>\n${c.transcript}\n</transcript>';
      final chat = await model.createChat(
        temperature: 0.1,
        // flutter_edge_ai 2.2+ takes unset sampling from the model file;
        // these are flutter_gemma 1.x's defaults, which every number here used.
        topK: 1,
        randomSeed: 1,
        modelType: ModelType.gemmaIt,
      );
      active = chat;
      await chat.addQueryChunk(Message.text(text: prompt, isUser: true));

      final buf = StringBuffer();
      await for (final r in chat.generateChatResponseAsync()) {
        if (r is TextResponse) buf.write(r.token);
      }
      final note = buf.toString();

      final noteNums = _numberTokens(note);
      final noteDigits = noteNums.map(_digits).toList();
      final expectedDigits = c.expected.map(_digits).toSet();

      final correct = <String>[];
      final corrupt = <String>[];
      final missing = <String>[];
      for (final e in c.expected) {
        final canonical = e.replaceAll(' ', '.'); // "8 4" -> "8.4"
        final cd = _digits(canonical);
        if (noteNums.contains(canonical) || noteNums.contains(cd)) {
          correct.add(e);
          continue;
        }
        // Appended/extra-digit corruption: a note number whose digits start
        // with the expected digits but are longer, and which is not itself
        // another expected value. Restrict to >=3-digit values to avoid
        // false positives on small dose/list integers.
        String? bad;
        if (cd.length >= 3) {
          for (var i = 0; i < noteDigits.length; i++) {
            final md = noteDigits[i];
            if (md != cd &&
                md.length > cd.length &&
                md.startsWith(cd) &&
                !expectedDigits.contains(md)) {
              bad = noteNums[i];
              break;
            }
          }
        }
        if (bad != null) {
          corrupt.add('$e->$bad');
        } else {
          missing.add(e);
        }
      }

      totalCorrect += correct.length;
      totalCorrupt += corrupt.length;
      totalMissing += missing.length;

      debugPrint(
        'RESULT backend=$backendName id=${c.id} '
        'correct=${correct.length} corrupt=${corrupt.length} '
        'missing=${missing.length} '
        'CORRUPT=${corrupt.join("|")} MISSING=${missing.join("|")}',
      );
      debugPrint('NOTENUMS id=${c.id} ${noteNums.join(" ")}');
      debugPrint('NOTE_BEGIN id=${c.id}\n$note\nNOTE_END id=${c.id}');
    }

    debugPrint(
      'SUMMARY backend=$backendName correct=$totalCorrect '
      'corrupt=$totalCorrupt missing=$totalMissing',
    );
  }, timeout: const Timeout(Duration(minutes: 30)));
}
