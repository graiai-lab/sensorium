import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:sensorium/models/transcription_segment.dart';
import 'package:sensorium/services/asr/isolated_offline_recognizer.dart';
import 'package:sensorium/services/asr/model_paths.dart';
import 'package:sensorium/services/asr/speaker_diarization_service.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

String get _provider => Platform.isAndroid ? 'nnapi' : 'cpu';

/// Conversation ASR service using Parakeet-TDT 0.6B v2 solo.
///
/// Replaced whisper-distil + sensevoice ROVER fusion (2026-04-20).
/// Malleus experiment showed Parakeet solo (13.76% WER) within 0.71pp of
/// the fused (13.05%) at half the compute and a single model to load.
///
/// Parakeet decode runs on a worker isolate so the main Dart isolate
/// stays unblocked for the ~200-400ms per-segment decode. Speaker
/// diarization runs on main after the decode returns — short work,
/// not worth the protocol surface to move.
class ConversationAsrService extends ChangeNotifier {
  IsolatedOfflineRecognizer? _worker;
  final SpeakerDiarizationService _diarization = SpeakerDiarizationService();

  bool _isInitialized = false;
  // Cached future from an in-flight initialize() so repeated callers wait
  // for the same init instead of racing with parallel model loads (which
  // leak OfflineRecognizers and silently drop early audio). See
  // EncounterScreen initState pre-warm + _toggleRecording double-tap.
  Future<bool>? _initFuture;
  bool _isProcessing = false;
  String _transcript = '';
  String _statusMessage = '';

  final List<TranscriptionSegment> _segments = [];
  int _segmentCounter = 0;

  bool get isInitialized =>
      _isInitialized && (_worker?.isAlive ?? false);
  bool get isProcessing => _isProcessing;
  String get transcript => _transcript;
  String get statusMessage => _statusMessage;
  List<TranscriptionSegment> get segments => List.unmodifiable(_segments);

  Future<bool> initialize() {
    if (_isInitialized && (_worker?.isAlive ?? false)) {
      return Future.value(true);
    }
    // Return the in-flight future if one exists; do NOT start a parallel
    // init. Parakeet encoder load is ~650MB and running it twice leaks
    // OfflineRecognizers and corrupts any audio processed during overlap.
    return _initFuture ??= _initializeOnce();
  }

  Future<bool> _initializeOnce() async {
    try {
      _statusMessage = 'Loading Parakeet-TDT...';
      notifyListeners();
      // Yield so the UI can paint "Loading..." before we hand off to
      // the worker for the (multi-hundred-ms) model construction.
      await Future<void>.delayed(Duration.zero);

      // Resolve paths on main — path_provider needs platform channels,
      // which background isolates don't get by default.
      final encoder = await AsrModelPaths.parakeetEncoder;
      final decoder = await AsrModelPaths.parakeetDecoder;
      final joiner = await AsrModelPaths.parakeetJoiner;
      final tokens = await AsrModelPaths.parakeetTokens;
      debugPrint('ASR init: encoder=$encoder');
      debugPrint('ASR init: decoder=$decoder');
      debugPrint('ASR init: joiner=$joiner');
      debugPrint('ASR init: tokens=$tokens');
      debugPrint('ASR init: provider=$_provider (worker isolate)');

      _worker = IsolatedOfflineRecognizer(
        initPayload: ParakeetInitPayload(
          encoderPath: encoder,
          decoderPath: decoder,
          joinerPath: joiner,
          tokensPath: tokens,
          provider: _provider,
        ),
        handleBuilder: buildParakeetHandle,
        displayName: 'Parakeet',
      );
      await _worker!.spawn();

      // Speaker diarization is optional — don't block ASR if unavailable.
      // Runs on main isolate (short per-call, not a UX pain point).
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
    } on Object catch (e, stack) {
      debugPrint('ASR init error: $e');
      debugPrint('Stack: $stack');
      _statusMessage = 'Init failed: $e';
      _initFuture = null; // allow retry after failure
      _isInitialized = false;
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
    debugPrint(
      'processSegment: ${audioSamples.length} samples '
      '(${durationS.toStringAsFixed(1)}s)',
    );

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
      // Kick off decode on the worker; diarization (on main, cheap) can
      // run in parallel while we await the worker's response.
      final asrFuture = _worker == null
          ? Future<String>.value('')
          : _worker!.decode(audioSamples);

      if (_diarization.isInitialized) {
        segment.speakerId = _diarization.assignSpeaker(audioSamples);
      }

      final text = await asrFuture;
      debugPrint('PARAKEET: $text');

      segment
        ..setFusedText(text, 0.85)
        ..finalize();
      _updateTranscript();
    } on Object catch (e) {
      debugPrint('Segment processing error: $e');
      segment.finalize();
    }

    _isProcessing = false;
    notifyListeners();
    return segment;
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
    _diarization.resetEncounter();
    notifyListeners();
  }

