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
        // A destination may sit in a folder (Qwen3-ASR's tokenizer).
        await File(destPath).parent.create(recursive: true);

        if (file.localSource != null && File(file.localSource!).existsSync()) {
          // Copy from local workspace (desktop dev path)
          await _copyFile(file.localSource!, destPath);
          _progress[modelId] = ((i + 1) * 100 / fileCount).round();
          notifyListeners();
        } else if (file.url != null) {
          // Stream-download from URL, reporting byte-level progress so large
          // files (e.g. the 757MB Qwen3-ASR decoder) don't appear frozen.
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
  ///
  /// Public: tool/model_downloads_check_test.dart calls it to check every
  /// pinned file before a release.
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
      displayName: 'Parakeet unified 0.6B',
      description: 'Conversation mode (batch, leads the fusion)',
      // sherpa-onnx's int8 export (Hugging Face csukuangfj2), the files the
      // fusion was measured with (ossicles, 2026-12-10).
      files: [
        ModelFile(
          destName: 'parakeet-unified-0.6b-encoder.int8.onnx',
          localSource:
              '$_graiai/ossicles/assets/models/sherpa-onnx-nemo-parakeet-unified-en-0.6b-int8-non-streaming/encoder.int8.onnx',
          url:
              'https://huggingface.co/csukuangfj2/'
              'sherpa-onnx-nemo-parakeet-unified-en-0.6b-int8-non-streaming/'
              'resolve/8c3a10fb13408c7a7054f6898958bf1c64a8d6c7/'
              'encoder.int8.onnx',
          sha256:
              '6716910b7a0833997fec7a410494c995'
              'd70124001a0e9b66d6370d6aced577e0',
        ),
        ModelFile(
          destName: 'parakeet-unified-0.6b-decoder.int8.onnx',
          localSource:
              '$_graiai/ossicles/assets/models/sherpa-onnx-nemo-parakeet-unified-en-0.6b-int8-non-streaming/decoder.int8.onnx',
          url:
              'https://huggingface.co/csukuangfj2/'
              'sherpa-onnx-nemo-parakeet-unified-en-0.6b-int8-non-streaming/'
              'resolve/8c3a10fb13408c7a7054f6898958bf1c64a8d6c7/'
              'decoder.int8.onnx',
          sha256:
              'a5e223392c90e75f8144cdb5eb95af76'
              '25db389e39edef2bd1a9c872b3298fe6',
        ),
        ModelFile(
          destName: 'parakeet-unified-0.6b-joiner.int8.onnx',
          localSource:
              '$_graiai/ossicles/assets/models/sherpa-onnx-nemo-parakeet-unified-en-0.6b-int8-non-streaming/joiner.int8.onnx',
          url:
              'https://huggingface.co/csukuangfj2/'
              'sherpa-onnx-nemo-parakeet-unified-en-0.6b-int8-non-streaming/'
              'resolve/8c3a10fb13408c7a7054f6898958bf1c64a8d6c7/'
              'joiner.int8.onnx',
          sha256:
              '869f43f7d24595c55581ad3bf249a935'
              'fb8a71389fbdaa7504b9f46f93140f8a',
        ),
        ModelFile(
          destName: 'parakeet-unified-0.6b-tokens.txt',
          localSource:
              '$_graiai/ossicles/assets/models/sherpa-onnx-nemo-parakeet-unified-en-0.6b-int8-non-streaming/tokens.txt',
          url:
              'https://huggingface.co/csukuangfj2/'
              'sherpa-onnx-nemo-parakeet-unified-en-0.6b-int8-non-streaming/'
              'resolve/8c3a10fb13408c7a7054f6898958bf1c64a8d6c7/'
              'tokens.txt',
          sha256:
              'dc0b4584ab2e4ddbf888425c076c61b7'
              '36e7356a015250db7d307e6f1a8188ff',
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
      id: 'qwen3-asr',
      displayName: 'Qwen3-ASR 0.6B',
      description: 'Conversation fusion corrector (negation/numeric)',
      // sherpa-onnx's int8 export at its first revision (2026-03-25), the
      // files the fusion was measured with (ossicles, 2026-12-10). The
      // repository's later revision (2026-04-07) has a different decoder,
      // not measured.
      files: [
        ModelFile(
          destName: 'qwen3-asr-0.6b-conv_frontend.onnx',
          localSource:
              '$_graiai/ossicles/assets/models/sherpa-onnx-qwen3-asr-0.6B-int8-2026-03-25/conv_frontend.onnx',
          url:
              'https://huggingface.co/csukuangfj2/'
              'sherpa-onnx-qwen3-asr-0.6B-int8-2026-03-25/'
              'resolve/2cc50d1abfe4d4f2df8d71f536d108bb40f943d2/'
              'conv_frontend.onnx',
          sha256:
              'd22dc4423e0940e49884e903d2ea2f7e'
              '5567c14fc1aed97e4e26d6b8f208ef9e',
        ),
        ModelFile(
          destName: 'qwen3-asr-0.6b-encoder.int8.onnx',
          localSource:
              '$_graiai/ossicles/assets/models/sherpa-onnx-qwen3-asr-0.6B-int8-2026-03-25/encoder.int8.onnx',
          url:
              'https://huggingface.co/csukuangfj2/'
              'sherpa-onnx-qwen3-asr-0.6B-int8-2026-03-25/'
              'resolve/2cc50d1abfe4d4f2df8d71f536d108bb40f943d2/'
              'encoder.int8.onnx',
          sha256:
              '60748d3e6744a57c9c91e1b17424a6c2'
              '990567e8adceb0783940c03ed98fa9d9',
        ),
        ModelFile(
          destName: 'qwen3-asr-0.6b-decoder.int8.onnx',
          localSource:
              '$_graiai/ossicles/assets/models/sherpa-onnx-qwen3-asr-0.6B-int8-2026-03-25/decoder.int8.onnx',
          url:
              'https://huggingface.co/csukuangfj2/'
              'sherpa-onnx-qwen3-asr-0.6B-int8-2026-03-25/'
              'resolve/2cc50d1abfe4d4f2df8d71f536d108bb40f943d2/'
              'decoder.int8.onnx',
          sha256:
              '61e5f8249f9e7c82d5e01e1938c79fb3'
              'f5b3135f91664928033029e42451bd18',
        ),
        ModelFile(
          destName: 'qwen3-asr-0.6b-tokenizer/vocab.json',
          localSource:
              '$_graiai/ossicles/assets/models/sherpa-onnx-qwen3-asr-0.6B-int8-2026-03-25/tokenizer/vocab.json',
          url:
              'https://huggingface.co/csukuangfj2/'
              'sherpa-onnx-qwen3-asr-0.6B-int8-2026-03-25/'
              'resolve/2cc50d1abfe4d4f2df8d71f536d108bb40f943d2/'
              'tokenizer/vocab.json',
          sha256:
              'ca10d7e9fb3ed18575dd1e277a2579c1'
              '6d108e32f27439684afa0e10b1440910',
        ),
        ModelFile(
          destName: 'qwen3-asr-0.6b-tokenizer/merges.txt',
          localSource:
              '$_graiai/ossicles/assets/models/sherpa-onnx-qwen3-asr-0.6B-int8-2026-03-25/tokenizer/merges.txt',
          url:
              'https://huggingface.co/csukuangfj2/'
              'sherpa-onnx-qwen3-asr-0.6B-int8-2026-03-25/'
              'resolve/2cc50d1abfe4d4f2df8d71f536d108bb40f943d2/'
              'tokenizer/merges.txt',
          sha256:
              '8831e4f1a044471340f7c0a83d7bd713'
              '06a5b867e95fd870f74d0c5308a904d5',
        ),
        ModelFile(
          destName: 'qwen3-asr-0.6b-tokenizer/tokenizer_config.json',
          localSource:
              '$_graiai/ossicles/assets/models/sherpa-onnx-qwen3-asr-0.6B-int8-2026-03-25/tokenizer/tokenizer_config.json',
          url:
              'https://huggingface.co/csukuangfj2/'
              'sherpa-onnx-qwen3-asr-0.6B-int8-2026-03-25/'
              'resolve/2cc50d1abfe4d4f2df8d71f536d108bb40f943d2/'
              'tokenizer/tokenizer_config.json',
          sha256:
              '4942d005604266809309cabc9f4e9cb8'
              '9ce855d59b14681fdc0e1cc62ea26c4c',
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
