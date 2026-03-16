import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:sensorium/models/encounter.dart';
import 'package:sensorium/services/asr/circular_buffer.dart';
import 'package:sensorium/services/asr/conversation_asr_service.dart';
import 'package:sensorium/services/asr/dictation_asr_service.dart';
import 'package:vad/vad.dart';

/// Audio capture service — bridges microphone input to ASR services.
///
/// Uses the `vad` package for mic capture + speech activity detection.
/// Both modes use VAD-segmented batch processing:
///
/// **Conversation mode**: Speech segments →
/// ConversationAsrService.processSegment()
/// for dual-model (whisper-distil + sensevoice)
/// ROVER fusion.
///
/// **Dictation mode**: Speech segments → DictationAsrService.processSegment()
/// for MedASR solo batch recognition.
class AudioCaptureService extends ChangeNotifier {
  static const int _sampleRate = 16000;
  static const int _preRollMs = 200;
  static const int _preRollSamples = (_sampleRate * _preRollMs) ~/ 1000;
  // Force-flush segments longer than this to avoid decode timeouts / ANR
  static const int _maxSegmentSeconds = 10;
  static const int _maxSegmentSamples = _sampleRate * _maxSegmentSeconds;

  late final VadHandler _vadHandler;
  bool _vadCreated = false;

  // External services (injected)
  ConversationAsrService? _conversationAsr;
  DictationAsrService? _dictationAsr;

  // State
  EncounterMode _mode = EncounterMode.conversation;
  bool _isRecording = false;
  bool _permissionsGranted = false;

  // Speech segment tracking (both modes)
  final CircularBuffer _preRollBuffer =
      CircularBuffer(capacity: _preRollSamples);
  final List<double> _currentSegmentAudio = [];
  bool _isSpeechActive = false;
  int _totalSamplesProcessed = 0;
  int _segmentStartSample = 0;

  // VAD subscriptions
  StreamSubscription<void>? _onSpeechStartSub;
  StreamSubscription<List<double>>? _onSpeechEndSub;
  StreamSubscription<({List<double> frame, double isSpeech, double notSpeech})>?
      _onFrameProcessedSub;

  bool get isRecording => _isRecording;

  /// Attach the ASR services that will receive audio.
  void attachServices({
    required ConversationAsrService conversationAsr,
    required DictationAsrService dictationAsr,
  }) {
    _conversationAsr = conversationAsr;
    _dictationAsr = dictationAsr;
  }

  /// Request microphone permissions.
  Future<bool> requestPermissions() async {
    if (Platform.isLinux || Platform.isWindows || Platform.isMacOS) {
      _permissionsGranted = true;
      return true;
    }

    if (Platform.isAndroid || Platform.isIOS) {
      final status = await Permission.microphone.request();
      return _permissionsGranted = status.isGranted;
    }

    _permissionsGranted = true;
    return true;
  }

  /// Start recording in the given mode.
  Future<void> startRecording(EncounterMode mode) async {
    if (_isRecording) return;

    if (!_permissionsGranted) {
      final granted = await requestPermissions();
      if (!granted) {
        throw Exception('Microphone permission denied');
      }
    }

    _mode = mode;

    // Create VAD handler if needed
    if (!_vadCreated) {
      _vadHandler = VadHandler.create();
      _vadCreated = true;
    }

    // Reset state
    _isRecording = true;
    _isSpeechActive = false;
    _totalSamplesProcessed = 0;
    _segmentStartSample = 0;
    _currentSegmentAudio.clear();
    _preRollBuffer.clear();

    // Start VAD listening (captures from microphone)
    await _vadHandler.startListening(
      positiveSpeechThreshold: 0.65,
      preSpeechPadFrames: 2,
      minSpeechFrames: 4,
    );

    _setupSubscriptions();
    notifyListeners();
    debugPrint('Audio capture started in ${_mode.name} mode');
  }

  /// Stop recording.
  Future<void> stopRecording() async {
    if (!_isRecording) return;

    _isRecording = false;
    _isSpeechActive = false;

    await _vadHandler.stopListening();
    await _cancelSubscriptions();

    notifyListeners();
    debugPrint('Audio capture stopped');
  }

