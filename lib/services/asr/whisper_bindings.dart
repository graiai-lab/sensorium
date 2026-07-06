import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

/// Thrown when the whisper native stack cannot be loaded on this
/// platform/ABI (e.g. x86_64 emulator — the vendored libs are arm64-only).
/// Callers treat this as "sim engine unavailable", not a crash.
class WhisperUnavailableException implements Exception {
  /// Creates the exception with the underlying loader [message].
  WhisperUnavailableException(this.message);

  /// Why loading failed.
  final String message;

  @override
  String toString() => 'WhisperUnavailableException: $message';
}

/// Native signature of the shim's per-segment progress callback
/// (`sw_segment_cb` in sensorium_whisper_shim.h). Fires on the
/// `sw_transcribe` caller thread — i.e. the worker isolate's own thread.
typedef SwSegmentCbNative =
    Void Function(
      Int32 segIndex,
      Int32 nSegments,
      Int64 t0,
      Int64 t1,
      Pointer<Utf8> text,
      Pointer<Void> userData,
    );

/// Native signature of `sw_init`.
typedef SwInitNative = Pointer<Void> Function(Pointer<Utf8>);
/// Dart signature of `sw_init`.
typedef SwInitDart = Pointer<Void> Function(Pointer<Utf8>);
/// Native signature of `sw_last_error`.
typedef SwLastErrorNative = Pointer<Utf8> Function();
/// Dart signature of `sw_last_error`.
typedef SwLastErrorDart = Pointer<Utf8> Function();
/// Native signature of `sw_transcribe`.
typedef SwTranscribeNative =
    Int32 Function(
      Pointer<Void>,
      Pointer<Float>,
      Int32,
      Int32,
      Pointer<NativeFunction<SwSegmentCbNative>>,
      Pointer<Void>,
    );
/// Dart signature of `sw_transcribe`.
typedef SwTranscribeDart =
    int Function(
      Pointer<Void>,
      Pointer<Float>,
      int,
      int,
      Pointer<NativeFunction<SwSegmentCbNative>>,
      Pointer<Void>,
    );
/// Native signature of `sw_result_text`.
typedef SwResultTextNative = Pointer<Utf8> Function(Pointer<Void>);
/// Dart signature of `sw_result_text`.
typedef SwResultTextDart = Pointer<Utf8> Function(Pointer<Void>);
/// Native signature of `sw_cancel`.
typedef SwCancelNative = Void Function(Pointer<Void>);
/// Dart signature of `sw_cancel`.
typedef SwCancelDart = void Function(Pointer<Void>);
/// Native signature of `sw_free`.
typedef SwFreeNative = Void Function(Pointer<Void>);
/// Dart signature of `sw_free`.
typedef SwFreeDart = void Function(Pointer<Void>);

/// Per-isolate loader + FFI surface for the whisper.cpp fork shim.
///
/// FFI bindings are per-isolate static state (same rule as sherpa's
/// `initBindings()` — see dictation_asr_service.dart). Every isolate that
/// touches the shim calls [init] first: the worker isolate for the full
/// surface, the main isolate for [cancelByAddress] only. [init] is
/// idempotent within an isolate; `dlopen` is refcounted process-wide, so
/// repeat opens are cheap.
///
/// Libraries are opened LEAF-FIRST (ggml-base → ggml-cpu → ggml → whisper
/// → shim) so every DT_NEEDED soname is already resolved in-process before
/// its dependent loads — this makes missing RUNPATHs in the vendored libs
/// irrelevant.
class WhisperBindings {
  WhisperBindings._(DynamicLibrary shim)
    : swInitFn = shim.lookupFunction<SwInitNative, SwInitDart>('sw_init'),
      swLastErrorFn = shim
          .lookupFunction<SwLastErrorNative, SwLastErrorDart>(
            'sw_last_error',
          ),
      swTranscribeFn = shim
          .lookupFunction<SwTranscribeNative, SwTranscribeDart>(
            'sw_transcribe',
          ),
      swResultTextFn = shim
          .lookupFunction<SwResultTextNative, SwResultTextDart>(
            'sw_result_text',
          ),
      swCancelFn = shim.lookupFunction<SwCancelNative, SwCancelDart>(
        'sw_cancel',
      ),
      swFreeFn = shim.lookupFunction<SwFreeNative, SwFreeDart>('sw_free');

