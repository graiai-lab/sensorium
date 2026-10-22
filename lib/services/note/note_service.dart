import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:sensorium/models/encounter.dart';
import 'package:sensorium/models/mdm_result.dart';
import 'package:sensorium/models/note_type.dart';
import 'package:sensorium/services/app_paths.dart';
import 'package:sensorium/services/llm/multipass_journal.dart';
import 'package:sensorium/services/llm/multipass_note.dart';

/// Manages note state, merging, and persistence.
class NoteService extends ChangeNotifier {
  /// [documentsDirProvider] exists for tests (inject a temp dir); production
  /// code uses the platform documents directory.
  NoteService({Future<Directory> Function()? documentsDirProvider})
    : _documentsDirProvider = documentsDirProvider ?? AppPaths.documents;

  final Future<Directory> Function() _documentsDirProvider;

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

  /// Save the current encounter to disk — the full debug bundle, not just
  /// the user-facing note. Everything the pipeline produced rides along:
  /// per-segment raw ASR hypotheses (fusion inputs), every note-generation
  /// run (prompts, partials, raw output, number flags), every MDM analysis
  /// (all entities/spans/levels), and dictation raw/formatted utterances.
  Future<String> saveEncounter(Encounter encounter) async {
    final encounterDir = await AppPaths.encounters(_documentsDirProvider);

    final file = File('${encounterDir.path}/${encounter.id}.json');
    final data = {
      'id': encounter.id,
      'startTime': encounter.startTime.toIso8601String(),
      'savedAt': DateTime.now().toIso8601String(),
      'mode': encounter.mode.name,
      'transcript': encounter.transcript,
      'note': _currentNote,
      'entities': encounter.entities.map((e) => e.toJson()).toList(),
      'speakerNames': encounter.speakerNames.map(
        (id, name) => MapEntry(id.toString(), name),
      ),
      'segments': encounter.segments.map((s) => s.toJson()).toList(),
      'mdmResult': encounter.mdmResult?.toJson(),
      'noteGenerations': encounter.noteGenCaptures
          .map((c) => c.toJson())
          .toList(),
      'mdmAnalyses': encounter.mdmCaptures.map((c) => c.toJson()).toList(),
      'dictationUtterances': encounter.dictationCaptures
          .map((c) => c.toJson())
          .toList(),
      'simTranscriptions': encounter.simCaptures
          .map((c) => c.toJson())
          .toList(),
      'simFeedback': encounter.simFeedback,
    };

    await file.writeAsString(jsonEncode(data));
    return file.path;
  }

  /// Load encounter list (metadata only).
  /// Each note type's asks, read once: the journal key carries them. Null
  /// for a type with no asks file, which cannot have journaled a note.
  final Map<NoteType, List<String>?> _asks = {};

  Future<List<String>?> _asksFor(NoteType noteType) async {
    if (_asks.containsKey(noteType)) return _asks[noteType];
    List<String>? asks;
    try {
      asks = await multipassAsksFor(noteType);
    } on Object {
      // NoteTypeSpec.load throws a StateError for a type with no file.
      asks = null;
    }
    return _asks[noteType] = asks;
  }

