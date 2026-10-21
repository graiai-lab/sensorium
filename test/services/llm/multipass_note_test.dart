import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/services/llm/llm_service.dart';
import 'package:sensorium/services/llm/multipass_journal.dart';
import 'package:sensorium/services/llm/multipass_note.dart';
import 'package:sensorium/services/llm/note_generation_service.dart';
import 'package:sensorium/services/llm/section_probes.dart';

/// A scripted conversation: answers each ask from [replies] in order and
/// records every message it was sent.
class _FakeConversation implements LlmConversation {
  _FakeConversation(this.replies, this.log, {this.loopOn, this.errorOn});
  final List<String> replies;
  final List<String> log;
  final String? loopOn;
  final String? errorOn;
  var _i = 0;
  bool closed = false;

  @override
  Future<TurnResult> ask(
    String text, {
    void Function(String token)? onToken,
  }) async {
    log.add(text);
    final reply = replies[_i++ % replies.length];
    for (final t in reply.split(' ')) {
      onToken?.call('$t ');
    }
    final section = text.split('\n').last;
    final looped = loopOn != null && section.contains(loopOn!);
    return TurnResult(
      text: reply,
      rawText: looped ? '$reply $reply $reply' : null,
      looped: looped,
      cancelled: false,
      tokens: reply.split(' ').length,
      elapsedMs: 1,
      error: errorOn != null && section.contains(errorOn!) ? 'boom' : null,
    );
  }

  final List<({String role, String text})> seeded = [];

  @override
  Future<bool> seedHistory(List<({String role, String text})> turns) async {
    seeded.addAll(turns);
    return true;
  }

  @override
  Future<void> close() async => closed = true;
}

