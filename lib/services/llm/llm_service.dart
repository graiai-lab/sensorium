import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter_edge_ai/flutter_edge_ai.dart';
import 'package:flutter_edge_ai_litertlm/flutter_edge_ai_litertlm.dart'
    show FfiInferenceModelSession;
import 'package:sensorium/services/llm/model_manager.dart';

// flutter_edge_ai 2.2+ takes any sampling value left unset from the model
// file (Gemma's: temperature 1.0, topK 64, topP 0.95), so greedy decoding
// must be asked for. These are flutter_gemma 1.x's defaults, which every
// note measured before the 2026-10-21 migration was generated with.
const int _topK = 1;
const int _randomSeed = 1;

/// What one turn of an [LlmConversation] produced.
class TurnResult {
  const TurnResult({
    required this.text,
    required this.looped,
    required this.cancelled,
    required this.tokens,
    required this.elapsedMs,
    this.rawText,
    this.error,
  });

  /// The turn's text, repetition-trimmed when [looped].
  final String text;

  /// The text as generated up to the stop, before the trim; null unless
  /// [looped]. Kept so a loop stop can be audited: until 2026-09-17 only the
  /// trimmed text was saved, and whether a recorded loop was one could only
  /// be guessed from where it was cut.
  final String? rawText;

  /// The repetition guard fired and generation was stopped and drained.
  final bool looped;

  /// The user stopped generation during this turn.
  final bool cancelled;

  /// Tokens received, including any drained after a stop.
  final int tokens;

  final int elapsedMs;

  /// The native stream failed; [text] holds whatever arrived before it.
  final String? error;
}

/// One multi-turn chat on the loaded model: the transcript rides on the
/// first ask and every later ask is an instruction alone, the way the
/// harness's `run_section_multipass.py` drives the LiteRT-LM server.
abstract class LlmConversation {
  /// Send [text] as the next user turn and stream the reply.
  ///
  /// [onToken] sees each token as it arrives, up to the point a loop or a
  /// user stop silences the stream; the returned [TurnResult.text] is the
  /// trimmed turn and is the one to keep.
  Future<TurnResult> ask(String text, {void Function(String token)? onToken});

  /// Give a fresh conversation completed turns, role-preserving, so the
  /// model sees the history an uninterrupted run would have had. False when
  /// this conversation cannot be seeded. Used to resume a note after the
  /// app was killed mid-way (PLAN.md 16.5).
  Future<bool> seedHistory(List<({String role, String text})> turns);

  /// Release the conversation. The service keeps the native session alive
  /// (freeing it under LiteRT-LM can SEGV); the next open replaces it.
  Future<void> close();
}

/// A conversation on an `openSession` session, driven directly: the user
/// message goes in with `addQueryChunk`, the reply streams from
/// `getResponseAsync` through the same two filters `InferenceChat` applies
/// to plain text (thinking markers, iOS stop token), and the loop guard runs
/// in [LlmService.driveTurn]. Not `InferenceChat`: it keeps its own copy of
/// the history that a seeded session would not have, and recreates the
/// session behind our back at its token limit.
class _SessionConversation implements LlmConversation {
  _SessionConversation(this._service, this._session);

  final LlmService _service;
  final InferenceModelSession _session;
  bool _open = true;

  @override
  Future<TurnResult> ask(
    String text, {
    void Function(String token)? onToken,
  }) async {
    if (!_open) {
      return const TurnResult(
        text: '',
        looped: false,
        cancelled: false,
        tokens: 0,
        elapsedMs: 0,
        error: 'conversation closed',
      );
    }
    _service._status('Turn: sending ${text.length} chars...');
    // This turn's own tokens. `_currentOutput` runs across the whole
    // conversation, so a failed turn that returned it put every earlier
    // section into its own (va_N685, flutter_edge_ai 2.6.0, 2026-11-19).
    final turnText = StringBuffer();
    var turnTokens = 0;
    try {
      await _session.addQueryChunk(Message.text(text: text, isUser: true));
      final tokens = LlmService.filterTurn(_session.getResponseAsync());
      final result = await LlmService.driveTurn(
        tokens,
        stop: _session.stopGeneration,
        stopRequested: () => _service._stopRequested,
        onToken: (t) {
          turnText.write(t);
          turnTokens++;
          _service._currentOutput += t;
          onToken?.call(t);
        },
      );
      if (result.looped) _service._repetitionDetected = true;
      _service._status(
        result.looped
            ? 'Turn done: loop at ${result.tokens} tokens, trimmed'
            : 'Turn done: ${result.tokens} tokens',
      );
      return result;
    } on Exception catch (e) {
      _service._status('Turn error: $e');
      return TurnResult(
        text: turnText.toString(),
        looped: false,
        cancelled: false,
        tokens: turnTokens,
        elapsedMs: 0,
        error: e.toString(),
      );
    }
  }

