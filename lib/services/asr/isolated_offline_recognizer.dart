import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:sensorium/services/asr/isolate_channel.dart';

/// Model-specific init data passed from main to the worker. Services
/// subclass this with the strings/ints their [RecognizerHandle] builder
/// needs (e.g. model path, tokens path, numThreads). Must contain only
/// isolate-transferable data — no FFI pointers, no open file handles.
abstract class IsolatedRecognizerInitPayload {
  const IsolatedRecognizerInitPayload();
}

/// Decode + dispose surface the worker calls. Production services wrap
/// a sherpa.OfflineRecognizer; tests supply a fake returning
/// deterministic strings.
abstract class RecognizerHandle {
  /// Decode an audio buffer to text. Called only on the worker isolate.
  String decode(Float32List samples);

  /// Free native resources. Called on the worker when a DisposeRequest
  /// arrives, before [Isolate.exit].
  void dispose();
}

/// Top-level function that constructs a handle from the init payload.
/// MUST be a top-level function (not a closure or instance method) —
/// Dart's Isolate.spawn cannot transfer closures that capture state.
typedef HandleBuilder =
    RecognizerHandle Function(
      IsolatedRecognizerInitPayload payload,
    );

// =============================================================
// Internal protocol — private to this library
// =============================================================

class _WorkerInit {
  _WorkerInit(this.sendPort, this.payload, this.handleBuilder);
  final SendPort sendPort;
  final IsolatedRecognizerInitPayload payload;
  final HandleBuilder handleBuilder;
}

sealed class _Request {
  _Request(this.id);
  final int id;
}

class _DecodeRequest extends _Request {
  _DecodeRequest(super.id, this.samples);
  final Float32List samples;
}

class _DisposeRequest extends _Request {
  _DisposeRequest() : super(-1);
}

sealed class _Response {
  _Response(this.id);
  final int id;
}

class _ReadyResponse extends _Response {
  _ReadyResponse(this.workerSend) : super(-1);
  final SendPort workerSend;
}

class _InitErrorResponse extends _Response {
  _InitErrorResponse(this.message) : super(-1);
  final String message;
}

class _DecodeResponse extends _Response {
  _DecodeResponse(super.id, this.text);
  final String text;
}

class _DecodeErrorResponse extends _Response {
  _DecodeErrorResponse(super.id, this.message);
  final String message;
}

/// Worker-side entrypoint. Constructs the handle, sends a ready signal
/// with its own receive-port's SendPort, then loops on decode/dispose.
void _workerEntrypoint(_WorkerInit init) {
  RecognizerHandle? handle;
  try {
    handle = init.handleBuilder(init.payload);
  } on Object catch (e) {
    init.sendPort.send(_InitErrorResponse(e.toString()));
    return;
  }

  final workerReceive = ReceivePort();
  init.sendPort.send(_ReadyResponse(workerReceive.sendPort));

  workerReceive.listen((msg) {
    if (msg is _DecodeRequest) {
      try {
        final text = handle!.decode(msg.samples);
        init.sendPort.send(_DecodeResponse(msg.id, text));
      } on Object catch (e) {
        init.sendPort.send(_DecodeErrorResponse(msg.id, e.toString()));
      }
    } else if (msg is _DisposeRequest) {
      try {
        handle!.dispose();
      } on Object catch (_) {
        // Swallow errors during dispose — we're exiting anyway.
      }
      workerReceive.close();
      Isolate.exit();
    }
  });
}

// =============================================================
// Public helper
// =============================================================

/// Wraps a sherpa_onnx OfflineRecognizer (or any [RecognizerHandle])
/// in a worker isolate so decode calls don't block the main Dart
/// isolate. Both DictationAsrService (MedASR) and ConversationAsrService
/// (Parakeet-TDT) use this to keep Flutter UI painting during long
/// decodes at end-of-long-utterance.
///
/// Hot-reload caveat: sherpa_onnx's native memory isn't freed on hot
/// restart (sherpa-onnx issue #2638). Development-only; production
/// app-process lifetime matches the isolate's, so no leak.
class IsolatedOfflineRecognizer {
  IsolatedOfflineRecognizer({
    required this.initPayload,
    required this.handleBuilder,
    this.displayName = 'recognizer',
  });

  final IsolatedRecognizerInitPayload initPayload;
  final HandleBuilder handleBuilder;
  final String displayName;

  late final IsolateChannel _channel = IsolateChannel(
    displayName: displayName,
    onMessage: _handleResponse,
    onDeath: _failPending,
  );

  final Map<int, Completer<String>> _pending = {};
  int _nextId = 0;

  /// Whether the worker isolate is alive and ready to accept decode
  /// requests. False before [spawn], after [dispose], or after the
  /// worker has crashed.
  bool get isAlive => _channel.isAlive;

  /// Spawn the worker, construct the handle, and wait for ready.
  /// Throws [StateError] if init fails (handle builder throws) or if
  /// the worker dies before sending ready.
  Future<void> spawn() => _channel.spawn(
    _workerEntrypoint,
    (mainSend) => _WorkerInit(mainSend, initPayload, handleBuilder),
  );

