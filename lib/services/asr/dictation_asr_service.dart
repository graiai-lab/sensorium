import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:sensorium/services/asr/medasr_post_processor.dart';
import 'package:sensorium/services/asr/model_paths.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

/// Dictation ASR service using MedASR solo (batch, VAD-segmented).
///
/// MedASR dominates on dictation benchmarks (18.42% WER on ezDI).
/// ROVER actually hurts for dictation since MedASR is so much better
/// than other models that fusion contaminates the output.
///
/// Audio is segmented by the AudioCaptureService's VAD, then each segment
/// is batch-recognized by MedASR. Text is appended after each segment
/// with a small delay (~segment duration).
class DictationAsrService extends ChangeNotifier {
  sherpa.OfflineRecognizer? _recognizer;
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

  bool get isInitialized => _isInitialized;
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
    if (_isInitialized) return Future.value(true);
    // Idempotent: parallel callers (pre-warm + lazy) share the same load.
    return _initFuture ??= _initializeOnce();
  }

  Future<bool> _initializeOnce() async {
    try {
      _statusMessage = 'Loading MedASR...';
      notifyListeners();

      final modelPath = await AsrModelPaths.medasrModel;
      final tokensPath = await AsrModelPaths.medasrTokens;

      debugPrint('Dictation ASR init: provider=cpu');
      _recognizer = sherpa.OfflineRecognizer(
        sherpa.OfflineRecognizerConfig(
          model: sherpa.OfflineModelConfig(
            medasr: sherpa.OfflineMedAsrCtcModelConfig(
              model: modelPath,
            ),
            tokens: tokensPath,
            numThreads: 2,
          ),
        ),
      );

      _isInitialized = true;
      _statusMessage = 'Ready';
      notifyListeners();
      return true;
    } on Exception catch (e) {
      _statusMessage = 'Init failed: $e';
      _initFuture = null; // allow retry on next attempt
      notifyListeners();
      return false;
    }
  }

  // Minimum samples for MedASR (0.5s at 16kHz). Shorter segments
  // crash the encoder subsampler with invalid input shape.
  static const int _minSamples = 8000;

  /// Recognize a VAD-segmented audio chunk and append the result.
  Future<void> processSegment(Float32List samples) async {
    if (!_isInitialized || _recognizer == null) return;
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
      final stream = _recognizer!.createStream()
        ..acceptWaveform(samples: samples, sampleRate: 16000);
      _recognizer!.decode(stream);
      final result = _recognizer!.getResult(stream);
      stream.free();

      debugPrint('MEDASR RAW: "${result.text}"');
      if (result.text.isNotEmpty) {
        _lastSegmentText = _postProcessor.process(
          result.text.trim(),
          previousText: _text.toString(),
        );
        debugPrint('MEDASR FORMATTED: "$_lastSegmentText"');
        if (_lastSegmentText.isNotEmpty) {
          if (_text.isNotEmpty) _text.write(' ');
          _text.write(_lastSegmentText);
          _textController.add(currentText);
        }
      }
    } on Exception catch (e) {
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
  // audio buffers. A 20s buffer decodes in ~300ms, well under the 1200ms
  // preview interval, so the main-isolate block at commit time is the
  // only latency we can't amortize away with the current architecture.
  Future<void> processPreview(Float32List samples) async {
    if (!_isInitialized || _recognizer == null) return;
    if (_previewInFlight || _isProcessing) return;
    if (samples.length < _minSamples) return;

    _previewInFlight = true;
    try {
      final stream = _recognizer!.createStream()
        ..acceptWaveform(samples: samples, sampleRate: 16000);
      _recognizer!.decode(stream);
      final result = _recognizer!.getResult(stream);
      stream.free();

      if (result.text.isEmpty) {
        _partialTextController.add('');
        return;
      }

      final formatted = _postProcessor.process(
        result.text.trim(),
        previousText: _text.toString(),
      );
      _partialTextController.add(formatted);
    } on Exception catch (e) {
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
    _recognizer?.free();
    unawaited(_textController.close());
    unawaited(_partialTextController.close());
    super.dispose();
  }
}
