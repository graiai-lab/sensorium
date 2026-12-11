import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/services/asr/conversation_asr_service.dart';

void main() {
  test("Qwen3-ASR's cache holds the longest piece and its whole output", () {
    // sherpa-onnx 2.0.3 logged a context of 26 tokens (scaffold plus at
    // least one audio token) for a near-empty piece, and 261 audio tokens
    // for a 20.1 s piece, the longest the app's VAD makes (2026-12-10).
    const scaffold = 25;
    const longestAudio = 261;
    expect(
      qwen3MaxTotalLen,
      greaterThanOrEqualTo(scaffold + longestAudio + qwen3MaxNewTokens),
    );
  });
}
