import 'dart:async';
import 'dart:ffi';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:sensorium/services/asr/whisper_bindings.dart';

/// One finalized whisper segment, forwarded from the worker while a
/// transcription is in flight (~one per 30-second decode window).
@immutable
class SegmentEvent {
  /// Creates a segment progress event.
  const SegmentEvent({
    required this.index,
    required this.nSegments,
    required this.t0Cs,
    required this.t1Cs,
    required this.text,
  });

  /// Zero-based segment index.
  final int index;

  /// Total segments finalized so far.
  final int nSegments;

  /// Segment start, centiseconds from the start of the (compacted) audio.
  final int t0Cs;

  /// Segment end, centiseconds.
  final int t1Cs;

  /// Segment text.
  final String text;
}

/// Final outcome of a transcription run.
@immutable
class TranscriptResult {
  /// Creates a result. [cancelled] results carry the partial transcript.
  const TranscriptResult({required this.text, required this.cancelled});

  /// Full (or, when [cancelled], partial) transcript.
  final String text;

  /// True when the run was aborted via [IsolatedWhisperTranscriber.cancel].
  final bool cancelled;
}

/// Isolate-transferable init data for the worker. Only strings/ints —
/// no FFI pointers, no open handles (same rule as the sherpa services).
class WhisperTranscriberInitPayload {
  /// Creates the payload. Paths must be resolved on the MAIN isolate
  /// (path_provider platform channels don't work on workers).
  const WhisperTranscriberInitPayload({
    required this.modelPath,
    this.nThreads = 6,
    this.libDir,
  });

  /// Absolute path to ggml-large-v3-q8_0.bin.
  final String modelPath;

  /// Threads for whisper decode (validated default 6 on the target device).
  final int nThreads;

  /// Optional override for where the native libs live (desktop tests).
  final String? libDir;
}

/// Transcribe + dispose surface the worker calls. The production handle
/// wraps the shim; tests supply a fake emitting deterministic segments.
abstract class WhisperHandle {
  /// Address of the native `sw_ctx` (0 for fakes). Shipped to the main
  /// isolate so [IsolatedWhisperTranscriber.cancel] can set the abort flag
  /// while the worker is blocked inside [transcribe].
  int get ctxAddr;

  /// Blocking batch transcription. Called only on the worker isolate.
  /// [onSegment] fires synchronously per finalized segment.
  TranscriptResult transcribe(
    Float32List samples,
    void Function(SegmentEvent event) onSegment,
  );

  /// Free native resources. Called on the worker before [Isolate.exit].
  void dispose();
}

/// Top-level builder function type (Isolate.spawn cannot transfer closures).
typedef WhisperHandleBuilder =
    WhisperHandle Function(WhisperTranscriberInitPayload payload);

// =============================================================
// Production handle (runs on the worker isolate)
// =============================================================

/// Builds the real shim-backed handle. Top-level so it can cross the
/// isolate boundary; initializes [WhisperBindings] on the WORKER first
/// (FFI bindings are per-isolate static state).
WhisperHandle buildWhisperHandle(WhisperTranscriberInitPayload payload) {
  WhisperBindings.init(libDir: payload.libDir);
  return _ShimHandle(payload);
}

class _ShimHandle implements WhisperHandle {
  _ShimHandle(this._payload) {
    final b = WhisperBindings.instance;
    final pathPtr = _payload.modelPath.toNativeUtf8();
    try {
      _ctx = b.swInitFn(pathPtr);
    } finally {
      calloc.free(pathPtr);
    }
    if (_ctx == nullptr) {
      throw StateError(
        'sw_init failed: ${b.swLastErrorFn().toDartString()}',
      );
    }
  }

  final WhisperTranscriberInitPayload _payload;
  late final Pointer<Void> _ctx;

  @override
  int get ctxAddr => _ctx.address;

