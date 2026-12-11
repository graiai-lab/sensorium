import 'dart:async';
import 'dart:isolate';

/// The main-isolate half of a worker protocol: ports, readiness, death.
///
/// Both ASR workers (`IsolatedOfflineRecognizer`,
/// `IsolatedWhisperTranscriber`) had this written out separately — the
/// same three ports, the same ready completer, the same cleanup, the same
/// "the isolate died, fail what is in flight" (call census, 2026-09-22).
/// The protocol messages themselves stay with each worker: one decodes a
/// buffer, the other streams segments and can be cancelled.
///
/// The caller supplies [onMessage] for its own messages and [onDeath] to
/// fail whatever it has in flight, and calls [markReady] / [failReady]
/// when it recognises the worker's ready or init-error message.
class IsolateChannel {
  IsolateChannel({
    required this.displayName,
    required this.onMessage,
    required this.onDeath,
  });

  /// Names the ports, the isolate and the errors.
  final String displayName;

  /// Every message from the worker, in arrival order.
  final void Function(Object? message) onMessage;

  /// The worker died without a graceful dispose. The caller fails its
  /// in-flight work with the error it is given.
  final void Function(StateError error) onDeath;

  SendPort? _workerSend;
  ReceivePort? _mainReceive;
  ReceivePort? _errorPort;
  ReceivePort? _exitPort;
  StreamSubscription<dynamic>? _responseSub;
  Completer<void>? _ready;
  Completer<void>? _exited;
  bool _isAlive = false;
  bool _isDisposing = false;

  /// The worker's port, once it has said it is ready.
  SendPort? get workerSend => _workerSend;

  /// Ready and not disposed.
  bool get isAlive => _isAlive;

  /// [beginDispose] has been called.
  bool get isDisposing => _isDisposing;

  /// Completes when the worker isolate has terminated, by any route: a
  /// graceful exit, a crash, or a failed start. Await it before [cleanup],
  /// which closes the port it arrives on. Already complete when nothing was
  /// spawned.
  Future<void> get exited => _exited?.future ?? Future<void>.value();

  /// Spawn [entrypoint] with the message [build] makes from this
  /// channel's own [SendPort], and wait for [markReady].
  ///
  /// Throws [StateError] if the channel is already alive, and whatever
  /// [failReady] was given if the worker cannot start; the ports are
  /// closed before the error leaves.
  Future<void> spawn<M>(
    void Function(M message) entrypoint,
    M Function(SendPort mainSend) build,
  ) async {
    if (_isAlive) {
      throw StateError('$displayName worker is already alive');
    }
    _mainReceive = ReceivePort('$displayName-main');
    _errorPort = ReceivePort('$displayName-error');
    _exitPort = ReceivePort('$displayName-exit');
    _ready = Completer<void>();
    final exited = _exited = Completer<void>();

    _responseSub = _mainReceive!.listen(onMessage);
    _errorPort!.listen((_) => handleDeath());
    _exitPort!.listen((_) {
      handleDeath();
      if (!exited.isCompleted) exited.complete();
    });

    try {
      await Isolate.spawn(
        entrypoint,
        build(_mainReceive!.sendPort),
        onError: _errorPort!.sendPort,
        onExit: _exitPort!.sendPort,
        debugName: '$displayName-worker',
      );
      await _ready!.future;
    } on Object {
      await cleanup();
      rethrow;
    }
  }

  /// The worker is ready on [workerSend]; [spawn] returns.
  void markReady(SendPort workerSend) {
    _workerSend = workerSend;
    _isAlive = true;
    if (_ready?.isCompleted == false) _ready!.complete();
  }

  /// The worker could not start; [spawn] throws with [message].
  void failReady(String message) {
    _isAlive = false;
    if (_ready?.isCompleted == false) {
      _ready!.completeError(
        StateError('$displayName init failed: $message'),
      );
    }
  }

  /// The worker died. Silent during a graceful dispose, and after a
  /// death already handled.
  void handleDeath() {
    if (_isDisposing) return;
    if (!_isAlive && (_ready?.isCompleted ?? false)) return;
    _isAlive = false;
    final err = StateError('$displayName worker isolate died unexpectedly');
    if (_ready != null && !_ready!.isCompleted) _ready!.completeError(err);
    _workerSend = null;
    onDeath(err);
  }

  /// Mark a graceful dispose, so a later exit message is not a death.
  /// Returns false when dispose was already begun.
  bool beginDispose() {
    if (_isDisposing) return false;
    _isDisposing = true;
    return true;
  }

  /// The worker is being disposed: stop treating it as alive.
  void markDisposed() => _isAlive = false;

  /// Close every port. Idempotent.
  Future<void> cleanup() async {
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
}
