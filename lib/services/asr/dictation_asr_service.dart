import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:sensorium/models/pipeline_capture.dart';
import 'package:sensorium/services/asr/isolated_offline_recognizer.dart';
import 'package:sensorium/services/asr/medasr_post_processor.dart';
import 'package:sensorium/services/asr/model_paths.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

/// Dictation ASR service using MedASR solo (batch, VAD-segmented).
///
/// MedASR dominates on dictation benchmarks: 17.1% WER on ezDI for this
/// int8 model on the pieces this app's VAD cuts (ossicles, 2026-12-08); the
/// best model that is not MedASR scored 25.9%.
/// ROVER actually hurts for dictation since MedASR is so much better
/// than other models that fusion contaminates the output.
///
/// Audio is segmented by the AudioCaptureService's VAD, then each segment
/// is batch-recognized by MedASR on a worker isolate (so commit decode
/// never blocks the main Dart isolate). Text is appended after each
/// segment with a small delay (~segment duration + ~1ms port round-trip).
class DictationAsrService extends ChangeNotifier {
  IsolatedOfflineRecognizer? _worker;
  bool _isInitialized = false;
  Future<bool>? _initFuture;
  bool _isProcessing = false;
  String _statusMessage = '';

  static const _postProcessor = MedasrPostProcessor();

  final StringBuffer _text = StringBuffer();
  final _textController = StreamController<String>.broadcast();
  final _partialTextController = StreamController<String>.broadcast();
  String _lastSegmentText = '';
  bool _previewInFlight = false;

  /// Invoked for each committed utterance with the raw MedASR decode and
  /// the post-processed text. Previews are NOT captured (transient
  /// re-decodes of the same audio, not pipeline output).
  void Function(DictationUtteranceCapture capture)? onUtteranceCaptured;

  bool get isInitialized => _isInitialized && (_worker?.isAlive ?? false);
  bool get isProcessing => _isProcessing;
  String get currentText => _text.toString();
  String get statusMessage => _statusMessage;
  Stream<String> get textStream => _textController.stream;

  /// Preview text emitted while an utterance is in flight. Each event is
  /// the full current decode of the accumulated audio (not a delta), so
  /// subscribers should replace — not append — previous preview content.
  /// An empty string means "clear the current preview."
  Stream<String> get partialTextStream => _partialTextController.stream;

  /// Consume the most recently recognized segment (returns it and
  /// clears it so it's not inserted twice).
  String consumeLastSegment() {
    final text = _lastSegmentText;
    _lastSegmentText = '';
    return text;
  }

  Future<bool> initialize() {
    if (_isInitialized && (_worker?.isAlive ?? false)) {
      return Future.value(true);
    }
    // Idempotent: parallel callers (pre-warm + lazy) share the same load.
    return _initFuture ??= _initializeOnce();
  }

  Future<bool> _initializeOnce() async {
    try {
      _statusMessage = 'Loading MedASR...';
      notifyListeners();

      // Resolve model paths on main — path_provider needs platform
      // channels, which background isolates don't get by default.
      final modelPath = await AsrModelPaths.medasrModel;
      final tokensPath = await AsrModelPaths.medasrTokens;

      debugPrint('Dictation ASR init: worker isolate, provider=cpu');
      _worker = IsolatedOfflineRecognizer(
        initPayload: MedasrInitPayload(
          modelPath: modelPath,
          tokensPath: tokensPath,
        ),
        handleBuilder: buildMedasrHandle,
        displayName: 'MedASR',
      );
      await _worker!.spawn();

      _isInitialized = true;
      _statusMessage = 'Ready';
      notifyListeners();
      return true;
    } on Object catch (e, stack) {
      debugPrint('Dictation ASR init error: $e');
      debugPrint('Stack: $stack');
      _statusMessage = 'Init failed: $e';
      _initFuture = null; // allow retry on next attempt
      _isInitialized = false;
      notifyListeners();
      return false;
    }
  }

  // Minimum samples for MedASR (0.5s at 16kHz). Shorter segments
  // crash the encoder subsampler with invalid input shape.
  static const int _minSamples = 8000;

  /// Recognize a VAD-segmented audio chunk and append the result.
  Future<void> processSegment(Float32List samples) async {
    if (!isInitialized || _worker == null) return;
    if (samples.length < _minSamples) {
      debugPrint(
        'Dictation: skipping short segment '
        '(${samples.length} samples)',
      );
      return;
    }

    _isProcessing = true;
    notifyListeners();

    try {
      final rawText = await _worker!.decode(samples);
      debugPrint('MEDASR RAW: "$rawText"');
      if (rawText.isNotEmpty) {
        _lastSegmentText = _postProcessor.process(
          rawText.trim(),
          previousText: _text.toString(),
        );
        debugPrint('MEDASR FORMATTED: "$_lastSegmentText"');
        onUtteranceCaptured?.call(
          DictationUtteranceCapture(
            rawText: rawText.trim(),
            formattedText: _lastSegmentText,
            audioSeconds: samples.length / 16000,
          ),
        );
        if (_lastSegmentText.isNotEmpty) {
          if (_text.isNotEmpty) _text.write(' ');
          _text.write(_lastSegmentText);
          _textController.add(currentText);
        }
      }
    } on Object catch (e) {
      debugPrint('Dictation ASR error: $e');
    } finally {
      _isProcessing = false;
      notifyListeners();
    }
  }

