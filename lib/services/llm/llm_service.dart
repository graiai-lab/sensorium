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
      // bug). NPU cannot load this model. See the investigation evidence in
      // fusion_debug/gpu_number_corruption_evidence/FINDINGS.md. Backend stays
      // parameterized (default CPU) so benchmarks can still exercise GPU.
      _model = await FlutterGemma.getActiveModel(
        maxTokens: 8192,
        preferredBackend: backend,
      );
      _debugInfo = 'Model loaded ($backend, 8192 ctx)';
      modelManager.setStatus(ModelStatus.ready);
      notifyListeners();
      return true;
    } on Exception catch (e) {
      _debugInfo = 'Load failed: $e';
      modelManager.setStatus(ModelStatus.error, error: 'Model load error: $e');
      notifyListeners();
      return false;
    }
  }

  void stopGeneration() {
    _stopRequested = true;
  }

  static bool _hasRepetition(String output, {int windowSize = 60}) {
    if (output.length < windowSize * 2) return false;
    final tail = output.substring(output.length - windowSize);
    final head = output.substring(0, output.length - windowSize);
    return head.contains(tail);
  }

  static String trimRepetition(String output) {
    for (var windowSize = 100; windowSize >= 30; windowSize -= 10) {
      if (output.length < windowSize * 2) continue;
      final tail = output.substring(output.length - windowSize);
      final head = output.substring(0, output.length - windowSize);
      final firstOccurrence = head.indexOf(tail);
      if (firstOccurrence >= 0) {
        final trimmed = output.substring(0, firstOccurrence + windowSize);
        final lastNewline = trimmed.lastIndexOf('\n');
        if (lastNewline > trimmed.length * 0.8) {
          return trimmed.substring(0, lastNewline + 1).trimRight();
        }
        return trimmed.trimRight();
      }
    }
    return output;
  }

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
      chat = await _model!.createChat(
        temperature: 0.1,
        modelType: ModelType.gemmaIt,
      );
      _activeChat = chat;

      _debugInfo = 'Chat session created, sending query...';
      notifyListeners();

      await chat.addQueryChunk(
        Message.text(
          text: prompt,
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

          if (tokenCount % 15 == 0 && _hasRepetition(_currentOutput)) {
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