Map<String, String> _sections(Map<String, dynamic> j) =>
    j.map((k, v) => MapEntry(k, v as String));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  _admissionTurns();
  _admissionHpiAsk();
  _headingsOnce();
  group('turn order', () {
    test('the eight probes resolve, in the measured order', () async {
      final probes = await multipassProbesFor(NoteType.outpatientFollowup);
      expect(probes.map((p) => p.section), [
        'Interval History',
        'Histories',
        'Medications',
        'Review of Systems',
        'Physical Exam',
        'Data',
        'Assessment and Plan',
        'Reason for Visit',
      ]);
      expect(probes.map((p) => p.variant), [
        'h1',
        'g1',
        'm5',
        'm8',
        'm9',
        'm10',
        'm3',
        'm1c',
      ]);
      for (final p in probes) {
        expect(p.instruction.trim(), isNotEmpty);
      }
    });

    test('transcript rides on the first turn only', () {
      expect(
        turnMessage(index: 0, transcript: 'T', instruction: 'I'),
        'T\n\nI',
      );
      expect(turnMessage(index: 3, transcript: 'T', instruction: 'I'), 'I');
    });
  });

  group('sumSection (split_sum.py port)', () {
    test('placeholder dropped when another chunk has content', () {
      expect(sumSection(['[NOT MENTIONED]', '* a\n* b']), '* a\n* b');
      expect(sumSection(['* a', '[NOT MENTIONED]', '* b']), '* a\n* b');
    });

    test('placeholder kept once when every chunk is empty', () {
      expect(
        sumSection(['[NOT MENTIONED]', '[NOT MENTIONED]']),
        '[NOT MENTIONED]',
      );
      expect(sumSection(['', '  ']), '');
      expect(sumSection([]), '');
    });

    test('a self-written heading is stripped, mid-section too', () {
      expect(
        sumSection(['## Data\n* x', '## Data\n[NOT MENTIONED]', '* y']),
        '* x\n* y',
      );
    });

    test('grouped bodies merge by sub-heading in first-seen order', () {
      const a =
          '## Past Medical History\n* htn\n\n'
          '## Social History\n[NOT MENTIONED]';
      const b =
          '## Past Medical History\n* dm\n\n'
          '## Social History\n* smokes\n\n'
          '## Family History\n[NOT MENTIONED]';
      expect(
        sumSection([a, b], grouped: true),
        '## Past Medical History\n* htn\n* dm\n\n'
        '## Social History\n* smokes\n\n'
        '## Family History\n[NOT MENTIONED]',
      );
    });
  });

  group('sumChunks / renderMultipass', () {
    test('one chunk keeps its content, trimmed, not the same map', () {
      // It no longer passes through: one chunk goes through sumSection so a
      // heading the model wrote itself is stripped once (2026-09-22).
      final one = {'Interval History': ' * a \n', 'Data': '[NOT MENTIONED]'};
      final out = sumChunks([one]);
      expect(identical(out, one), isFalse);
      expect(out['Interval History'], '* a');
      expect(out['Data'], '[NOT MENTIONED]');
      expect(out.keys.toList(), ['Interval History', 'Data']);
    });

    test('render prepends headings, grouped bare, empty skipped', () {
      final note = renderMultipass(
        {
          'Interval History': '* a\n',
          'Histories': '## Past Medical History\n* htn',
          'Data': '',
        },
        ['Interval History', 'Histories', 'Data'],
      );
      expect(
        note,
        '## Interval History\n* a\n\n## Past Medical History\n* htn',
      );
    });

    for (final id in ['va_C737', 'va_F017', 'va_Q228']) {
      test('parity with the harness split2 row $id', () async {
        final j =
            jsonDecode(
                  File(
                    'test/fixtures/multipass_split/$id.json',
                  ).readAsStringSync(),
                )
                as Map<String, dynamic>;
        final chunks = (j['chunks'] as List<dynamic>)
            .map((c) => _sections(c as Map<String, dynamic>))
            .toList();
        final summed = sumChunks(chunks);
        expect(summed, _sections(j['sections'] as Map<String, dynamic>));
        final order = (await multipassProbesFor(
          NoteType.outpatientFollowup,
        )).map((p) => p.section).toList();
        expect(renderMultipass(summed, order), j['output']);
      });
    }
  });

  group('MultipassRunner', () {
    late List<SectionProbe> probes;
    setUpAll(() async {
      probes = await multipassProbesFor(NoteType.outpatientFollowup);
    });

    test(
      'one chunk: eight asks, transcript on the first, note rendered',
      () async {
        final log = <String>[];
        final replies = List.generate(8, (i) => 'reply $i');
        _FakeConversation? conv;
        final runner = MultipassRunner(
          open: () async => conv = _FakeConversation(replies, log),
          probes: probes,
        );
        final starts = <String>[];
        final tokens = StringBuffer();
        final r = await runner.run(
          'DOCTOR hello\n\nPATIENT hi',
          onTurnStart: (c, n, s) => starts.add('$c/$n $s'),
          onToken: (c, s, t) => tokens.write(t),
        );
        expect(log, hasLength(8));
        expect(log.first, startsWith('DOCTOR hello\n\nPATIENT hi\n\n'));
        expect(log.first, endsWith(probes.first.instruction));
        for (var j = 1; j < 8; j++) {
          expect(log[j], probes[j].instruction);
        }
        expect(starts.first, '0/1 Interval History');
        expect(starts.last, '0/1 Reason for Visit');
        expect(r.chunks, hasLength(1));
        expect(r.sections['Reason for Visit'], 'reply 7');
        expect(r.note, startsWith('## Interval History\nreply 0\n\nreply 1'));
        expect(r.note, endsWith('## Reason for Visit\nreply 7'));
        expect(r.turns, hasLength(8));
        expect(r.turns[1].variant, 'g1');
        expect(r.loops, isEmpty);
        expect(r.error, isNull);
        expect(r.cancelled, isFalse);
        expect(conv!.closed, isTrue);
        expect(tokens.toString(), contains('reply 3 '));
      },
    );

    test(
      'two chunks: two conversations, sections summed, loops tagged',
      () async {
        final log = <String>[];
        final runner = MultipassRunner(
          open: () async => _FakeConversation(
            ['* x', '[NOT MENTIONED]', '* m'],
            log,
            loopOn: 'Medications',
          ),
          probes: probes,
          split: (t) => t.split('|'),
        );
        final r = await runner.run('first half|second half');
        expect(log, hasLength(16));
        expect(log[0], startsWith('first half\n\n'));
        expect(log[8], startsWith('second half\n\n'));
        expect(r.chunks, ['first half', 'second half']);
        expect(r.chunkSections, hasLength(2));
        // Each turn cycles x / NOT MENTIONED / m, so the summed sections are
        // the split_sum rules applied twice over.
        expect(r.sections['Interval History'], '* x\n* x');
        expect(r.sections['Histories'], '[NOT MENTIONED]');
        expect(r.sections['Medications'], '* m\n* m');
        expect(r.loops, ['chunk 1 Medications', 'chunk 2 Medications']);
        expect(r.turns.where((t) => t.chunk == 1), hasLength(8));
      },
    );

    group('journal and resume (16.5c)', () {
      late Directory dir;
      setUp(() async {
        dir = await Directory.systemTemp.createTemp('runner_journal_');
      });
      tearDown(() async {
        await dir.delete(recursive: true);
      });

      test('every finished turn is journaled as it lands', () async {
        final journal = MultipassJournal(root: dir, key: 'j');
        final runner = MultipassRunner(
          open: () async => _FakeConversation(
            ['reply', '* l'],
            <String>[],
            loopOn: 'Medications',
          ),
          probes: probes,
        );
        await runner.run('T', journal: journal);
        final turns = await journal.load();
        expect(turns, hasLength(8));
        expect(turns.first.section, 'Interval History');
        expect(turns[2].section, 'Medications');
        // The looped turn keeps its raw text beside the trimmed one.
        expect(turns[2].raw, isNotNull);
        expect(turns.first.raw, isNull);
      });

      test(
        'resume: journaled turns are not asked, history is seeded',
        () async {
          final journal = MultipassJournal(root: dir, key: 'j');
          await journal.append(
            chunk: 0,
            section: 'Interval History',
            text: 'ih',
          );
          await journal.append(
            chunk: 0,
            section: 'Histories',
            text: 'hist',
            raw: 'hist hist hist',
          );
          await journal.append(chunk: 0, section: 'Medications', text: 'meds');
          final log = <String>[];
          _FakeConversation? conv;
          final runner = MultipassRunner(
            open: () async => conv = _FakeConversation(['r'], log),
            probes: probes,
          );
          final r = await runner.run('T', journal: journal);
          // Five asks, from Review of Systems on.
          expect(log, hasLength(5));
          expect(log.first, probes[3].instruction);
          // The seed is the three completed turns, user then assistant, with
          // the transcript on the first user turn and RAW text where kept.
          expect(conv!.seeded, hasLength(6));
          expect(conv!.seeded[0].role, 'user');
          expect(conv!.seeded[0].text, 'T\n\n${probes[0].instruction}');
          expect(conv!.seeded[1], (role: 'assistant', text: 'ih'));
          expect(conv!.seeded[2].text, probes[1].instruction);
          expect(conv!.seeded[3], (role: 'assistant', text: 'hist hist hist'));
          expect(conv!.seeded[5], (role: 'assistant', text: 'meds'));
          // The note carries the journaled sections and the new ones.
          expect(r.sections['Interval History'], 'ih');
          expect(r.sections['Histories'], 'hist');
          expect(r.sections['Review of Systems'], 'r');
          expect(r.turns, hasLength(8));
          expect(r.turns.take(3).every((t) => t.resumed), isTrue);
          expect(r.turns[3].resumed, isFalse);
          // The journal now holds all eight.
          expect(await journal.load(), hasLength(8));
        },
      );

      test('resume: a fully journaled chunk opens no conversation', () async {
        final journal = MultipassJournal(root: dir, key: 'j');
        for (final p in probes) {
          await journal.append(chunk: 0, section: p.section, text: 'c0');
        }
        await journal.append(chunk: 1, section: 'Interval History', text: 'c1');
        var opened = 0;
        final log = <String>[];
        _FakeConversation? conv;
        final runner = MultipassRunner(
          open: () async {
            opened++;
            return conv = _FakeConversation(['r'], log);
          },
          probes: probes,
          split: (t) => t.split('|'),
        );
        final r = await runner.run('a|b', journal: journal);
        expect(opened, 1);
        expect(log, hasLength(7));
        expect(conv!.seeded, hasLength(2));
        expect(conv!.seeded[0].text, 'b\n\n${probes[0].instruction}');
        expect(r.chunkSections[0]['Reason for Visit'], 'c0');
        expect(r.chunkSections[1]['Interval History'], 'c1');
        expect(r.chunkSections[1]['Histories'], 'r');
      });

      test('resume: everything journaled means no model call at all', () async {
        final journal = MultipassJournal(root: dir, key: 'j');
        for (final p in probes) {
          await journal.append(chunk: 0, section: p.section, text: 'done');
        }
        var opened = 0;
        final runner = MultipassRunner(
          open: () async {
            opened++;
            return null;
          },
          probes: probes,
        );
        final r = await runner.run('T', journal: journal);
        expect(opened, 0);
        expect(r.error, isNull);
        expect(r.sections['Reason for Visit'], 'done');
      });
    });

    test('a failed turn ends its chunk and is reported', () async {
      final runner = MultipassRunner(
        open: () async => _FakeConversation(['ok'], [], errorOn: 'Data'),
        probes: probes,
      );
      final r = await runner.run('t');
      expect(r.error, 'Data: boom');
      expect(r.turns, hasLength(6));
      expect(r.sections.containsKey('Assessment and Plan'), isFalse);
      expect(r.sections['Physical Exam'], 'ok');
    });

    test('a user stop ends the run', () async {
      var asked = 0;
      final runner = MultipassRunner(
        open: () async => _FakeConversation(['ok'], []),
        probes: probes,
      );
      final r = await runner.run(
        't',
        onTurnStart: (a, b, c) => asked++,
        stopRequested: () => asked >= 3,
      );
      expect(r.cancelled, isTrue);
      expect(r.turns, hasLength(3));
    });

    test('no model: error, no turns', () async {
      final runner = MultipassRunner(open: () async => null, probes: probes);
      final r = await runner.run('t');
      expect(r.error, 'model not loaded');
      expect(r.turns, isEmpty);
      expect(r.note, '');
    });
  });
}

