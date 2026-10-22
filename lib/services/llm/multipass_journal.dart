import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

/// One journaled turn.
/// `raw` is the text as generated when the turn was loop-trimmed (what the
/// model's own history held), null otherwise.
typedef JournaledTurn = ({int chunk, String section, String text, String? raw});

/// Every finished multipass turn, on disk the moment it finishes.
///
/// Why: on the OnePlus, OxygenOS kills the app within a minute of the phone
/// being unplugged while a note generates, foreground service or not
/// (exit record 2026-09-17 19:46:26, `o-kill(79)` at importance 125), and
/// the OnePlus page at dontkillmyapp.com says there is no developer-side
/// fix. So a kill has to cost one turn, not the note: the runner replays
/// these turns into a fresh conversation and carries on at the first one
/// missing (PLAN.md 16.5).
///
/// One file per [key] under `<root>/<key>.jsonl`, one JSON object per line,
/// flushed on every append. The key is a hash of the inputs the note is
/// made from, the asks included, so a journal can never resume a different
/// transcript's note, nor turns written under different asks: before the asks
/// were in it, a harness run after a prompt change replayed five old turns
/// (take_t14, 2026-10-21). The engine is not in it; runs that compare engines
/// keep their journals apart by folder (harness_arm_screen).
class MultipassJournal {
  MultipassJournal({required this.root, required this.key});

  final Directory root;
  final String key;

  File get _file => File('${root.path}/$key.jsonl');

  /// sha256 over the inputs that determine the note.
  static String keyFor({
    required String noteType,
    required String transcript,
    required String? previousNote,
    required List<String> asks,
  }) {
    final bytes = utf8.encode(
      jsonEncode({
        'noteType': noteType,
        'transcript': transcript,
        'previousNote': previousNote,
        'asks': asks,
      }),
    );
    return sha256.convert(bytes).toString();
  }

  /// Append one finished turn and flush it to disk.
  Future<void> append({
    required int chunk,
    required String section,
    required String text,
    String? raw,
  }) async {
    if (!root.existsSync()) root.createSync(recursive: true);
    final line = jsonEncode({
      'chunk': chunk,
      'section': section,
      'text': text,
      'raw': ?raw,
    });
    await _file.writeAsString('$line\n', mode: FileMode.append, flush: true);
  }

  /// Every turn on disk, in the order written. A torn last line (the app
  /// died mid-write) is dropped.
  Future<List<JournaledTurn>> load() async {
    if (!_file.existsSync()) return const [];
    final turns = <JournaledTurn>[];
    for (final line in await _file.readAsLines()) {
      if (line.trim().isEmpty) continue;
      final Object? decoded;
      try {
        decoded = jsonDecode(line);
      } on FormatException {
        break;
      }
      if (decoded is! Map<String, dynamic>) break;
      final chunk = decoded['chunk'];
      final section = decoded['section'];
      final text = decoded['text'];
      final raw = decoded['raw'];
      if (chunk is! int || section is! String || text is! String) break;
      if (raw != null && raw is! String) break;
      turns.add((chunk: chunk, section: section, text: text, raw: raw));
    }
    return turns;
  }

  /// Remove the journal; the note was saved, or abandoned.
  Future<void> delete() async {
    if (_file.existsSync()) await _file.delete();
  }
}
