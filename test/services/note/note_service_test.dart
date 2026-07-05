import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/models/encounter.dart';
import 'package:sensorium/models/mdm_result.dart';
import 'package:sensorium/models/pipeline_capture.dart';
import 'package:sensorium/models/transcription_segment.dart';
import 'package:sensorium/services/note/note_service.dart';

void main() {
  late Directory tempDir;
  late NoteService service;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('note_service_test');
    service = NoteService(documentsDirProvider: () async => tempDir);
  });

  tearDown(() {
    tempDir.deleteSync(recursive: true);
  });

  /// Builds an encounter that exercised every pipeline stage.
  Encounter buildFullEncounter() {
    final encounter = Encounter(mode: EncounterMode.conversation);
    encounter.segments.add(
      TranscriptionSegment(
        id: 'seg_0',
        startTime: Duration.zero,
        endTime: const Duration(seconds: 10),
      )
        ..rawHypotheses = {
          'parakeet': 'raw parakeet',
          'medasr': 'raw medasr',
          'paraformer-en': 'raw paraformer',
        }
        ..setFusedText('fused text', 0.85)
        ..finalize(),
    );
    encounter.speakerNames = {0: 'Dr. Smith'};

    const entity = MdmEntity(
      text: 'hypertension',
      type: MdmEntityType.problemLow,
      startOffset: 0,
      endOffset: 12,
    );
    encounter.mdmResult = MdmResult.fromEntities(const [entity]);
    encounter.mdmCaptures.add(
      MdmAnalysisCapture(
        analyzedNote: 'Assessment: hypertension',
        result: encounter.mdmResult!,
        durationMs: 1200,
      ),
    );

    encounter.noteGenCaptures.add(
      NoteGenerationCapture(
        noteType: 'outpatientFollowup',
        transcript: 'fused text',
      )
        ..singlePassPrompt = 'the exact prompt'
        ..rawStreamedOutput = 'raw streamed note'
        ..finalNote = 'trimmed note',
    );

    encounter.dictationCaptures.add(
      DictationUtteranceCapture(
        rawText: 'raw dictation',
        formattedText: 'Formatted dictation.',
        audioSeconds: 2,
      ),
    );

    return encounter;
  }

  group('saveEncounter', () {
    test('persists the full debug bundle, not just the note', () async {
      final encounter = buildFullEncounter();
      service.setNote('final note text');

      final path = await service.saveEncounter(encounter);

      final saved =
          jsonDecode(File(path).readAsStringSync()) as Map<String, dynamic>;

      // Existing user-facing fields still present.
      expect(saved['id'], encounter.id);
      expect(saved['mode'], 'conversation');
      expect(saved['transcript'], 'fused text');
      expect(saved['note'], 'final note text');
      expect(saved['savedAt'], isNotNull);

      // Per-segment raw ASR hypotheses (fusion inputs).
      final segments = saved['segments'] as List<dynamic>;
      expect(segments, hasLength(1));
      final seg = segments.first as Map<String, dynamic>;
      expect(
        (seg['rawHypotheses'] as Map<String, dynamic>)['medasr'],
        'raw medasr',
      );

      // Speaker names survive with string keys.
      expect(
        (saved['speakerNames'] as Map<String, dynamic>)['0'],
        'Dr. Smith',
      );

      // Latest MDM result with every entity and all pillar levels.
      final mdm = saved['mdmResult'] as Map<String, dynamic>;
      expect(mdm['entities'], hasLength(1));
      expect(mdm['problemLevel'], 'low');
      expect(mdm['overallLevel'], isNotNull);

      // Every MDM analysis run.
      final analyses = saved['mdmAnalyses'] as List<dynamic>;
      expect(analyses, hasLength(1));
      expect(
        (analyses.first as Map<String, dynamic>)['analyzedNote'],
        'Assessment: hypertension',
      );

      // Every note-generation run with prompts and raw output.
      final generations = saved['noteGenerations'] as List<dynamic>;
      expect(generations, hasLength(1));
      final gen = generations.first as Map<String, dynamic>;
      expect(gen['singlePassPrompt'], 'the exact prompt');
      expect(gen['rawStreamedOutput'], 'raw streamed note');
      expect(gen['finalNote'], 'trimmed note');

      // Dictation raw/formatted utterances.
      final utterances = saved['dictationUtterances'] as List<dynamic>;
      expect(utterances, hasLength(1));
      expect(
        (utterances.first as Map<String, dynamic>)['rawText'],
        'raw dictation',
      );
    });

    test('listEncounters still reads saved bundles', () async {
      final encounter = buildFullEncounter();
      service.setNote('note');
      await service.saveEncounter(encounter);

      final listed = await service.listEncounters();

      expect(listed, hasLength(1));
      expect(listed.first['id'], encounter.id);
      expect(listed.first['mode'], 'conversation');
    });
  });
}
