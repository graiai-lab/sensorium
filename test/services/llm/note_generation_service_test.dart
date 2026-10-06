import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/models/pipeline_capture.dart';
import 'package:sensorium/services/llm/llm_service.dart';
import 'package:sensorium/services/llm/model_manager.dart';
import 'package:sensorium/services/llm/multipass_journal.dart';
import 'package:sensorium/services/llm/multipass_note.dart';
import 'package:sensorium/services/llm/note_generation_service.dart';

/// A scripted multi-turn conversation for the multipass path: records every
/// ask and answers `turn N` (or whatever [reply] returns) as a few tokens.
class FakeConversation implements LlmConversation {
  FakeConversation(this.asks, this.reply);
  final List<String> asks;
  final String Function(int turn, String ask) reply;

  @override
  Future<TurnResult> ask(
    String text, {
    void Function(String token)? onToken,
  }) async {
    final i = asks.length;
    asks.add(text);
    final r = reply(i, text);
    for (final t in r.split(' ')) {
      onToken?.call('$t ');
    }
    return TurnResult(
      text: r,
      looped: false,
      cancelled: false,
      tokens: r.split(' ').length,
      elapsedMs: 1,
    );
  }

  final List<({String role, String text})> seeded = [];

  @override
  Future<bool> seedHistory(List<({String role, String text})> turns) async {
    seeded.addAll(turns);
    return true;
  }

