import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/services/llm/llm_service.dart';
import 'package:sensorium/services/llm/multipass_note.dart';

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
    return TurnResult(
      text: reply,
      looped: loopOn != null && section.contains(loopOn!),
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
  group('turn order', () {
    test('the eight probes resolve, in the measured order', () {
      final probes = multipassTurnProbes();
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
    test('one chunk passes through untouched', () {
      final one = {'Interval History': ' * a \n', 'Data': '[NOT MENTIONED]'};
      expect(identical(sumChunks([one]), one), isTrue);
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
      test('parity with the harness split2 row $id', () {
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
        final order = kMultipassTurns.map((t) => t.section).toList();
        expect(renderMultipass(summed, order), j['output']);
      });
    }
  });

  group('MultipassRunner', () {
    final probes = multipassTurnProbes();

    test('one chunk: eight asks, transcript on the first, note rendered',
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
    });

    test('two chunks: two conversations, sections summed, loops tagged',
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
