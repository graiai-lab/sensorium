import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sensorium/models/encounter.dart';
import 'package:sensorium/services/note/note_merger.dart';

/// Manages note state, merging, and persistence.
class NoteService extends ChangeNotifier {
  String _currentNote = '';
  final List<String> _noteHistory = []; // for undo

  String get currentNote => _currentNote;
  bool get canUndo => _noteHistory.isNotEmpty;

  /// Set the note content directly (e.g., from editor).
  void setNote(String note) {
    if (note != _currentNote) {
      _noteHistory.add(_currentNote);
      _currentNote = note;
      notifyListeners();
    }
  }

  /// Merge a model-generated update into the current note.
  void mergeUpdate(String update) {
    _noteHistory.add(_currentNote);
    _currentNote = NoteMerger.merge(_currentNote, update);
    notifyListeners();
  }

  /// Replace the entire note (for first generation).
  void replaceNote(String note) {
    _noteHistory.add(_currentNote);
    _currentNote = note;
    notifyListeners();
  }

  /// Undo the last change.
  void undo() {
    if (_noteHistory.isNotEmpty) {
      _currentNote = _noteHistory.removeLast();
      notifyListeners();
    }
  }

  /// Start with an empty scaffold.
  void startEmpty() {
    _noteHistory.clear();
    _currentNote = '';
    notifyListeners();
  }

  /// Save the current encounter to disk.
  Future<String> saveEncounter(Encounter encounter) async {
    final dir = await getApplicationDocumentsDirectory();
    final encounterDir = Directory('${dir.path}/encounters');
    await encounterDir.create(recursive: true);

    final file = File('${encounterDir.path}/${encounter.id}.json');
    final data = {
      'id': encounter.id,
      'startTime': encounter.startTime.toIso8601String(),
      'mode': encounter.mode.name,
      'transcript': encounter.transcript,
      'note': _currentNote,
      'entities': encounter.entities.map((e) => e.toJson()).toList(),
    };

    await file.writeAsString(jsonEncode(data));
    return file.path;
  }

  /// Load encounter list (metadata only).
  Future<List<Map<String, dynamic>>> listEncounters() async {
    final dir = await getApplicationDocumentsDirectory();
    final encounterDir = Directory('${dir.path}/encounters');

    if (!encounterDir.existsSync()) return [];

    final encounters = <Map<String, dynamic>>[];
    await for (final entity in encounterDir.list()) {
      if (entity is File && entity.path.endsWith('.json')) {
        try {
          final data =
              jsonDecode(await entity.readAsString()) as Map<String, dynamic>;
          encounters.add({
            'id': data['id'],
            'startTime': data['startTime'],
            'mode': data['mode'],
          });
        } on Exception catch (_) {}
      }
    }

    encounters.sort(
      (a, b) => (b['startTime'] as String).compareTo(a['startTime'] as String),
    );
    return encounters;
  }

  void reset() {
    _currentNote = '';
    _noteHistory.clear();
    notifyListeners();
  }
}