  /// Run a decode on the worker. Returns the decoded text, or rejects
  /// if the handle's decode throws, the worker dies mid-call, or the
  /// recognizer has been disposed.
  Future<String> decode(Float32List samples) {
    final send = _channel.workerSend;
    if (!_channel.isAlive || send == null) {
      return Future.error(
        StateError('$displayName worker is not alive'),
      );
    }
    final id = _nextId++;
    final completer = Completer<String>();
    _pending[id] = completer;
    send.send(_DecodeRequest(id, samples));
    return completer.future;
  }

  /// Ask the worker to free native resources and exit, and return once it
  /// has: the handle's [RecognizerHandle.dispose] has run and the isolate is
  /// gone, so the model's memory is back. A decode already running on the
  /// worker finishes first; its caller still gets the disposed error.
  /// Idempotent.
  ///
  /// Returning before the worker had freed anything let Gemma load beside
  /// ~4 GB of speech models still resident (Pixel 7, 2026-12-10: the call
  /// returned in 10 ms, the native heap fell 30 s later).
  Future<void> dispose() async {
    if (!_channel.beginDispose()) return;

    if (!_channel.isAlive) {
      await _channel.cleanup();
      return;
    }
    _channel.markDisposed();
    _channel.workerSend?.send(_DisposeRequest());

    // Fail any in-flight decodes so callers don't hang.
    _failPending(StateError('$displayName worker disposed'));

    await _channel.exited;
    await _channel.cleanup();
  }

  /// Fail every decode still waiting on the worker.
  void _failPending(StateError error) {
    for (final c in _pending.values) {
      if (!c.isCompleted) c.completeError(error);
    }
    _pending.clear();
  }

  void _handleResponse(Object? msg) {
    if (msg is _ReadyResponse) {
      _channel.markReady(msg.workerSend);
    } else if (msg is _InitErrorResponse) {
      _channel.failReady(msg.message);
    } else if (msg is _DecodeResponse) {
      _pending.remove(msg.id)?.complete(msg.text);
    } else if (msg is _DecodeErrorResponse) {
      _pending
          .remove(msg.id)
          ?.completeError(
            StateError('$displayName decode failed: ${msg.message}'),
          );
    }
  }
}

// =============================================================
// Test fake — @visibleForTesting
// =============================================================

/// Test-only init payload for the fake handle. Configures the fake's
/// behavior without requiring a real ASR model on disk.
@visibleForTesting
class FakeRecognizerInitPayload extends IsolatedRecognizerInitPayload {
  const FakeRecognizerInitPayload({
    this.echoPrefix = 'fake:',
    this.throwOnInit = false,
    this.throwAfterDecodes,
    this.delayMs = 0,
    this.disposeMarkerPath,
    this.disposeDelayMs = 0,
  });

  /// Prefix used in the deterministic echo reply (echoPrefix + samples.length).
  final String echoPrefix;

  /// If true, the handle builder throws during worker init — used to
  /// exercise the InitErrorResponse path.
  final bool throwOnInit;

  /// If set, decode() throws on calls strictly greater than this count.
  /// Used to simulate a mid-session crash.
  final int? throwAfterDecodes;

  /// Optional sleep inside decode() to simulate a long decode.
  final int delayMs;

  /// If set, the handle's dispose() writes this file, after
  /// [disposeDelayMs], so a test can tell whether the worker had freed its
  /// handle by the time the main side's dispose returned.
  final String? disposeMarkerPath;

  /// Busy-wait inside dispose() before writing [disposeMarkerPath].
  final int disposeDelayMs;
}

@visibleForTesting
RecognizerHandle buildFakeRecognizerHandle(
  IsolatedRecognizerInitPayload payload,
) {
  final p = payload as FakeRecognizerInitPayload;
  if (p.throwOnInit) {
    throw StateError('fake init failure (throwOnInit=true)');
  }
  return _FakeHandle(p);
}

class _FakeHandle implements RecognizerHandle {
  _FakeHandle(this._payload);
  final FakeRecognizerInitPayload _payload;
  int _calls = 0;

  @override
  String decode(Float32List samples) {
    _calls++;
    if (_payload.throwAfterDecodes != null &&
        _calls > _payload.throwAfterDecodes!) {
      throw StateError(
        'fake decode crash (throwAfterDecodes=${_payload.throwAfterDecodes})',
      );
    }
    if (_payload.delayMs > 0) {
      final until = DateTime.now().millisecondsSinceEpoch + _payload.delayMs;
      while (DateTime.now().millisecondsSinceEpoch < until) {
        // Busy-wait so we actually simulate blocking work.
      }
    }
    return '${_payload.echoPrefix}${samples.length}';
  }

  @override
  void dispose() {
    // Nothing to free for the fake; it only leaves a mark when asked.
    final marker = _payload.disposeMarkerPath;
    if (marker == null) return;
    final until =
        DateTime.now().millisecondsSinceEpoch + _payload.disposeDelayMs;
    while (DateTime.now().millisecondsSinceEpoch < until) {
      // Busy-wait: freeing a real model takes time on the worker.
    }
    File(marker).writeAsStringSync('disposed');
  }
}