void _admissionTurns() {
  group('admission H&P turns', () {
    test('every admission turn resolves to a probe', () async {
      final probes = await multipassProbesFor(NoteType.admissionHp);
      expect(probes, hasLength(8));
      expect(probes.first.section, 'History of Present Illness');
      expect(probes.last.section, 'Reason for Admission');
    });

    test(
      'only the two section names differ from the follow-up turns',
      () async {
        final fu = await multipassProbesFor(NoteType.outpatientFollowup);
        final adm = await multipassProbesFor(NoteType.admissionHp);
        expect(adm.length, fu.length);
        final renamed = <String, String>{};
        for (var i = 0; i < adm.length; i++) {
          if (adm[i].section != fu[i].section) {
            renamed[fu[i].section] = adm[i].section;
          }
        }
        expect(renamed, {
          'Interval History': 'History of Present Illness',
          'Reason for Visit': 'Reason for Admission',
        });
      },
    );

    test(
      'the asks differ only by name, the two measured HPI sentences and '
      'the code-status sentence',
      () async {
        // The History of Present Illness ask adds two sentences. The age
        // one: with the H&P name and without it, the model invented ages
        // (admission40 arm C). The scope one: the HPI carried today's exam,
        // results, plan and code status in 37 of 40 admission notes
        // (admissionHp_hpiscope, adopted 2026-10-16).
        const ageSentence =
            'Do not open with an age or a demographic summary unless the age '
            'was spoken. ';
        const scopeSentences =
            'Write only the story of the illness up to this visit: what '
            'happened, when it started, how it changed, and what was tried '
            "before. Today's examination, today's test results, the "
            'diagnosis, the plan and code status have their own sections, '
            'asked for later; leave them out of this one. ';
        // Assessment and Plan adds one: the note wrote the patient's words,
        // 'Code status is "Do everything."', in takes 14 and 15 (2026-10-21),
        // then 'Full code (DNR/DNI not specified, ...)' until told to write
        // the status alone.
        const codeStatusSentence =
            'If code status was discussed, write the code status alone in '
            'standard clinical terms, with no explanation or qualifier, not '
            "in the patient's words. ";
        String body(SectionProbe p) => p.instruction
            .replaceAll(p.section, 'X')
            .replaceAll(RegExp(r'\s+'), ' ')
            .replaceAll(ageSentence, '')
            .replaceAll(scopeSentences, '')
            .replaceAll(codeStatusSentence, '');
        final fu = await multipassProbesFor(NoteType.outpatientFollowup);
        final adm = await multipassProbesFor(NoteType.admissionHp);
        for (var i = 0; i < adm.length; i++) {
          expect(body(adm[i]), body(fu[i]), reason: adm[i].section);
        }
      },
    );

    test('every measured note type uses multipass', () {
      // Five of six are measured against hand-written reference facts, 40
      // cases each: inpatient 0.936, first visit 0.933, ER 0.927, admission
      // 0.894, follow-up 0.847 (2026-10-05/06).
      for (final t in [
        NoteType.outpatientFollowup,
        NoteType.admissionHp,
        NoteType.erInitial,
        NoteType.inpatientSoap,
        NoteType.outpatientInitial,
      ]) {
        expect(
          NoteGenerationService.usesMultipass(t),
          isTrue,
          reason: '$t is measured and should be multipass',
        );
      }
    });

    test('every note type is multipass, including the unmeasured consult', () {
      // consultSpecialty carries no measurement: no conversation data exists
      // for it. It is on the list on the clinical argument instead - it is an
      // H&P focused on one specialty, so the shape that works for an H&P
      // should work for it (Grey, 2026-10-06).
      for (final t in NoteType.values) {
        expect(NoteGenerationService.usesMultipass(t), isTrue, reason: '$t');
      }
    });
  });
}