  @override
  Future<bool> seedHistory(List<({String role, String text})> turns) async {
    if (!_open) return false;
    final s = _session;
    if (s is! FfiInferenceModelSession) return false;
    return s.seedHistory(turns);
  }

  @override
  Future<void> close() async {
    if (!_open) return;
    _open = false;
    _service._endConversation();
  }
}

class LlmService extends ChangeNotifier {
  final ModelManager modelManager;
  bool _isGenerating = false;
  bool _stopRequested = false;
  String _currentOutput = '';
  InferenceModel? _model;

  /// The single-call path's chat (generateStream).
  InferenceChat? _activeChat;

  /// The multipass path's session (openConversation).
  InferenceModelSession? _activeSession;
  String _debugInfo = '';
  bool _repetitionDetected = false;

  /// [loadedModel] starts the service with a model already loaded, so a
  /// test can unload a fake one: a test has no engine to load.
  LlmService(
    this.modelManager, {
    @visibleForTesting InferenceModel? loadedModel,
  }) : _model = loadedModel;

  /// A conversation over [session] exactly as [openConversation] builds it,
  /// so a test can drive [LlmConversation.ask] over a fake session.
  @visibleForTesting
  static LlmConversation conversationOverSession(
    LlmService service,
    InferenceModelSession session,
  ) => _SessionConversation(service, session);

  bool get isGenerating => _isGenerating;
  String get currentOutput => _currentOutput;
  String get debugInfo => _debugInfo;
  bool get repetitionDetected => _repetitionDetected;

  /// The backend the loaded model actually runs on, or null before a load.
  ///
  /// NOT the backend that was asked for. If the GPU engine cannot be created
  /// the SDK falls back to CPU and reports no error, so a GPU arm that trusts
  /// its own request can measure CPU and call it GPU
  /// (DenisovAV/flutter_gemma#520 review).
  PreferredBackend? get activeBackend => _model?.activeBackend;

  /// The backend [loadDefaultModel] asks for.
  ///
  /// A constant a unit test can read: a test has no engine, so it cannot
  /// observe which backend a real load chose.
  ///
  /// CPU SINCE 2026-11-21, on flutter_edge_ai 2.6.0. MEASURED on this phone,
  /// one run each, the same 40 VA follow-up and 40 admission cases:
  ///   VA follow-up  CPU recall 0.848, GPU float32 0.842; wrong or invented
  ///                 lines CPU 2, GPU about 10 (one reversed symptom)
  ///   Admission     CPU 0.882, GPU 0.888; invented denials CPU 6 lines,
  ///                 GPU 9 (flutter_gemma 1.11.4 on GPU: 3)
  ///   about 150 s a note on CPU against about 95 s on GPU
  /// (thalamus reports/engine_ab_edgeai26_cpu_verdicts_2026-11-21.md). The
  /// GPU path on 2.6.0 invents more; why is being measured. The GPU float32
  /// load stays available through [loadModel] for harness arms.
  static const PreferredBackend defaultBackend = PreferredBackend.cpu;

  /// Loads the model on [defaultBackend], at the model's own activations.
  Future<bool> loadDefaultModel() => loadModel();

