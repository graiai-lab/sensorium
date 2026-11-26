import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:sensorium/services/app_paths.dart';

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

  /// HTTP URL for remote download, pinned to one revision of its host
  /// so the bytes cannot change under the app.
  final String? url;

  /// Lower-case hex SHA-256 of the file at [url]. A download whose bytes do
  /// not hash to this is deleted and reported as an error.
  final String? sha256;

  const ModelFile({
    required this.destName,
    this.localSource,
    this.url,
    this.sha256,
  });
}

/// Manages downloading/copying model files for ASR and NER.
///
/// Gemma is handled separately by ModelManager (flutter_edge_ai).
/// The SHA-256 algorithm, named so it does not clash with
/// [ModelFile.sha256].
const Hash sha256Hasher = sha256;

/// Collects the single digest a chunked hash conversion emits.
class _DigestSink implements Sink<Digest> {
  late Digest _value;

  Digest get value => _value;

  @override
  void add(Digest data) => _value = data;

  @override
  void close() {}
}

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
          await downloadVerified(
            file.url!,
            destPath,
            sha256: file.sha256,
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
    return (await AppPaths.models()).path;
  }

  Future<void> _copyFile(String source, String dest) async {
    final src = File(source);
    await src.copy(dest);
  }

  /// Streams [url] to [dest], hashing as it goes.
  ///
  /// The bytes land in `<dest>.part` and are renamed to [dest] only after
  /// the hash matches [sha256] (when given), so a cut-off or altered
  /// download never looks installed to [checkAll].
  @visibleForTesting
  static Future<void> downloadVerified(
    String url,
    String dest, {
    String? sha256,
    void Function(double fraction)? onProgress,
    http.Client? client,
  }) async {
    final httpClient = client ?? http.Client();
    final part = File('$dest.part');
    try {
      final response = await httpClient.send(
        http.Request('GET', Uri.parse(url)),
      );
      if (response.statusCode != 200) {
        throw Exception('HTTP ${response.statusCode} downloading $url');
      }
      final total = response.contentLength ?? 0;
      var received = 0;
      final digest = _DigestSink();
      final hasher = sha256Hasher.startChunkedConversion(digest);
      final sink = part.openWrite();
      try {
        await response.stream.forEach((chunk) {
          sink.add(chunk);
          hasher.add(chunk);
          received += chunk.length;
          if (total > 0) onProgress?.call(received / total);
        });
      } finally {
        await sink.close();
        hasher.close();
      }
      final got = digest.value.toString();
      if (sha256 != null && got != sha256) {
        await part.delete();
        throw Exception(
          'SHA-256 mismatch for $url: expected $sha256, got $got',
        );
      }
      await part.rename(dest);
    } finally {
      if (client == null) httpClient.close();
      if (part.existsSync()) await part.delete();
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
          url:
              'https://huggingface.co/csukuangfj/'
              'sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8/'
              'resolve/1ab9323565ddb038682214b292f588070a538ce2/'
              'encoder.int8.onnx',
          sha256:
              'a32b12d17bbbc309d0686fbbcc2987b5'
              'e9b8333a7da83fa6b089f0a2acd651ab',
        ),
        ModelFile(
          destName: 'parakeet-tdt-0.6b-v2-decoder.int8.onnx',
          localSource:
              '$_graiai/ossicles/assets/models/sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8/decoder.int8.onnx',
          url:
              'https://huggingface.co/csukuangfj/'
              'sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8/'
              'resolve/1ab9323565ddb038682214b292f588070a538ce2/'
              'decoder.int8.onnx',
          sha256:
              'b6bb64963457237b900e496ee9994b59'
              '294526439fbcc1fecf705b31a15c6b4e',
        ),
        ModelFile(
          destName: 'parakeet-tdt-0.6b-v2-joiner.int8.onnx',
          localSource:
              '$_graiai/ossicles/assets/models/sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8/joiner.int8.onnx',
          url:
              'https://huggingface.co/csukuangfj/'
              'sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8/'
              'resolve/1ab9323565ddb038682214b292f588070a538ce2/'
              'joiner.int8.onnx',
          sha256:
              '7946164367946e7f9f29a122407c3252'
              'b680dbae9a51343eb2488d057c3c43d2',
        ),
        ModelFile(
          destName: 'parakeet-tdt-0.6b-v2-tokens.txt',
          localSource:
              '$_graiai/ossicles/assets/models/sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8/tokens.txt',
          url:
              'https://huggingface.co/csukuangfj/'
              'sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8/'
              'resolve/1ab9323565ddb038682214b292f588070a538ce2/'
              'tokens.txt',
          sha256:
              'ec182b70dd42113aff6c5372c75cac58'
              'c952443eb22322f57bbd7f53977d497d',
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
          url:
              'https://huggingface.co/csukuangfj/'
              'sherpa-onnx-medasr-ctc-en-int8-2025-12-25/'
              'resolve/780221e413159bd82fcbd728632213cdf1b2bc81/'
              'model.int8.onnx',
          sha256:
              '2c20f03265ee6144c566fd18b0f7bbb4'
              'f0d005d11ce9440dd641920210f4c33a',
        ),
        ModelFile(
          destName: 'medasr-tokens.txt',
          localSource:
              '$_graiai/ossicles/assets/models/sherpa-onnx-medasr-ctc-en-int8-2025-12-25/tokens.txt',
          url:
              'https://huggingface.co/csukuangfj/'
              'sherpa-onnx-medasr-ctc-en-int8-2025-12-25/'
              'resolve/780221e413159bd82fcbd728632213cdf1b2bc81/'
              'tokens.txt',
          sha256:
              'b43987c0f8f660068a166d155f02b1e4'
              '39d1f03dda36d50759b4e282e98814f2',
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
              'sherpa-onnx-paraformer-en-2024-03-09/resolve/'
              'a079ea4836725b361277beaf67aac4683d59c17e/'
              'model.int8.onnx',
          sha256:
              '889e95b79b80c62851a091b52fea82ea'
              'c1fd59ad2b1e28ebee6437838cdd76e3',
        ),
        ModelFile(
          destName: 'paraformer-en-tokens.txt',
          localSource:
              '$_graiai/ossicles/assets/models/sherpa-onnx-paraformer-en-2024-03-09/tokens.txt',
          url:
              'https://huggingface.co/csukuangfj/'
              'sherpa-onnx-paraformer-en-2024-03-09/resolve/'
              'a079ea4836725b361277beaf67aac4683d59c17e/'
              'tokens.txt',
          sha256:
              'cbf55cc04b3a789c6a149a446f755069'
              '509e029f8514f2b433cb49650ff8b7b5',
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