  void _setupSubscriptions() {
    _onSpeechStartSub = _vadHandler.onSpeechStart.listen((_) {
      _handleSpeechStart();
    });

    _onFrameProcessedSub = _vadHandler
        .onFrameProcessed
        .listen(_handleFrameProcessed);

    _onSpeechEndSub = _vadHandler.onSpeechEnd.listen(_handleSpeechEnd);
  }

  Future<void> _cancelSubscriptions() async {
    await _onSpeechStartSub?.cancel();
    await _onSpeechEndSub?.cancel();
    await _onFrameProcessedSub?.cancel();
    _onSpeechStartSub = null;
    _onSpeechEndSub = null;
    _onFrameProcessedSub = null;
  }

  // --- Frame handling ---

  void _handleFrameProcessed(
    ({List<double> frame, double isSpeech, double notSpeech}) event,
  ) {
    final samples = event.frame;
    _totalSamplesProcessed += samples.length;

    if (!_isSpeechActive) {
      // During silence: maintain pre-roll buffer
      _preRollBuffer.write(samples);
    } else {
      // During speech: accumulate audio for the current segment
      _currentSegmentAudio.addAll(samples);

      // Force-flush if segment is too long (prevents decode ANR)
      if (_currentSegmentAudio.length >= _maxSegmentSamples) {
        debugPrint('Force-flushing segment at ${_maxSegmentSeconds}s');
        _flushCurrentSegment();
      }
    }
  }

  /// Force-flush accumulated audio as a segment
  /// without ending speech detection.
  void _flushCurrentSegment() {
    if (_currentSegmentAudio.isEmpty) return;

    final segmentAudio = Float32List.fromList(
      _currentSegmentAudio,
    );
    final startTime = Duration(
      microseconds:
          (_segmentStartSample * 1000000 / _sampleRate)
              .round(),
    );
    final endTime = Duration(
      microseconds: (_totalSamplesProcessed * 1000000 / _sampleRate).round(),
    );

    if (_mode == EncounterMode.conversation) {
      unawaited(
        _conversationAsr?.processSegment(
          segmentAudio,
          startTime,
          endTime,
        ),
      );
    } else {
      unawaited(_dictationAsr?.processSegment(segmentAudio));
    }

    _currentSegmentAudio.clear();
    _segmentStartSample = _totalSamplesProcessed;
  }

  void _handleSpeechStart() {
    debugPrint('Speech started');
    _isSpeechActive = true;
    _segmentStartSample = _totalSamplesProcessed;
    _currentSegmentAudio.clear();

    // Add pre-roll audio for context
    final preRoll = _preRollBuffer.readAll();
    if (preRoll.isNotEmpty) {
      _currentSegmentAudio.addAll(preRoll);
    }
  }

  void _handleSpeechEnd(List<double> audioData) {
    debugPrint('Speech ended (${_currentSegmentAudio.length} samples)');
    _isSpeechActive = false;

    if (_currentSegmentAudio.isEmpty && audioData.isEmpty) return;

    // Build complete segment audio
    final segmentAudio = Float32List.fromList(
      _currentSegmentAudio.isNotEmpty ? _currentSegmentAudio : audioData,
    );

    // Calculate timing
    final startTime = Duration(
      microseconds: (_segmentStartSample * 1000000 / _sampleRate).round(),
    );
    final endTime = Duration(
      microseconds: (_totalSamplesProcessed * 1000000 / _sampleRate).round(),
    );

    // Route to the appropriate ASR service
    if (_mode == EncounterMode.conversation) {
      unawaited(
        _conversationAsr?.processSegment(
          segmentAudio,
          startTime,
          endTime,
        ),
      );
    } else {
      unawaited(_dictationAsr?.processSegment(segmentAudio));
    }

    _currentSegmentAudio.clear();
  }

  /// Get final dictation text (call after stopRecording in dictation mode).
  String get dictationText => _dictationAsr?.currentText ?? '';

  @override
  void dispose() {
    unawaited(stopRecording());
    super.dispose();
  }
}
