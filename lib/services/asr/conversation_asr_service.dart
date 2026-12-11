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
import 'package:sensorium/services/asr/parakeet_preprocess.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

String get _provider => Platform.isAndroid ? 'nnapi' : 'cpu';

/// Conversation ASR service: Parakeet unified (0.6B) primary, corrected per
/// chunk by MedASR (drug names) and Qwen3-ASR 0.6B (negation/numeric) via the
/// fusion ported from the ossicles R&D (see lib/services/asr/fusion/,
/// [fuseAllTokens] for the measured roles).
///
/// Each VAD chunk is decoded by all three models concurrently (separate
/// worker isolates) and fused before display, so the transcript shown to the
/// clinician is the fused result. The correctors are optional: if MedASR or
/// Qwen3-ASR is not installed, fusion degrades gracefully to Parakeet solo.
/// Speaker diarization runs on main while the decodes are in flight.
class ConversationAsrService extends ChangeNotifier {
  IsolatedOfflineRecognizer? _worker;
  IsolatedOfflineRecognizer? _medasrWorker;
  IsolatedOfflineRecognizer? _qwen3Worker;
  DrugVocab? _drugVocab;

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
  Map<String, int> _lastDecodeMs = const {};
  // processSegment calls not yet finished: releaseModels waits for them, so
  // the segment stopRecording commits last is decoded, not failed.
  final Set<Future<void>> _inFlight = {};

  /// Invoked after each segment is fused and finalized, with the raw
  /// per-model hypotheses attached (segment.rawHypotheses). Used by the
  /// encounter screen to stream debug captures to disk as they happen.
  void Function(TranscriptionSegment segment)? onSegmentCaptured;

  bool get isInitialized => _isInitialized && (_worker?.isAlive ?? false);
  bool get isProcessing => _isProcessing;
  String get transcript => _transcript;
  String get statusMessage => _statusMessage;
  List<TranscriptionSegment> get segments => List.unmodifiable(_segments);

