import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/services/llm/llm_service.dart';
import 'package:sensorium/services/llm/model_manager.dart';
import 'package:sensorium/services/llm/note_generation_service.dart';

/// Builds a transcript longer than the single-pass threshold (17KB) so
/// map-reduce routing is triggered. ~22KB with explicit speaker boundaries.
String _longTranscript() =>
    'DOCTOR\nlong utterance with filler content here\n\n'
        'PATIENT\nlong reply with filler words\n\n' *
    500;

/// Fake LlmService for unit-testing NoteGenerationService. Overrides the two
/// LLM dispatch methods to return configurable text without loading a real
/// model; records each prompt received so tests can assert routing.
class FakeLlmService extends LlmService {
  FakeLlmService() : super(ModelManager());

  final List<String> generatedFromPrompts = [];
  final List<String> streamedFromPrompts = [];

  /// Function to build a response for any prompt. Override in tests.
  String Function(String prompt) response = (p) => 'MOCK NOTE';

  @override
  bool get repetitionDetected => false;

  @override
  Stream<String> generateStream(String prompt) async* {
    streamedFromPrompts.add(prompt);
    final text = response(prompt);
    // Yield a few "tokens" to mimic streaming behavior.
    for (final p in text.split(' ')) {
      yield '$p ';
    }
  }

  @override
  Future<String> generate(String prompt) async {
    generatedFromPrompts.add(prompt);
    return response(prompt);
  }
}