  /// Decode a preview of the in-flight utterance. Unlike [processSegment],
  /// this does NOT mutate [currentText] or the committed transcript — it
  /// only emits on [partialTextStream] so the UI can display tentative text.
  ///
  /// Dropped if a preview is already in flight, if a commit decode is
  /// running, or if [samples] is too short for the MedASR encoder.
  // Measured RTF on OnePlus 15 (CPU provider): 0.013-0.035 across 1.7-16s
  // audio buffers. A 20s buffer decodes in ~300ms. Worker isolate adds
  // ~1ms port round-trip on top — imperceptible.
  Future<void> processPreview(Float32List samples) async {
    if (!isInitialized || _worker == null) return;
    if (_previewInFlight || _isProcessing) return;
    if (samples.length < _minSamples) return;

    _previewInFlight = true;
    try {
      final rawText = await _worker!.decode(samples);

      if (rawText.isEmpty) {
        _partialTextController.add('');
        return;
      }

      final formatted = _postProcessor.process(
        rawText.trim(),
        previousText: _text.toString(),
      );
      _partialTextController.add(formatted);
    } on Object catch (e) {
      debugPrint('Dictation preview error: $e');
    } finally {
      _previewInFlight = false;
    }
  }

  /// Signal that any in-flight preview should be considered abandoned and
  /// that subscribers should clear their tentative UI state. The decode
  /// itself cannot be cancelled once sherpa has been called; this just
  /// drops the in-flight flag so the next tick is allowed through and
  /// emits an empty string to clear the UI.
  void clearPreview() {
    _previewInFlight = false;
    if (!_partialTextController.isClosed) {
      _partialTextController.add('');
    }
  }

  void reset() {
    _text.clear();
    _isProcessing = false;
    notifyListeners();
  }

  @override
  void dispose() {
    unawaited(_worker?.dispose());
    _worker = null;
    _isInitialized = false;
    unawaited(_textController.close());
    unawaited(_partialTextController.close());
    super.dispose();
  }
}

// =============================================================
// Worker-side: MedASR handle + builder + init payload.
// These must be top-level so Isolate.spawn can transfer them.
// =============================================================

/// Init payload for the MedASR worker. Paths resolved on main;
/// sherpa recognizer is constructed on the worker side from these
/// strings via [buildMedasrHandle]. Used by DictationAsrService and, for
/// drug fusion, by ConversationAsrService.
class MedasrInitPayload extends IsolatedRecognizerInitPayload {
  const MedasrInitPayload({
    required this.modelPath,
    required this.tokensPath,
    this.numThreads = 2,
  });

  final String modelPath;
  final String tokensPath;
  final int numThreads;
}

/// Top-level [HandleBuilder] that constructs a sherpa OfflineRecognizer
/// for MedASR on the worker isolate. Called inside the worker during
/// [IsolatedOfflineRecognizer.spawn].
RecognizerHandle buildMedasrHandle(IsolatedRecognizerInitPayload payload) {
  // sherpa-onnx FFI bindings are per-isolate static state. The worker
  // isolate has fresh Dart VM state, so we must call initBindings()
  // here before constructing any sherpa runtime object — the call in
  // main.dart only initializes the main isolate's bindings.
  sherpa.initBindings();
  final p = payload as MedasrInitPayload;
  final recognizer = sherpa.OfflineRecognizer(
    sherpa.OfflineRecognizerConfig(
      model: sherpa.OfflineModelConfig(
        medasr: sherpa.OfflineMedAsrCtcModelConfig(
          model: p.modelPath,
        ),
        tokens: p.tokensPath,
        numThreads: p.numThreads,
      ),
    ),
  );
  return _MedasrHandle(recognizer);
}

class _MedasrHandle implements RecognizerHandle {
  _MedasrHandle(this._recognizer);
  final sherpa.OfflineRecognizer _recognizer;

  @override
  String decode(Float32List samples) {
    final stream = _recognizer.createStream()
      ..acceptWaveform(samples: samples, sampleRate: 16000);
    _recognizer.decode(stream);
    final result = _recognizer.getResult(stream);
    stream.free();
    return result.text;
  }

  @override
  void dispose() {
    _recognizer.free();
  }
}
