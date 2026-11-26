import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_edge_ai/flutter_edge_ai.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sensorium/services/app_paths.dart';

enum ModelStatus {
  notDownloaded,
  downloading,
  downloaded,
  loading,
  ready,
  error,
}

/// Registry entry for a switchable LLM: UI label + the flutter_gemma
/// [ModelType] its architecture requires at install time.
class ModelSpec {
  const ModelSpec({required this.display, required this.type});
  final String display;
  final ModelType type;
}

class ModelManager extends ChangeNotifier {
  /// The LLM to load is a persisted parameter selecting from this
  /// hardcoded registry (a handful at most, by design). Any
  /// flutter_gemma-supported model becomes switchable by dropping its
  /// .litertlm into app storage and adding one entry here — including a
  /// non-Gemma [ModelType] if the architecture needs it. (Prompt-template
  /// differences for non-Gemma architectures are a clinical_prompts
  /// concern, not the loader's.) Same inference code path for all.
  static const Map<String, ModelSpec> knownModels = {
    'gemma-4-E4B-it.litertlm': ModelSpec(
      display: 'Gemma 4 E4B (default, most thorough)',
      type: ModelType.gemmaIt,
    ),
    'gemma-4-E2B-it.litertlm': ModelSpec(
      display: 'Gemma 4 E2B (smaller, ~2x faster)',
      type: ModelType.gemmaIt,
    ),
  };

  /// Default model URL for HuggingFace download, pinned to a revision whose
  /// file is the one every measurement used (SHA-256 starts 0b2a8980ce; the
  /// file at resolve/main was the same on 2026-11-25, but main can move).
  static const String defaultModelUrl =
      'https://huggingface.co/litert-community/gemma-4-E4B-it-litert-lm/'
      'resolve/f254b5ba6e36f7d89cc7892e268e9877bc20f0a0/'
      'gemma-4-E4B-it.litertlm';

  /// Default model filename (used for local file detection and deploy script).
  static const String defaultModelFilename = 'gemma-4-E4B-it.litertlm';

  /// Approximate download size for UI display.
  static const String modelDisplaySize = '~3.7 GB';

  /// Optional directory overrides for tests (app docs dir and the
  /// flutter_gemma compiled-cache dir).
  ModelManager({Directory? directory, Directory? cacheDirectory})
    : _directory = directory,
      _cacheDirectory = cacheDirectory;

  final Directory? _directory;
  final Directory? _cacheDirectory;

  ModelStatus _status = ModelStatus.notDownloaded;
  int _downloadProgress = 0;
  String? _errorMessage;
  String _selectedModelFilename = defaultModelFilename;

  ModelStatus get status => _status;
  int get downloadProgress => _downloadProgress;
  String? get errorMessage => _errorMessage;

  /// The persisted model-selection parameter.
  String get selectedModelFilename => _selectedModelFilename;

  /// Display name for the current selection.
  String get modelDisplayName =>
      knownModels[_selectedModelFilename]?.display ?? _selectedModelFilename;

  /// flutter_gemma ModelType for the current selection (registry-driven;
  /// unknown files assume the Gemma family).
  ModelType get selectedModelType =>
      knownModels[_selectedModelFilename]?.type ?? ModelType.gemmaIt;

  Future<Directory> get _appDir async =>
      _directory ?? await AppPaths.documents();

  Future<Directory> get _cacheDir async =>
      _cacheDirectory ?? await getTemporaryDirectory();

  Future<File> get _selectionFile async =>
      File('${(await _appDir).path}/llm_model_selection.json');

  /// Load the persisted selection (call once at startup, before install).
  Future<void> loadSelection() async {
    try {
      final f = await _selectionFile;
      if (f.existsSync()) {
        final data = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
        final sel = data['model'] as String?;
        if (sel != null && sel.endsWith('.litertlm')) {
          _selectedModelFilename = sel;
        }
      }
    } on Exception catch (_) {
      _selectedModelFilename = defaultModelFilename;
    }
    notifyListeners();
  }

