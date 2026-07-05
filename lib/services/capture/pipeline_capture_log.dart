import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// Incremental on-disk debug log for one encounter's pipeline events.
///
/// Every pipeline stage (fused ASR segment, dictation utterance, note
/// generation, MDM analysis) is appended to
/// `<AppDocuments>/debug_captures/<encounterId>.jsonl` the moment it
/// completes — flushed per event, so a crash mid-session loses nothing
/// already produced. The consolidated bundle written by
/// NoteService.saveEncounter is the authoritative save; this sidecar exists
/// so unsaved/crashed sessions can still be debugged.
class PipelineCaptureLog {
  PipelineCaptureLog({
    required this.encounterId,
    Future<Directory> Function()? documentsDirProvider,
  }) : _documentsDirProvider =
           documentsDirProvider ?? getApplicationDocumentsDirectory;

  final String encounterId;
  final Future<Directory> Function() _documentsDirProvider;

  /// Serializes writes so concurrent log calls can't interleave lines.
  Future<void> _writeQueue = Future.value();

  /// Path of the log file once the first event has been written.
  String? _path;
  String? get path => _path;

  /// Append one event as a JSON line and flush it to disk immediately.
  ///
  /// Never throws: capture must not be able to break the clinical pipeline,
  /// so I/O failures are logged and swallowed.
  Future<void> log(String kind, Map<String, dynamic> payload) {
    final line = jsonEncode({
      'ts': DateTime.now().toIso8601String(),
      'kind': kind,
      ...payload,
    });
    return _writeQueue = _writeQueue.then((_) async {
      try {
        final dir = await _documentsDirProvider();
        final captureDir = Directory('${dir.path}/debug_captures');
        await captureDir.create(recursive: true);
        final file = File('${captureDir.path}/$encounterId.jsonl');
        _path = file.path;
        await file.writeAsString(
          '$line\n',
          mode: FileMode.append,
          flush: true,
        );
      } on Object catch (e) {
        debugPrint('PipelineCaptureLog write failed: $e');
      }
    });
  }
}