  Future<bool> loadModel({
    PreferredBackend backend = defaultBackend,
    ActivationDataType? activationDataType,
  }) async {
    modelManager.setStatus(ModelStatus.loading);

    try {
      // The app loads on CPU (loadDefaultModel, measured 2026-11-21). From
      // 2026-10-06 to 2026-11-21, on flutter_gemma, the default was GPU at
      // float32; the history of that choice follows.
      //
      // The GPU backend used to corrupt numbers: a dose of 600 written 60000,
      // a BP of 152/94 written 1520/94. Measured 2026-09-03 over 40
      // transcripts on flutter_gemma 1.7.0: 15 of 40 notes carried a wrong
      // number on GPU against CPU's 3. The cause was fp16 activations
      // flipping a number token's argmax, fixed upstream by
      // DenisovAV/flutter_gemma#520 exposing activationDataType.
      //
      // MEASURED on this phone, same 40 cases, 2026-10-06:
      //   GPU float32  97.3s median/note, 0 wrong numbers of 388, recall 0.841
      //   CPU         197.2s median/note, 0 wrong numbers of 348, recall 0.833
      // So float32 removes the corruption and keeps the 2x speed. One run,
      // one device. NPU cannot load this model.
      // maxTokens is the CONTEXT WINDOW: prompt + generated note share it.
      // maxTokens is the CONTEXT WINDOW: prompt + generated note share it.
      // At 8192 a real 2300-word encounter left ~1500 tokens for the note and
      // truncated it mid-line after Medications, losing the Assessment and
      // Plan entirely (measured on-device 2026-08-28, va_V087).
      // activationDataType is flutter_gemma 1.10.0+. float32 makes the GPU
      // text decoder compute activations at fp32 instead of fp16, which is
      // the digit corruption above: a number token's argmax flips under fp16
      // accumulation. Null keeps the model's own setting, so CPU runs and
      // every existing caller are untouched. It costs prefill time and more
      // GPU memory, and it is UNMEASURED on our corpus.
      _model = await FlutterEdgeAi.getActiveModel(
        maxTokens: 8192,
        preferredBackend: backend,
        activationDataType: activationDataType,
      );
      final got = _model?.activeBackend;
      _debugInfo =
          'Model loaded (asked $backend, got $got, 8192 ctx'
          '${activationDataType == null ? '' : ', $activationDataType'})';
      modelManager.setStatus(ModelStatus.ready);
      notifyListeners();
      return true;
      // Object, not Exception: a missing engine registration throws
      // StateError, which is an Error. Catching only Exception let it
      // escape and the UI sat on "Loading model..." for 19 minutes with
      // no CPU use, reading as a hang (2026-09-03).
    } on Object catch (e) {
      _debugInfo = 'Load failed: $e';
      modelManager.setStatus(ModelStatus.error, error: 'Model load error: $e');
      notifyListeners();
      return false;
    }
  }

  void stopGeneration() {
    _stopRequested = true;
  }

  /// Shortest looped unit the guard looks for, in characters.
  static const int repetitionMinPeriod = 10;

  /// Longest looped unit the guard looks for, in characters. Was 200 until
  /// va_N685 (phone, flutter_edge_ai 2.5.0 and 2.6.0, 2026-11-19) looped on
  /// a 769-character unit until the context filled. At 1000 the guard trips
  /// on 4 of 14,784 stored multipass sections, all true loops (thalamus
  /// `harness/guard_max_period_census.py`); 500 misses N685.
  static const int repetitionMaxPeriod = 1000;

  /// Contiguous exact copies of a unit that make a loop.
  static const int repetitionCopies = 3;

  /// Smallest period whose unit ends [output] [repetitionCopies] times
  /// over; 0 when there is none.
  static int _loopPeriod(String output) {
    final n = output.length;
    for (var p = repetitionMinPeriod; p <= repetitionMaxPeriod; p++) {
      if (n < repetitionCopies * p) break;
      final unit = output.substring(n - p);
      var all = true;
      for (var k = 1; k < repetitionCopies && all; k++) {
        all = output.substring(n - (k + 1) * p, n - k * p) == unit;
      }
      if (all) return p;
    }
    return 0;
  }

  /// True when [output] ends in three contiguous EXACT copies of one unit
  /// of 10-1000 characters: the signature of a degenerate loop.
  ///
  /// All five true loops held in full (13K-28K chars; thalamus
  /// `reports/guard_periodic_validation.log`) are exactly periodic, period
  /// 30-106. The rule this replaced (the last 30-100 chars found anywhere
  /// in the 2w before them) fired on two bullets sharing a stem,
  /// `* Patient has a history of X.\n* Patient has a history of `, and cut
  /// legitimate sections mid-bullet: 378 of 10,013 stored multipass
  /// sections against 8 for this rule, all 8 genuine repeats (2026-09-17).
  /// Distant restatement (the med list again in the plan) is not a loop
  /// under either rule. Python twin: thalamus `harness/guards.py`, held to
  /// this by `test/fixtures/repetition_guard/cases.json`.
  static bool hasRepetition(String output) => _loopPeriod(output) > 0;

