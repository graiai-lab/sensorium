// On-device latency scaling test for clinical note generation on the CPU
// backend (the validated fix for the GPU number-corruption bug).
//
// Drives the REAL NoteGenerationService (single-pass for <=17KB, map-reduce
// chunk->merge for longer) on three real VA-style transcripts of increasing
// length, and reports wall-clock generation time for each so we can see
// whether long conversations scale linearly (acceptable) or worse.
//
// Run on the connected device over USB:
//   flutter test integration_test/note_latency_test.dart -d <device>
//
// Results are emitted via debugPrint (relayed to host) as LATENCY lines and
// also appended to the app documents dir for adb pull. Each transcript logs
// immediately after it finishes, so a crash on the largest still yields the
// smaller results.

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

import '_long_transcripts.g.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('CPU note-generation latency vs transcript length', (
    tester,
  ) async {
    await FlutterEdgeAi.initialize();

    // Reuse the already-pushed model (install-from-file is idempotent).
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

    // Real app path: LlmService.loadModel() uses PreferredBackend.cpu (the
    // committed-pending fix), then NoteGenerationService orchestrates
    // single-pass vs map-reduce exactly as the app does.
    final modelManager = ModelManager();
    final llm = LlmService(modelManager);
    final loaded = await llm.loadModel();
    expect(loaded, isTrue, reason: 'CPU model load failed: ${llm.debugInfo}');

    final noteGen = NoteGenerationService(llm);
    final resultsFile = File('${appDir.path}/note_latency_results.tsv');
    await resultsFile.writeAsString(
      'label\tchars\tchunks\tsecs\tnote_chars\ttok_per_s_approx\n',
    );

    final cases = <String, String>{
      'singlePass_16k': LongTranscripts.singlePass,
      'mapReduce_33k': LongTranscripts.twoChunk,
      'mapReduce_71k': LongTranscripts.fourChunk,
    };

    for (final entry in cases.entries) {
      final label = entry.key;
      final transcript = entry.value;
      final chunks = TranscriptChunker.needsMapReduce(transcript)
          ? TranscriptChunker.split(transcript).length
          : 1;

      final sw = Stopwatch()..start();
      final buffer = StringBuffer();
      await noteGen
          .generateFromTranscript(
            transcript,
            noteType: noteTypeFromDefine(
              const String.fromEnvironment('NOTE_TYPE'),
            ),
          )
          .forEach(buffer.write);
      sw.stop();

      // The streamed buffer is only the FINAL stage; currentOutput holds the
      // full final note. Use note length as a rough size signal.
      final note = noteGen.currentOutput;
      final secs = sw.elapsedMilliseconds / 1000.0;
      // ~4 chars/token; final-note tokens only (intermediate chunks excluded).
      final approxTps = (note.length / 4 / secs).toStringAsFixed(1);
      final line =
          '$label\t${transcript.length}\t$chunks\t'
          '${secs.toStringAsFixed(1)}\t${note.length}\t$approxTps';
      // Append immediately so partial results survive a later crash.
      await resultsFile.writeAsString(
        '$line\n',
        mode: FileMode.append,
        flush: true,
      );
      debugPrint('LATENCY $line');
      expect(note.length, greaterThan(100), reason: '$label produced no note');
    }

    debugPrint('LATENCY_DONE results=${resultsFile.path}');
  }, timeout: const Timeout(Duration(minutes: 30)));
}