  @override
  TranscriptResult transcribe(
    Float32List samples,
    void Function(SegmentEvent event) onSegment,
  ) {
    final b = WhisperBindings.instance;

    final pcm = calloc<Float>(samples.length);
    pcm.asTypedList(samples.length).setAll(0, samples);

    // isolateLocal is correct here: the shim invokes the callback on the
    // sw_transcribe caller thread — this worker's own thread — so it
    // synchronously re-enters Dart. Body stays minimal (decode-critical
    // path): decode the strings and hand off.
    final callable =
        NativeCallable<SwSegmentCbNative>.isolateLocal((
          int segIndex,
          int nSegments,
          int t0,
          int t1,
          Pointer<Utf8> text,
          Pointer<Void> userData,
        ) {
          onSegment(
            SegmentEvent(
              index: segIndex,
              nSegments: nSegments,
              t0Cs: t0,
              t1Cs: t1,
              text: text.toDartString(),
            ),
          );
        });

    try {
      final ret = b.swTranscribeFn(
        _ctx,
        pcm,
        samples.length,
        _payload.nThreads,
        callable.nativeFunction,
        nullptr,
      );
      final text = b.swResultTextFn(_ctx).toDartString();
      if (ret == 1) {
        return TranscriptResult(text: text, cancelled: true);
      }
      if (ret != 0) {
        throw StateError(
          'sw_transcribe failed ($ret): '
          '${b.swLastErrorFn().toDartString()}',
        );
      }
      return TranscriptResult(text: text, cancelled: false);
    } finally {
      callable.close();
      calloc.free(pcm);
    }
  }

  @override
  void dispose() {
    WhisperBindings.instance.swFreeFn(_ctx);
  }
}

// =============================================================
// Internal protocol
// =============================================================

class _WorkerInit {
  _WorkerInit(this.sendPort, this.payload, this.handleBuilder);
  final SendPort sendPort;
  final WhisperTranscriberInitPayload payload;
  final WhisperHandleBuilder handleBuilder;
}

sealed class _Request {
  _Request(this.id);
  final int id;
}

class _TranscribeRequest extends _Request {
  _TranscribeRequest(super.id, this.samples);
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
  _ReadyResponse(this.workerSend, this.ctxAddr) : super(-1);
  final SendPort workerSend;
  final int ctxAddr;
}

class _InitErrorResponse extends _Response {
  _InitErrorResponse(this.message) : super(-1);
  final String message;
}

class _SegmentResponse extends _Response {
  _SegmentResponse(super.id, this.event);
  final SegmentEvent event;
}

class _TranscribeResponse extends _Response {
  _TranscribeResponse(super.id, this.result);
  final TranscriptResult result;
}

class _TranscribeErrorResponse extends _Response {
  _TranscribeErrorResponse(super.id, this.message);
  final String message;
}

