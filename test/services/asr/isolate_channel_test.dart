import 'dart:async';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/services/asr/isolate_channel.dart';

/// Worker: says ready, echoes what it is sent, exits on 'bye'.
void _echoWorker(SendPort mainSend) {
  final receive = ReceivePort();
  mainSend.send(['ready', receive.sendPort]);
  receive.listen((msg) {
    if (msg == 'bye') {
      receive.close();
      Isolate.exit();
    }
    mainSend.send(['echo', msg]);
  });
}

/// Worker: dies before saying ready.
void _throwingWorker(SendPort mainSend) {
  throw StateError('cannot start');
}

/// Worker: says ready, then exits by itself.
void _quittingWorker(SendPort mainSend) {
  final receive = ReceivePort();
  mainSend.send(['ready', receive.sendPort]);
  receive.close();
  Isolate.exit();
}

void main() {
  test('spawn completes when the worker says it is ready', () async {
    late IsolateChannel channel;
    final echoed = Completer<Object?>();
    channel = IsolateChannel(
      displayName: 'echo',
      onMessage: (msg) {
        final parts = msg! as List;
        if (parts.first == 'ready') {
          channel.markReady(parts[1] as SendPort);
        } else if (!echoed.isCompleted) {
          echoed.complete(parts[1]);
        }
      },
      onDeath: (_) {},
    );

    await channel.spawn(_echoWorker, (mainSend) => mainSend);
    expect(channel.isAlive, isTrue);
    channel.workerSend!.send('hello');
    expect(await echoed.future, 'hello');

    channel.beginDispose();
    channel.workerSend!.send('bye');
    await channel.cleanup();
  });

  test('a worker that cannot start makes spawn throw, ports closed', () async {
    late IsolateChannel channel;
    channel = IsolateChannel(
      displayName: 'bad',
      onMessage: (_) {},
      onDeath: (_) {},
    );
    await expectLater(
      channel.spawn(_throwingWorker, (mainSend) => mainSend),
      throwsA(isA<StateError>()),
    );
    expect(channel.isAlive, isFalse);
    expect(channel.workerSend, isNull);
  });

  test('an unexpected exit fails in-flight work once', () async {
    late IsolateChannel channel;
    final deaths = <StateError>[];
    final ready = Completer<void>();
    channel = IsolateChannel(
      displayName: 'quitter',
      onMessage: (msg) {
        final parts = msg! as List;
        if (parts.first == 'ready') {
          channel.markReady(parts[1] as SendPort);
          if (!ready.isCompleted) ready.complete();
        }
      },
      onDeath: deaths.add,
    );

    await channel.spawn(_quittingWorker, (mainSend) => mainSend);
    await ready.future;
    await Future<void>.delayed(const Duration(milliseconds: 200));

    expect(deaths, hasLength(1));
    expect(deaths.single.message, contains('died unexpectedly'));
    expect(channel.isAlive, isFalse);
    await channel.cleanup();
  });

  test('death is silent once dispose has begun', () async {
    late IsolateChannel channel;
    final deaths = <StateError>[];
    channel = IsolateChannel(
      displayName: 'graceful',
      onMessage: (msg) {
        final parts = msg! as List;
        if (parts.first == 'ready') channel.markReady(parts[1] as SendPort);
      },
      onDeath: deaths.add,
    );
    await channel.spawn(_echoWorker, (mainSend) => mainSend);
    expect(channel.beginDispose(), isTrue);
    expect(channel.beginDispose(), isFalse);
    channel.workerSend!.send('bye');
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(deaths, isEmpty);
    await channel.cleanup();
  });

  test('exited completes once the worker has gone, and not before', () async {
    late IsolateChannel channel;
    channel = IsolateChannel(
      displayName: 'exit',
      onMessage: (msg) {
        final parts = msg! as List;
        if (parts.first == 'ready') channel.markReady(parts[1] as SendPort);
      },
      onDeath: (_) {},
    );
    await expectLater(channel.exited, completes, reason: 'nothing spawned');

    await channel.spawn(_echoWorker, (mainSend) => mainSend);
    var exited = false;
    unawaited(channel.exited.then((_) => exited = true));
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(exited, isFalse, reason: 'the worker is still running');

    channel.beginDispose();
    channel.workerSend!.send('bye');
    await channel.exited.timeout(const Duration(seconds: 5));
    expect(exited, isTrue);
    await channel.cleanup();
  });

  test('spawn on a live channel throws', () async {
    late IsolateChannel channel;
    channel = IsolateChannel(
      displayName: 'twice',
      onMessage: (msg) {
        final parts = msg! as List;
        if (parts.first == 'ready') channel.markReady(parts[1] as SendPort);
      },
      onDeath: (_) {},
    );
    await channel.spawn(_echoWorker, (mainSend) => mainSend);
    await expectLater(
      channel.spawn(_echoWorker, (mainSend) => mainSend),
      throwsA(isA<StateError>()),
    );
    channel.beginDispose();
    channel.workerSend!.send('bye');
    await channel.cleanup();
  });
}