void _headingsOnce() {
  group('a heading the model wrote itself', () {
    test('is stripped for one chunk, so the note carries it once', () {
      final chunk = {
        'Interval History': '## Interval History\n* cough 3 days',
        'Medications': '## Medications\n* amoxicillin',
      };
      final note = renderMultipass(sumChunks([chunk]), [
        'Interval History',
        'Medications',
      ]);
      expect('## Interval History'.allMatches(note).length, 1);
      expect('## Medications'.allMatches(note).length, 1);
      expect(note, contains('* cough 3 days'));
      expect(note, contains('* amoxicillin'));
    });

    test('is stripped the same way across two chunks', () {
      final note = renderMultipass(
        sumChunks([
          {'Medications': '## Medications\n* amoxicillin'},
          {'Medications': '## Medications\n* ibuprofen'},
        ]),
        ['Medications'],
      );
      expect('## Medications'.allMatches(note).length, 1);
      expect(note, contains('* amoxicillin'));
      expect(note, contains('* ibuprofen'));
    });
  });
}

void _admissionHpiAsk() {
  test('the admission history ask forbids an invented age', () async {
    final probe = (await multipassProbesFor(NoteType.admissionHp)).first;
    expect(probe.section, 'History of Present Illness');
    expect(
      probe.instruction,
      contains('Do not open with an age or a demographic summary'),
    );
    // The follow-up ask is unchanged: it invented no ages (arm B).
    final fu = (await multipassProbesFor(NoteType.outpatientFollowup)).first;
    expect(fu.instruction, isNot(contains('demographic summary')));
  });
}
