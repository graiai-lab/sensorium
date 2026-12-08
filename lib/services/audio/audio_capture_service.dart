import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:record/record.dart';
import 'package:sensorium/models/encounter.dart';
import 'package:sensorium/services/asr/conversation_asr_service.dart';
import 'package:sensorium/services/asr/dictation_asr_service.dart';
import 'package:sensorium/services/audio/speech_segmenter.dart';
import 'package:sensorium/services/platform/battery_exemption.dart';
import 'package:sensorium/services/platform/recording_foreground_service.dart';
import 'package:vad/vad.dart';

/// Audio capture service — bridges microphone input to ASR services.
///
/// Architecture: a single raw PCM stream from the `record` package is
/// forked to (a) our own segment accumulator and (b) the `vad` package's
/// Silero VAD for speech boundary detection. Audio is NEVER filtered
/// through VAD — every sample from the mic flows to the ASR services.
/// VAD events are used only to decide when to commit a segment; the
/// cutting itself is [SpeechSegmenter]'s.
///
/// This is deliberately different from the `vad` package's built-in
/// recorder, which forces `voiceCommunication` audio source +
/// AEC/AGC/NS + speakerphone mode — a phone-call profile that destroys
/// clinical speech. We open our own recorder with
/// `voiceRecognition` source and all DSP disabled.
class AudioCaptureService extends ChangeNotifier {
  static const int _sampleRate = 16000;
  // How often to emit a preview decode while in an utterance.
  static const int _previewIntervalMs = 1200;

  final AudioRecorder _recorder = AudioRecorder();
  late final VadHandler _vadHandler;

  /// Where the bundled Silero VAD model lives (see startRecording).
  static const String _vadAssetPath = 'assets/vad/';
  bool _vadCreated = false;

  // External services (injected)
  ConversationAsrService? _conversationAsr;
  DictationAsrService? _dictationAsr;

  // State
  EncounterMode _mode = EncounterMode.conversation;
  bool _isRecording = false;
  bool _permissionsGranted = false;

  // Sim mode: continuous raw accumulation (no VAD segmentation — the
  // whole recording is compacted + batch-transcribed at stop). Chunks are
  // kept as-converted to avoid quadratic growth; ~40MB for a 10-min sim.
  final List<Float32List> _simChunks = [];
  int _simSamples = 0;
  // Memory safety ceiling for sim recordings (auto-stops the recorder).
  static const int _maxSimSeconds = 1200;
  static const int _maxSimSamples = _sampleRate * _maxSimSeconds;

  // Segment accumulation — audio always flows here, never gated.
  late final SpeechSegmenter _segmenter = SpeechSegmenter(
    onSegment: _commitSegment,
  );

  // Diagnostics
  int _rawBytesReceived = 0;
  int _segmentsCommitted = 0;

  // Debug-only input level meter (PLAN.md 16.3). Android documents that a
  // capturing app without a foreground service or visible UI "continued
  // running but received silence", so a byte count cannot tell a live
  // microphone from a silenced one. Every 5 s this logs the RMS, the peak
  // and the share of exactly-zero samples of what the recorder delivered.
  int _levelSamples = 0;
  int _levelZeros = 0;
  int _levelPeak = 0;
  double _levelSumSq = 0;
  int _levelWindows = 0;

  // Subscriptions
  StreamSubscription<Uint8List>? _rawStreamSub;
  StreamSubscription<void>? _onSpeechStartSub;
  StreamSubscription<List<double>>? _onSpeechEndSub;
  StreamSubscription<void>? _onMisfireSub;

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
    _segmenter.reset();
    _rawBytesReceived = 0;
    _levelSamples = 0;
    _levelZeros = 0;
    _levelPeak = 0;
    _levelSumSq = 0;
    _levelWindows = 0;
    _segmentsCommitted = 0;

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

