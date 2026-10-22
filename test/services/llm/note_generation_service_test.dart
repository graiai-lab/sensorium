import 'dart:convert';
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
          .generateFromTranscript(
            'DOCTOR hi\n\nPATIENT hello',
            noteType: NoteType.outpatientFollowup,
          )
          .drain<void>();
      final key = MultipassJournal.keyFor(
        noteType: 'outpatientFollowup',
        transcript: 'DOCTOR hi\n\nPATIENT hello',
        previousNote: null,
        asks: await multipassAsksFor(NoteType.outpatientFollowup),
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
          asks: await multipassAsksFor(NoteType.outpatientFollowup),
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
        await svc
            .generateFromTranscript(
              transcript,
              noteType: NoteType.outpatientFollowup,
            )
            .forEach(streamed.write);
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

    test(
      'turns journaled under different asks are not resumed',
      () async {
        // take_t14 2026-10-21: after the A&P ask changed, a run replayed
        // five turns journaled under the old asks, by another engine.
        const transcript = 'DOCTOR hi\n\nPATIENT hello';
        final asks = await multipassAsksFor(NoteType.outpatientFollowup);
        final oldKey = MultipassJournal.keyFor(
          noteType: 'outpatientFollowup',
          transcript: transcript,
          previousNote: null,
          asks: [...asks.take(asks.length - 1), '${asks.last} Changed.'],
        );
        final old = MultipassJournal(root: dir, key: oldKey);
        await old.append(chunk: 0, section: 'Interval History', text: '* x');
        await old.append(chunk: 0, section: 'Histories', text: '* y');
        final fake = FakeLlmService()..turnReply = (i, a) => '* fresh';
        final svc = NoteGenerationService(
          fake,
          journalDirProvider: () async => dir,
          holdForeground: () async {},
          releaseForeground: () async {},
        );
        await svc
            .generateFromTranscript(
              transcript,
              noteType: NoteType.outpatientFollowup,
            )
            .drain<void>();
        expect(
          svc.lastCapture!.multipassTurns.where((t) => t.resumed),
          isEmpty,
        );
        expect(fake.conversationAsks, hasLength(8));
        expect(svc.finalNote, isNot(contains('* x')));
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
      await svc
          .generateFromTranscript('t', noteType: NoteType.outpatientFollowup)
          .drain<void>();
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
          journalDirProvider: journalDir,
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

    test('released when the engine is unusable', () async {
      // It used to assert a thrown StateError. Multipass does not throw: a
      // failed run is CAPTURED (multipassError) and the stream ends empty,
      // which the multipass group asserts separately. What matters here is
      // that the hold is still released, and that is what this now checks.
      final events = <String>[];
      final fake = FakeLlmService()..haveModel = false;
      final svc = NoteGenerationService(
        fake,
        journalDirProvider: journalDir,
        holdForeground: () async => events.add('hold'),
        releaseForeground: () async => events.add('release'),
      );
      await svc
          .generateFromTranscript(
            'short transcript',
            noteType: NoteType.consultSpecialty,
          )
          .drain<void>();
      expect(events, ['hold', 'release']);
      expect(svc.lastCapture!.multipassError, 'model not loaded');
    });

    test('a hold that fails does not stop the note', () async {
      final fake = FakeLlmService();
      final svc = NoteGenerationService(
        fake,
        journalDirProvider: journalDir,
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
      expect(buf.toString(), isNotEmpty);
      expect(svc.lastCapture!.multipassError, isNull);
    });
  });

  // The 'single-pass, no prior', 'single-pass with prior' and 'map-reduce'
  // groups were here. All three tested paths deleted on 2026-10-06, when
  // every note type moved to multipass: a whole note from one prompt, and
  // splitting a long transcript into partial notes to merge. What replaced
  // them is the multipass group below, which covers the short-transcript,
  // long-transcript-chunked and with-prior cases on the path that runs.
  //
  // One assertion from them is kept in the multipass group rather than
  // dropped: that a prior note still streams through the prior-merge stage,
  // which is the only part of the old prior path that survived.

  group('NoteGenerationService progress reporting', () {
    test('notifies listeners with progress status during generation', () async {
      final fake = FakeLlmService();
      final svc = NoteGenerationService(fake, journalDirProvider: journalDir);

      final statuses = <String>[];
      svc.addListener(() {
        if (svc.progressStatus.isNotEmpty) statuses.add(svc.progressStatus);
      });

      await svc
          .generateFromTranscript('x', noteType: NoteType.outpatientFollowup)
          .drain<void>();

      expect(statuses, isNotEmpty);
      expect(statuses.last, equals('Done'));
    });

    // 'map-reduce emits per-chunk status' removed 2026-10-06 with the
    // map-reduce path. Multipass reports progress per TURN, which the
    // multipass group covers.
  });

  group('generation capture (debug storage)', () {
    // 'single-pass run captures prompt and raw output' removed
    // 2026-10-06: there is no single-pass run. The multipass group's
    // 'capture round-trips through JSON' covers capture now.

    // 'map-reduce run captures every chunk prompt and partial' removed
    // 2026-10-06 with the path. capture.chunkPrompts and chunkPartials
    // stay on PipelineCapture so stored captures from before today
    // still parse.

    // 'prior-merge run captures todayNote and the merge prompt' removed
    // 2026-10-06: it drove the prior path through a SINGLE call. The
    // multipass group's 'with a prior note' test covers the prior-merge
    // stage on the path that runs.
  });

  group('multipass (outpatient follow-up)', () {
    test(
      'short transcript: one conversation, eight asks, live stream',
      () async {
        final fake = FakeLlmService();
        final svc = NoteGenerationService(fake, journalDirProvider: journalDir);

        final buf = StringBuffer();
        await svc
            .generateFromTranscript(
              'DOCTOR hello\n\nPATIENT hi',
              noteType: NoteType.outpatientFollowup,
            )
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
      await svc
          .generateFromTranscript(long, noteType: NoteType.outpatientFollowup)
          .forEach(items.add);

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
          .generateFromTranscript(
            't',
            previousNote: 'PRIOR',
            noteType: NoteType.outpatientFollowup,
          )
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
      await svc
          .generateFromTranscript('t', noteType: NoteType.outpatientFollowup)
          .forEach(items.add);

      expect(fake.conversationAsks, isEmpty);
      expect(items, isEmpty);
      expect(svc.finalNote, '');
      expect(svc.lastCapture!.multipassError, 'model not loaded');
    });

    test('capture round-trips through JSON', () async {
      final fake = FakeLlmService();
      final svc = NoteGenerationService(fake, journalDirProvider: journalDir);
      await svc
          .generateFromTranscript('t', noteType: NoteType.outpatientFollowup)
          .drain<void>();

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

  group('multipass, every note type', () {
    // The follow-up group above was the only coverage until 2026-10-15;
    // these run the same path for each type from its own turn file.
    for (final type in NoteType.values) {
      final spec =
          jsonDecode(
                File('assets/note_types/${type.name}.json').readAsStringSync(),
              )
              as Map<String, dynamic>;
      final turns = (spec['turns']! as List).cast<Map<String, dynamic>>();
      final grouped = ((spec['grouped'] as List?) ?? const []).cast<String>();
      final sections = [for (final t in turns) t['section'] as String];

      test('${type.name}: one ask per turn, sections in turn order', () async {
        final fake = FakeLlmService();
        final svc = NoteGenerationService(fake, journalDirProvider: journalDir);
        final buf = StringBuffer();
        await svc
            .generateFromTranscript(
              'DOCTOR hi\n\nPATIENT hello',
              noteType: type,
            )
            .forEach(buf.write);

        expect(fake.conversationAsks, hasLength(turns.length));
        expect(svc.lastCapture!.noteType, type.name);
        final firstLive = sections.firstWhere((s) => !grouped.contains(s));
        expect(buf.toString(), startsWith('## $firstLive\n'));
        var at = -1;
        for (final s in sections.where((s) => !grouped.contains(s))) {
          final i = svc.finalNote!.indexOf('## $s\n');
          expect(i, greaterThan(at), reason: '${type.name}: ## $s');
          at = i;
        }
      });

      test(
        '${type.name}: a heading the model repeats is not shown twice live',
        () async {
          // take12 (2026-10-15): the model opened 5 of 8 admission answers
          // with the heading the live view had already written.
          final fake = FakeLlmService()
            ..turnReply = (i, ask) =>
                '## ${sections[i % sections.length]}\n* fact $i';
          final svc = NoteGenerationService(
            fake,
            journalDirProvider: journalDir,
          );
          final buf = StringBuffer();
          await svc
              .generateFromTranscript('t', noteType: type)
              .forEach(buf.write);
          final live = buf.toString();
          for (final s in sections.where((s) => !grouped.contains(s))) {
            expect(
              RegExp(
                '^## ${RegExp.escape(s)}\$',
                multiLine: true,
              ).allMatches(live).length,
              1,
              reason: '${type.name}: ## $s on screen',
            );
          }
        },
      );
    }
  });
}
