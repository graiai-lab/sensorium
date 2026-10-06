import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

/// Thrown when none of the default paths for `liblens_ort` can be loaded.
/// Includes the dlopen error from every attempted path.
class OrtBridgeLoadException implements Exception {
  OrtBridgeLoadException({required this.paths, required this.errors});

  final List<String> paths;
  final List<String> errors;

  @override
  String toString() =>
      'OrtBridgeLoadException: could not load lens_ort native library.\n'
      'Tried ${paths.length} path(s):\n'
      '${errors.map((e) => '  - $e').join('\n')}';
}

/// FFI bridge to the lens_ort native library.
/// This wraps a thin C layer that calls the ONNX Runtime C API.
class OrtBridge {
  late final DynamicLibrary _lib;

  // Native function bindings
  late final int Function(Pointer<Utf8>) _init;
  late final int Function(Pointer<Utf8>, int) _createSession;
  late final int Function(
    int,
    Pointer<Int64>,
    Pointer<Int64>,
    int,
    Pointer<Float>,
    int,
  )
  _run;
  late final void Function(int) _releaseSession;
  late final void Function() _cleanup;
  late final Pointer<Utf8> Function() _getError;

  OrtBridge({String? libPath}) {
    // liblens_ort.so has a NEEDED reference to libonnxruntime.so's
    // OrtGetApiBase. Dart's DynamicLibrary.open uses RTLD_LOCAL, so
    // its symbols are not visible to subsequent dlopens. We must call
    // dlopen() directly with RTLD_GLOBAL so the ORT symbols enter the
    // process-wide symbol table and liblens_ort.so can resolve them.
    if (Platform.isAndroid || Platform.isLinux) {
      _preloadOrtGlobal();
    }

    if (libPath != null) {
      _lib = DynamicLibrary.open(libPath);
    } else {
      final paths = _defaultLibPaths();
      final errors = <String>[];
      DynamicLibrary? loaded;
      for (final path in paths) {
        try {
          loaded = DynamicLibrary.open(path);
          break;
          // DynamicLibrary.open throws ArgumentError (an Error,
          // not Exception), so we must catch broadly here.
          // ignore: avoid_catches_without_on_clauses
        } catch (e) {
          errors.add('$path: $e');
        }
      }
      if (loaded == null) {
        throw OrtBridgeLoadException(paths: paths, errors: errors);
      }
      _lib = loaded;
    }

    _init = _lib
        .lookup<NativeFunction<Int32 Function(Pointer<Utf8>)>>(
          'lens_ort_init',
        )
        .asFunction();

    _createSession = _lib
        .lookup<NativeFunction<Int64 Function(Pointer<Utf8>, Int32)>>(
          'lens_ort_create_session',
        )
        .asFunction();

    _run = _lib
        .lookup<
          NativeFunction<
            Int32 Function(
              Int64,
              Pointer<Int64>,
              Pointer<Int64>,
              Int32,
              Pointer<Float>,
              Int32,
            )
          >
        >(
          'lens_ort_run',
        )
        .asFunction();

    _releaseSession = _lib
        .lookup<NativeFunction<Void Function(Int64)>>(
          'lens_ort_release_session',
        )
        .asFunction();

    _cleanup = _lib
        .lookup<NativeFunction<Void Function()>>(
          'lens_ort_cleanup',
        )
        .asFunction();

    _getError = _lib
        .lookup<NativeFunction<Pointer<Utf8> Function()>>(
          'lens_ort_get_error',
        )
        .asFunction();
  }

  List<String> _defaultLibPaths() {
    if (Platform.isLinux) {
      return [
        'liblens_ort.so',
        './liblens_ort.so',
        '/usr/local/lib/liblens_ort.so',
      ];
    } else if (Platform.isAndroid) {
      return ['liblens_ort.so'];
    } else if (Platform.isMacOS || Platform.isIOS) {
      return ['liblens_ort.dylib'];
    }
    return ['liblens_ort.so'];
  }

  List<String> _ortLibPaths() {
    if (Platform.isAndroid) {
      return ['libonnxruntime.so'];
    } else if (Platform.isLinux) {
      return [
        'libonnxruntime.so',
        './libonnxruntime.so',
        '/usr/local/lib/libonnxruntime.so',
      ];
    }
    return [];
  }

