import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:sensorium/models/transcription_segment.dart';
import 'package:sensorium/services/asr/model_paths.dart';
import 'package:sensorium/services/asr/rover_fusion.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

String get _provider => Platform.isAndroid ? 'nnapi' : 'cpu';

/// Conversation ASR service using whisper-distil + sensevoice ROVER fusion.
///
/// Unlike dictator's streaming+batch approach, conversation mode uses
/// two batch models since real-time display isn't needed. VAD segments
/// the audio, both models run on each segment, ROVER fuses the results.
class ConversationAsrService extends ChangeNotifier {
  // Whisper-distil is model1 (better: 13.47% vs 14.83%)
  // Without per-word confidence from sherpa-onnx,
  // we bias toward whisper-distil.
  // TODO(grey): Wire in ConfidenceCalibrator when sherpa_onnx
  // Dart exposes word confidences
  final ROVERFusion _roverFusion = ROVERFusion(
    model1Weight: 0.55,
    model2Weight: 0.45,
  );

  sherpa.OfflineRecognizer? _whisperRecognizer;
  sherpa.OfflineRecognizer? _sensevoiceRecognizer;

  bool _isInitialized = false;
  bool _isProcessing = false;
  String _transcript = '';
  String _statusMessage = '';

  // Segment tracking
  final List<TranscriptionSegment> _segments = [];
  int _segmentCounter = 0;

  bool get isInitialized => _isInitialized;
  bool get isProcessing => _isProcessing;
  String get transcript => _transcript;
  String get statusMessage => _statusMessage;
  List<TranscriptionSegment> get segments => List.unmodifiable(_segments);

  Future<bool> initialize() async {
    try {
      _statusMessage = 'Loading whisper-distil...';
      notifyListeners();
      // Yield to let UI update before blocking FFI call
      await Future<void>.delayed(Duration.zero);

      final whisperEncoder = await AsrModelPaths.whisperDistilEncoder;
      final whisperDecoder = await AsrModelPaths.whisperDistilDecoder;
      final whisperTokens = await AsrModelPaths.whisperDistilTokens;
      debugPrint('ASR init: encoder=$whisperEncoder');
      debugPrint('ASR init: decoder=$whisperDecoder');
      debugPrint('ASR init: tokens=$whisperTokens');
      debugPrint('ASR init: provider=$_provider');

      _whisperRecognizer = sherpa.OfflineRecognizer(
        sherpa.OfflineRecognizerConfig(
          model: sherpa.OfflineModelConfig(
            whisper: sherpa.OfflineWhisperModelConfig(
              encoder: whisperEncoder,
              decoder: whisperDecoder,
            ),
            tokens: whisperTokens,
            numThreads: 2,
            provider: _provider,
          ),
        ),
      );

      _statusMessage = 'Loading sensevoice...';
      notifyListeners();
      await Future<void>.delayed(Duration.zero);

      final svModel = await AsrModelPaths.sensevoiceModel;
      final svTokens = await AsrModelPaths.sensevoiceTokens;

      _sensevoiceRecognizer = sherpa.OfflineRecognizer(
        sherpa.OfflineRecognizerConfig(
          model: sherpa.OfflineModelConfig(
            senseVoice: sherpa.OfflineSenseVoiceModelConfig(
              model: svModel,
            ),
            tokens: svTokens,
            numThreads: 2,
            provider: _provider,
          ),
        ),
      );

      _isInitialized = true;
      _statusMessage = 'Ready';
      notifyListeners();
      return true;
    } on Exception catch (e, stack) {
      debugPrint('ASR init error: $e');
      debugPrint('Stack: $stack');
      _statusMessage = 'Init failed: $e';
      notifyListeners();
      return false;
    }
  }

  /// Process a complete audio segment through both models + ROVER.
  Future<TranscriptionSegment> processSegment(
    Float32List audioSamples,
    Duration startTime,
    Duration endTime,
  ) async {
    debugPrint('processSegment: ${audioSamples.length} samples '
        '(${(audioSamples.length / 16000).toStringAsFixed(1)}s)');

    _isProcessing = true;
    notifyListeners();

    final segmentId = 'seg_${_segmentCounter++}';
    final segment = TranscriptionSegment(
      id: segmentId,
      startTime: startTime,
      endTime: endTime,
    );

    try {
      // Run both models in parallel
      final results = await Future.wait([
        _recognizeWithWhisper(audioSamples),
        _recognizeWithSensevoice(audioSamples),
      ]);

      final whisperText = results[0];
      final sensevoiceText = results[1];

      segment
        ..updateFromStream1(whisperText)
        ..completeStream1()
        ..updateFromStream2(sensevoiceText);

      // ROVER fusion
      final fusedText = _roverFusion.fuse(
        text1: whisperText,
        text2: sensevoiceText,
      );

      segment
        ..setFusedText(fusedText, 0.85)
        ..finalize();

      _segments.add(segment);
      _updateTranscript();
    } on Exception catch (e) {
      debugPrint('Segment processing error: $e');
      segment.finalize();
    }

    _isProcessing = false;
    notifyListeners();
    return segment;
  }

  Future<String> _recognizeWithWhisper(Float32List samples) async {
    if (_whisperRecognizer == null) return '';
    final stream = _whisperRecognizer!.createStream()
      ..acceptWaveform(samples: samples, sampleRate: 16000);
    _whisperRecognizer!.decode(stream);
    final result = _whisperRecognizer!.getResult(stream);
    stream.free();
    return result.text;
  }

  Future<String> _recognizeWithSensevoice(Float32List samples) async {
    if (_sensevoiceRecognizer == null) return '';
    final stream = _sensevoiceRecognizer!.createStream()
      ..acceptWaveform(samples: samples, sampleRate: 16000);
    _sensevoiceRecognizer!.decode(stream);
    final result = _sensevoiceRecognizer!.getResult(stream);
    stream.free();
    return result.text;
  }

  void _updateTranscript() {
    final buffer = StringBuffer();
    for (final segment in _segments) {
      if (buffer.isNotEmpty) buffer.write(' ');
      buffer.write(segment.displayText);
    }
    _transcript = buffer.toString();
  }

  void reset() {
    _segments.clear();
    _segmentCounter = 0;
    _transcript = '';
    _isProcessing = false;
    notifyListeners();
  }

  @override
  void dispose() {
    _whisperRecognizer?.free();
    _sensevoiceRecognizer?.free();
    super.dispose();
  }
}
