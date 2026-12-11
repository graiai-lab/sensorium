import 'dart:io';
import 'package:sensorium/services/app_paths.dart';

/// Configuration for ASR model paths.
///
/// Models are stored in the app's documents directory under models/.
/// The user downloads them via the settings screen.
class AsrModelPaths {
  static String? _basePath;

  static Future<String> get basePath async {
    if (_basePath != null) return _basePath!;
    _basePath = (await AppPaths.models()).path;
    return _basePath!;
  }

  // --- Conversation mode primary: Parakeet unified 0.6B (int8) ---
  // sherpa-onnx nemo_transducer bundle: encoder + decoder + joiner + tokens.
  // Replaced Parakeet-TDT 0.6B v2 on 2026-12-10: the fusion with it leading
  // measured 4,493 term errors over PriMock57, OSCE and Kazi against 5,162
  // (ossicles fusion sweep; see fuseAllTokens).

  static Future<String> get parakeetEncoder async =>
      '${await basePath}/parakeet-unified-0.6b-encoder.int8.onnx';

  static Future<String> get parakeetDecoder async =>
      '${await basePath}/parakeet-unified-0.6b-decoder.int8.onnx';

  static Future<String> get parakeetJoiner async =>
      '${await basePath}/parakeet-unified-0.6b-joiner.int8.onnx';

  static Future<String> get parakeetTokens async =>
      '${await basePath}/parakeet-unified-0.6b-tokens.txt';

  // --- Dictation mode: MedASR solo ---
  // Also reused in conversation mode as the drug-fusion corrector.

  static Future<String> get medasrModel async =>
      '${await basePath}/medasr.onnx';

  static Future<String> get medasrTokens async =>
      '${await basePath}/medasr-tokens.txt';

  // --- Conversation fusion corrector: Qwen3-ASR 0.6B (int8) ---
  // Runs alongside Parakeet + MedASR; supplies negation/numeric corrections.
  // Replaced paraformer-en on 2026-12-10. The tokenizer is a directory
  // (vocab.json, merges.txt, tokenizer_config.json).

  static Future<String> get qwen3ConvFrontend async =>
      '${await basePath}/qwen3-asr-0.6b-conv_frontend.onnx';

  static Future<String> get qwen3Encoder async =>
      '${await basePath}/qwen3-asr-0.6b-encoder.int8.onnx';

  static Future<String> get qwen3Decoder async =>
      '${await basePath}/qwen3-asr-0.6b-decoder.int8.onnx';

  static Future<String> get qwen3TokenizerDir async =>
      '${await basePath}/qwen3-asr-0.6b-tokenizer';

  // --- Sim mode: whisper.cpp fork, large-v3 q8_0 (SPEC Stage 8) ---
  // Batch code/sim transcription. Validated on-device 2026-07-06:
  // sustained RTF 0.89, WER 38.4 vs the human-verified sim1 reference.

  static Future<String> get whisperLargeV3Q8 async =>
      '${await basePath}/ggml-large-v3-q8_0.bin';

  // --- MDM NER (only NER in production; runs AFTER note generation) ---

  static Future<String> get mdmNerModel async =>
      '${await basePath}/mdm-ner.onnx';

  static Future<String> get mdmNerTokenizer async =>
      '${await basePath}/mdm-ner-tokenizer.json';

  static Future<String> get mdmNerCrf async =>
      '${await basePath}/mdm-ner-crf.json';

  /// Check which models are available on disk.
  static Future<Map<String, bool>> checkAvailability() async {
    final base = await basePath;
    return {
      'parakeet': File(
        '$base/parakeet-unified-0.6b-encoder.int8.onnx',
      ).existsSync(),
      'medasr': File('$base/medasr.onnx').existsSync(),
      'qwen3-asr': [
        'qwen3-asr-0.6b-conv_frontend.onnx',
        'qwen3-asr-0.6b-encoder.int8.onnx',
        'qwen3-asr-0.6b-decoder.int8.onnx',
        'qwen3-asr-0.6b-tokenizer/vocab.json',
        'qwen3-asr-0.6b-tokenizer/merges.txt',
        'qwen3-asr-0.6b-tokenizer/tokenizer_config.json',
      ].every((name) => File('$base/$name').existsSync()),
      'whisper-large-v3-q8': File(
        '$base/ggml-large-v3-q8_0.bin',
      ).existsSync(),
      'mdm-ner': File('$base/mdm-ner.onnx').existsSync(),
    };
  }
}