    // The microphone-type foreground service keeps the input live if the
    // app is backgrounded mid-recording (PLAN.md 16.3: without it every
    // sample is zero). Android only creates it while the app is visible,
    // which it is here: this runs from the Rec tap. A failed start leaves
    // the recording unprotected, never stopped.
    final held = await RecordingForegroundService.start();
    debugPrint(
      'recording service: ${held ? 'started' : 'NOT started '
                '(${RecordingForegroundService.lastError})'}',
    );

    final rawStream = (await _recorder.startStream(config)).asBroadcastStream();

    // OxygenOS kills this process within a minute of the cable coming
    // out unless the user has exempted it (PLAN.md 16.4). Asked once per
    // process, after the service is holding, so the dialog cannot delay
    // the start of the recording.
    unawaited(BatteryExemption.askOnce());

    // Our own subscription drives segment accumulation.
    _rawStreamSub = rawStream.listen(_handleRawAudio);

    if (_mode == EncounterMode.sim) {
      // Sim mode: continuous capture only. No VAD, no segmentation, no
      // previews — the full recording is compacted and batch-transcribed
      // after stop (SPEC Stage 8).
      _simChunks.clear();
      _simSamples = 0;
      notifyListeners();
      debugPrint('Audio capture started in sim mode (raw accumulation)');
      return;
    }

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
    // baseAssetPath: the Silero model ships in the app. vad 0.0.8 defaults
    // to 'https://cdn.jsdelivr.net/npm/@keyurmaru/vad@0.0.1/' and
    // DOWNLOADS the model on every startListening (native
    // silero_v4_model.dart _loadModelBytes: http(s) -> HttpClient, else
    // rootBundle.load). With no network, Rec failed with "Failed host
    // lookup: 'cdn.jsdelivr.net'" (phone, 2026-09-21). The bundled file is
    // that CDN's silero_vad_legacy.onnx byte for byte (sha256 a35ebf52...),
    // the v4 model the default already used, so detection is unchanged.
    await _vadHandler.startListening(
      preSpeechPadFrames: 6,
      audioStream: rawStream,
      baseAssetPath: _vadAssetPath,
    );

    _onSpeechStartSub = _vadHandler.onSpeechStart.listen((_) {
      _handleSpeechStart();
    });
    _onSpeechEndSub = _vadHandler.onSpeechEnd.listen((_) {
      _handleSpeechEnd();
    });
    _onMisfireSub = _vadHandler.onVADMisfire.listen((_) {
      _handleMisfire();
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
    _stopPreviewTimer();

    // Commit an open utterance as a final segment (not sim — sim keeps the
    // whole recording for batch transcription).
    if (_mode != EncounterMode.sim) _segmenter.stop();

    await _rawStreamSub?.cancel();
    _rawStreamSub = null;

    if (_vadCreated && _mode != EncounterMode.sim) {
      await _vadHandler.stopListening();
    }
    await _onSpeechStartSub?.cancel();
    await _onSpeechEndSub?.cancel();
    await _onMisfireSub?.cancel();
    _onSpeechStartSub = null;
    _onSpeechEndSub = null;
    _onMisfireSub = null;

    await _recorder.stop();
    await RecordingForegroundService.stop();

    debugPrint(
      'Audio capture stopped '
      '(raw bytes: $_rawBytesReceived, segments: $_segmentsCommitted)',
    );
    notifyListeners();
  }

  // --- Raw audio handling ---

  void _handleRawAudio(Uint8List bytes) {
    _rawBytesReceived += bytes.length;
    if (kDebugMode) _meterLevel(bytes);
    final samples = _int16ToFloat32(bytes);

    if (_mode == EncounterMode.sim) {
      _simChunks.add(samples);
      _simSamples += samples.length;
      if (_simSamples >= _maxSimSamples) {
        debugPrint('Sim recording hit ${_maxSimSeconds}s ceiling — stopping');
        unawaited(stopRecording());
      }
      return;
    }

    _segmenter.addAudio(samples);
  }

  void _meterLevel(Uint8List bytes) {
    final pcm = bytes.buffer.asByteData(bytes.offsetInBytes, bytes.length);
    for (var i = 0; i + 1 < bytes.length; i += 2) {
      final v = pcm.getInt16(i, Endian.little);
      if (v == 0) _levelZeros++;
      final a = v.abs();
      if (a > _levelPeak) _levelPeak = a;
      _levelSumSq += v * v;
      _levelSamples++;
    }
    if (_levelSamples >= _sampleRate * 5) {
      _levelWindows++;
      final rms = math.sqrt(_levelSumSq / _levelSamples);
      final zeros = 100 * _levelZeros / _levelSamples;
      debugPrint(
        '[mic-level] t=${_levelWindows * 5}s '
        'rms=${rms.toStringAsFixed(1)} peak=$_levelPeak '
        'zeros=${zeros.toStringAsFixed(1)}% bytes=$_rawBytesReceived',
      );
      _levelSamples = 0;
      _levelZeros = 0;
      _levelPeak = 0;
      _levelSumSq = 0;
    }
  }

  void _handleSpeechStart() {
    debugPrint('Speech started');
    _segmenter.speechStart();
    _startPreviewTimer();
  }

  void _handleSpeechEnd() {
    debugPrint('Speech ended (${_segmenter.pendingLength} samples)');
    _stopPreviewTimer();
    _segmenter.speechEnd();
  }

  /// A start the VAD took back: the utterance is dropped, so any preview
  /// of it on screen goes too.
  void _handleMisfire() {
    debugPrint('Speech start was a misfire; utterance dropped');
    _stopPreviewTimer();
    _segmenter.misfire();
    if (_mode == EncounterMode.dictation) _dictationAsr?.clearPreview();
  }

  /// Send a committed segment to the mode's ASR. Segments never overlap:
  /// an earlier design retained 1.5s as acoustic context for the next
  /// segment's decoder, but since MedASR decodes the overlap twice (once
  /// at the tail of segment N, once at the head of N+1), the resulting
  /// text visibly duplicates across the splice. The residual risk of a
  /// mid-word split at the 20s cap is accepted because it rarely fires in
  /// clinical dictation (Silero VAD segments well before 20s of
  /// continuous speech).
  void _commitSegment(CommittedSegment segment) {
    if (segment.reason == SegmentReason.cap) {
      debugPrint('Segment cut at the 20 s cap mid-speech');
    }
    // The timeline starts at speech start, not at the lead-in.
    final startTime = Duration(
      microseconds: (segment.speechStart * 1000000 / _sampleRate).round(),
    );
    final endTime = Duration(
      microseconds: (segment.end * 1000000 / _sampleRate).round(),
    );

    _segmentsCommitted++;

    switch (_mode) {
      case EncounterMode.conversation:
        unawaited(
          _conversationAsr?.processSegment(segment.audio, startTime, endTime),
        );
      case EncounterMode.dictation:
        unawaited(_dictationAsr?.processSegment(segment.audio));
      case EncounterMode.sim:
        // Unreachable: sim mode never enters utterance segmentation.
        debugPrint('BUG: _commitSegment reached in sim mode');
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
    if (!_segmenter.inUtterance) return;
    if (_segmenter.pendingLength < SpeechSegmenter.minSegmentSamples) return;
    unawaited(_dictationAsr?.processPreview(_segmenter.snapshot()));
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

  /// Seconds of sim audio accumulated so far (live elapsed indicator).
  double get simRecordedSeconds => _simSamples / _sampleRate;

  /// Take the accumulated sim recording (call after stopRecording in sim
  /// mode). Clears the buffer; returns null when nothing was recorded.
  Float32List? takeSimRecording() {
    if (_simSamples == 0) return null;
    final out = Float32List(_simSamples);
    var offset = 0;
    for (final chunk in _simChunks) {
      out.setRange(offset, offset + chunk.length, chunk);
      offset += chunk.length;
    }
    _simChunks.clear();
    _simSamples = 0;
    return out;
  }

  @override
  void dispose() {
    unawaited(stopRecording());
    super.dispose();
  }
}
