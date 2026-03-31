import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:sensorium/models/transcription_segment.dart';
import 'package:sensorium/services/asr/model_paths.dart';
import 'package:sensorium/services/asr/rover_fusion.dart';
import 'package:sensorium/services/asr/speaker_diarization_service.dart';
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
  final SpeakerDiarizationService _diarization = SpeakerDiarizationService();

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
              language: 'en',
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
              language: 'en',
            ),
            tokens: svTokens,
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

  /// Process a complete audio segment through both models + ROVER.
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

    // Normalize audio amplitude — phone mics can be quiet
    final normalized = _normalizeAudio(audioSamples);

    try {
      // Start ASR + diarization in parallel
      final whisperFuture = _recognizeWithWhisper(normalized);
      final sensevoiceFuture = _recognizeWithSensevoice(normalized);

      // Speaker diarization (non-blocking — runs on audio while ASR processes)
      if (_diarization.isInitialized) {
        segment.speakerId = _diarization.assignSpeaker(normalized);
      }

      // Show whisper result as soon as it's ready (real-time display)
      final whisperText = await whisperFuture;
      segment
        ..updateFromStream1(whisperText)
        ..completeStream1();
      _updateTranscript();
      notifyListeners(); // UI updates with whisper text immediately

      // Wait for sensevoice, then fuse
      final sensevoiceText = await sensevoiceFuture;
      segment.updateFromStream2(sensevoiceText);

      debugPrint('WHISPER:  $whisperText');
      debugPrint('SENSEV:   $sensevoiceText');

      final fusedText = _roverFusion.fuse(
        text1: whisperText,
        text2: sensevoiceText,
      );

      debugPrint('ROVER:    $fusedText');

      segment
        ..setFusedText(fusedText, 0.85)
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

  /// Normalize audio to use full amplitude range.
  /// Phone mics often produce quiet audio — ASR models work better louder.
  static Float32List _normalizeAudio(Float32List samples) {
    var peak = 0.0;
    for (final s in samples) {
      final abs = s.abs();
      if (abs > peak) peak = abs;
    }
    if (peak < 0.01) return samples; // silence — don't amplify noise
    if (peak > 0.9) return samples; // already loud enough

    final gain = 0.95 / peak;
    final out = Float32List(samples.length);
    for (var i = 0; i < samples.length; i++) {
      out[i] = samples[i] * gain;
    }
    debugPrint('Audio normalized: peak=${peak.toStringAsFixed(3)} '
        'gain=${gain.toStringAsFixed(1)}x');
    return out;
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
    _diarization.dispose();
    super.dispose();
  }
}
