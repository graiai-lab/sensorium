import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/services/asr/isolated_whisper_transcriber.dart';

void main() {
  Float32List samples(int n) => Float32List(n);

  group('IsolatedWhisperTranscriber (fake handle)', () {
    test('transcribe returns joined segment text', () async {
      final t = IsolatedWhisperTranscriber(
        initPayload: const FakeWhisperInitPayload(
          segmentTexts: ['hello world', 'give atropine'],
        ),
        handleBuilder: buildFakeWhisperHandle,
      );
      await t.spawn();
      expect(t.isAlive, isTrue);

      final result = await t.transcribe(samples(16000));
      expect(result.text, 'hello world\ngive atropine');
      expect(result.cancelled, isFalse);

      await t.dispose();
    });

    test('segment events arrive in order with fields', () async {
      final t = IsolatedWhisperTranscriber(
        initPayload: const FakeWhisperInitPayload(
          segmentTexts: ['one', 'two', 'three'],
        ),
        handleBuilder: buildFakeWhisperHandle,
      );
      await t.spawn();

      final events = <SegmentEvent>[];
      await t.transcribe(samples(100), onSegment: events.add);

      expect(events, hasLength(3));
      expect(events[0].index, 0);
      expect(events[0].text, 'one');
      expect(events[2].index, 2);
      expect(events[2].t0Cs, 6000);
      expect(events[2].t1Cs, 9000);

      await t.dispose();
    });

    test('spawn surfaces init failure', () async {
      final t = IsolatedWhisperTranscriber(
        initPayload: const FakeWhisperInitPayload(throwOnInit: true),
        handleBuilder: buildFakeWhisperHandle,
      );
      await expectLater(
        t.spawn(),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('init failed'),
          ),
        ),
      );
      expect(t.isAlive, isFalse);
    });

    test('transcribe surfaces handle errors', () async {
      final t = IsolatedWhisperTranscriber(
        initPayload: const FakeWhisperInitPayload(throwOnTranscribe: true),
        handleBuilder: buildFakeWhisperHandle,
      );
      await t.spawn();

      await expectLater(
        t.transcribe(samples(100)),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('transcribe failed'),
          ),
        ),
      );
      expect(t.isAlive, isTrue, reason: 'worker survives a failed run');

      await t.dispose();
    });

    test('rejects a second transcribe while one is in flight', () async {
      final t = IsolatedWhisperTranscriber(
        initPayload: const FakeWhisperInitPayload(delayMs: 200),
        handleBuilder: buildFakeWhisperHandle,
      );
      await t.spawn();

      final first = t.transcribe(samples(100));
      expect(t.isTranscribing, isTrue);
      await expectLater(
        t.transcribe(samples(100)),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('already in flight'),
          ),
        ),
      );
      await first;

      await t.dispose();
    });

    test('cancel sets the native flag via the worker ctx address', () async {
      final cancelledAddrs = <int>[];
      final t = IsolatedWhisperTranscriber(
        initPayload: const FakeWhisperInitPayload(
          delayMs: 200,
          fakeCtxAddr: 0xBEEF,
        ),
        handleBuilder: buildFakeWhisperHandle,
        cancelNative: cancelledAddrs.add,
      );
      await t.spawn();

      final run = t.transcribe(samples(100));
      t.cancel();
      expect(cancelledAddrs, [0xBEEF]);
      await run;

      await t.dispose();
    });

    test('cancel is a no-op when idle', () async {
      final cancelledAddrs = <int>[];
      final t = IsolatedWhisperTranscriber(
        initPayload: const FakeWhisperInitPayload(),
        handleBuilder: buildFakeWhisperHandle,
        cancelNative: cancelledAddrs.add,
      );
      await t.spawn();

      t.cancel();
      expect(cancelledAddrs, isEmpty);

      await t.dispose();
    });

    test('transcribe after dispose rejects', () async {
      final t = IsolatedWhisperTranscriber(
        initPayload: const FakeWhisperInitPayload(),
        handleBuilder: buildFakeWhisperHandle,
      );
      await t.spawn();
      await t.dispose();

      expect(t.isAlive, isFalse);
      await expectLater(
        t.transcribe(samples(100)),
        throwsA(isA<StateError>()),
      );
    });

    test('dispose is idempotent', () async {
      final t = IsolatedWhisperTranscriber(
        initPayload: const FakeWhisperInitPayload(),
        handleBuilder: buildFakeWhisperHandle,
      );
      await t.spawn();
      await t.dispose();
      await t.dispose();
      expect(t.isAlive, isFalse);
    });
  });
}
