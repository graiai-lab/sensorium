import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/services/llm/llm_service.dart';

/// A stream that emits [tokens] one at a time and records how many were
/// pulled, so a test can prove the guard drained to the end.
class _Feed {
  _Feed(this.tokens);
  final List<String> tokens;
  int pulled = 0;
  Stream<String> stream() async* {
    for (final t in tokens) {
      pulled++;
      yield t;
    }
  }
}

/// A degenerate loop: a clean opening, then one sentence emitted over and
/// over in 6-char tokens, the shape the guard exists for.
List<String> _loopTokens() {
  const opening = 'Patient reports headache and nausea since yesterday. ';
  const unit = 'She states the headache started yesterday. ';
  final text = opening + unit * 12;
  final out = <String>[];
  for (var i = 0; i < text.length; i += 6) {
    out.add(text.substring(i, i + 6 > text.length ? text.length : i + 6));
  }
  return out;
}

void main() {
  group('LlmService.filterTurn', () {
    test('plain tokens come through with their text intact', () async {
      final out = await LlmService.filterTurn(
        Stream.fromIterable(['* BP ', '120/80', '\n', '* HR ', '72']),
      ).join();
      expect(out, '* BP 120/80\n* HR 72');
    });

    test('a Gemma thought block is removed, the note text kept', () async {
      final out = await LlmService.filterTurn(
        Stream.fromIterable([
          '<|channel>thought\n',
          'let me think',
          '<channel|>',
          '* Patient reports headache.',
        ]),
      ).join();
      expect(out, '* Patient reports headache.');
    });
  });

  group('LlmService.driveTurn', () {
    test('clean stream: every token forwarded, no stop, not looped', () async {
      final feed = _Feed(['* BP ', '120/80', '\n', '* HR ', '72']);
      var stops = 0;
      final seen = StringBuffer();
      final r = await LlmService.driveTurn(
        feed.stream(),
        stop: () async => stops++,
        onToken: seen.write,
      );
      expect(r.text, '* BP 120/80\n* HR 72');
      expect(seen.toString(), r.text);
      expect(r.looped, isFalse);
      expect(r.cancelled, isFalse);
      expect(stops, 0);
      expect(r.rawText, isNull);
      expect(r.tokens, 5);
      expect(feed.pulled, 5);
    });

    test('loop: stop called once, stream drained, turn trimmed', () async {
      final feed = _Feed(_loopTokens());
      var stops = 0;
      final seen = StringBuffer();
      final r = await LlmService.driveTurn(
        feed.stream(),
        stop: () async => stops++,
        onToken: seen.write,
      );
      expect(r.looped, isTrue);
      expect(stops, 1);
      // Drained to the end: breaking the native stream cancels the session.
      expect(feed.pulled, feed.tokens.length);
      expect(r.tokens, feed.tokens.length);
      // Tokens after the stop never reach the caller.
      expect(seen.length, lessThan(feed.tokens.join().length));
      // The kept text is trimmed and still carries the clean opening.
      expect(r.text, startsWith('Patient reports headache'));
      expect(r.text.length, lessThan(seen.length));
      expect(LlmService.hasRepetition(r.text), isFalse);
      // The text as generated, before the trim, is kept for audit: it is
      // exactly what the caller saw up to the stop.
      expect(r.rawText, seen.toString());
    });

    test('a loop the model ends between checks is still trimmed', () async {
      // Linux va_E485 Medications, 2026-09-17: the same bullet three times,
      // then the model ended the turn before the next 15-token check.
      const lead = '* Patient is taking medication for heart problems.\n';
      const unit = '* Patient is taking medications for a heart condition.\n';
      final feed = _Feed([lead, unit, unit, unit]);
      var stops = 0;
      final r = await LlmService.driveTurn(
        feed.stream(),
        stop: () async => stops++,
      );
      expect(stops, 0, reason: 'the stream had already ended');
      expect(r.looped, isTrue);
      expect(r.text, (lead + unit).trimRight());
      expect(r.rawText, lead + unit * 3);
    });

    test('user stop: cancelled, stop called, drained, text kept', () async {
      final feed = _Feed(List.generate(40, (i) => 'w$i '));
      var stops = 0;
      var requested = false;
      final r = await LlmService.driveTurn(
        feed.stream(),
        stop: () async => stops++,
        stopRequested: () => requested,
        onToken: (t) {
          if (t == 'w9 ') requested = true;
        },
      );
      expect(r.cancelled, isTrue);
      expect(r.looped, isFalse);
      expect(stops, 1);
      expect(feed.pulled, 40);
      expect(r.text, 'w0 w1 w2 w3 w4 w5 w6 w7 w8 w9 ');
    });

    test('empty stream', () async {
      final r = await LlmService.driveTurn(
        const Stream<String>.empty(),
        stop: () async {},
      );
      expect(r.text, '');
      expect(r.tokens, 0);
      expect(r.looped, isFalse);
    });
  });
}