  @override
  Future<void> close() async {}
}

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

  /// Every ask sent through [openConversation], across conversations.
  final List<String> conversationAsks = [];

  /// Reply for the multipass turns. Override in tests.
  String Function(int turn, String ask) turnReply = (i, a) => 'turn $i';

  /// False simulates no loaded model: [openConversation] returns null.
  bool haveModel = true;

  @override
  Future<LlmConversation?> openConversation() async =>
      haveModel ? FakeConversation(conversationAsks, turnReply) : null;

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
  // The note types are bundled assets; loading one needs the binding.
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory journalRoot;
  Future<Directory> journalDir() async => journalRoot;
  setUp(() async {
    journalRoot = await Directory.systemTemp.createTemp('notegen_journal_');
  });
  tearDown(() async {
    await journalRoot.delete(recursive: true);
  });

  group('generation journal (PLAN.md 16.5d)', () {
    late Directory dir;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('notegen_journal_');
    });
    tearDown(() async {
      await dir.delete(recursive: true);
    });

    test('a multipass run is journaled under the key of its inputs', () async {
      final fake = FakeLlmService()..turnReply = (i, a) => '* fact';
      final svc = NoteGenerationService(
        fake,
        journalDirProvider: () async => dir,
        holdForeground: () async {},
        releaseForeground: () async {},
      );
      await svc
          .generateFromTranscript('DOCTOR hi\n\nPATIENT hello')
          .drain<void>();
      final key = MultipassJournal.keyFor(
        noteType: 'outpatientFollowup',
        transcript: 'DOCTOR hi\n\nPATIENT hello',
        previousNote: null,
      );
      final turns = await MultipassJournal(root: dir, key: key).load();
      expect(turns, hasLength(8));
      expect(svc.lastCapture!.multipassTurns.where((t) => t.resumed), isEmpty);
    });

    test(
      'a second run after a kill resumes from the journal, silently',
      () async {
        const transcript = 'DOCTOR hi\n\nPATIENT hello';
        final key = MultipassJournal.keyFor(
          noteType: 'outpatientFollowup',
          transcript: transcript,
          previousNote: null,
        );
        final j = MultipassJournal(root: dir, key: key);
        await j.append(chunk: 0, section: 'Interval History', text: '* before');
        await j.append(chunk: 0, section: 'Histories', text: '## PMH\n* old');
        final fake = FakeLlmService()..turnReply = (i, a) => '* after';
        final svc = NoteGenerationService(
          fake,
          journalDirProvider: () async => dir,
          holdForeground: () async {},
          releaseForeground: () async {},
        );
        final streamed = StringBuffer();
        await svc.generateFromTranscript(transcript).forEach(streamed.write);
        final turns = svc.lastCapture!.multipassTurns;
        expect(turns.where((t) => t.resumed), hasLength(2));
        expect(fake.conversationAsks, hasLength(6));
        expect(svc.finalNote, contains('* before'));
        expect(svc.finalNote, contains('* after'));
        // Resumed runs do not stream turn by turn: the note arrives whole.
        expect(streamed.toString(), svc.finalNote);
        expect(await j.load(), hasLength(8));
      },
    );

    test("discardJournal removes the run's journal", () async {
      final fake = FakeLlmService()..turnReply = (i, a) => '* fact';
      final svc = NoteGenerationService(
        fake,
        journalDirProvider: () async => dir,
        holdForeground: () async {},
        releaseForeground: () async {},
      );
      await svc.generateFromTranscript('t').drain<void>();
      expect(dir.listSync().whereType<File>(), hasLength(1));
      await svc.discardJournal();
      expect(dir.listSync().whereType<File>(), isEmpty);
    });
  });

  group('foreground hold (PLAN.md 16.2)', () {
    test(
      'held before the first token and released when the note is done',
      () async {
        final events = <String>[];
        final fake = FakeLlmService()..response = (p) => 'CC: test.';
        final svc = NoteGenerationService(
          fake,
          holdForeground: () async => events.add('hold'),
          releaseForeground: () async => events.add('release'),
        );
        await svc
            .generateFromTranscript(
              'short transcript',
              noteType: NoteType.consultSpecialty,
            )
            .forEach((_) => events.add('token'));
        expect(events.first, 'hold');
        expect(events.last, 'release');
        expect(events.where((e) => e == 'hold'), hasLength(1));
        expect(events.where((e) => e == 'release'), hasLength(1));
        expect(events, contains('token'));
      },
    );

    test('released when generation throws', () async {
      final events = <String>[];
      final fake = FakeLlmService()
        ..response = (p) => throw StateError('engine died');
      final svc = NoteGenerationService(
        fake,
        holdForeground: () async => events.add('hold'),
        releaseForeground: () async => events.add('release'),
      );
      await expectLater(
        svc
            .generateFromTranscript(
              'short transcript',
              noteType: NoteType.consultSpecialty,
            )
            .drain<void>(),
        throwsStateError,
      );
      expect(events, ['hold', 'release']);
    });

    test('a hold that fails does not stop the note', () async {
      final fake = FakeLlmService()..response = (p) => 'CC: test.';
      final svc = NoteGenerationService(
        fake,
        holdForeground: () async => throw StateError('no service'),
        releaseForeground: () async {},
      );
      final buf = StringBuffer();
      await svc
          .generateFromTranscript(
            'short transcript',
            noteType: NoteType.consultSpecialty,
          )
          .forEach(buf.write);
      expect(buf.toString().trim(), 'CC: test.');
    });
  });

  group('single-pass, no prior', () {
    test('short transcript routes to single-pass, streams to output', () async {
      final fake = FakeLlmService()..response = (p) => 'CC: test. HPI: brief.';
      final svc = NoteGenerationService(fake, journalDirProvider: journalDir);

      final buf = StringBuffer();
      await svc
          .generateFromTranscript(
            'short transcript',
            noteType: NoteType.consultSpecialty,
          )
          .forEach(buf.write);

      expect(fake.streamedFromPrompts, hasLength(1));
      expect(fake.generatedFromPrompts, isEmpty);
      expect(fake.streamedFromPrompts.first, contains('short transcript'));
      expect(
        fake.streamedFromPrompts.first,
        contains('specialty consultation note'),
      );
      expect(buf.toString().trim(), equals('CC: test. HPI: brief.'));
      expect(svc.currentOutput.trim(), equals('CC: test. HPI: brief.'));
    });

    test('uses note type specified', () async {
      // consultSpecialty, not erInitial: the ER note is multipass since
      // 2026-10-06, so its single-call prompt is built and never streamed.
      final fake = FakeLlmService();
      final svc = NoteGenerationService(fake, journalDirProvider: journalDir);

      await svc
          .generateFromTranscript('x', noteType: NoteType.consultSpecialty)
          .drain<void>();

      expect(
        fake.streamedFromPrompts.first,
        contains('specialty consultation note'),
      );
    });

    test('admission H&P takes the multipass path, not a single call', () async {
      // Measured 2026-09-22 on 40 admission conversations: the multipass
      // turns scored 0.885 against this prompt's 0.836, so admissionHp
      // stopped being a single-call type.
      final fake = FakeLlmService();
      final svc = NoteGenerationService(fake, journalDirProvider: journalDir);

      await svc
          .generateFromTranscript('x', noteType: NoteType.admissionHp)
          .drain<void>();

      expect(fake.streamedFromPrompts, isEmpty);
      expect(NoteGenerationService.usesMultipass(NoteType.admissionHp), isTrue);
    });

    test(
      'each single-call note type produces a distinct prompt shape',
      () async {
        // Only consultSpecialty still goes through the single call. The
        // other four are multipass since 2026-10-06, so their prompts are
        // built but never streamed, and asserting on streamedFromPrompts
        // for them would assert nothing. Their wording is covered by the
        // note_types/*.json parity test instead.
        for (final entry in {
          NoteType.consultSpecialty: 'specialty consultation note',
        }.entries) {
          final fake = FakeLlmService();
          final svc = NoteGenerationService(
            fake,
            journalDirProvider: journalDir,
          );
          await svc
              .generateFromTranscript('x', noteType: entry.key)
              .drain<void>();
          expect(
            fake.streamedFromPrompts.first,
            contains(entry.value),
            reason:
                'Note type ${entry.key} should use fragment "${entry.value}"',
          );
        }
      },
    );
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
      final svc = NoteGenerationService(fake, journalDirProvider: journalDir);

      final buf = StringBuffer();
      await svc
          .generateFromTranscript(
            'transcript',
            previousNote: 'prior note content',
            noteType: NoteType.consultSpecialty,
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
      final svc = NoteGenerationService(fake, journalDirProvider: journalDir);

      await svc
          .generateFromTranscript(
            'x',
            previousNote: '   ',
            noteType: NoteType.consultSpecialty,
          )
          .drain<void>();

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
      final svc = NoteGenerationService(fake, journalDirProvider: journalDir);

      final buf = StringBuffer();
      await svc
          .generateFromTranscript(long, noteType: NoteType.consultSpecialty)
          .forEach(buf.write);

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
        final svc = NoteGenerationService(fake, journalDirProvider: journalDir);

        final buf = StringBuffer();
        await svc
            .generateFromTranscript(
              long,
              previousNote: 'prior note',
              noteType: NoteType.consultSpecialty,
            )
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
      final svc = NoteGenerationService(fake, journalDirProvider: journalDir);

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
      final svc = NoteGenerationService(fake, journalDirProvider: journalDir);

      final statuses = <String>[];
      svc.addListener(() {
        if (svc.progressStatus.isNotEmpty &&
            (statuses.isEmpty || statuses.last != svc.progressStatus)) {
          statuses.add(svc.progressStatus);
        }
      });

      await svc
          .generateFromTranscript(long, noteType: NoteType.consultSpecialty)
          .drain<void>();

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
      final svc = NoteGenerationService(fake, journalDirProvider: journalDir);

      await svc
          .generateFromTranscript(
            'short transcript',
            noteType: NoteType.consultSpecialty,
          )
          .drain<void>();

      final capture = svc.lastCapture;
      expect(capture, isNotNull);
      expect(capture!.noteType, 'consultSpecialty');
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
      final svc = NoteGenerationService(fake, journalDirProvider: journalDir);

      await svc
          .generateFromTranscript(long, noteType: NoteType.consultSpecialty)
          .drain<void>();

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
      final svc = NoteGenerationService(fake, journalDirProvider: journalDir);

      await svc
          .generateFromTranscript(
            'short',
            previousNote: 'PRIOR NOTE',
            noteType: NoteType.consultSpecialty,
          )
          .drain<void>();

      final capture = svc.lastCapture!;
      expect(capture.previousNote, 'PRIOR NOTE');
      expect(capture.todayNote, 'MERGED');
      expect(capture.priorMergePrompt, contains('PRIOR NOTE'));
      expect(capture.rawStreamedOutput.trim(), 'MERGED');
    });
  });

  group('multipass (outpatient follow-up)', () {
    test(
      'short transcript: one conversation, eight asks, live stream',
      () async {
        final fake = FakeLlmService();
        final svc = NoteGenerationService(fake, journalDirProvider: journalDir);

        final buf = StringBuffer();
        await svc
            .generateFromTranscript('DOCTOR hello\n\nPATIENT hi')
            .forEach(buf.write);

        expect(fake.streamedFromPrompts, isEmpty);
        expect(fake.generatedFromPrompts, isEmpty);
        expect(fake.conversationAsks, hasLength(8));
        expect(fake.conversationAsks.first, startsWith('DOCTOR hello'));
        expect(fake.conversationAsks[1], isNot(contains('DOCTOR hello')));

        // The live stream carries headings and tokens as they arrive.
        final streamed = buf.toString();
        expect(streamed, startsWith('## Interval History\nturn 0 '));
        expect(streamed, contains('\n\n## Medications\nturn 2 '));
        // Grouped Histories gets no heading of its own.
        expect(streamed, isNot(contains('## Histories')));

        // The assembled note is the one to keep, and currentOutput matches it.
        expect(svc.finalNote, isNotNull);
        expect(
          svc.finalNote,
          startsWith('## Interval History\nturn 0\n\nturn 1'),
        );
        expect(svc.finalNote, endsWith('## Reason for Visit\nturn 7'));
        expect(svc.currentOutput, svc.finalNote);
        expect(svc.progressStatus, 'Done');

        final capture = svc.lastCapture!;
        expect(capture.usedMultipass, isTrue);
        expect(capture.usedMapReduce, isFalse);
        expect(capture.multipassTurns, hasLength(8));
        expect(capture.multipassTurns[1].variant, 'g1');
        expect(capture.chunkChars, ['DOCTOR hello\n\nPATIENT hi'.length]);
        expect(capture.multipassLoops, isEmpty);
        expect(capture.multipassError, isNull);
      },
    );

    test('long transcript: chunks run silently, note emitted once', () async {
      final long = _longTranscript();
      final chunks = multipassChunks(long).length;
      expect(chunks, greaterThan(1));
      final fake = FakeLlmService();
      final svc = NoteGenerationService(fake, journalDirProvider: journalDir);

      final items = <String>[];
      await svc.generateFromTranscript(long).forEach(items.add);

      expect(fake.conversationAsks, hasLength(8 * chunks));
      expect(items, hasLength(1));
      expect(items.single, svc.finalNote);
      // The fake numbers asks across conversations: chunk 2 opens at 8.
      expect(svc.finalNote, contains('## Interval History\nturn 0\nturn 8'));
      expect(svc.lastCapture!.chunkChars, hasLength(chunks));
      expect(svc.lastCapture!.multipassTurns, hasLength(8 * chunks));
    });

    test('with a prior note: multipass silent, prior-merge streams', () async {
      final fake = FakeLlmService()..response = (p) => 'PRIOR-MERGED';
      final svc = NoteGenerationService(fake, journalDirProvider: journalDir);

      final buf = StringBuffer();
      await svc
          .generateFromTranscript('t', previousNote: 'PRIOR')
          .forEach(buf.write);

      expect(fake.conversationAsks, hasLength(8));
      expect(fake.streamedFromPrompts, hasLength(1));
      expect(fake.streamedFromPrompts.first, contains('<today_note>'));
      expect(fake.streamedFromPrompts.first, contains('## Reason for Visit'));
      expect(buf.toString().trim(), 'PRIOR-MERGED');
      expect(svc.finalNote, isNull);
      expect(
        svc.lastCapture!.todayNote,
        startsWith('## Interval History\nturn 0'),
      );
    });

    test('no model loaded: the error is captured, nothing streams', () async {
      final fake = FakeLlmService()..haveModel = false;
      final svc = NoteGenerationService(fake, journalDirProvider: journalDir);

      final items = <String>[];
      await svc.generateFromTranscript('t').forEach(items.add);

      expect(fake.conversationAsks, isEmpty);
      expect(items, isEmpty);
      expect(svc.finalNote, '');
      expect(svc.lastCapture!.multipassError, 'model not loaded');
    });

    test('capture round-trips through JSON', () async {
      final fake = FakeLlmService();
      final svc = NoteGenerationService(fake, journalDirProvider: journalDir);
      await svc.generateFromTranscript('t').drain<void>();

      final back = NoteGenerationCapture.fromJson(svc.lastCapture!.toJson());
      expect(back.usedMultipass, isTrue);
      expect(back.multipassTurns, hasLength(8));
      expect(back.multipassTurns[7].section, 'Reason for Visit');
      expect(back.multipassTurns[7].output, 'turn 7');
      expect(back.chunkChars, [1]);
      expect(back.multipassLoops, isEmpty);
      expect(back.multipassError, isNull);
    });
  });
}
