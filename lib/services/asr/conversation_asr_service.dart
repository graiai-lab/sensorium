import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:sensorium/models/transcription_segment.dart';
import 'package:sensorium/services/asr/dictation_asr_service.dart'
    show MedasrInitPayload, buildMedasrHandle;
import 'package:sensorium/services/asr/fusion/drug_vocab.dart';
import 'package:sensorium/services/asr/fusion/transcript_fusion.dart';
import 'package:sensorium/services/asr/isolated_offline_recognizer.dart';
import 'package:sensorium/services/asr/model_paths.dart';
import 'package:sensorium/services/asr/speaker_diarization_service.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

String get _provider => Platform.isAndroid ? 'nnapi' : 'cpu';

/// Conversation ASR service: Parakeet-TDT primary, corrected per chunk by
/// MedASR (drug names) and paraformer-en (negation/numeric) via the fusion
/// ported from the ossicles R&D (see lib/services/asr/fusion/).
///
/// Each VAD chunk is decoded by all three models concurrently (separate
/// worker isolates) and fused before display, so the transcript shown to the
/// clinician is the fused result. The correctors are optional: if MedASR or
/// paraformer-en is not installed, fusion degrades gracefully to Parakeet
/// solo. Speaker diarization runs on main while the decodes are in flight.
class ConversationAsrService extends ChangeNotifier {
  IsolatedOfflineRecognizer? _worker;
  IsolatedOfflineRecognizer? _medasrWorker;
  IsolatedOfflineRecognizer? _paraformerWorker;
  DrugVocab? _drugVocab;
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

      final availability = await AsrModelPaths.checkAvailability();

      // Fusion correctors run on their own worker isolates alongside Parakeet.
      // Both optional — fusion degrades to Parakeet solo if either is absent.
      if (availability['medasr'] ?? false) {
        _statusMessage = 'Loading MedASR (fusion)...';
        notifyListeners();
        await Future<void>.delayed(Duration.zero);
        _medasrWorker = IsolatedOfflineRecognizer(
          initPayload: MedasrInitPayload(
            modelPath: await AsrModelPaths.medasrModel,
            tokensPath: await AsrModelPaths.medasrTokens,
          ),
          handleBuilder: buildMedasrHandle,
          displayName: 'MedASR(fusion)',
        );
        await _medasrWorker!.spawn();
      }
      if (availability['paraformer-en'] ?? false) {
        _statusMessage = 'Loading paraformer-en (fusion)...';
        notifyListeners();
        await Future<void>.delayed(Duration.zero);
        _paraformerWorker = IsolatedOfflineRecognizer(
          initPayload: ParaformerInitPayload(
            modelPath: await AsrModelPaths.paraformerEnModel,
            tokensPath: await AsrModelPaths.paraformerEnTokens,
          ),
          handleBuilder: buildParaformerHandle,
          displayName: 'Paraformer(fusion)',
        );
        await _paraformerWorker!.spawn();
      }
      // Drug vocab is a bundled asset; load once for fuseAll.
      _drugVocab = await DrugVocab.load();

      // Speaker diarization is optional — don't block ASR if unavailable.
      // Runs on main isolate (short per-call, not a UX pain point).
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
      // Decode the same audio with every available model concurrently
      // (separate worker isolates). Diarization (on main, cheap) runs while
      // the decodes are in flight.
      final parakeetFut =
          _worker?.decode(audioSamples) ?? Future<String>.value('');
      final medasrFut =
          _medasrWorker?.decode(audioSamples) ?? Future<String>.value('');
      final paraformerFut =
          _paraformerWorker?.decode(audioSamples) ?? Future<String>.value('');

      if (_diarization.isInitialized) {
        segment.speakerId = _diarization.assignSpeaker(audioSamples);
      }

      final results =
          await Future.wait([parakeetFut, medasrFut, paraformerFut]);
      final parakeetText = results[0];
      final medasrText = results[1];
      final paraformerText = results[2];
      debugPrint('PARAKEET: $parakeetText');
      debugPrint('MEDASR: $medasrText');
      debugPrint('PARAFORMER: $paraformerText');

      // Fuse per chunk: drug correction (MedASR) + negation/numeric inserts
      // (MedASR + paraformer-en). Falls back to Parakeet if vocab is unloaded.
      final vocab = _drugVocab;
      final fused = vocab == null
          ? parakeetText
          : fuseAll(parakeetText, medasrText, paraformerText, vocab);
      if (fused != parakeetText) debugPrint('FUSED: $fused');

      segment
        ..setFusedText(fused, 0.85)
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
    unawaited(_medasrWorker?.dispose());
    unawaited(_paraformerWorker?.dispose());
    _worker = null;
    _medasrWorker = null;
    _paraformerWorker = null;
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

// =============================================================
// Worker-side: paraformer-en fusion corrector (negation/numeric).
// =============================================================

/// Init payload for the paraformer-en fusion worker.
class ParaformerInitPayload extends IsolatedRecognizerInitPayload {
  const ParaformerInitPayload({
    required this.modelPath,
    required this.tokensPath,
    this.numThreads = 2,
  });

  final String modelPath;
  final String tokensPath;
  final int numThreads;
}

/// Top-level [HandleBuilder] constructing a sherpa OfflineRecognizer for
/// paraformer-en on the worker isolate.
RecognizerHandle buildParaformerHandle(
  IsolatedRecognizerInitPayload payload,
) {
  // sherpa-onnx FFI bindings are per-isolate static state — must init here.
  sherpa.initBindings();
  final p = payload as ParaformerInitPayload;
  final recognizer = sherpa.OfflineRecognizer(
    sherpa.OfflineRecognizerConfig(
      model: sherpa.OfflineModelConfig(
        paraformer: sherpa.OfflineParaformerModelConfig(
          model: p.modelPath,
        ),
        tokens: p.tokensPath,
        numThreads: p.numThreads,
      ),
    ),
  );
  return _ParaformerHandle(recognizer);
}

class _ParaformerHandle implements RecognizerHandle {
  _ParaformerHandle(this._recognizer);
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
