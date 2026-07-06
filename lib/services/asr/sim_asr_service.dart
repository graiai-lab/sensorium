import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:sensorium/models/pipeline_capture.dart';
import 'package:sensorium/services/asr/isolated_whisper_transcriber.dart';
import 'package:sensorium/services/asr/model_paths.dart';
import 'package:sensorium/services/asr/sim_vad_compactor.dart';
import 'package:vad/vad.dart';

/// Sim-transcription lifecycle state.
enum SimAsrStatus {
  /// No run active.
  idle,

  /// Computing VAD compaction (fast — seconds).
  compacting,

  /// Whisper model loading on the worker (~seconds for 1.65GB).
  loadingModel,

  /// whisper_full in flight (~RTF 0.9 of the compacted duration).
  transcribing,

  /// Finished successfully; [SimAsrService.transcript] is complete.
  done,

  /// Aborted by the user; [SimAsrService.transcript] is partial.
  cancelled,

  /// Failed; [SimAsrService.errorMessage] set.
  error,
}

/// Factory for the worker wrapper — injectable so tests use fake handles.
typedef TranscriberFactory =
    IsolatedWhisperTranscriber Function(
      WhisperTranscriberInitPayload payload,
    );

IsolatedWhisperTranscriber _defaultTranscriberFactory(
  WhisperTranscriberInitPayload payload,
) => IsolatedWhisperTranscriber(initPayload: payload);

/// Orchestrates the sim-mode transcription pipeline (SPEC Stage 8):
/// raw recording → fw-parity VAD compaction → one whisper.cpp batch call
/// on a worker isolate → transcript, with per-window progress.
///
/// Memory choreography: the whisper worker (1.65GB model) is spawned per
/// run and ALWAYS disposed when the run ends — Gemma (Stage 9) must never
/// be resident at the same time.
class SimAsrService extends ChangeNotifier {
  /// Creates the service. All dependencies are injectable for tests;
  /// production defaults wire the vad package's silero v5 and the real
  /// whisper handle.
  SimAsrService({
    SpeechProbsFn? probsFn,
    TranscriberFactory? transcriberFactory,
    Future<String> Function()? modelPathProvider,
    this.nThreads = 6,
  }) : _transcriberFactory = transcriberFactory ?? _defaultTranscriberFactory,
       _modelPathProvider =
           modelPathProvider ?? (() => AsrModelPaths.whisperLargeV3Q8) {
    _compactor = SimVadCompactor(probsFn: probsFn ?? packageSileroProbs);
  }

  final TranscriberFactory _transcriberFactory;
  final Future<String> Function() _modelPathProvider;

  /// Whisper decode threads (validated default 6 on the target device).
  final int nThreads;

  late final SimVadCompactor _compactor;

  IsolatedWhisperTranscriber? _transcriber;

  SimAsrStatus _status = SimAsrStatus.idle;
  String _transcript = '';
  String _errorMessage = '';
  double _audioSeconds = 0;
  double _compactedSeconds = 0;
  int _segmentsDone = 0;
  int _lastT1Cs = 0;
  SimTranscriptionCapture? _lastCapture;

  /// Current pipeline state.
  SimAsrStatus get status => _status;

  /// Transcript so far (line per whisper segment; complete when [status]
  /// is [SimAsrStatus.done]).
  String get transcript => _transcript;

  /// Failure description when [status] is [SimAsrStatus.error].
  String get errorMessage => _errorMessage;

  /// Whisper segments finalized so far.
  int get segmentsDone => _segmentsDone;

  /// Fraction of the compacted audio transcribed (0..1), for progress UI.
  double get progressFraction {
    if (_compactedSeconds <= 0) return 0;
    final f = (_lastT1Cs / 100) / _compactedSeconds;
    return f.clamp(0.0, 1.0);
  }

  /// Capture record of the last completed/cancelled run.
  SimTranscriptionCapture? get lastCapture => _lastCapture;

  /// Fired when a run produces its capture record (screen persists it).
  void Function(SimTranscriptionCapture capture)? onCaptured;