  /// Model files actually present in app storage.
  Future<List<String>> listAvailableModelFiles() async {
    try {
      final dir = await _appDir;
      return dir
          .listSync()
          .whereType<File>()
          .map((f) => f.uri.pathSegments.last)
          .where((n) => n.endsWith('.litertlm'))
          .toList()
        ..sort();
    } on Exception catch (_) {
      return [];
    }
  }

  /// Switch the active model. Persists the selection, clears the
  /// flutter_gemma compiled cache (REQUIRED when the model changes —
  /// stale .bin caches poison the swap), uninstalls the previously
  /// installed model, and resets status so the new file installs.
  /// Returns true if this was an actual change.
  Future<bool> selectModel(String filename) async {
    if (filename == _selectedModelFilename) return false;
    _selectedModelFilename = filename;
    try {
      final f = await _selectionFile;
      await f.writeAsString(jsonEncode({'model': filename}));
    } on Exception catch (_) {}
    await clearCompiledCache();
    // Best-effort uninstall of the previous model; the plugin throws a
    // StateError (not Exception) when uninitialized (tests, cold start).
    try {
      final ids = await FlutterEdgeAi.listInstalledModels();
      for (final id in ids) {
        await FlutterEdgeAi.uninstallModel(id);
      }
    } on Object catch (_) {}
    _status = ModelStatus.notDownloaded;
    _downloadProgress = 0;
    notifyListeners();
    return true;
  }

  /// Delete flutter_gemma's compiled model cache (cache/*.bin).
  Future<void> clearCompiledCache() async {
    try {
      final dir = await _cacheDir;
      for (final f in dir.listSync().whereType<File>()) {
        if (f.path.endsWith('.bin')) {
          f.deleteSync();
          debugPrint('Cleared compiled cache: ${f.path}');
        }
      }
    } on Exception catch (e) {
      debugPrint('clearCompiledCache: $e');
    }
  }

  Future<void> checkModelExists() async {
    try {
      final ids = await FlutterEdgeAi.listInstalledModels();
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

  /// Find the local model file for the CURRENT SELECTION.
  /// Falls back to any .litertlm file only if the selected one is absent.
  Future<String?> _findLocalModel() async {
    final appDir = await _appDir;

    final selected = File('${appDir.path}/$_selectedModelFilename');
    if (selected.existsSync()) {
      debugPrint('Found selected local model: ${selected.path}');
      return selected.path;
    }

    // Fallback: any .litertlm file (deploy-script compatibility).
    try {
      final files = appDir.listSync().whereType<File>().where(
        (f) => f.path.endsWith('.litertlm'),
      );
      if (files.isNotEmpty) {
        debugPrint(
          'Selected model absent; falling back to '
          '${files.first.path}',
        );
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
        debugPrint(
          'Installing from local file: $localPath '
          '(type: $selectedModelType)',
        );
        await FlutterEdgeAi.installModel(
          modelType: selectedModelType,
          // fileType picks the ENGINE and is NOT inferred from the filename.
          // Defaulting to .task routed our .litertlm model to MediaPipe, whose
          // systemInstruction is pasted onto the front of the user message
          // rather than becoming a real system turn. LiteRT-LM passes it
          // natively via ConversationConfig.systemInstruction.
          fileType: ModelFileType.litertlm,
        ).fromFile(localPath).withProgress((progress) {
          _downloadProgress = progress;
          notifyListeners();
        }).install();
      } else {
        const hfToken = String.fromEnvironment('HF_TOKEN');
        debugPrint('Downloading from: $defaultModelUrl');
        await FlutterEdgeAi.installModel(
              modelType: selectedModelType,
              fileType: ModelFileType.litertlm,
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
      final ids = await FlutterEdgeAi.listInstalledModels();
      for (final id in ids) {
        await FlutterEdgeAi.uninstallModel(id);
      }
    } on Exception catch (_) {}
    _status = ModelStatus.notDownloaded;
    _downloadProgress = 0;
    notifyListeners();
  }
}
