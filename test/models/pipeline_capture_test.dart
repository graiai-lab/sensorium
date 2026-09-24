import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/models/mdm_result.dart';
import 'package:sensorium/models/pipeline_capture.dart';
import 'package:sensorium/services/note/number_consistency_guard.dart';

void main() {
  group('NoteGenerationCapture', () {
    test('round-trips all fields through JSON', () {
      final capture =
          NoteGenerationCapture(
              noteType: 'outpatientFollowup',
              transcript: 'patient reports chest pain',
              previousNote: 'CC: prior visit',
              startedAt: DateTime.parse('2026-07-05T10:00:00.000'),
            )
            ..usedMapReduce = true
            ..singlePassPrompt = null
            ..mergePrompt = 'merge these partials'
            ..todayNote = 'today note'
            ..priorMergePrompt = 'merge with prior'
            ..rawStreamedOutput = 'RAW OUTPUT RAW OUTPUT'
            ..repetitionDetected = true
            ..cancelled = false
            ..finalNote = 'RAW OUTPUT'
            ..durationMs = 4321
            ..numberFlags = const [
              NumberFlag(
                noteValue: '1520',
                suggested: '152',
                section: 'Plan',
                context: 'BP 1520/94',
              ),
            ];
      capture.chunkPrompts.addAll(['chunk prompt 1', 'chunk prompt 2']);
      capture.chunkPartials.addAll(['partial 1', 'partial 2']);

      final restored = NoteGenerationCapture.fromJson(capture.toJson());

      expect(restored.noteType, 'outpatientFollowup');
      expect(restored.transcript, 'patient reports chest pain');
      expect(restored.previousNote, 'CC: prior visit');
      expect(restored.startedAt, DateTime.parse('2026-07-05T10:00:00.000'));
      expect(restored.usedMapReduce, isTrue);
      expect(restored.chunkPrompts, ['chunk prompt 1', 'chunk prompt 2']);
      expect(restored.chunkPartials, ['partial 1', 'partial 2']);
      expect(restored.mergePrompt, 'merge these partials');
      expect(restored.todayNote, 'today note');
      expect(restored.priorMergePrompt, 'merge with prior');
      expect(restored.rawStreamedOutput, 'RAW OUTPUT RAW OUTPUT');
      expect(restored.repetitionDetected, isTrue);
      expect(restored.cancelled, isFalse);
      expect(restored.finalNote, 'RAW OUTPUT');
      expect(restored.durationMs, 4321);
      expect(restored.numberFlags, hasLength(1));
      expect(restored.numberFlags.first.noteValue, '1520');
      expect(restored.numberFlags.first.suggested, '152');
    });

    test('tolerates minimal JSON (missing optional keys)', () {
      final restored = NoteGenerationCapture.fromJson({
        'noteType': 'erInitial',
        'transcript': 't',
        'startedAt': '2026-07-05T10:00:00.000',
      });

      expect(restored.usedMapReduce, isFalse);
      expect(restored.chunkPrompts, isEmpty);
      expect(restored.numberFlags, isEmpty);
      expect(restored.rawStreamedOutput, isEmpty);
    });
  });

  group('MdmAnalysisCapture', () {
    test('round-trips the full MDM result through JSON', () {
      const entity = MdmEntity(
        text: 'poorly controlled diabetes',
        type: MdmEntityType.problemModerate,
        startOffset: 10,
        endOffset: 36,
        confidence: 0.93,
      );
      final capture = MdmAnalysisCapture(
        analyzedNote: 'Assessment: poorly controlled diabetes',
        result: MdmResult.fromEntities(const [entity]),
        durationMs: 1500,
        timestamp: DateTime.parse('2026-07-05T11:00:00.000'),
      );

      final restored = MdmAnalysisCapture.fromJson(capture.toJson());

      expect(
        restored.analyzedNote,
        'Assessment: poorly controlled diabetes',
      );
      expect(restored.durationMs, 1500);
      expect(restored.timestamp, DateTime.parse('2026-07-05T11:00:00.000'));
      expect(restored.result.entities, hasLength(1));
      expect(
        restored.result.entities.first.type,
        MdmEntityType.problemModerate,
      );
      expect(restored.result.entities.first.startOffset, 10);
      expect(restored.result.entities.first.endOffset, 36);
      expect(restored.result.entities.first.confidence, closeTo(0.93, 1e-9));
      expect(restored.result.problemLevel, MdmLevel.moderate);
      expect(restored.result.overallLevel, capture.result.overallLevel);
    });
  });

  group('DictationUtteranceCapture', () {
    test('round-trips raw and formatted text through JSON', () {
      final capture = DictationUtteranceCapture(
        rawText: 'patient on lisinopril ten milligrams',
        formattedText: 'Patient on lisinopril 10 mg.',
        audioSeconds: 3.5,
        timestamp: DateTime.parse('2026-07-05T12:00:00.000'),
      );

      final restored = DictationUtteranceCapture.fromJson(capture.toJson());

      expect(restored.rawText, 'patient on lisinopril ten milligrams');
      expect(restored.formattedText, 'Patient on lisinopril 10 mg.');
      expect(restored.audioSeconds, closeTo(3.5, 1e-9));
      expect(restored.timestamp, DateTime.parse('2026-07-05T12:00:00.000'));
    });
  });
}