  /// Re-cluster every segment into K=2 speakers using the stored embeddings.
  /// Call when the clinician hits Stop. Updates `segment.speakerId` for
  /// every segment that had an embedding extracted during recording; null
  /// segments (too short for reliable embedding) inherit from the nearest
  /// non-null predecessor.
  ///
  /// This is the authoritative speaker attribution for the encounter —
  /// the online per-chunk labels shown during recording are a best-effort
  /// live feedback; the offline k-means sees all segments together and
  /// assigns them more reliably.
  void finalizeDiarization() {
    if (!_diarization.isInitialized) return;
    if (_segments.isEmpty) return;

    final labels = _diarization.kmeansK2();
    if (labels.length != _segments.length) {
      debugPrint(
        'finalizeDiarization: label count (${labels.length}) '
        '!= segment count (${_segments.length}); skipping',
      );
      return;
    }

    int? lastNonNull;
    for (var i = 0; i < _segments.length; i++) {
      final lbl = labels[i];
      if (lbl != null) {
        _segments[i].speakerId = lbl;
        lastNonNull = lbl;
      } else if (lastNonNull != null) {
        _segments[i].speakerId = lastNonNull;
      }
    }
    _updateTranscript();
    notifyListeners();
  }

  @override
  void dispose() {
    unawaited(_worker?.dispose());
    _worker = null;
    _isInitialized = false;
    _diarization.dispose();
    super.dispose();
  }
}

// =============================================================
// Worker-side: Parakeet handle + builder + init payload.
// All top-level so Isolate.spawn can transfer them.
// =============================================================

/// Init payload for the Parakeet worker. Paths resolved on main;
/// sherpa recognizer is constructed on the worker side from these
/// strings via [buildParakeetHandle].
@visibleForTesting
class ParakeetInitPayload extends IsolatedRecognizerInitPayload {
  const ParakeetInitPayload({
    required this.encoderPath,
    required this.decoderPath,
    required this.joinerPath,
    required this.tokensPath,
    required this.provider,
    this.numThreads = 2,
  });

  final String encoderPath;
  final String decoderPath;
  final String joinerPath;
  final String tokensPath;
  final String provider;
  final int numThreads;
}

/// Top-level [HandleBuilder] that constructs a sherpa OfflineRecognizer
/// for Parakeet-TDT on the worker isolate.
@visibleForTesting
RecognizerHandle buildParakeetHandle(
  IsolatedRecognizerInitPayload payload,
) {
  // sherpa-onnx FFI bindings are per-isolate static state. The worker
  // isolate has fresh Dart VM state, so we must call initBindings()
  // here before constructing any sherpa runtime object.
  sherpa.initBindings();
  final p = payload as ParakeetInitPayload;
  final recognizer = sherpa.OfflineRecognizer(
    sherpa.OfflineRecognizerConfig(
      model: sherpa.OfflineModelConfig(
        transducer: sherpa.OfflineTransducerModelConfig(
          encoder: p.encoderPath,
          decoder: p.decoderPath,
          joiner: p.joinerPath,
        ),
        tokens: p.tokensPath,
        modelType: 'nemo_transducer',
        numThreads: p.numThreads,
        provider: p.provider,
      ),
    ),
  );
  return _ParakeetHandle(recognizer);
}

class _ParakeetHandle implements RecognizerHandle {
  _ParakeetHandle(this._recognizer);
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