  /// Everything before the loop plus ONE copy of the looped unit. No-op
  /// when [output] does not end in a loop.
  ///
  /// The periodic region is grown backwards as far as it holds and one
  /// period of it is kept. Growing backwards can swallow the end of the
  /// text before the loop when it ends the way the unit does (`.\n`, `. `),
  /// which leaves the kept copy short by those characters, so a cut that
  /// lands mid-line is completed to the end of the line, or in prose with
  /// no newline, to the end of the sentence.
  static String trimRepetition(String output) {
    final p = _loopPeriod(output);
    if (p == 0) return output;
    final n = output.length;
    var s = n - p;
    while (s > 0 && output[s - 1] == output[s - 1 + p]) {
      s--;
    }
    var cut = s + p;
    final kept = output.substring(0, cut).replaceFirst(RegExp(r' +$'), '');
    final atBoundary =
        kept.endsWith('\n') ||
        kept.endsWith('.') ||
        kept.endsWith('!') ||
        kept.endsWith('?');
    if (!atBoundary) {
      final window = output.substring(cut, cut + p > n ? n : cut + p);
      final nl = window.indexOf('\n');
      if (nl >= 0) {
        cut += nl + 1;
      } else {
        final ends = [
          for (final m in const ['. ', '! ', '? ']) window.indexOf(m),
        ].where((i) => i >= 0).toList()..sort();
        if (ends.isNotEmpty) cut += ends.first + 1;
      }
    }
    return output.substring(0, cut).trimRight();
  }

  void _status(String line) {
    _debugInfo = line;
    notifyListeners();
  }

  void _endConversation() {
    _isGenerating = false;
    _stopRequested = false;
    notifyListeners();
  }

  /// Open a multi-turn conversation on the loaded model, the app's sampler
  /// (temperature 0.1 on flutter_gemma's default topK 1: greedy) and no
  /// system instruction, which is exactly how every multipass arm was
  /// measured on the Linux server. Null when the model is not loaded or a
  /// generation is already running.
  Future<LlmConversation?> openConversation() async {
    if (_isGenerating || _model == null) return null;
    _isGenerating = true;
    _stopRequested = false;
    _repetitionDetected = false;
    _currentOutput = '';
    if (_activeSession != null) {
      try {
        await _activeSession!.close();
      } on Exception catch (_) {}
      _activeSession = null;
    }
    try {
      // openSession, not createChat: after the loop guard stops a turn the
      // native conversation is dead (every later turn returns 0 tokens, no
      // error; measured on the phone 2026-09-17). An openSession session
      // keeps its history in Dart and the vendored flutter_gemma_litertlm
      // rebuilds the conversation from it; the same history is what
      // seedHistory sets to resume a killed note. See third_party/README.md.
      final session = await _model!.openSession(
        temperature: 0.1,
        topK: _topK,
        randomSeed: _randomSeed,
      );
      _activeSession = session;
      _debugInfo = 'Conversation opened';
      notifyListeners();
      return _SessionConversation(this, session);
    } on Exception catch (e) {
      _isGenerating = false;
      _debugInfo = 'Conversation open failed: $e';
      notifyListeners();
      return null;
    }
  }

  /// The text tokens of a session's reply, filtered the way `InferenceChat`
  /// filters plain text: Gemma thinking markers removed. Pure over the stream
  /// so it is testable.
  ///
  /// StopTokenFilter was here and is gone. Read in flutter_gemma 1.11.3,
  /// `core/chat.dart:1295`: `filterStopTokens` yields the original stream
  /// unchanged unless the file is .litertlm AND not web AND the platform is
  /// iOS, so on Android and Linux it never did anything. Its deprecation
  /// notice says "No engine needs this since 0.14.0: LiteRT-LM ends the turn
  /// natively on every platform, and InferenceChat no longer applies it", and
  /// we are far past 0.14.0. UNVERIFIED on iOS: there is no iOS device here,
  /// so that half rests on the package's own statement, not a measurement.
  static Stream<String> filterTurn(Stream<String> raw) {
    final responses = raw.map<ModelResponse>(TextResponse.new);
    return ModelThinkingFilter.filterThinkingStream(
      responses,
      modelType: ModelType.gemmaIt,
    ).where((r) => r is TextResponse).map((r) => (r as TextResponse).token);
  }