  /// How long each model took on the last segment, in ms from the moment
  /// all three decodes were started (they run at once, so each is wall
  /// time while sharing the CPU). Keys are the segment's rawHypotheses keys.
  Map<String, int> get lastDecodeMs => _lastDecodeMs;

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
    final total = Stopwatch()..start();
    try {
      _statusMessage = 'Loading ASR models...';
      notifyListeners();
      // Yield so the UI can paint "Loading..." before we hand off to
      // the workers for the (multi-hundred-ms) model construction.
      await Future<void>.delayed(Duration.zero);

      // Resolve paths on main — path_provider needs platform channels,
      // which background isolates don't get by default.
      final encoder = await AsrModelPaths.parakeetEncoder;
      final decoder = await AsrModelPaths.parakeetDecoder;
      final joiner = await AsrModelPaths.parakeetJoiner;
      final tokens = await AsrModelPaths.parakeetTokens;
      final availability = await AsrModelPaths.checkAvailability();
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

      // Fusion correctors run on their own worker isolates alongside Parakeet.
      // Both optional — fusion degrades to Parakeet solo if either is absent.
      if (availability['medasr'] ?? false) {
        _medasrWorker = IsolatedOfflineRecognizer(
          initPayload: MedasrInitPayload(
            modelPath: await AsrModelPaths.medasrModel,
            tokensPath: await AsrModelPaths.medasrTokens,
          ),
          handleBuilder: buildMedasrHandle,
          displayName: 'MedASR(fusion)',
        );
      }
      if (availability['qwen3-asr'] ?? false) {
        _qwen3Worker = IsolatedOfflineRecognizer(
          initPayload: Qwen3InitPayload(
            convFrontendPath: await AsrModelPaths.qwen3ConvFrontend,
            encoderPath: await AsrModelPaths.qwen3Encoder,
            decoderPath: await AsrModelPaths.qwen3Decoder,
            tokenizerDir: await AsrModelPaths.qwen3TokenizerDir,
          ),
          handleBuilder: buildQwen3Handle,
          displayName: 'Qwen3-ASR(fusion)',
        );
      }

      // Spawn all recognizer isolates CONCURRENTLY. They are independent;
      // spawning them serially made the first record tap wait on ~1GB of
      // back-to-back model loads. Each spawn is timed so the breakdown lands
      // in logcat (`ASR spawn <name>: <ms>ms`) — data, not a guess, about
      // where init time actually goes (e.g. NNAPI graph compilation).
      Future<void> timedSpawn(IsolatedOfflineRecognizer w, String name) async {
        final t = Stopwatch()..start();
        await w.spawn();
        debugPrint('ASR spawn $name: ${t.elapsedMilliseconds}ms');
      }

      _statusMessage = 'Loading ASR models...';
      notifyListeners();
      await Future<void>.delayed(Duration.zero);
      await Future.wait([
        timedSpawn(_worker!, 'parakeet'),
        if (_medasrWorker != null) timedSpawn(_medasrWorker!, 'medasr'),
        if (_qwen3Worker != null) timedSpawn(_qwen3Worker!, 'qwen3-asr'),
      ]);

      // Drug vocab is a bundled asset; load once for fuseAllText.
      final vsw = Stopwatch()..start();
      _drugVocab = await DrugVocab.load();
      debugPrint('ASR load drugVocab: ${vsw.elapsedMilliseconds}ms');

      _isInitialized = true;
      _statusMessage = 'Ready';
      debugPrint('ASR init TOTAL: ${total.elapsedMilliseconds}ms');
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

    final done = Completer<void>();
    _inFlight.add(done.future);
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
      // (separate worker isolates).
      final started = Stopwatch()..start();
      final decodeMs = <String, int>{};
      Future<String> timed(String name, IsolatedOfflineRecognizer? worker) {
        if (worker == null) return Future<String>.value('');
        return worker.decode(audioSamples).then((text) {
          decodeMs[name] = started.elapsedMilliseconds;
          return text;
        });
      }

      final results = await Future.wait([
        timed('parakeet', _worker),
        timed('medasr', _medasrWorker),
        timed('qwen3-asr', _qwen3Worker),
      ]);
      _lastDecodeMs = decodeMs;
      final parakeetText = results[0];
      final medasrText = results[1];
      final qwen3Text = results[2];
      debugPrint('PARAKEET: $parakeetText');
      debugPrint('MEDASR: $medasrText');
      debugPrint('QWEN3: $qwen3Text');

      // Fuse per chunk: drug correction (MedASR) + negation/numeric inserts
      // (Qwen3-ASR); see fuseAllTokens for the measured roles. fuseAllText
      // preserves Parakeet's decimals ("3.2"), slashes ("152/94"), casing,
      // and punctuation. Falls back to Parakeet (already rich) if vocab is
      // unloaded.
      final vocab = _drugVocab;
      final fused = vocab == null
          ? parakeetText
          : fuseAllText(parakeetText, medasrText, qwen3Text, vocab);
      if (fused != parakeetText) debugPrint('FUSED: $fused');

      // Keep the raw fusion inputs on the segment so the fused transcript
      // can be debugged (and re-fused offline) after the fact.
      segment
        ..rawHypotheses = {
          'parakeet': parakeetText,
          'medasr': medasrText,
          'qwen3-asr': qwen3Text,
        }
        ..setFusedText(fused, 0.85)
        ..finalize();
      _updateTranscript();
      onSegmentCaptured?.call(segment);
    } on Object catch (e) {
      debugPrint('Segment processing error: $e');
      segment.finalize();
      onSegmentCaptured?.call(segment);
    }

