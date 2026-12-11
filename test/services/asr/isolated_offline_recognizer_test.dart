import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/services/asr/isolated_offline_recognizer.dart';

/// Unit tests for [IsolatedOfflineRecognizer] using the
/// [buildFakeRecognizerHandle] factory — no real ASR model required.
/// Real-model round-trip is covered by Phase 4 on-device validation.
void main() {
  group('IsolatedOfflineRecognizer', () {
    test('spawn + decode returns the fake echo', () async {
      final r = IsolatedOfflineRecognizer(
        initPayload: const FakeRecognizerInitPayload(echoPrefix: 'echo:'),
        handleBuilder: buildFakeRecognizerHandle,
        displayName: 'fake',
      );
      await r.spawn();
      expect(r.isAlive, isTrue);

      final text = await r.decode(Float32List(16000));
      expect(text, 'echo:16000');

      await r.dispose();
    });

    test('isAlive flips to false after dispose', () async {
      final r = IsolatedOfflineRecognizer(
        initPayload: const FakeRecognizerInitPayload(),
        handleBuilder: buildFakeRecognizerHandle,
        displayName: 'fake',
      );
      await r.spawn();
      expect(r.isAlive, isTrue);
      await r.dispose();
      expect(r.isAlive, isFalse);
    });

    test('concurrent decode calls return correct results per id', () async {
      final r = IsolatedOfflineRecognizer(
        initPayload: const FakeRecognizerInitPayload(
          echoPrefix: 'c:',
          delayMs: 30,
        ),
        handleBuilder: buildFakeRecognizerHandle,
        displayName: 'fake',
      );
      await r.spawn();

      // Fire three decodes with different buffer sizes. They serialize
      // on the worker but each Future completes with its own id's result.
      final futures = <Future<String>>[
        r.decode(Float32List(100)),
        r.decode(Float32List(200)),
        r.decode(Float32List(300)),
      ];
      final results = await Future.wait(futures);
      expect(results, ['c:100', 'c:200', 'c:300']);

      await r.dispose();
    });

    test(
      'decode below the fake-crash threshold succeeds, above throws',
      () async {
        final r = IsolatedOfflineRecognizer(
          initPayload: const FakeRecognizerInitPayload(
            echoPrefix: 'x:',
            throwAfterDecodes: 2,
          ),
          handleBuilder: buildFakeRecognizerHandle,
          displayName: 'fake',
        );
        await r.spawn();

        expect(await r.decode(Float32List(10)), 'x:10');
        expect(await r.decode(Float32List(20)), 'x:20');

        // Third call throws on the worker side and surfaces as a decode error.
        await expectLater(
          r.decode(Float32List(30)),
          throwsA(isA<StateError>()),
        );

        await r.dispose();
      },
    );

    test(
      'throwOnInit surfaces as a spawn failure, isAlive stays false',
      () async {
        final r = IsolatedOfflineRecognizer(
          initPayload: const FakeRecognizerInitPayload(throwOnInit: true),
          handleBuilder: buildFakeRecognizerHandle,
          displayName: 'fake',
        );

        await expectLater(r.spawn(), throwsA(isA<StateError>()));
        expect(r.isAlive, isFalse);
      },
    );

    test('decode before spawn rejects', () async {
      final r = IsolatedOfflineRecognizer(
        initPayload: const FakeRecognizerInitPayload(),
        handleBuilder: buildFakeRecognizerHandle,
        displayName: 'fake',
      );
      await expectLater(
        r.decode(Float32List(100)),
        throwsA(isA<StateError>()),
      );
    });

    test('decode after dispose rejects', () async {
      final r = IsolatedOfflineRecognizer(
        initPayload: const FakeRecognizerInitPayload(),
        handleBuilder: buildFakeRecognizerHandle,
        displayName: 'fake',
      );
      await r.spawn();
      await r.dispose();
      await expectLater(
        r.decode(Float32List(100)),
        throwsA(isA<StateError>()),
      );
    });

    test(
      'dispose returns only after the worker has freed its handle',
      () async {
        // The speech models must be gone before Gemma loads (Pixel 7,
        // 2026-12-10). The fake's dispose takes 300 ms on the worker, then
        // leaves a mark; a dispose that returns on sending the request
        // returns long before the mark exists.
        final dir = Directory.systemTemp.createTempSync('dispose_waits');
        addTearDown(() => dir.deleteSync(recursive: true));
        final marker = '${dir.path}/disposed';
        final r = IsolatedOfflineRecognizer(
          initPayload: FakeRecognizerInitPayload(
            disposeMarkerPath: marker,
            disposeDelayMs: 300,
          ),
          handleBuilder: buildFakeRecognizerHandle,
          displayName: 'fake',
        );
        await r.spawn();
        await r.dispose();
        expect(File(marker).existsSync(), isTrue);
      },
    );

    test('dispose is idempotent', () async {
      final r = IsolatedOfflineRecognizer(
        initPayload: const FakeRecognizerInitPayload(),
        handleBuilder: buildFakeRecognizerHandle,
        displayName: 'fake',
      );
      await r.spawn();
      await r.dispose();
      await r.dispose(); // second call is a no-op, not an error
    });

    test(
      'a fresh instance can spawn after a previous one was disposed',
      () async {
        final first = IsolatedOfflineRecognizer(
          initPayload: const FakeRecognizerInitPayload(echoPrefix: 'a:'),
          handleBuilder: buildFakeRecognizerHandle,
          displayName: 'fake',
        );
        await first.spawn();
        expect(await first.decode(Float32List(50)), 'a:50');
        await first.dispose();

        final second = IsolatedOfflineRecognizer(
          initPayload: const FakeRecognizerInitPayload(echoPrefix: 'b:'),
          handleBuilder: buildFakeRecognizerHandle,
          displayName: 'fake',
        );
        await second.spawn();
        expect(await second.decode(Float32List(50)), 'b:50');
        await second.dispose();
      },
    );

    test('decodes run on the worker — main isolate is not blocked', () async {
      // Confirmation that worker decode actually runs off-main: sleep in
      // the fake for 200ms, and while that Future is in flight, assert
      // that the event loop on main is still processing other work.
      final r = IsolatedOfflineRecognizer(
        initPayload: const FakeRecognizerInitPayload(
          echoPrefix: 'sleep:',
          delayMs: 200,
        ),
        handleBuilder: buildFakeRecognizerHandle,
        displayName: 'fake',
      );
      await r.spawn();

      var mainTickCount = 0;
      final ticker = Stream<void>.periodic(
        const Duration(milliseconds: 20),
      ).take(8).listen((_) => mainTickCount++);

      final decodeFuture = r.decode(Float32List(42));

      await decodeFuture;
      await ticker.cancel();

      // Main isolate should have processed multiple ticker events while
      // the worker was busy-waiting 200ms.
      expect(mainTickCount, greaterThanOrEqualTo(5));

      await r.dispose();
    });
  });
}
