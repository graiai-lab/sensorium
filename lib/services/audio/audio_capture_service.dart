import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:record/record.dart';
import 'package:sensorium/models/encounter.dart';
import 'package:sensorium/services/asr/circular_buffer.dart';
import 'package:sensorium/services/asr/conversation_asr_service.dart';
import 'package:sensorium/services/asr/dictation_asr_service.dart';
import 'package:vad/vad.dart';

/// Audio capture service — bridges microphone input to ASR services.
///
/// Architecture: a single raw PCM stream from the `record` package is
/// forked to (a) our own segment accumulator and (b) the `vad` package's
/// Silero VAD for speech boundary detection. Audio is NEVER filtered
/// through VAD — every sample from the mic flows to the ASR services.
/// VAD events are used only to decide when to commit a segment.
///
/// This is deliberately different from the `vad` package's built-in
/// recorder, which forces `voiceCommunication` audio source +
/// AEC/AGC/NS + speakerphone mode — a phone-call profile that destroys
/// clinical speech. We open our own recorder with
/// `voiceRecognition` source and all DSP disabled.
class AudioCaptureService extends ChangeNotifier {
  static const int _sampleRate = 16000;
  static const int _preRollMs = 500;
  static const int _preRollSamples = (_sampleRate * _preRollMs) ~/ 1000;
  // Force-flush in-flight utterances longer than this to bound preview
  // decode time. Previews keep the UI "live" between VAD boundaries, so
  // the ceiling exists only to cap decode latency, not UX lag.
  static const int _maxSegmentSeconds = 20;
  static const int _maxSegmentSamples = _sampleRate * _maxSegmentSeconds;
  // On force-flush, retain this much of the tail audio as the head of the
  // next segment so MedASR has context continuity across the split.
  static const int _forceFlushOverlapSamples = (_sampleRate * 3) ~/ 2;
  // MedASR subsampler crashes on segments < 0.5s; mirror that here.
  static const int _minSegmentSamples = 8000;
  // How often to emit a preview decode while in an utterance.
  static const int _previewIntervalMs = 1200;

  final AudioRecorder _recorder = AudioRecorder();
  late final VadHandler _vadHandler;
  bool _vadCreated = false;

  // External services (injected)
  ConversationAsrService? _conversationAsr;
  DictationAsrService? _dictationAsr;

  // State
  EncounterMode _mode = EncounterMode.conversation;
  bool _isRecording = false;
  bool _permissionsGranted = false;

  // Segment accumulation — audio always flows here, never gated.
  final CircularBuffer _preRollBuffer = CircularBuffer(
    capacity: _preRollSamples,
  );
  final List<double> _currentSegmentAudio = [];
  bool _isInUtterance = false;
  int _totalSamplesProcessed = 0;
  int _segmentStartSample = 0;

  // Diagnostics
  int _rawBytesReceived = 0;
  int _segmentsCommitted = 0;

  // Subscriptions
  StreamSubscription<Uint8List>? _rawStreamSub;
  StreamSubscription<void>? _onSpeechStartSub;
  StreamSubscription<List<double>>? _onSpeechEndSub;

  // Periodic preview timer (dictation mode only — conversation mode's
  // batch-per-segment UX doesn't use partial hypotheses).
  Timer? _previewTimer;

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

    // Reset state
    _isRecording = true;
    _isInUtterance = false;
    _totalSamplesProcessed = 0;
    _segmentStartSample = 0;
    _rawBytesReceived = 0;
    _segmentsCommitted = 0;
    _currentSegmentAudio.clear();
    _preRollBuffer.clear();

    // Clean ASR-oriented recording config. `record`'s defaults already give
    // us: no AEC/AGC/NS, audioManagerMode=modeNormal, speakerphone=false.
    // We override audioSource to voiceRecognition (ASR preset, minimal
    // hardware processing) and manageBluetooth=false so OS doesn't reroute
    // mid-recording. NEVER add echoCancel/autoGain/noiseSuppress or switch
    // audioSource to voiceCommunication — that's what the vad package's
    // built-in recorder does and it destroys clinical speech.
    const config = RecordConfig(
      encoder: AudioEncoder.pcm16bits,
      sampleRate: _sampleRate,
      numChannels: 1,
      androidConfig: AndroidRecordConfig(
        audioSource: AndroidAudioSource.voiceRecognition,
        manageBluetooth: false,
      ),
    );

    final rawStream = (await _recorder.startStream(config)).asBroadcastStream();

    // Our own subscription drives segment accumulation.
    _rawStreamSub = rawStream.listen(_handleRawAudio);

    // VAD handler, fed from the same broadcast stream.
    if (!_vadCreated) {
      _vadHandler = VadHandler.create();
      _vadCreated = true;
    }
    // VAD thresholds here are ONLY used for endpointing (deciding when to
    // commit a segment); no audio is ever filtered through VAD. Keep
    // Silero's defaults for positiveSpeechThreshold and minSpeechFrames;
    // the only override is preSpeechPadFrames bumped from 1 to 6 so that
    // brief onset energy doesn't trip a premature speech-start event.
    await _vadHandler.startListening(
      preSpeechPadFrames: 6,
      audioStream: rawStream,
    );

    _onSpeechStartSub = _vadHandler.onSpeechStart.listen((_) {
      _handleSpeechStart();
    });
    _onSpeechEndSub = _vadHandler.onSpeechEnd.listen((_) {
      _handleSpeechEnd();
    });