    _isProcessing = false;
    _inFlight.remove(done.future);
    done.complete();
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
    notifyListeners();
  }

  /// Tests hand in workers built on fake handles instead of loading models.
  @visibleForTesting
  void useWorkersForTest({
    required IsolatedOfflineRecognizer parakeet,
    IsolatedOfflineRecognizer? medasr,
    IsolatedOfflineRecognizer? qwen3,
  }) {
    _worker = parakeet;
    _medasrWorker = medasr;
    _qwen3Worker = qwen3;
    _isInitialized = true;
  }

  /// Frees the three recognizers and returns once their memory is back;
  /// [initialize] loads them again (6 s on the Pixel 7). A load still in
  /// flight finishes first, and so does every segment already handed to
  /// [processSegment], so the last words of a recording reach the
  /// transcript.
  ///
  /// The encounter calls this before Gemma works: with both resident the
  /// Pixel 7 ran out of memory and swap (2026-12-10).
  Future<void> releaseModels() async {
    final loading = _initFuture;
    if (loading != null) await loading;
    await Future.wait(_inFlight.toList());
    final workers = [_worker, _medasrWorker, _qwen3Worker];
    _worker = null;
    _medasrWorker = null;
    _qwen3Worker = null;
    _isInitialized = false;
    _initFuture = null;
    await Future.wait([
      for (final w in workers)
        if (w != null) w.dispose(),
    ]);
  }

  @override
  void dispose() {
    unawaited(_worker?.dispose());
    unawaited(_medasrWorker?.dispose());
    unawaited(_qwen3Worker?.dispose());
    _worker = null;
    _medasrWorker = null;
    _qwen3Worker = null;
    _isInitialized = false;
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
    // Guard against the parakeet quiet-audio collapse: RMS-normalize + seeded
    // dither before decoding. parakeet ONLY — medasr/qwen3-asr stay raw.
    // Validated full-corpus in ossicles; see parakeet_preprocess.dart.
    final prepped = rmsDitherPreprocess(samples);
    final stream = _recognizer.createStream()
      ..acceptWaveform(samples: prepped, sampleRate: 16000);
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
// Worker-side: Qwen3-ASR fusion corrector (negation/numeric).
// =============================================================

/// Init payload for the Qwen3-ASR fusion worker.
class Qwen3InitPayload extends IsolatedRecognizerInitPayload {
  const Qwen3InitPayload({
    required this.convFrontendPath,
    required this.encoderPath,
    required this.decoderPath,
    required this.tokenizerDir,
    this.numThreads = 2,
  });

  final String convFrontendPath;
  final String encoderPath;
  final String decoderPath;

  /// The directory holding vocab.json, merges.txt and tokenizer_config.json.
  final String tokenizerDir;
  final int numThreads;
}

/// The most text Qwen3-ASR may write for one piece. Qwen's own README loads
/// the model with max_new_tokens=256. The longest real output on the
/// phone-cut pieces (at most 20.1 s) of PriMock57, OSCE and Kazi was 102
/// words; the one piece above that, OSCE RES0107 piece 41, looped "Any
/// confusion? No." about 400 times under the harness's 2,048 (ossicles,
/// 2026-12-10). The cap ends such a loop early instead of decoding it to the
/// end on the phone.
const int qwen3MaxNewTokens = 256;

/// The positions Qwen3-ASR's key/value cache holds. sherpa-onnx allocates
/// the whole cache (28 layers, keys and values, 8 x 128 floats a position)
/// for every decode, so 4,096 positions is 0.94 GB before the decoder's
/// outputs. A piece needs the prompt scaffold (at most 25 tokens: sherpa
/// logged a context of 26 for a near-empty piece), its audio (261 tokens for
/// 20.1 s, the longest piece the app's VAD makes) and at most
/// [qwen3MaxNewTokens]: 542. Measured 2026-12-10: 1024 against the 4096 the
/// fusion was scored with gave the same text on 1,922 of 1,922 desktop pieces
/// (16 files) and 43 of 43 Pixel 7 pieces, and cut the Pixel's peak resident
/// memory from 4.95 GB to 4.45 GB at the same speed.
const int qwen3MaxTotalLen = 1024;

/// Top-level [HandleBuilder] constructing a sherpa OfflineRecognizer for
/// Qwen3-ASR on the worker isolate. Decoding settings are the ones the
/// fusion was measured with (ossicles scripts/evaluate_benchmark.py
/// `qwen3-asr`, through sherpa-onnx's Python `from_qwen3_asr`), except
/// [qwen3MaxNewTokens] and [qwen3MaxTotalLen]: 128 feature bins (that
/// factory's default; the Dart config's is 80, and sherpa-onnx 2.0.3 gave the
/// same text with either on four OSCE pieces), sherpa's defaults otherwise,
/// and the language set to English on every stream.
RecognizerHandle buildQwen3Handle(IsolatedRecognizerInitPayload payload) {
  // sherpa-onnx FFI bindings are per-isolate static state — must init here.
  sherpa.initBindings();
  final p = payload as Qwen3InitPayload;
  final recognizer = sherpa.OfflineRecognizer(
    sherpa.OfflineRecognizerConfig(
      feat: const sherpa.FeatureConfig(featureDim: 128),
      model: sherpa.OfflineModelConfig(
        qwen3Asr: sherpa.OfflineQwen3AsrModelConfig(
          convFrontend: p.convFrontendPath,
          encoder: p.encoderPath,
          decoder: p.decoderPath,
          tokenizer: p.tokenizerDir,
          maxTotalLen: qwen3MaxTotalLen,
          maxNewTokens: qwen3MaxNewTokens,
        ),
        tokens: '',
        numThreads: p.numThreads,
      ),
    ),
  );
  return _Qwen3Handle(recognizer);
}

class _Qwen3Handle implements RecognizerHandle {
  _Qwen3Handle(this._recognizer);
  final sherpa.OfflineRecognizer _recognizer;

  @override
  String decode(Float32List samples) {
    // Without a language the model guesses, and wrote Chinese on short
    // pieces (ossicles harness/model_research/qwen3-asr-official.md).
    final stream = _recognizer.createStream()
      ..setOption(key: 'language', value: 'English')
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
