import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

/// Status of a single model's download/install.
enum DownloadStatus {
  notInstalled,
  downloading,
  installed,
  error,
}

/// Describes a downloadable model and its files.
class ModelInfo {
  final String id;
  final String displayName;
  final String description;
  final List<ModelFile> files;

  const ModelInfo({
    required this.id,
    required this.displayName,
    required this.description,
    required this.files,
  });
}

/// A single file within a model.
class ModelFile {
  /// Destination filename in the models directory.
  final String destName;

  /// Local source path (for dev, copy from workspace).
  final String? localSource;

  /// HTTP URL for remote download.
  final String? url;

  const ModelFile({
    required this.destName,
    this.localSource,
    this.url,
  });
}

/// Manages downloading/copying model files for ASR and NER.
///
/// Gemma is handled separately by ModelManager/flutter_gemma.
class ModelDownloadService extends ChangeNotifier {
  final Map<String, DownloadStatus> _statuses = {};
  final Map<String, int> _progress = {}; // 0-100
  final Map<String, String> _errors = {};

  DownloadStatus statusOf(String modelId) =>
      _statuses[modelId] ?? DownloadStatus.notInstalled;
  int progressOf(String modelId) => _progress[modelId] ?? 0;
  String? errorOf(String modelId) => _errors[modelId];

  /// Check which models are already installed.
  Future<void> checkAll() async {
    final modelsDir = await _modelsDir();
    for (final model in models) {
      final allPresent = model.files.every(
        (f) => File('$modelsDir/${f.destName}').existsSync(),
      );
      _statuses[model.id] = allPresent
          ? DownloadStatus.installed
          : DownloadStatus.notInstalled;
    }
    notifyListeners();
  }

  /// Install a model by copying from local source or downloading.
  Future<void> install(String modelId) async {
    final model = models.firstWhere((m) => m.id == modelId);
    final modelsDir = await _modelsDir();

    _statuses[modelId] = DownloadStatus.downloading;
    _progress[modelId] = 0;
    _errors.remove(modelId);
    notifyListeners();

    try {
      final fileCount = model.files.length;
      for (var i = 0; i < fileCount; i++) {
        final file = model.files[i];
        final destPath = '$modelsDir/${file.destName}';

        if (file.localSource != null && File(file.localSource!).existsSync()) {
          // Copy from local workspace (desktop dev path)
          await _copyFile(file.localSource!, destPath);
          _progress[modelId] = ((i + 1) * 100 / fileCount).round();
          notifyListeners();
        } else if (file.url != null) {
          // Stream-download from URL, reporting byte-level progress so large
          // files (e.g. the 229MB paraformer-en model) don't appear frozen.
          await _downloadFile(
            file.url!,
            destPath,
            onProgress: (fraction) {
              _progress[modelId] = ((i + fraction) * 100 / fileCount).round();
              notifyListeners();
            },
          );
        } else {
          throw Exception('No source for ${file.destName}');
        }
      }

      _statuses[modelId] = DownloadStatus.installed;
    } on Exception catch (e) {
      _statuses[modelId] = DownloadStatus.error;
      _errors[modelId] = '$e';
    }
    notifyListeners();
  }

  /// Delete a model's files.
  Future<void> uninstall(String modelId) async {
    final model = models.firstWhere((m) => m.id == modelId);
    final modelsDir = await _modelsDir();

    for (final file in model.files) {
      final f = File('$modelsDir/${file.destName}');
      if (f.existsSync()) await f.delete();
    }

    _statuses[modelId] = DownloadStatus.notInstalled;
    _progress[modelId] = 0;
    notifyListeners();
  }

  Future<String> _modelsDir() async {
    final dir = await getApplicationDocumentsDirectory();
    final modelsDir = '${dir.path}/models';
    await Directory(modelsDir).create(recursive: true);
    return modelsDir;
  }

  Future<void> _copyFile(String source, String dest) async {
    final src = File(source);
    await src.copy(dest);
  }

  Future<void> _downloadFile(
    String url,
    String dest, {
    void Function(double fraction)? onProgress,
  }) async {
    final client = http.Client();
    try {
      final request = http.Request('GET', Uri.parse(url));
      final response = await client.send(request);
      if (response.statusCode != 200) {
        throw Exception('HTTP ${response.statusCode} downloading $url');
      }

      final total = response.contentLength ?? 0;
      var received = 0;
      final sink = File(dest).openWrite();
      try {
        await response.stream.forEach((chunk) {
          sink.add(chunk);
          received += chunk.length;
          if (total > 0) onProgress?.call(received / total);
        });
      } finally {
        await sink.close();
      }
    } finally {
      client.close();
    }
  }