  static WhisperBindings? _instance;

  /// `sw_init(model_path)` — returns the opaque context or nullptr.
  final SwInitDart swInitFn;

  /// `sw_last_error()` — message for the last init/transcribe failure.
  final SwLastErrorDart swLastErrorFn;

  /// `sw_transcribe(ctx, pcm, n, threads, cb, user_data)`.
  final SwTranscribeDart swTranscribeFn;

  /// `sw_result_text(ctx)` — full transcript, shim-owned memory.
  final SwResultTextDart swResultTextFn;

  /// `sw_cancel(ctx)` — atomic abort flag, callable from any thread.
  final SwCancelDart swCancelFn;

  /// `sw_free(ctx)`.
  final SwFreeDart swFreeFn;

  /// The isolate-local bindings. Call [init] first.
  static WhisperBindings get instance {
    final i = _instance;
    if (i == null) {
      throw StateError(
        'WhisperBindings.init() has not been called on this isolate',
      );
    }
    return i;
  }

  /// Whether [init] has succeeded on this isolate.
  static bool get isInitialized => _instance != null;

  /// Load the native stack on the current isolate. Idempotent.
  ///
  /// [libDir] overrides where the libraries are found — used by desktop
  /// tests (pointed at `third_party/whisper_native/linux/x64`) and by the
  /// worker payload. When null: Android opens bare sonames from the APK's
  /// native lib dir; Linux opens versioned names from the app bundle's
  /// `lib/` directory (next to the executable).
  ///
  /// Throws [WhisperUnavailableException] when loading fails (wrong ABI,
  /// missing vendored libs) — callers surface "sim mode unavailable".
  static void init({String? libDir}) {
    if (_instance != null) {
      return;
    }
    try {
      final DynamicLibrary shim;
      if (Platform.isAndroid) {
        // APK native lib dir is on the linker path; sonames are unversioned.
        DynamicLibrary.open('libggml-base.so');
        DynamicLibrary.open('libggml-cpu.so');
        DynamicLibrary.open('libggml.so');
        DynamicLibrary.open('libwhisper.so');
        shim = DynamicLibrary.open('libsensorium_whisper_shim.so');
      } else if (Platform.isLinux) {
        final dir =
            libDir ??
            '${File(Platform.resolvedExecutable).parent.path}/lib';
        DynamicLibrary.open('$dir/libggml-base.so.0');
        DynamicLibrary.open('$dir/libggml-cpu.so.0');
        DynamicLibrary.open('$dir/libggml.so.0');
        DynamicLibrary.open('$dir/libwhisper.so.1');
        shim = DynamicLibrary.open('$dir/libsensorium_whisper_shim.so');
      } else {
        throw WhisperUnavailableException(
          'unsupported platform: ${Platform.operatingSystem}',
        );
      }
      _instance = WhisperBindings._(shim);
    } on WhisperUnavailableException {
      rethrow;
    } on Object catch (e) {
      throw WhisperUnavailableException(e.toString());
    }
  }

  /// Test-only: forget the isolate-local instance so [init] can be
  /// exercised again with a different `libDir`.
  static void resetForTesting() {
    _instance = null;
  }

  /// Request abort of an in-flight transcription owned by another isolate.
  ///
  /// The worker ships its `sw_ctx*` address in its ready message; the main
  /// isolate calls this with that address. Safe only while the owning
  /// worker is alive and the address has not been freed — the transcriber
  /// enforces that ordering.
  static void cancelByAddress(int ctxAddr) {
    instance.swCancelFn(Pointer<Void>.fromAddress(ctxAddr));
  }
}