  Future<List<Map<String, dynamic>>> listEncounters() async {
    final encounterDir = await AppPaths.encounters(_documentsDirProvider);
    if (!encounterDir.existsSync()) return [];
    final journalDir = await AppPaths.generationJournal(
      _documentsDirProvider,
    );

    final encounters = <Map<String, dynamic>>[];
    await for (final entity in encounterDir.list()) {
      if (entity is File && entity.path.endsWith('.json')) {
        try {
          final data =
              jsonDecode(await entity.readAsString()) as Map<String, dynamic>;
          final hasNote = (data['note'] as String? ?? '').trim().isNotEmpty;
          final transcript = data['transcript'] as String? ?? '';
          // A transcript with no note and a generation journal for it: the
          // app was killed mid-generation; the note can be resumed
          // (PLAN.md 16.5). Checked for every note type, since the journal
          // key carries the type the clinician had chosen.
          String? interrupted;
          if (!hasNote && transcript.isNotEmpty) {
            for (final noteType in NoteType.values) {
              final asks = await _asksFor(noteType);
              if (asks == null) continue;
              final key = MultipassJournal.keyFor(
                noteType: noteType.name,
                transcript: transcript,
                previousNote: null,
                asks: asks,
              );
              final f = File('${journalDir.path}/$key.jsonl');
              if (f.existsSync()) {
                interrupted = noteType.name;
                break;
              }
            }
          }
          encounters.add({
            'id': data['id'],
            'startTime': data['startTime'],
            'mode': data['mode'],
            'hasNote': hasNote,
            'noteInterrupted': interrupted != null,
            'interruptedNoteType': interrupted,
          });
        } on Exception catch (_) {}
      }
    }

    encounters.sort(
      (a, b) => (b['startTime'] as String).compareTo(a['startTime'] as String),
    );
    return encounters;
  }

  /// Load a saved sim encounter's transcript + debrief feedback by id.
  ///
  /// Returns null when the encounter is missing or has no transcript. The
  /// transcript is taken from the last sim-transcription capture (falling
  /// back to the flat `transcript` field for older bundles); feedback is
  /// whatever debrief was generated and saved (empty string if none). This
  /// is what the Code/Sim history entry reopens so the Feedback button can
  /// (re)generate a debrief without re-running the ~9-minute transcription.
  Future<({String transcript, String feedback})?> loadSimEncounter(
    String id,
  ) async {
    final dir = await _documentsDirProvider();
    final file = File('${dir.path}/encounters/$id.json');
    if (!file.existsSync()) return null;
    try {
      final data =
          jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      final sims = data['simTranscriptions'] as List<dynamic>? ?? [];
      var transcript = '';
      if (sims.isNotEmpty) {
        final last = sims.last as Map<String, dynamic>;
        transcript = (last['transcript'] as String? ?? '').trim();
      }
      if (transcript.isEmpty) {
        transcript = (data['transcript'] as String? ?? '').trim();
      }
      if (transcript.isEmpty) return null;
      final feedback = (data['simFeedback'] as String? ?? '').trim();
      return (transcript: transcript, feedback: feedback);
    } on Exception catch (_) {
      return null;
    }
  }

  /// Load a saved encounter's note text by id (null when missing/empty).
  Future<String?> loadEncounterNote(String id) async {
    final dir = await _documentsDirProvider();
    final file = File('${dir.path}/encounters/$id.json');
    if (!file.existsSync()) return null;
    try {
      final data =
          jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      final note = (data['note'] as String? ?? '').trim();
      return note.isEmpty ? null : note;
    } on Exception catch (_) {
      return null;
    }
  }

  /// Load a saved conversation/dictation encounter for read-only viewing.
  ///
  /// Returns null when the file is missing/corrupt or has neither a note
  /// nor a transcript (nothing to show).
  Future<
    ({
      String note,
      String transcript,
      MdmResult? mdmResult,
      String mode,
      DateTime? startTime,
    })?
  >
  loadEncounterBundle(String id) async {
    final dir = await _documentsDirProvider();
    final file = File('${dir.path}/encounters/$id.json');
    if (!file.existsSync()) return null;
    try {
      final data =
          jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      final note = (data['note'] as String? ?? '').trim();
      final transcript = (data['transcript'] as String? ?? '').trim();
      if (note.isEmpty && transcript.isEmpty) return null;
      MdmResult? mdm;
      final mdmJson = data['mdmResult'];
      if (mdmJson is Map<String, dynamic>) {
        mdm = MdmResult.fromJson(mdmJson);
      }
      return (
        note: note,
        transcript: transcript,
        mdmResult: mdm,
        mode: data['mode'] as String? ?? 'conversation',
        startTime: DateTime.tryParse(data['startTime'] as String? ?? ''),
      );
    } on Exception catch (_) {
      return null;
    }
  }

  void reset() {
    _currentNote = '';
    _noteHistory.clear();
    notifyListeners();
  }
}