void main() {
  group('single-pass, no prior', () {
    test('short transcript routes to single-pass, streams to output', () async {
      final fake = FakeLlmService()..response = (p) => 'CC: test. HPI: brief.';
      final svc = NoteGenerationService(fake);

      final buf = StringBuffer();
      await svc.generateFromTranscript('short transcript').forEach(buf.write);

      expect(fake.streamedFromPrompts, hasLength(1));
      expect(fake.generatedFromPrompts, isEmpty);
      expect(fake.streamedFromPrompts.first, contains('short transcript'));
      expect(fake.streamedFromPrompts.first, contains('follow-up note'));
      expect(buf.toString().trim(), equals('CC: test. HPI: brief.'));
      expect(svc.currentOutput.trim(), equals('CC: test. HPI: brief.'));
    });

    test('uses note type specified', () async {
      final fake = FakeLlmService();
      final svc = NoteGenerationService(fake);

      await svc
          .generateFromTranscript('x', noteType: NoteType.admissionHp)
          .drain<void>();

      expect(fake.streamedFromPrompts.first, contains('History and Physical'));
    });

    test('each note type produces a distinct prompt shape', () async {
      for (final entry in {
        NoteType.outpatientFollowup: 'follow-up note',
        NoteType.outpatientInitial: 'comprehensive initial visit note',
        NoteType.erInitial: 'emergency department note',
        NoteType.admissionHp: 'History and Physical',
        NoteType.inpatientSoap: 'daily progress note',
        NoteType.consultSpecialty: 'specialty consultation note',
      }.entries) {
        final fake = FakeLlmService();
        final svc = NoteGenerationService(fake);
        await svc
            .generateFromTranscript('x', noteType: entry.key)
            .drain<void>();
        expect(
          fake.streamedFromPrompts.first,
          contains(entry.value),
          reason: 'Note type ${entry.key} should use fragment "${entry.value}"',
        );
      }
    });
  });

  group('single-pass with prior', () {
    test('silently generates today note then streams prior-merge', () async {
      final fake = FakeLlmService()
        ..response = (p) {
          if (p.contains('<today_note>')) {
            return 'MERGED FINAL NOTE';
          }
          return 'TODAY ONLY NOTE';
        };
      final svc = NoteGenerationService(fake);

      final buf = StringBuffer();
      await svc
          .generateFromTranscript(
            'transcript',
            previousNote: 'prior note content',
          )
          .forEach(buf.write);

      // 1 silent generate (today's note), 1 streamed (prior-merge).
      expect(fake.generatedFromPrompts, hasLength(1));
      expect(fake.streamedFromPrompts, hasLength(1));
      expect(fake.streamedFromPrompts.first, contains('<today_note>'));
      expect(fake.streamedFromPrompts.first, contains('TODAY ONLY NOTE'));
      expect(fake.streamedFromPrompts.first, contains('prior note content'));
      expect(buf.toString().trim(), equals('MERGED FINAL NOTE'));
    });

    test('empty previousNote treated as no prior (single-pass only)', () async {
      final fake = FakeLlmService();
      final svc = NoteGenerationService(fake);

      await svc.generateFromTranscript('x', previousNote: '   ').drain<void>();

      // Only 1 stream call, no silent generate.
      expect(fake.streamedFromPrompts, hasLength(1));
      expect(fake.generatedFromPrompts, isEmpty);
    });
  });

  group('map-reduce', () {
    test('long transcript chunks silently, streams merge', () async {
      // Force map-reduce by exceeding the single-pass threshold.
      final long = _longTranscript();
      final fake = FakeLlmService()
        ..response = (p) {
          if (p.contains('<task>Merge')) return 'MERGED FROM CHUNKS';
          return 'CHUNK PARTIAL';
        };
      final svc = NoteGenerationService(fake);

      final buf = StringBuffer();
      await svc.generateFromTranscript(long).forEach(buf.write);

      // N silent generates (one per chunk), 1 streamed (merge).
      expect(fake.generatedFromPrompts.length, greaterThanOrEqualTo(2));
      expect(fake.streamedFromPrompts, hasLength(1));
      expect(fake.streamedFromPrompts.first, contains('<task>Merge'));
      expect(fake.streamedFromPrompts.first, contains('CHUNK PARTIAL'));
      expect(buf.toString().trim(), equals('MERGED FROM CHUNKS'));
    });

    test(
      'long transcript with prior: chunks silent, prior-merge streams',
      () async {
        final long = _longTranscript();
        final fake = FakeLlmService()
          ..response = (p) {
            if (p.contains('<today_note>')) return 'PRIOR-MERGED FINAL';
            if (p.contains('<task>Merge')) return 'CHUNK-MERGED TODAY';
            return 'CHUNK PARTIAL';
          };
        final svc = NoteGenerationService(fake);

        final buf = StringBuffer();
        await svc
            .generateFromTranscript(long, previousNote: 'prior note')
            .forEach(buf.write);

        // N chunks + 1 merge = N+1 silent. 1 streamed (prior-merge).
        expect(fake.generatedFromPrompts.length, greaterThanOrEqualTo(3));
        expect(fake.streamedFromPrompts, hasLength(1));
        expect(fake.streamedFromPrompts.first, contains('<today_note>'));
        expect(fake.streamedFromPrompts.first, contains('CHUNK-MERGED TODAY'));
        expect(buf.toString().trim(), equals('PRIOR-MERGED FINAL'));
      },
    );
  });

  group('NoteGenerationService progress reporting', () {
    test('notifies listeners with progress status during generation', () async {
      final fake = FakeLlmService();
      final svc = NoteGenerationService(fake);

      final statuses = <String>[];
      svc.addListener(() {
        if (svc.progressStatus.isNotEmpty) statuses.add(svc.progressStatus);
      });

      await svc.generateFromTranscript('x').drain<void>();

      expect(statuses, isNotEmpty);
      expect(statuses.last, equals('Done'));
    });

    test('map-reduce emits per-chunk status', () async {
      final long = _longTranscript();
      final fake = FakeLlmService();
      final svc = NoteGenerationService(fake);

      final statuses = <String>[];
      svc.addListener(() {
        if (svc.progressStatus.isNotEmpty &&
            (statuses.isEmpty || statuses.last != svc.progressStatus)) {
          statuses.add(svc.progressStatus);
        }
      });

      await svc.generateFromTranscript(long).drain<void>();

      expect(
        statuses.any((s) => s.contains('Processing chunk 1 of')),
        isTrue,
        reason: 'statuses: $statuses',
      );
      expect(
        statuses.any((s) => s.contains('Consolidating')),
        isTrue,
      );
    });
  });

  group('generation capture (debug storage)', () {
    test('single-pass run captures prompt and raw output', () async {
      final fake = FakeLlmService()..response = (p) => 'CC: test.';
      final svc = NoteGenerationService(fake);

      await svc.generateFromTranscript('short transcript').drain<void>();

      final capture = svc.lastCapture;
      expect(capture, isNotNull);
      expect(capture!.noteType, 'outpatientFollowup');
      expect(capture.transcript, 'short transcript');
      expect(capture.usedMapReduce, isFalse);
      expect(capture.singlePassPrompt, contains('short transcript'));
      expect(capture.chunkPrompts, isEmpty);
      expect(capture.rawStreamedOutput.trim(), 'CC: test.');
      expect(capture.cancelled, isFalse);
    });

    test('map-reduce run captures every chunk prompt and partial', () async {
      final long = _longTranscript();
      final fake = FakeLlmService()..response = (p) => 'PARTIAL NOTE';
      final svc = NoteGenerationService(fake);

      await svc.generateFromTranscript(long).drain<void>();

      final capture = svc.lastCapture!;
      expect(capture.usedMapReduce, isTrue);
      expect(capture.chunkPrompts.length, greaterThan(1));
      expect(capture.chunkPartials.length, capture.chunkPrompts.length);
      expect(capture.chunkPartials.first, 'PARTIAL NOTE');
      expect(capture.mergePrompt, isNotNull);
      expect(capture.rawStreamedOutput.trim(), 'PARTIAL NOTE');
    });

    test('prior-merge run captures todayNote and the merge prompt', () async {
      final fake = FakeLlmService()..response = (p) => 'MERGED';
      final svc = NoteGenerationService(fake);

      await svc
          .generateFromTranscript('short', previousNote: 'PRIOR NOTE')
          .drain<void>();

      final capture = svc.lastCapture!;
      expect(capture.previousNote, 'PRIOR NOTE');
      expect(capture.todayNote, 'MERGED');
      expect(capture.priorMergePrompt, contains('PRIOR NOTE'));
      expect(capture.rawStreamedOutput.trim(), 'MERGED');
    });
  });
}
