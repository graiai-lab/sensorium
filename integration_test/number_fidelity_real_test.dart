// Real-world number-fidelity via the ACTUAL app pipeline.
//
// Unlike the synthetic tests (which single-pass small transcripts), this drives
// NoteGenerationService — so transcripts <=17KB go single-pass and larger ones
// go through map-reduce (chunk -> partial notes -> merge), exactly as the app
// does. This is the faithful way to measure real-world corruption incidence
// across encounters of ALL sizes.
//
// A fresh model is loaded per transcript (clean GPU/native state each note),
// which also avoids the GPU-OOM crash seen when forcing a huge single-context
// generation the app would never do.
//
//   flutter test integration_test/number_fidelity_real_test.dart -d <dev> \
//       --dart-define=BACKEND=gpu   (or cpu)
//
// Corruption is scored offline (scan_all_corruptions.py) from the NOTENUMS +
// full NOTE lines; RESULT counts here are a lower bound (in-test detector).

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_edge_ai/flutter_edge_ai.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sensorium/services/llm/llm_service.dart';
import 'package:sensorium/services/llm/model_manager.dart';
import 'package:sensorium/services/llm/note_generation_service.dart';
import 'package:sensorium/services/llm/transcript_chunker.dart';

import '_number_fidelity_real.g.dart';

List<String> _numberTokens(String s) =>
    RegExp(r'\d+(?:\.\d+)?').allMatches(s).map((m) => m[0]!).toList();

String _digits(String s) => s.replaceAll('.', '');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  const backendName = String.fromEnvironment('BACKEND', defaultValue: 'cpu');
  const backend = backendName == 'gpu'
      ? PreferredBackend.gpu
      : PreferredBackend.cpu;

  testWidgets('real-world number fidelity via pipeline on $backendName', (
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

    debugPrint(
      'MODEL_READY backend=$backendName cases='
      '${kNumberFidelityCases.length}',
    );

    for (final c in kNumberFidelityCases) {
      // Fresh model + service per transcript (clean state; avoids GPU OOM).
      final modelManager = ModelManager();
      final llm = LlmService(modelManager);
      // backend is a runtime dart-define; passing it is required for the gpu
      // case even though it equals the default in the cpu case.
      // ignore: avoid_redundant_argument_values
      final loaded = await llm.loadModel(backend: backend);
      if (!loaded) {
        debugPrint(
          'MODEL_LOAD_FAILED backend=$backendName id=${c.id} '
          'info=${llm.debugInfo}',
        );
        fail('model load failed: ${llm.debugInfo}');
      }
      final noteGen = NoteGenerationService(llm);

      final chunks = TranscriptChunker.needsMapReduce(c.transcript)
          ? TranscriptChunker.split(c.transcript).length
          : 1;
      debugPrint(
        'GEN_START id=${c.id} chars=${c.transcript.length} '
        'chunks=$chunks path=${chunks == 1 ? "single" : "mapreduce"}',
      );

      final buf = StringBuffer();
      try {
        await noteGen
            .generateFromTranscript(
              c.transcript,
              noteType: noteTypeFromDefine(
                const String.fromEnvironment('NOTE_TYPE'),
              ),
            )
            .forEach(buf.write);
      } on Object catch (e) {
        debugPrint('GEN_ERROR id=${c.id} error=$e');
      }
      final note = noteGen.currentOutput.isNotEmpty
          ? noteGen.currentOutput
          : buf.toString();

      await llm.unloadModel();

      final noteNums = _numberTokens(note);
      final noteDigits = noteNums.map(_digits).toList();
      final expectedDigits = c.expected.map(_digits).toSet();
      final expectedVals = <double>{};
      for (final e in c.expected) {
        final v = double.tryParse(e.replaceAll(' ', '.'));
        if (v != null) expectedVals.add(v);
      }

      final corrupt = <String>[];
      for (var i = 0; i < noteNums.length; i++) {
        final md = noteDigits[i];
        if (expectedDigits.contains(md)) continue;
        final val = double.tryParse(noteNums[i]);
        if (val != null && expectedVals.contains(val)) continue; // 10.0 == 10
        // append-variant of a transcript number (>=2 digit), 1-2 extra digits
        for (final e in c.expected) {
          final cd = _digits(e);
          if (cd.length >= 2 &&
              (md.length == cd.length + 1 || md.length == cd.length + 2) &&
              md.startsWith(cd)) {
            corrupt.add('$e->${noteNums[i]}');
            break;
          }
        }
      }

      debugPrint(
        'RESULT backend=$backendName id=${c.id} '
        'note_chars=${note.length} corrupt=${corrupt.length} '
        'CORRUPT=${corrupt.join("|")}',
      );
      debugPrint('NOTENUMS id=${c.id} ${noteNums.join(" ")}');
      debugPrint('NOTE_BEGIN id=${c.id}\n$note\nNOTE_END id=${c.id}');
    }

    debugPrint('SUMMARY_DONE backend=$backendName');
  }, timeout: const Timeout(Duration(minutes: 180)));
}