  // Bionic + glibc use the same dlfcn.h numeric constants.
  static const int _rtldLazy = 1;
  static const int _rtldGlobal = 0x100;

  /// Preload libonnxruntime.so via raw dlopen() with RTLD_GLOBAL so its
  /// symbols (e.g. OrtGetApiBase) are visible to subsequent dlopens of
  /// wrapper libraries that have a NEEDED reference to it. Dart's
  /// DynamicLibrary.open uses RTLD_LOCAL and is not sufficient here.
  void _preloadOrtGlobal() {
    final DynamicLibrary libdl;
    try {
      libdl = DynamicLibrary.process();
      // DynamicLibrary.process can throw on some platforms; if so,
      // there's nothing more we can do — fall through and let the
      // wrapper open produce a clear error.
      // ignore: avoid_catches_without_on_clauses
    } catch (_) {
      return;
    }

    final Pointer<Void> Function(Pointer<Utf8>, int) dlopen;
    try {
      dlopen = libdl
          .lookupFunction<
            Pointer<Void> Function(Pointer<Utf8>, Int32),
            Pointer<Void> Function(Pointer<Utf8>, int)
          >('dlopen');
      // lookupFunction throws ArgumentError (an Error) if the symbol is
      // not found; catch broadly since there is nothing useful to do.
      // ignore: avoid_catches_without_on_clauses
    } catch (_) {
      return;
    }

    for (final path in _ortLibPaths()) {
      final pathPtr = path.toNativeUtf8();
      try {
        final handle = dlopen(pathPtr, _rtldLazy | _rtldGlobal);
        if (handle != nullptr) {
          return;
        }
      } finally {
        calloc.free(pathPtr);
      }
    }
  }

  /// Initialize the ONNX Runtime environment.
  void init({String? ortLibPath}) {
    final pathPtr = ortLibPath != null
        ? ortLibPath.toNativeUtf8()
        : nullptr.cast<Utf8>();
    final result = _init(pathPtr);
    if (ortLibPath != null) calloc.free(pathPtr);

    if (result != 0) {
      throw OrtException(
        'Failed to initialize ORT: '
        '${_getError().toDartString()}',
      );
    }
  }

  /// Create a session for the given ONNX model.
  /// Returns a session handle.
  int createSession(String modelPath, int numThreads) {
    final pathPtr = modelPath.toNativeUtf8();
    final handle = _createSession(pathPtr, numThreads);
    calloc.free(pathPtr);

    if (handle <= 0) {
      throw OrtException(
        'Failed to create session: '
        '${_getError().toDartString()}',
      );
    }
    return handle;
  }

  /// Run inference and return raw logits.
  ///
  /// Returns a Float32List of shape [seqLen * numLabels].
  Float32List run(
    int sessionHandle,
    List<int> inputIds,
    List<int> attentionMask, {
    required int numLabels,
  }) {
    final seqLen = inputIds.length;
    assert(
      attentionMask.length == seqLen,
      'attentionMask length must equal inputIds length',
    );

    // Allocate native memory for inputs and output
    final inputIdsPtr = calloc<Int64>(seqLen);
    final attnMaskPtr = calloc<Int64>(seqLen);
    final outputPtr = calloc<Float>(seqLen * numLabels);

    try {
      // Copy input data
      for (var i = 0; i < seqLen; i++) {
        inputIdsPtr[i] = inputIds[i];
        attnMaskPtr[i] = attentionMask[i];
      }

      final result = _run(
        sessionHandle,
        inputIdsPtr,
        attnMaskPtr,
        seqLen,
        outputPtr,
        numLabels,
      );

      if (result != 0) {
        throw OrtException(
          'Inference failed: '
          '${_getError().toDartString()}',
        );
      }

      // Copy output to Dart
      final output = Float32List(seqLen * numLabels);
      for (var i = 0; i < output.length; i++) {
        output[i] = outputPtr[i];
      }
      return output;
    } finally {
      calloc
        ..free(inputIdsPtr)
        ..free(attnMaskPtr)
        ..free(outputPtr);
    }
  }

  void releaseSession(int handle) => _releaseSession(handle);
  void cleanup() => _cleanup();
}

class OrtException implements Exception {
  final String message;
  OrtException(this.message);
  @override
  String toString() => 'OrtException: $message';
}
