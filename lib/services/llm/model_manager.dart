import 'package:flutter/foundation.dart';
import 'package:flutter_gemma/flutter_gemma.dart';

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

  Future<void> downloadModel() async {
    if (_status == ModelStatus.downloading) return;

    _status = ModelStatus.downloading;
    _downloadProgress = 0;
    _errorMessage = null;
    notifyListeners();

    try {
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

      _status = ModelStatus.downloaded;
      notifyListeners();
    } on Exception catch (e) {
      _status = ModelStatus.error;
      _errorMessage = 'Download failed: $e';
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
