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
  static const String _modelUrl =
      'https://huggingface.co/google/gemma-3n-E4B-it-litert-lm/resolve/main/gemma-3n-E4B-it-int4.litertlm';
  static const String _modelFilename = 'gemma-3n-E4B-it-int4.litertlm';

  ModelStatus _status = ModelStatus.notDownloaded;
  int _downloadProgress = 0;
  String? _errorMessage;

  ModelStatus get status => _status;
  int get downloadProgress => _downloadProgress;
  String? get errorMessage => _errorMessage;

  Future<void> checkModelExists() async {
    try {
      // Check all known model IDs and filenames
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
  /// Checks app documents dir first, then legacy /sdcard/ path.
  Future<String?> _findLocalModel() async {
    // App documents dir (accessible on all Android versions)
    final appDir = await getApplicationDocumentsDirectory();
    final appFile = File('${appDir.path}/$_modelFilename');
    if (appFile.existsSync()) {
      debugPrint('Found local model in app docs: ${appFile.path}');
      return appFile.path;
    }

    // Legacy /sdcard/ path (may not work on Android 11+)
    const legacyPath =
        '/sdcard/sensorium_models/$_modelFilename';
    final legacyFile = File(legacyPath);
    if (legacyFile.existsSync()) {
      debugPrint('Found local model at legacy path: $legacyPath');
      return legacyPath;
    }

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
        debugPrint('Installing Gemma from local file: $localPath');
        await FlutterGemma.installModel(
          modelType: ModelType.gemmaIt,
        ).fromFile(localPath).withProgress((progress) {
          _downloadProgress = progress;
          notifyListeners();
        }).install();
      } else {
        // Fall back to network download
        const hfToken = String.fromEnvironment('HF_TOKEN');
        await FlutterGemma.installModel(
          modelType: ModelType.gemmaIt,
        ).fromNetwork(
          _modelUrl,
          token: hfToken.isNotEmpty ? hfToken : null,
        ).withProgress((progress) {
          _downloadProgress = progress;
          notifyListeners();
        }).install();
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
      await FlutterGemma.uninstallModel('gemma3n-e4b-litertlm');
    } on Exception catch (_) {}
    _status = ModelStatus.notDownloaded;
    _downloadProgress = 0;
    notifyListeners();
  }
}
