import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_gemma/flutter_gemma.dart';
import 'package:path_provider/path_provider.dart';

enum ModelStatus {
  notDownloaded,
  downloading,
  downloaded,
  loading,
  ready,
  error,
}

class ModelManager extends ChangeNotifier {
  /// Default model URL for HuggingFace download.
  static const String defaultModelUrl =
      'https://huggingface.co/litert-community/gemma-4-E4B-it-litert-lm/resolve/main/gemma-4-E4B-it.litertlm';

  /// Default model filename (used for local file detection and deploy script).
  static const String defaultModelFilename = 'gemma-4-E4B-it.litertlm';

  /// Display name shown in UI.
  static const String modelDisplayName = 'Gemma 4 E4B';

  /// Approximate download size for UI display.
  static const String modelDisplaySize = '~3.7 GB';

  ModelStatus _status = ModelStatus.notDownloaded;
  int _downloadProgress = 0;
  String? _errorMessage;

  ModelStatus get status => _status;
  int get downloadProgress => _downloadProgress;
  String? get errorMessage => _errorMessage;

  Future<void> checkModelExists() async {
    try {
      final ids = await FlutterGemma.listInstalledModels();
      debugPrint('Installed Gemma models: $ids');
      if (ids.isNotEmpty) {
        _status = ModelStatus.downloaded;
      } else {
        _status = ModelStatus.notDownloaded;
      }
    } on Exception catch (e) {
      debugPrint('checkModelExists error: $e');
      _status = ModelStatus.notDownloaded;
    }
    notifyListeners();
  }

  /// Find local model file pushed via adb.
  /// Checks app documents dir for any .litertlm file.
  Future<String?> _findLocalModel() async {
    final appDir = await getApplicationDocumentsDirectory();

    // Check for the default filename first
    final defaultFile = File('${appDir.path}/$defaultModelFilename');
    if (defaultFile.existsSync()) {
      debugPrint('Found local model: ${defaultFile.path}');
      return defaultFile.path;
    }

    // Check for ANY .litertlm file (supports swapping models via deploy script)
    try {
      final files = appDir.listSync().whereType<File>().where(
        (f) => f.path.endsWith('.litertlm'),
      );
      if (files.isNotEmpty) {
        debugPrint('Found local model: ${files.first.path}');
        return files.first.path;
      }
    } on Exception catch (_) {}

    debugPrint('No local model found');
    return null;
  }

  Future<void> downloadModel() async {
    if (_status == ModelStatus.downloading) return;

    _status = ModelStatus.downloading;
    _downloadProgress = 0;
    _errorMessage = null;
    notifyListeners();

    try {
      final localPath = await _findLocalModel();
      if (localPath != null) {
        debugPrint('Installing from local file: $localPath');
        await FlutterGemma.installModel(
          modelType: ModelType.gemmaIt,
        ).fromFile(localPath).withProgress((progress) {
          _downloadProgress = progress;
          notifyListeners();
        }).install();
      } else {
        const hfToken = String.fromEnvironment('HF_TOKEN');
        debugPrint('Downloading from: $defaultModelUrl');
        await FlutterGemma.installModel(
              modelType: ModelType.gemmaIt,
            )
            .fromNetwork(
              defaultModelUrl,
              token: hfToken.isNotEmpty ? hfToken : null,
            )
            .withProgress((progress) {
              _downloadProgress = progress;
              notifyListeners();
            })
            .install();
      }

      _status = ModelStatus.downloaded;
      notifyListeners();
    } on Exception catch (e) {
      _status = ModelStatus.error;
      _errorMessage = 'Install failed: $e';
      notifyListeners();
    }
  }

  void setStatus(ModelStatus newStatus, {String? error}) {
    _status = newStatus;
    if (error != null) _errorMessage = error;
    notifyListeners();
  }

  Future<void> deleteModel() async {
    try {
      final ids = await FlutterGemma.listInstalledModels();
      for (final id in ids) {
        await FlutterGemma.uninstallModel(id);
      }
    } on Exception catch (_) {}
    _status = ModelStatus.notDownloaded;
    _downloadProgress = 0;
    notifyListeners();
  }
}
