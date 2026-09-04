import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter_gemma/flutter_gemma.dart';
import 'package:sensorium/services/llm/model_manager.dart';

class LlmService extends ChangeNotifier {
  final ModelManager modelManager;
  bool _isGenerating = false;
  bool _stopRequested = false;
  String _currentOutput = '';
  InferenceModel? _model;
  InferenceChat? _activeChat;
  String _debugInfo = '';
  bool _repetitionDetected = false;

  LlmService(this.modelManager);

  bool get isGenerating => _isGenerating;
  String get currentOutput => _currentOutput;
  String get debugInfo => _debugInfo;
  bool get repetitionDetected => _repetitionDetected;

  Future<bool> loadModel({
    PreferredBackend backend = PreferredBackend.cpu,
  }) async {
    modelManager.setStatus(ModelStatus.loading);

    try {
      // Default CPU (clinical-safety fix). The on-device GPU (Adreno) backend
      // silently corrupts numbers in generated notes via digit duplication
      // (e.g. 152/94 -> 1520/94, "ibuprofen 600" -> 60000, "30 days" -> 300),
      // measured at ~47% of real mid-size clinical encounters with frequent
      // x10/x100 dose magnitude errors. It is GPU-backend-specific and
      // deterministic per input; CPU is clean on the identical prompt+model,
      // and it persists in the latest flutter_gemma/LiteRT-LM (not a version
      // bug). NPU cannot load this model. Retested 2026-09-03 on
      // flutter_gemma 1.7.0 over 40 clinical transcripts: GPU corrupts
      // numbers in 15/40 notes (37.5%) against CPU's 7.5%, and the two
      // affected sets do not overlap, so CPU's are a different fault
      // (fabricated vitals, not corruption). google-ai-edge/LiteRT-LM#2249
      // is NOT fixed. See the investigation evidence in
      // fusion_debug/gpu_number_corruption_evidence/FINDINGS.md. Backend stays
      // parameterized (default CPU) so benchmarks can still exercise GPU.
      // maxTokens is the CONTEXT WINDOW: prompt + generated note share it.
      // At 8192 a real 2300-word encounter left ~1500 tokens for the note and
      // truncated it mid-line after Medications, losing the Assessment and
      // Plan entirely (measured on-device 2026-08-28, va_V087).
      _model = await FlutterGemma.getActiveModel(
        maxTokens: 8192,
        preferredBackend: backend,
      );
      _debugInfo = 'Model loaded ($backend, 8192 ctx)';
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

  /// True when the tail of [output] recurs ADJACENTLY — the loop
  /// signature of degenerate generation (the same chunk emitted
  /// back-to-back, at any period up to ~2 window widths).
  ///
  /// Deliberately NOT "tail appears anywhere earlier": clinical notes
  /// legitimately restate content at a distance (the med list under
  /// "## Medications" and again in the plan). The anywhere-match
  /// heuristic aborted generation and amputated a valid note at the
  /// first restated med list (2026-07-20 demo take), which also gutted
  /// the MDM analysis to 0 entities.
  static bool hasRepetition(String output) {
    for (var w = 30; w <= 100; w += 10) {
      if (output.length < w * 3) continue;
      final tail = output.substring(output.length - w);
      // Search only the 2w chars immediately preceding the tail:
      // catches loops with period <= 2w, ignores distant restatement.
      final local = output.substring(
        output.length - 3 * w,
        output.length - w,
      );
      if (local.contains(tail)) return true;
    }
    return false;
  }

  /// Strips a trailing degenerate loop, keeping everything before it
  /// (plus roughly one copy of the looped unit). No-op when the text
  /// has no adjacent repetition.
  static String trimRepetition(String output) {
    var result = output;
    while (hasRepetition(result)) {
      result = result.substring(0, result.length - 30).trimRight();
    }
    return result;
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

      chat = await _model!.createChat(
        temperature: 0.1,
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

  @override
  void dispose() {
    if (_activeChat != null) {
      unawaited(_activeChat!.session.close());
      _activeChat = null;
    }
    _model = null;
    super.dispose();
  }

  Future<void> unloadModel() async {
    if (_activeChat != null) {
      try {
        await _activeChat!.session.close();
      } on Exception catch (_) {}
      _activeChat = null;
    }
    _model = null;
    modelManager.setStatus(ModelStatus.downloaded);
  }
}
