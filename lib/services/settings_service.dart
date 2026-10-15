import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:sensorium/models/note_type.dart';
import 'package:sensorium/services/app_paths.dart';

/// Persists app settings to a JSON file.
///
/// Accepts an optional directory for testability (avoids path_provider).
class SettingsService extends ChangeNotifier {
  final Directory? _directory;
  bool _isDemoMode = false;
  NoteType? _lastNoteType;
  bool _loaded = false;

  SettingsService({Directory? directory}) : _directory = directory;

  bool get isDemoMode => _isDemoMode;
  bool get isLoaded => _loaded;

  /// The note type the clinician last chose; null if never chosen. A
  /// name that is no longer a NoteType reads as null, never as a default.
  NoteType? get lastNoteType => _lastNoteType;

  Future<File> get _file async {
    final dir = _directory ?? await AppPaths.documents();
    return File('${dir.path}/settings.json');
  }

  /// Load settings from disk. Missing or corrupted file defaults to false.
  Future<void> load() async {
    try {
      final f = await _file;
      if (f.existsSync()) {
        final data = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
        _isDemoMode = data['isDemoMode'] as bool? ?? false;
        final name = data['lastNoteType'] as String?;
        _lastNoteType = NoteType.values
            .where((t) => t.name == name)
            .firstOrNull;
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

  /// Remember the note type the clinician chose, and persist.
  Future<void> setLastNoteType(NoteType value) async {
    if (_lastNoteType == value) return;
    _lastNoteType = value;
    notifyListeners();
    await _save();
  }

  Future<void> _save() async {
    final f = await _file;
    await f.writeAsString(
      jsonEncode({
        'isDemoMode': _isDemoMode,
        if (_lastNoteType != null) 'lastNoteType': _lastNoteType!.name,
      }),
    );
  }
}
