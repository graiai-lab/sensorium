import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:sensorium/services/asr/model_paths.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

String get _provider => Platform.isAndroid ? 'nnapi' : 'cpu';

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
  bool _isProcessing = false;
  String _statusMessage = '';

  final StringBuffer _text = StringBuffer();
  final _textController = StreamController<String>.broadcast();

  bool get isInitialized => _isInitialized;
  bool get isProcessing => _isProcessing;
  String get currentText => _text.toString();
  String get statusMessage => _statusMessage;
  Stream<String> get textStream => _textController.stream;

  Future<bool> initialize() async {
    try {
      _statusMessage = 'Loading MedASR...';
      notifyListeners();

      final modelPath = await AsrModelPaths.medasrModel;
      final tokensPath = await AsrModelPaths.medasrTokens;

      debugPrint('Dictation ASR init: provider=$_provider');
      _recognizer = sherpa.OfflineRecognizer(
        sherpa.OfflineRecognizerConfig(
          model: sherpa.OfflineModelConfig(
            transducer: sherpa.OfflineTransducerModelConfig(
              encoder: modelPath,
            ),
            tokens: tokensPath,
            numThreads: 2,
            modelType: 'nemo_ctc',
            provider: _provider,
          ),
        ),
      );

      _isInitialized = true;
      _statusMessage = 'Ready';
      notifyListeners();
      return true;
    } on Exception catch (e) {
      _statusMessage = 'Init failed: $e';
      notifyListeners();
      return false;
    }
  }

  /// Recognize a VAD-segmented audio chunk and append the result.
  Future<void> processSegment(Float32List samples) async {
    if (!_isInitialized || _recognizer == null) return;

    _isProcessing = true;
    notifyListeners();

    try {
      final stream = _recognizer!.createStream()
        ..acceptWaveform(samples: samples, sampleRate: 16000);
      _recognizer!.decode(stream);
      final result = _recognizer!.getResult(stream);
      stream.free();

      if (result.text.isNotEmpty) {
        if (_text.isNotEmpty) _text.write(' ');
        _text.write(result.text.trim());
        _textController.add(currentText);
      }
    } on Exception catch (e) {
      debugPrint('Dictation ASR error: $e');
    } finally {
      _isProcessing = false;
      notifyListeners();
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
    super.dispose();
  }
}
