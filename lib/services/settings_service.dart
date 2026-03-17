import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// Persists app settings to a JSON file.
///
/// Accepts an optional directory for testability (avoids path_provider).
class SettingsService extends ChangeNotifier {
  final Directory? _directory;
  bool _isDemoMode = false;
  bool _loaded = false;

  SettingsService({Directory? directory}) : _directory = directory;

  bool get isDemoMode => _isDemoMode;
  bool get isLoaded => _loaded;

  Future<File> get _file async {
    final dir = _directory ?? await getApplicationDocumentsDirectory();
    return File('${dir.path}/settings.json');
  }

  /// Load settings from disk. Missing or corrupted file defaults to false.
  Future<void> load() async {
    try {
      final f = await _file;
      if (f.existsSync()) {
        final data = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
        _isDemoMode = data['isDemoMode'] as bool? ?? false;
      }
    } on Exception catch (_) {
      _isDemoMode = false;
    }
    _loaded = true;
    notifyListeners();
  }

  /// Toggle demo mode and persist.
  Future<void> setDemoMode({required bool value}) async {
    if (_isDemoMode == value) return;
    _isDemoMode = value;
    notifyListeners();
    await _save();
  }

  Future<void> _save() async {
    final f = await _file;
    await f.writeAsString(jsonEncode({'isDemoMode': _isDemoMode}));
  }
}
