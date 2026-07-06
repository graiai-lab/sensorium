import 'dart:io';
import 'package:path_provider/path_provider.dart';

/// Configuration for ASR model paths.
///
/// Models are stored in the app's documents directory under models/.
/// The user downloads them via the settings screen.
class AsrModelPaths {
  static String? _basePath;

  static Future<String> get basePath async {
    if (_basePath != null) return _basePath!;
    final dir = await getApplicationDocumentsDirectory();
    _basePath = '${dir.path}/models';
    await Directory(_basePath!).create(recursive: true);
    return _basePath!;
  }

  // --- Conversation mode: Parakeet-TDT 0.6B v2 solo ---
  // sherpa-onnx nemo_transducer bundle: encoder + decoder + joiner + tokens.
  // Replaced whisper-distil + sensevoice ROVER fusion (2026-04-20).
  // Malleus decided Parakeet solo 13.76% WER beats the fusion complexity
  // trade-off (0.71pp worse than 13.05% fused, but half the compute and
  // one model instead of two).

  static Future<String> get parakeetEncoder async =>
      '${await basePath}/parakeet-tdt-0.6b-v2-encoder.int8.onnx';

  static Future<String> get parakeetDecoder async =>
      '${await basePath}/parakeet-tdt-0.6b-v2-decoder.int8.onnx';

  static Future<String> get parakeetJoiner async =>
      '${await basePath}/parakeet-tdt-0.6b-v2-joiner.int8.onnx';

  static Future<String> get parakeetTokens async =>
      '${await basePath}/parakeet-tdt-0.6b-v2-tokens.txt';

  // --- Dictation mode: MedASR solo ---
  // Also reused in conversation mode as the drug-fusion corrector.

  static Future<String> get medasrModel async =>
      '${await basePath}/medasr.onnx';

  static Future<String> get medasrTokens async =>
      '${await basePath}/medasr-tokens.txt';

  // --- Conversation fusion corrector: paraformer-en ---
  // Runs alongside Parakeet + MedASR; supplies negation/numeric corrections.
  // sherpa-onnx OfflineParaformer single model + tokens.

  static Future<String> get paraformerEnModel async =>
      '${await basePath}/paraformer-en.int8.onnx';

  static Future<String> get paraformerEnTokens async =>
      '${await basePath}/paraformer-en-tokens.txt';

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
        '$base/parakeet-tdt-0.6b-v2-encoder.int8.onnx',
      ).existsSync(),
      'medasr': File('$base/medasr.onnx').existsSync(),
      'paraformer-en': File('$base/paraformer-en.int8.onnx').existsSync(),
      'whisper-large-v3-q8': File(
        '$base/ggml-large-v3-q8_0.bin',
      ).existsSync(),
      'mdm-ner': File('$base/mdm-ner.onnx').existsSync(),
    };
  }
}