    notifyListeners();
    debugPrint(
      'Audio capture started in ${_mode.name} mode '
      '(voiceRecognition source, no DSP, no VAD gating)',
    );
  }

  /// Stop recording.
  Future<void> stopRecording() async {
    if (!_isRecording) return;

    _isRecording = false;
    _isInUtterance = false;
    _stopPreviewTimer();

    // Flush any pending audio as a final segment.
    if (_currentSegmentAudio.length >= _minSegmentSamples) {
      _flushCurrentSegment();
    }

    await _rawStreamSub?.cancel();
    _rawStreamSub = null;

    await _vadHandler.stopListening();
    await _onSpeechStartSub?.cancel();
    await _onSpeechEndSub?.cancel();
    _onSpeechStartSub = null;
    _onSpeechEndSub = null;

    await _recorder.stop();

    debugPrint(
      'Audio capture stopped '
      '(raw bytes: $_rawBytesReceived, segments: $_segmentsCommitted)',
    );
    notifyListeners();
  }

  // --- Raw audio handling ---

  void _handleRawAudio(Uint8List bytes) {
    _rawBytesReceived += bytes.length;
    final samples = _int16ToFloat32(bytes);
    _totalSamplesProcessed += samples.length;

    if (_isInUtterance) {
      _currentSegmentAudio.addAll(samples);
      // Force-flush if segment grew too long (decode ANR guard). In
      // practice Silero VAD segments before this triggers for natural
      // clinical dictation; this is a safety net for continuous-sound
      // runs longer than _maxSegmentSeconds.
      if (_currentSegmentAudio.length >= _maxSegmentSamples) {
        debugPrint('Force-flushing at ${_maxSegmentSeconds}s ceiling');
        _flushCurrentSegment(retainOverlap: true);
        // Stay in-utterance — VAD hasn't declared end yet.
        _segmentStartSample = _totalSamplesProcessed;
      }
    } else {
      // Between utterances: keep pre-roll so we have lead-in context
      // when the next speech start fires.
      _preRollBuffer.write(samples);
    }
  }

  void _handleSpeechStart() {
    debugPrint('Speech started');
    _isInUtterance = true;
    _segmentStartSample = _totalSamplesProcessed;
    _currentSegmentAudio.clear();

    // Prepend pre-roll audio for onset context.
    final preRoll = _preRollBuffer.readAll();
    if (preRoll.isNotEmpty) {
      _currentSegmentAudio.addAll(preRoll);
    }

    _startPreviewTimer();
  }

  void _handleSpeechEnd() {
    debugPrint('Speech ended (${_currentSegmentAudio.length} samples)');
    _isInUtterance = false;
    _stopPreviewTimer();
    _flushCurrentSegment();
  }

  /// Commit accumulated audio as a segment. If [retainOverlap] is true
  /// (force-flush path), keep the trailing [_forceFlushOverlapSamples]
  /// samples in the buffer as context for the next segment. Otherwise
  /// the buffer is cleared (normal VAD end-of-speech path).
  void _flushCurrentSegment({bool retainOverlap = false}) {
    if (_currentSegmentAudio.length < _minSegmentSamples) {
      _currentSegmentAudio.clear();
      return;
    }

    final segmentAudio = Float32List.fromList(_currentSegmentAudio);
    final startTime = Duration(
      microseconds: (_segmentStartSample * 1000000 / _sampleRate).round(),
    );
    final endTime = Duration(
      microseconds: (_totalSamplesProcessed * 1000000 / _sampleRate).round(),
    );

    _segmentsCommitted++;

    if (_mode == EncounterMode.conversation) {
      unawaited(
        _conversationAsr?.processSegment(segmentAudio, startTime, endTime),
      );
    } else {
      unawaited(_dictationAsr?.processSegment(segmentAudio));
    }

    if (retainOverlap &&
        _currentSegmentAudio.length > _forceFlushOverlapSamples) {
      final overlapStart =
          _currentSegmentAudio.length - _forceFlushOverlapSamples;
      final overlap = _currentSegmentAudio.sublist(overlapStart);
      _currentSegmentAudio
        ..clear()
        ..addAll(overlap);
    } else {
      _currentSegmentAudio.clear();
    }
  }

  // --- Preview timer ---

  void _startPreviewTimer() {
    if (_mode != EncounterMode.dictation) return;
    if (_dictationAsr == null) return;
    _previewTimer?.cancel();
    _previewTimer = Timer.periodic(
      const Duration(milliseconds: _previewIntervalMs),
      _emitPreview,
    );
  }

  void _stopPreviewTimer() {
    _previewTimer?.cancel();
    _previewTimer = null;
  }

  void _emitPreview(Timer _) {
    if (!_isInUtterance) return;
    if (_currentSegmentAudio.length < _minSegmentSamples) return;
    final snapshot = Float32List.fromList(_currentSegmentAudio);
    unawaited(_dictationAsr?.processPreview(snapshot));
  }

  /// Convert little-endian signed 16-bit PCM to normalized float32 samples.
  Float32List _int16ToFloat32(Uint8List bytes) {
    final byteData = ByteData.sublistView(bytes);
    final sampleCount = bytes.length ~/ 2;
    final out = Float32List(sampleCount);
    for (var i = 0; i < sampleCount; i++) {
      out[i] = byteData.getInt16(i * 2, Endian.little) / 32768.0;
    }
    return out;
  }

  /// Get final dictation text (call after stopRecording in dictation mode).
  String get dictationText => _dictationAsr?.currentText ?? '';

  @override
  void dispose() {
    unawaited(stopRecording());
    super.dispose();
  }
}