  /// One turn's token stream, with the loop guard, as the harness's `ask()`
  /// does it: every 15 tokens check [hasRepetition]; on a loop, or on a user
  /// stop, ask the engine to stop and keep DRAINING to the end of the
  /// stream. Breaking out of the native stream cancels the whole session
  /// (every later turn then fails at prefill), and a turn left to loop fills
  /// the 8192-token context and crashes the engine at the next prefill.
  /// Pure over the stream so it is testable without a model.
  static Future<TurnResult> driveTurn(
    Stream<String> tokens, {
    required Future<void> Function() stop,
    bool Function()? stopRequested,
    void Function(String token)? onToken,
  }) async {
    final sw = Stopwatch()..start();
    final out = StringBuffer();
    var n = 0;
    var looped = false;
    var cancelled = false;
    var silenced = false;
    await for (final token in tokens) {
      n++;
      if (silenced) continue;
      if (stopRequested?.call() ?? false) {
        cancelled = true;
        silenced = true;
        await stop();
        continue;
      }
      out.write(token);
      onToken?.call(token);
      if (n % 15 == 0 && hasRepetition(out.toString())) {
        looped = true;
        silenced = true;
        await stop();
        continue;
      }
    }
    final raw = out.toString();
    // The model can finish a turn on a loop between two 15-token checks
    // (Linux va_E485 Medications, 2026-09-17: one bullet three times,
    // then end of turn). Nothing is left to stop; the text still needs
    // the trim.
    if (!looped && !cancelled && hasRepetition(raw)) looped = true;
    final text = looped ? trimRepetition(raw) : raw;
    return TurnResult(
      text: text,
      rawText: looped ? raw : null,
      looped: looped,
      cancelled: cancelled,
      tokens: n,
      elapsedMs: sw.elapsedMilliseconds,
    );
  }

  /// Where a clinical prompt stops being instructions and starts being the
  /// encounter. Everything before it is the instruction block; the transcript
  /// follows. Mirrors the harness's `--split-system`, which is how the
  /// sysrole arm was measured.
  static const String _systemSplitMark = 'Transcript:';

  Stream<String> generateStream(String prompt) async* {
    if (_isGenerating || _model == null) return;

    _isGenerating = true;
    _stopRequested = false;
    _repetitionDetected = false;
    _currentOutput = '';
    _debugInfo = 'Starting generation (prompt: ${prompt.length} chars)...';
    notifyListeners();

    InferenceChat? chat;
    try {
      if (_activeChat != null) {
        try {
          await _activeChat!.session.close();
        } on Exception catch (_) {}
        _activeChat = null;
      }

      // Clinical notes demand reproducible output: same transcript -> same
      // note, modulo small ASR variations. temperature 0.1 on top of
      // flutter_gemma's default topK=1 gives near-greedy decoding. Do NOT
      // raise temperature or topK without an explicit product reason — we
      // verified on-device that higher values (0.7, 40) shift note style
      // run-to-run even on near-identical transcripts.
      // Gemma 4 has native system-role support and this app never used it:
      // all ~2500 words of instruction went in the user turn alongside the
      // transcript. Measured on the dev 40 (sysrole arm), moving the
      // instructions to the system role left critical capture identical
      // (575 = 575) and gave the best structure of any arm --
      // placeholder-as-content 21->14, bad domains 12->8, empty labels
      // 40%->27%. Placement only; not one word of the prompt changes, and
      // the two halves still concatenate to exactly what was sent before.
      //
      // Prompts without the marker (spot-weld, note update) are unaffected:
      // they take the null path and behave exactly as they did.
      final splitAt = prompt.indexOf(_systemSplitMark);
      final systemInstruction = splitAt > 0
          ? prompt.substring(0, splitAt).trimRight()
          : null;
      final userTurn = splitAt > 0 ? prompt.substring(splitAt) : prompt;

      chat = await _model!.openChat(
        temperature: 0.1,
        topK: _topK,
        randomSeed: _randomSeed,
        modelType: ModelType.gemmaIt,
        systemInstruction: systemInstruction,
      );
      _activeChat = chat;

      _debugInfo = 'Chat session created, sending query...';
      notifyListeners();

      await chat.addQueryChunk(
        Message.text(
          text: userTurn,
          isUser: true,
        ),
      );

      _debugInfo = 'Query sent, streaming response...';
      notifyListeners();

      var tokenCount = 0;
      var silenced = false;
      var silencedAt = 0;

      // NEVER break from this loop — breaking cancels the native stream
      // and crashes the LiteRT-LM engine.
      await for (final response in chat.generateChatResponseAsync()) {
        if (response is TextResponse) {
          tokenCount++;

          if (silenced) {
            if ((tokenCount - silencedAt) % 50 == 0) {
              _debugInfo =
                  'Draining ${tokenCount - silencedAt}'
                  ' excess tokens...';
              notifyListeners();
            }
            continue;
          }

          if (_stopRequested) {
            silenced = true;
            silencedAt = tokenCount;
            _debugInfo = 'Stopped at $tokenCount tokens, draining...';
            notifyListeners();
            continue;
          }

          _currentOutput += response.token;

          if (tokenCount % 15 == 0 && hasRepetition(_currentOutput)) {
            _repetitionDetected = true;
            silenced = true;
            silencedAt = tokenCount;
            _debugInfo =
                'Repetition detected at token '
                '$tokenCount, draining...';
            notifyListeners();
            continue;
          }

          if (tokenCount <= 5) {
            _debugInfo = 'Token $tokenCount: "${response.token}"';
          } else {
            _debugInfo = '$tokenCount tokens generated';
          }
          notifyListeners();
          yield response.token;
        }
      }

      if (_repetitionDetected) {
        _debugInfo =
            'Done (repetition at $silencedAt, '
            'drained ${tokenCount - silencedAt}): '
            '$tokenCount total tokens';
      } else if (silencedAt > 0) {
        _debugInfo = 'Stopped at $silencedAt tokens ($tokenCount total)';
      } else {
        _debugInfo = 'Done: $tokenCount tokens';
      }
      notifyListeners();
    } on Exception catch (e) {
      _debugInfo = 'Error: $e';
      notifyListeners();
    } finally {
      // Don't close the session here — LiteRT-LM can SEGV if native
      // memory is freed while still referenced. Keep alive for reuse;
      // cleaned up in dispose() or before next generation.
      _isGenerating = false;
      _stopRequested = false;
      notifyListeners();
    }
  }