  /// Run the full pipeline on [audio] (16kHz mono). Returns the transcript
  /// (partial when cancelled). [source] tags the capture ('recording' or
  /// 'import').
  Future<String> transcribe(
    Float32List audio, {
    String source = 'recording',
  }) async {
    if (_status == SimAsrStatus.compacting ||
        _status == SimAsrStatus.loadingModel ||
        _status == SimAsrStatus.transcribing) {
      throw StateError('sim transcription already in progress');
    }

    final stopwatch = Stopwatch()..start();
    _transcript = '';
    _errorMessage = '';
    _segmentsDone = 0;
    _lastT1Cs = 0;
    _audioSeconds = audio.length / 16000;
    _setStatus(SimAsrStatus.compacting);

    try {
      final compacted = await _compactor.compact(audio);
      _compactedSeconds = compacted.samples.length / 16000;
      if (compacted.samples.isEmpty) {
        _setStatus(SimAsrStatus.error);
        _errorMessage = 'No speech detected in the recording';
        return '';
      }

      _setStatus(SimAsrStatus.loadingModel);
      final modelPath = await _modelPathProvider();
      final transcriber = _transcriberFactory(
        WhisperTranscriberInitPayload(
          modelPath: modelPath,
          nThreads: nThreads,
        ),
      );
      _transcriber = transcriber;
      await transcriber.spawn();

      _setStatus(SimAsrStatus.transcribing);
      final lines = <String>[];
      final result = await transcriber.transcribe(
        compacted.samples,
        onSegment: (event) {
          _segmentsDone = event.nSegments;
          _lastT1Cs = event.t1Cs;
          lines.add('${_mmss(event.t0Cs)} ${event.text.trim()}');
          _transcript = lines.join('\n');
          notifyListeners();
        },
      );

      // Prefer the [mm:ss]-anchored line form (Stage 9's debrief prompt
      // anchors claims to timestamps); fall back to the raw joined text
      // if no segment events arrived.
      if (lines.isEmpty) {
        _transcript = result.text.trim();
      }
      final capture = SimTranscriptionCapture(
        audioSeconds: _audioSeconds,
        compactedSeconds: _compactedSeconds,
        segmentCount: _segmentsDone,
        transcript: _transcript,
        elapsedMs: stopwatch.elapsedMilliseconds,
        cancelled: result.cancelled,
        source: source,
      );
      _lastCapture = capture;
      onCaptured?.call(capture);

      _setStatus(
        result.cancelled ? SimAsrStatus.cancelled : SimAsrStatus.done,
      );
      return _transcript;
    } on Object catch (e) {
      _errorMessage = e.toString();
      _setStatus(SimAsrStatus.error);
      rethrow;
    } finally {
      // Memory choreography: the 1.65GB worker never outlives the run —
      // Stage 9 loads Gemma next.
      final t = _transcriber;
      _transcriber = null;
      if (t != null) {
        await t.dispose();
      }
    }
  }

  /// Abort the in-flight transcription (sub-second). No-op when idle.
  void cancel() => _transcriber?.cancel();


  /// [mm:ss] prefix from centiseconds of the compacted timeline.
  static String _mmss(int cs) {
    final totalSeconds = cs ~/ 100;
    final m = (totalSeconds ~/ 60).toString().padLeft(2, '0');
    final sec = (totalSeconds % 60).toString().padLeft(2, '0');
    return '[$m:$sec]';
  }

  void _setStatus(SimAsrStatus s) {
    _status = s;
    notifyListeners();
  }

  /// Production probability source: the `vad` package's silero v5 at
  /// fw's 512-sample window (same model family fw uses; the hysteresis
  /// that consumes these is the sample-exact fw port in
  /// [SimVadCompactor]).
  static Future<List<double>> packageSileroProbs(Float32List audio) async {
    final iterator = await VadIterator.create(
      isDebug: false,
      sampleRate: 16000,
      frameSamples: 512,
      // Thresholds/frames only govern the iterator's own event stream,
      // which we ignore — we consume raw frameProcessed probabilities.
      positiveSpeechThreshold: 0.5,
      negativeSpeechThreshold: 0.35,
      redemptionFrames: 8,
      preSpeechPadFrames: 1,
      minSpeechFrames: 3,
      model: 'v5',
    );
    final probs = <double>[];
    iterator.setVadEventCallback((event) {
      if (event.type == VadEventType.frameProcessed &&
          event.probabilities != null) {
        probs.add(event.probabilities!.isSpeech);
      }
    });

    // Feed as PCM16 bytes in whole 512-sample frames (zero-padded tail),
    // matching fw's zero-padding of the final window.
    final frames = (audio.length + 511) ~/ 512;
    final bytes = Uint8List(frames * 512 * 2);
    final bd = ByteData.sublistView(bytes);
    for (var i = 0; i < audio.length; i++) {
      var v = (audio[i] * 32768.0).round();
      if (v > 32767) v = 32767;
      if (v < -32768) v = -32768;
      bd.setInt16(i * 2, v, Endian.little);
    }
    await iterator.processAudioData(bytes);
    await iterator.release();
    return probs;
  }

  @override
  void dispose() {
    cancel();
    unawaited(_transcriber?.dispose());
    _transcriber = null;
    super.dispose();
  }
}
