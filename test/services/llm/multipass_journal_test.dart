import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/services/llm/multipass_journal.dart';

void main() {
  late Directory dir;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('journal_test_');
  });
  tearDown(() async {
    await dir.delete(recursive: true);
  });

  test('the key depends on note type, transcript, previous note and asks', () {
    final a = MultipassJournal.keyFor(
      noteType: 'outpatientFollowup',
      transcript: 'D: hello',
      previousNote: null,
      asks: const ['a'],
    );
    expect(
      MultipassJournal.keyFor(
        noteType: 'outpatientFollowup',
        transcript: 'D: hello',
        previousNote: null,
        asks: const ['a'],
      ),
      a,
    );
    expect(
      MultipassJournal.keyFor(
        noteType: 'outpatientInitial',
        transcript: 'D: hello',
        previousNote: null,
        asks: const ['a'],
      ),
      isNot(a),
    );
    expect(
      MultipassJournal.keyFor(
        noteType: 'outpatientFollowup',
        transcript: 'D: hello!',
        previousNote: null,
        asks: const ['a'],
      ),
      isNot(a),
    );
    expect(
      MultipassJournal.keyFor(
        noteType: 'outpatientFollowup',
        transcript: 'D: hello',
        previousNote: 'old note',
        asks: const ['a'],
      ),
      isNot(a),
    );
    expect(
      MultipassJournal.keyFor(
        noteType: 'outpatientFollowup',
        transcript: 'D: hello',
        previousNote: null,
        asks: const ['a, reworded'],
      ),
      isNot(a),
    );
    expect(a, matches(RegExp(r'^[0-9a-f]{64}$')));
  });

  test(
    'a turn written is a turn read back, in order, after reopening',
    () async {
      final j = MultipassJournal(root: dir, key: 'k1');
      await j.append(chunk: 0, section: 'Interval History', text: '* a\n* b');
      await j.append(chunk: 0, section: 'Histories', text: '## PMH\n* c');
      await j.append(chunk: 1, section: 'Interval History', text: '* d');
      final again = MultipassJournal(root: dir, key: 'k1');
      final turns = await again.load();
      expect(turns, [
        (chunk: 0, section: 'Interval History', text: '* a\n* b', raw: null),
        (chunk: 0, section: 'Histories', text: '## PMH\n* c', raw: null),
        (chunk: 1, section: 'Interval History', text: '* d', raw: null),
      ]);
    },
  );

  test('every append is on disk at once, not at close', () async {
    final j = MultipassJournal(root: dir, key: 'k2');
    await j.append(chunk: 0, section: 'Interval History', text: 'x');
    final f = File('${dir.path}/k2.jsonl');
    expect(f.existsSync(), isTrue);
    expect(f.readAsStringSync().trim(), isNotEmpty);
  });

  test('a torn last line is dropped, the rows before it kept', () async {
    final j = MultipassJournal(root: dir, key: 'k3');
    await j.append(chunk: 0, section: 'Interval History', text: 'x');
    File(
      '${dir.path}/k3.jsonl',
    ).writeAsStringSync('{"chunk":0,"section":"Hist', mode: FileMode.append);
    expect((await j.load()).length, 1);
  });

  test('no file means no turns; delete removes it', () async {
    final j = MultipassJournal(root: dir, key: 'k4');
    expect(await j.load(), isEmpty);
    await j.append(chunk: 0, section: 's', text: 't');
    await j.delete();
    expect(File('${dir.path}/k4.jsonl').existsSync(), isFalse);
    expect(await j.load(), isEmpty);
  });

  test('a trimmed turn keeps its raw text beside it', () async {
    final j = MultipassJournal(root: dir, key: 'k6');
    await j.append(
      chunk: 0,
      section: 'Data',
      text: '* x',
      raw: '* x\n* x\n* x',
    );
    final t = (await j.load()).single;
    expect(t.text, '* x');
    expect(t.raw, '* x\n* x\n* x');
  });

  test('text with newlines and quotes survives the round trip', () async {
    final j = MultipassJournal(root: dir, key: 'k5');
    const text = '* "quoted"\n* line two\ttab\n[NOT MENTIONED]';
    await j.append(chunk: 0, section: 'Data', text: text);
    expect((await j.load()).single.text, text);
  });
}
