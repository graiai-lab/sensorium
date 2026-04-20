import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:sensorium/models/transcription_segment.dart';
import 'package:sensorium/services/asr/model_paths.dart';
import 'package:sensorium/services/asr/speaker_diarization_service.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

String get _provider => Platform.isAndroid ? 'nnapi' : 'cpu';

/// Conversation ASR service using Parakeet-TDT 0.6B v2 solo.
///
/// Replaced whisper-distil + sensevoice ROVER fusion (2026-04-20).
/// Malleus experiment showed Parakeet solo (13.76% WER) within 0.71pp of
/// the fused (13.05%) at half the compute and a single model to load.
class ConversationAsrService extends ChangeNotifier {
  sherpa.OfflineRecognizer? _parakeetRecognizer;
  final SpeakerDiarizationService _diarization = SpeakerDiarizationService();

  bool _isInitialized = false;
  bool _isProcessing = false;
  String _transcript = '';
  String _statusMessage = '';

  final List<TranscriptionSegment> _segments = [];
  int _segmentCounter = 0;

  bool get isInitialized => _isInitialized;
  bool get isProcessing => _isProcessing;
  String get transcript => _transcript;
  String get statusMessage => _statusMessage;
  List<TranscriptionSegment> get segments => List.unmodifiable(_segments);

  Future<bool> initialize() async {
    try {
      _statusMessage = 'Loading Parakeet-TDT...';
      notifyListeners();
      // Yield to let UI update before blocking FFI call
      await Future<void>.delayed(Duration.zero);

      final encoder = await AsrModelPaths.parakeetEncoder;
      final decoder = await AsrModelPaths.parakeetDecoder;
      final joiner = await AsrModelPaths.parakeetJoiner;
      final tokens = await AsrModelPaths.parakeetTokens;
      debugPrint('ASR init: encoder=$encoder');
      debugPrint('ASR init: decoder=$decoder');
      debugPrint('ASR init: joiner=$joiner');
      debugPrint('ASR init: tokens=$tokens');
      debugPrint('ASR init: provider=$_provider');

      _parakeetRecognizer = sherpa.OfflineRecognizer(
        sherpa.OfflineRecognizerConfig(
          model: sherpa.OfflineModelConfig(
            transducer: sherpa.OfflineTransducerModelConfig(
              encoder: encoder,
              decoder: decoder,
              joiner: joiner,
            ),
            tokens: tokens,
            modelType: 'nemo_transducer',
            numThreads: 2,
            provider: _provider,
          ),
        ),
      );

      // Speaker diarization is optional — don't block ASR if unavailable
      final availability = await AsrModelPaths.checkAvailability();
      if (availability['speaker-diarization'] ?? false) {
        _statusMessage = 'Loading speaker models...';
        notifyListeners();
        await Future<void>.delayed(Duration.zero);
        await _diarization.initialize();
      }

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

  /// Process a complete audio segment through Parakeet.
  Future<TranscriptionSegment> processSegment(
    Float32List audioSamples,
    Duration startTime,
    Duration endTime,
  ) async {
    final durationS = audioSamples.length / 16000;
    debugPrint('processSegment: ${audioSamples.length} samples '
        '(${durationS.toStringAsFixed(1)}s)');

    _isProcessing = true;
    notifyListeners();

    final segmentId = 'seg_${_segmentCounter++}';
    final segment = TranscriptionSegment(
      id: segmentId,
      startTime: startTime,
      endTime: endTime,
    );

    _segments.add(segment);

    try {
      // Run ASR + diarization in parallel
      final asrFuture = _recognizeWithParakeet(audioSamples);

      if (_diarization.isInitialized) {
        segment.speakerId = _diarization.assignSpeaker(audioSamples);
      }

      final text = await asrFuture;
      debugPrint('PARAKEET: $text');

      segment
        ..setFusedText(text, 0.85)
        ..finalize();
      _updateTranscript();
    } on Exception catch (e) {
      debugPrint('Segment processing error: $e');
      segment.finalize();
    }

    _isProcessing = false;
    notifyListeners();
    return segment;
  }

  Future<String> _recognizeWithParakeet(Float32List samples) async {
    if (_parakeetRecognizer == null) return '';
    final stream = _parakeetRecognizer!.createStream()
      ..acceptWaveform(samples: samples, sampleRate: 16000);
    _parakeetRecognizer!.decode(stream);
    final result = _parakeetRecognizer!.getResult(stream);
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
    _parakeetRecognizer?.free();
    _diarization.dispose();
    super.dispose();
  }
}