  Future<String> generate(String prompt) async {
    final buffer = StringBuffer();
    await generateStream(prompt).forEach(buffer.write);
    return buffer.toString();
  }

  void resetOutput() {
    _currentOutput = '';
    notifyListeners();
  }

  /// Closes the model as [unloadModel] does, without waiting: a widget's
  /// dispose cannot. Nulling the reference alone left the engine and its
  /// memory in the plugin's cache after the screen was gone.
  @override
  void dispose() {
    if (_activeChat != null) {
      unawaited(_activeChat!.session.close());
      _activeChat = null;
    }
    if (_activeSession != null) {
      unawaited(_activeSession!.close());
      _activeSession = null;
    }
    final model = _model;
    _model = null;
    if (model != null) {
      unawaited(
        model.close().onError<Object>(
          (e, _) => debugPrint('Gemma close on dispose failed: $e'),
        ),
      );
    }
    super.dispose();
  }

  /// Whether a model is loaded.
  bool get isModelLoaded => _model != null;

  /// Closes the loaded model and returns once its engine is deleted, so the
  /// memory is free for what loads next. True when no model is loaded
  /// afterwards.
  ///
  /// Until 2026-12-12 this only dropped the reference; the engine stayed in
  /// flutter_edge_ai's model cache, holding its memory. On a Pixel 7 Gemma
  /// held 4.35 GB after writing a note, and loading the three conversation
  /// speech models beside it made Android kill 49 processes in 3 s
  /// (ossicles harness/phone/pixel7_note_free_again_*).
  ///
  /// False, with the model kept, while a generation runs: closing the
  /// engine under it would end the note mid-section. False too when the
  /// close fails; [debugInfo] says why.
  Future<bool> unloadModel() async {
    final model = _model;
    if (model == null) return true;
    if (_isGenerating) return false;
    if (_activeChat != null) {
      try {
        await _activeChat!.session.close();
      } on Exception catch (_) {}
      _activeChat = null;
    }
    if (_activeSession != null) {
      try {
        await _activeSession!.close();
      } on Exception catch (_) {}
      _activeSession = null;
    }
    _model = null;
    var closed = true;
    try {
      await model.close();
      _debugInfo = 'Model closed';
    } on Exception catch (e) {
      closed = false;
      _debugInfo = 'Model close failed: $e';
    }
    modelManager.setStatus(ModelStatus.downloaded);
    notifyListeners();
    return closed;
  }
}