  // --- Model Registry ---

  static const _graiai = '/home/grey/dev/graiai';

  static const List<ModelInfo> models = [
    ModelInfo(
      id: 'parakeet',
      displayName: 'Parakeet-TDT 0.6B v2',
      description: 'Conversation mode (batch, solo)',
      files: [
        ModelFile(
          destName: 'parakeet-tdt-0.6b-v2-encoder.int8.onnx',
          localSource:
              '$_graiai/ossicles/assets/models/sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8/encoder.int8.onnx',
        ),
        ModelFile(
          destName: 'parakeet-tdt-0.6b-v2-decoder.int8.onnx',
          localSource:
              '$_graiai/ossicles/assets/models/sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8/decoder.int8.onnx',
        ),
        ModelFile(
          destName: 'parakeet-tdt-0.6b-v2-joiner.int8.onnx',
          localSource:
              '$_graiai/ossicles/assets/models/sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8/joiner.int8.onnx',
        ),
        ModelFile(
          destName: 'parakeet-tdt-0.6b-v2-tokens.txt',
          localSource:
              '$_graiai/ossicles/assets/models/sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8/tokens.txt',
        ),
      ],
    ),
    ModelInfo(
      id: 'medasr',
      displayName: 'MedASR',
      description: 'Dictation mode (batch)',
      files: [
        ModelFile(
          destName: 'medasr.onnx',
          localSource:
              '$_graiai/ossicles/assets/models/sherpa-onnx-medasr-ctc-en-int8-2025-12-25/model.int8.onnx',
        ),
        ModelFile(
          destName: 'medasr-tokens.txt',
          localSource:
              '$_graiai/ossicles/assets/models/sherpa-onnx-medasr-ctc-en-int8-2025-12-25/tokens.txt',
        ),
      ],
    ),
    ModelInfo(
      id: 'paraformer-en',
      displayName: 'Paraformer-EN',
      description: 'Conversation fusion corrector (negation/numeric)',
      files: [
        ModelFile(
          destName: 'paraformer-en.int8.onnx',
          localSource:
              '$_graiai/ossicles/assets/models/sherpa-onnx-paraformer-en-2024-03-09/model.int8.onnx',
          url:
              'https://huggingface.co/csukuangfj/'
              'sherpa-onnx-paraformer-en-2024-03-09/resolve/main/'
              'model.int8.onnx',
        ),
        ModelFile(
          destName: 'paraformer-en-tokens.txt',
          localSource:
              '$_graiai/ossicles/assets/models/sherpa-onnx-paraformer-en-2024-03-09/tokens.txt',
          url:
              'https://huggingface.co/csukuangfj/'
              'sherpa-onnx-paraformer-en-2024-03-09/resolve/main/'
              'tokens.txt',
        ),
      ],
    ),
    ModelInfo(
      id: 'whisper-large-v3-q8',
      displayName: 'Whisper large-v3 (q8)',
      description: 'Code/Sim mode transcription (batch, far-field)',
      files: [
        ModelFile(
          destName: 'ggml-large-v3-q8_0.bin',
          // Quantized by the fork's whisper-quantize tool (no public HF
          // hosting for this exact artifact — ggerganov/whisper.cpp hosts
          // no q8_0 large-v3; verified 404 on 2026-07-06). Dev flow =
          // localSource copy / adb push; production distribution needs
          // self-hosting before ship (open item).
          localSource: '$_graiai/whisper.cpp/models/ggml-large-v3-q8_0.bin',
        ),
      ],
    ),
    ModelInfo(
      id: 'mdm-ner',
      displayName: 'MDM NER',
      description: 'MDM billing analysis (educational)',
      files: [
        ModelFile(
          destName: 'mdm-ner.onnx',
          localSource: '$_graiai/lens/server/models/mdm-ner.onnx',
        ),
        ModelFile(
          destName: 'mdm-ner.onnx.data',
          localSource: '$_graiai/lens/server/models/mdm-ner.onnx.data',
        ),
        ModelFile(
          destName: 'mdm-ner-tokenizer.json',
          localSource: '$_graiai/lens/server/models/tokenizer.json',
        ),
      ],
    ),
  ];
}