void _workerEntrypoint(_WorkerInit init) {
  WhisperHandle? handle;
  try {
    handle = init.handleBuilder(init.payload);
  } on Object catch (e) {
    init.sendPort.send(_InitErrorResponse(e.toString()));
    return;
  }

  final workerReceive = ReceivePort();
  init.sendPort.send(_ReadyResponse(workerReceive.sendPort, handle.ctxAddr));

  workerReceive.listen((msg) {
    if (msg is _TranscribeRequest) {
      try {
        final result = handle!.transcribe(msg.samples, (event) {
          init.sendPort.send(_SegmentResponse(msg.id, event));
        });
        init.sendPort.send(_TranscribeResponse(msg.id, result));
      } on Object catch (e) {
        init.sendPort.send(_TranscribeErrorResponse(msg.id, e.toString()));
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

/// Runs the whisper.cpp fork's batch transcription on a worker isolate.
///
/// Differences from `IsolatedOfflineRecognizer`-style decode workers:
/// one transcribe call blocks the worker for ~minutes (a full sim), so the
/// protocol adds per-segment progress messages and out-of-band
/// cancellation. Cancel works while the worker's event loop is blocked
/// because the abort flag is a native atomic set from the MAIN isolate
/// via the `sw_ctx` address shipped in the ready message.
class IsolatedWhisperTranscriber {
  /// Creates the wrapper. [cancelNative] is injectable for tests; the
  /// default sets the shim's atomic abort flag.
  IsolatedWhisperTranscriber({
    required this.initPayload,
    this.handleBuilder = buildWhisperHandle,
    this.displayName = 'whisper',
    void Function(int ctxAddr)? cancelNative,
  }) : _cancelNative = cancelNative ?? _defaultCancelNative;

  static void _defaultCancelNative(int ctxAddr) {
    // Main isolate needs its own bindings init (per-isolate FFI state).
    WhisperBindings.init();
    WhisperBindings.cancelByAddress(ctxAddr);
  }

  /// Init data shipped to the worker.
  final WhisperTranscriberInitPayload initPayload;

  /// Handle factory (top-level function). Tests inject a fake.
  final WhisperHandleBuilder handleBuilder;

  /// Name used in errors and the isolate debug name.
  final String displayName;

  final void Function(int ctxAddr) _cancelNative;

  SendPort? _workerSend;
  ReceivePort? _mainReceive;
  ReceivePort? _errorPort;
  ReceivePort? _exitPort;
  StreamSubscription<dynamic>? _responseSub;

  int _nextId = 0;
  int? _ctxAddr;
  bool _isAlive = false;
  bool _isDisposing = false;
  Completer<void>? _readyCompleter;

  _InFlight? _inFlight;

  /// Whether the worker is alive and ready.
  bool get isAlive => _isAlive;

  /// Whether a transcription is currently running.
  bool get isTranscribing => _inFlight != null;

  /// Spawn the worker (loads the model — several seconds for 1.65GB).
  /// Throws [StateError] on init failure.
  Future<void> spawn() async {
    if (_isAlive) {
      throw StateError('$displayName worker is already alive');
    }

    _mainReceive = ReceivePort('$displayName-main');
    _errorPort = ReceivePort('$displayName-error');
    _exitPort = ReceivePort('$displayName-exit');
    _readyCompleter = Completer<void>();

    _responseSub = _mainReceive!.listen(_handleResponse);
    _errorPort!.listen((_) => _handleIsolateDeath());
    _exitPort!.listen((_) => _handleIsolateDeath());

    try {
      await Isolate.spawn(
        _workerEntrypoint,
        _WorkerInit(_mainReceive!.sendPort, initPayload, handleBuilder),
        onError: _errorPort!.sendPort,
        onExit: _exitPort!.sendPort,
        debugName: '$displayName-worker',
      );
      await _readyCompleter!.future;
    } on Object {
      await _cleanup();
      rethrow;
    }
  }

  /// Transcribe [samples] (16kHz mono, the full compacted recording).
  /// [onSegment] fires per finalized segment (~every 30s of audio).
  /// Only one transcription may be in flight.
  Future<TranscriptResult> transcribe(
    Float32List samples, {
    void Function(SegmentEvent event)? onSegment,
  }) {
    if (!_isAlive || _workerSend == null) {
      return Future.error(StateError('$displayName worker is not alive'));
    }
    if (_inFlight != null) {
      return Future.error(
        StateError('$displayName transcription already in flight'),
      );
    }
    final id = _nextId++;
    final inFlight = _InFlight(id, onSegment);
    _inFlight = inFlight;
    _workerSend!.send(_TranscribeRequest(id, samples));
    return inFlight.completer.future;
  }

  /// Abort the in-flight transcription (sub-second latency). No-op when
  /// idle. The transcribe future completes with `cancelled: true` and the
  /// partial transcript.
  void cancel() {
    final addr = _ctxAddr;
    if (_inFlight == null || addr == null) {
      return;
    }
    _cancelNative(addr);
  }

  /// Cancel any in-flight run, then free native resources and exit the
  /// worker. Idempotent.
  Future<void> dispose() async {
    if (_isDisposing) {
      return;
    }
    _isDisposing = true;

    if (_isAlive && _inFlight != null) {
      cancel();
      // Wait for the blocked transcribe to unwind so sw_free never races
      // an in-flight sw_transcribe (use-after-free guard).
      await _inFlight!.completer.future.then<void>(
        (_) {},
        onError: (_) {},
      );
    }

    _ctxAddr = null;
    if (_isAlive) {
      _isAlive = false;
      _workerSend?.send(_DisposeRequest());
    }

    final err = StateError('$displayName worker disposed');
    final inFlight = _inFlight;
    if (inFlight != null && !inFlight.completer.isCompleted) {
      inFlight.completer.completeError(err);
    }
    _inFlight = null;

    await _cleanup();
  }

  Future<void> _cleanup() async {
    await _responseSub?.cancel();
    _responseSub = null;
    _mainReceive?.close();
    _mainReceive = null;
    _errorPort?.close();
    _errorPort = null;
    _exitPort?.close();
    _exitPort = null;
    _workerSend = null;
  }

  void _handleResponse(dynamic msg) {
    if (msg is _ReadyResponse) {
      _workerSend = msg.workerSend;
      _ctxAddr = msg.ctxAddr;
      _isAlive = true;
      if (_readyCompleter?.isCompleted == false) {
        _readyCompleter!.complete();
      }
    } else if (msg is _InitErrorResponse) {
      _isAlive = false;
      if (_readyCompleter?.isCompleted == false) {
        _readyCompleter!.completeError(
          StateError('$displayName init failed: ${msg.message}'),
        );
      }
    } else if (msg is _SegmentResponse) {
      final inFlight = _inFlight;
      if (inFlight != null && inFlight.id == msg.id) {
        inFlight.onSegment?.call(msg.event);
      }
    } else if (msg is _TranscribeResponse) {
      final inFlight = _inFlight;
      if (inFlight != null && inFlight.id == msg.id) {
        _inFlight = null;
        inFlight.completer.complete(msg.result);
      }
    } else if (msg is _TranscribeErrorResponse) {
      final inFlight = _inFlight;
      if (inFlight != null && inFlight.id == msg.id) {
        _inFlight = null;
        inFlight.completer.completeError(
          StateError('$displayName transcribe failed: ${msg.message}'),
        );
      }
    }
  }

  void _handleIsolateDeath() {
    if (_isDisposing) {
      return;
    }
    if (!_isAlive && (_readyCompleter?.isCompleted ?? false)) {
      return;
    }

    _isAlive = false;
    _ctxAddr = null;
    final err = StateError('$displayName worker isolate died unexpectedly');
    if (_readyCompleter != null && !_readyCompleter!.isCompleted) {
      _readyCompleter!.completeError(err);
    }
    final inFlight = _inFlight;
    if (inFlight != null && !inFlight.completer.isCompleted) {
      inFlight.completer.completeError(err);
    }
    _inFlight = null;
    _workerSend = null;
  }
}

class _InFlight {
  _InFlight(this.id, this.onSegment);
  final int id;
  final void Function(SegmentEvent event)? onSegment;
  final Completer<TranscriptResult> completer = Completer<TranscriptResult>();
}

// =============================================================
// Test fake — @visibleForTesting
// =============================================================

/// Test-only payload configuring the fake handle (no native libs needed).
@visibleForTesting
class FakeWhisperInitPayload extends WhisperTranscriberInitPayload {
  /// Creates the fake payload.
  const FakeWhisperInitPayload({
    this.segmentTexts = const ['fake segment'],
    this.throwOnInit = false,
    this.throwOnTranscribe = false,
    this.fakeCtxAddr = 0xFA4E,
    this.delayMs = 0,
  }) : super(modelPath: '/nonexistent/fake.bin');

  /// Segment texts to emit (one SegmentEvent each, then joined as result).
  final List<String> segmentTexts;

  /// If true, the handle builder throws during worker init.
  final bool throwOnInit;

  /// If true, transcribe throws (exercises the error path).
  final bool throwOnTranscribe;

  /// Address reported in the ready message (for cancel-spy tests).
  final int fakeCtxAddr;

  /// Busy-wait inside transcribe to simulate a long blocking run, so
  /// cancel-while-in-flight behavior can be exercised.
  final int delayMs;
}

/// Top-level fake builder for tests.
@visibleForTesting
WhisperHandle buildFakeWhisperHandle(WhisperTranscriberInitPayload payload) {
  final p = payload as FakeWhisperInitPayload;
  if (p.throwOnInit) {
    throw StateError('fake init failure (throwOnInit=true)');
  }
  return _FakeWhisperHandle(p);
}

class _FakeWhisperHandle implements WhisperHandle {
  _FakeWhisperHandle(this._payload);
  final FakeWhisperInitPayload _payload;

  @override
  int get ctxAddr => _payload.fakeCtxAddr;

  @override
  TranscriptResult transcribe(
    Float32List samples,
    void Function(SegmentEvent event) onSegment,
  ) {
    if (_payload.throwOnTranscribe) {
      throw StateError('fake transcribe failure');
    }
    if (_payload.delayMs > 0) {
      final until =
          DateTime.now().millisecondsSinceEpoch + _payload.delayMs;
      while (DateTime.now().millisecondsSinceEpoch < until) {
        // Busy-wait so we actually simulate blocking work.
      }
    }
    for (var i = 0; i < _payload.segmentTexts.length; i++) {
      onSegment(
        SegmentEvent(
          index: i,
          nSegments: i + 1,
          t0Cs: i * 3000,
          t1Cs: (i + 1) * 3000,
          text: _payload.segmentTexts[i],
        ),
      );
    }
    return TranscriptResult(
      text: _payload.segmentTexts.join('\n'),
      cancelled: false,
    );
  }

  @override
  void dispose() {
    // Nothing to free for the fake.
  }
}
