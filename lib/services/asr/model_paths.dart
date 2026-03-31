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

  // --- Conversation mode: whisper-distil + sensevoice ROVER fusion ---

  static Future<String> get whisperDistilEncoder async =>
      '${await basePath}/whisper-distil-v3.5-encoder.onnx';

  static Future<String> get whisperDistilDecoder async =>
      '${await basePath}/whisper-distil-v3.5-decoder.onnx';

  static Future<String> get whisperDistilTokens async =>
      '${await basePath}/whisper-distil-v3.5-tokens.txt';

  static Future<String> get sensevoiceModel async =>
      '${await basePath}/sensevoice.onnx';

  static Future<String> get sensevoiceTokens async =>
      '${await basePath}/sensevoice-tokens.txt';

  // --- Dictation mode: MedASR solo ---

  static Future<String> get medasrModel async =>
      '${await basePath}/medasr.onnx';

  static Future<String> get medasrTokens async =>
      '${await basePath}/medasr-tokens.txt';

  // --- Speaker diarization ---

  static Future<String> get speakerSegmentationModel async =>
      '${await basePath}/speaker-segmentation.onnx';

  static Future<String> get speakerEmbeddingModel async =>
      '${await basePath}/speaker-embedding.onnx';

  // --- NER models ---

  static Future<String> get conversationNerModel async =>
      '${await basePath}/conversation-ner.onnx';

  static Future<String> get conversationNerTokenizer async =>
      '${await basePath}/conversation-ner-tokenizer.json';

  static Future<String> get conversationNerLabels async =>
      '${await basePath}/conversation-ner-id2label.json';

  static Future<String> get conversationNerCrf async =>
      '${await basePath}/conversation-ner-crf.json';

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
      'whisper-distil': File('$base/whisper-distil-v3.5-encoder.onnx').existsSync(),
      'sensevoice': File('$base/sensevoice.onnx').existsSync(),
      'medasr': File('$base/medasr.onnx').existsSync(),
      'conversation-ner': File('$base/conversation-ner.onnx').existsSync(),
      'mdm-ner': File('$base/mdm-ner.onnx').existsSync(),
      'speaker-diarization':
          File('$base/speaker-segmentation.onnx').existsSync() &&
              File('$base/speaker-embedding.onnx').existsSync(),
    };
  }
}
