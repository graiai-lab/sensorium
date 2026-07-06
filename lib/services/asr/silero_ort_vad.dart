import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:sensorium/services/asr/model_paths.dart';
import 'package:sensorium/services/asr/whisper_bindings.dart'
    show WhisperUnavailableException;

/// Native signature of `ss_vad_probs`.
typedef SsVadProbsNative =
    Int32 Function(
      Pointer<Utf8>,
      Pointer<Utf8>,
      Pointer<Float>,
      Int32,
      Pointer<Pointer<Float>>,
    );

/// Dart signature of `ss_vad_probs`.
typedef SsVadProbsDart =
    int Function(
      Pointer<Utf8>,
      Pointer<Utf8>,
      Pointer<Float>,
      int,
      Pointer<Pointer<Float>>,
    );

/// Native signature of `ss_probs_free`.
typedef SsProbsFreeNative = Void Function(Pointer<Float>);

/// Dart signature of `ss_probs_free`.
typedef SsProbsFreeDart = void Function(Pointer<Float>);

/// Native signature of `ss_last_error`.
typedef SsLastErrorNative = Pointer<Utf8> Function();

/// Dart signature of `ss_last_error`.
typedef SsLastErrorDart = Pointer<Utf8> Function();

/// faster-whisper-exact silero v6 VAD probabilities for sim-mode
/// compaction, via `libsensorium_silero_shim.so`.
///
/// The shim dlopens the libonnxruntime.so that sherpa-onnx ALREADY bundles
/// in this app (the lens_ort coupling rule: never link a second ORT into a
/// process that vendors sherpa's). Measured bit-parity with the fw fixture
/// probs on sim1: max |Δ| 5e-7, zero hysteresis-threshold flips
/// (2026-07-06). This replaced two measured-wrong sources — whisper.cpp's
/// ggml silero v5 (diverges in silence gaps: 1 segment where fw cuts 4)
/// and the `vad` pub package (v5, ~45ms/frame, deleted real speech on
/// quiet RMS-0.02 audio on-device).
class SileroOrtVad {
  SileroOrtVad._(DynamicLibrary shim)
    : vadProbsFn = shim.lookupFunction<SsVadProbsNative, SsVadProbsDart>(
        'ss_vad_probs',
      ),
      probsFreeFn = shim.lookupFunction<SsProbsFreeNative, SsProbsFreeDart>(
        'ss_probs_free',
      ),
      lastErrorFn = shim.lookupFunction<SsLastErrorNative, SsLastErrorDart>(
        'ss_last_error',
      );

  static SileroOrtVad? _instance;

  /// `ss_vad_probs(ort_lib, model, pcm, n, out)`.
  final SsVadProbsDart vadProbsFn;

  /// `ss_probs_free(probs)`.
  final SsProbsFreeDart probsFreeFn;

  /// `ss_last_error()`.
  final SsLastErrorDart lastErrorFn;

  /// The isolate-local bindings. Call [init] first.
  static SileroOrtVad get instance {
    final i = _instance;
    if (i == null) {
      throw StateError(
        'SileroOrtVad.init() has not been called on this isolate',
      );
    }
    return i;
  }

  /// Load the shim on the current isolate. Idempotent (same per-isolate
  /// rule as `WhisperBindings.init`).
  ///
  /// [libDir] overrides where the shim is found — desktop tests point it
  /// at `third_party/whisper_native/linux/x64`. When null: Android opens
  /// the bare soname from the APK's native lib dir; Linux opens it from
  /// the app bundle's `lib/` directory.
  static void init({String? libDir}) {
    if (_instance != null) {
      return;
    }
    try {
      final DynamicLibrary shim;
      if (Platform.isAndroid) {
        shim = DynamicLibrary.open('libsensorium_silero_shim.so');
      } else if (Platform.isLinux) {
        final dir =
            libDir ?? '${File(Platform.resolvedExecutable).parent.path}/lib';
        shim = DynamicLibrary.open('$dir/libsensorium_silero_shim.so');
      } else {
        throw WhisperUnavailableException(
          'unsupported platform: ${Platform.operatingSystem}',
        );
      }
      _instance = SileroOrtVad._(shim);
    } on WhisperUnavailableException {
      rethrow;
    } on Object catch (e) {
      throw WhisperUnavailableException(e.toString());
    }
  }

  /// Test-only: forget the isolate-local instance.
  static void resetForTesting() {
    _instance = null;
  }

  /// The libonnxruntime.so the shim should dlopen — always sherpa's own
  /// copy. Android: the APK native lib dir is on the linker path, so the
  /// bare soname resolves to the sherpa-bundled (and usually already
  /// loaded) runtime. Linux: sherpa's plugin bundles it next to the
  /// executable's `lib/`; fall back to the system copy for bare `flutter
  /// test` runs where no bundle exists.
  static String defaultOrtLibPath() {
    if (Platform.isAndroid) {
      return 'libonnxruntime.so';
    }
    final bundled =
        '${File(Platform.resolvedExecutable).parent.path}/lib/'
        'libonnxruntime.so';
    if (File(bundled).existsSync()) {
      return bundled;
    }
    return '/usr/local/lib/libonnxruntime.so';
  }

  /// Production probability source for `SimVadCompactor`: silero v6
  /// per-window speech probabilities, computed on a short-lived background
  /// isolate (never the main isolate — the on-device freeze rule).
  static Future<List<double>> probs(Float32List audio) async {
    final modelPath = await _ensureModelFile();
    return probsWithModel(audio, modelPath);
  }

  /// Testable core of [probs]: explicit model/ORT/shim locations.
  @visibleForTesting
  static Future<List<double>> probsWithModel(
    Float32List audio,
    String modelPath, {
    String? libDir,
    String? ortLibPath,
  }) {
    final ortLib = ortLibPath ?? defaultOrtLibPath();
    return Isolate.run(() {
      init(libDir: libDir);
      final b = instance;
      final pcm = calloc<Float>(audio.length);
      final out = calloc<Pointer<Float>>();
      final ortPtr = ortLib.toNativeUtf8();
      final modelPtr = modelPath.toNativeUtf8();
      try {
        pcm.asTypedList(audio.length).setAll(0, audio);
        final n = b.vadProbsFn(ortPtr, modelPtr, pcm, audio.length, out);
        if (n < 0) {
          throw StateError(
            'silero VAD failed: ${b.lastErrorFn().toDartString()}',
          );
        }
        final result = List<double>.from(out.value.asTypedList(n));
        b.probsFreeFn(out.value);
        return result;
      } finally {
        calloc
          ..free(modelPtr)
          ..free(ortPtr)
          ..free(out)
          ..free(pcm);
      }
    });
  }

  /// Extract the bundled silero v6 model (1.2MB asset, faster-whisper's
  /// own copy) to a real file once — the C API needs a filesystem path.
  static Future<String> _ensureModelFile() async {
    final path = '${await AsrModelPaths.basePath}/silero_vad_v6.onnx';
    final file = File(path);
    if (!file.existsSync()) {
      final bytes = await rootBundle.load('assets/vad/silero_vad_v6.onnx');
      await file.writeAsBytes(bytes.buffer.asUint8List(), flush: true);
    }
    return path;
  }
}
