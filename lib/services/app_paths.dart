import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// Where the app's files live.
///
/// Ten files called `getApplicationDocumentsDirectory` and then built a
/// subdirectory path out of a string literal (call census, 2026-09-22).
/// `debug_captures` was written out by hand in six of them, including both
/// the screens that write a capture and the service that exports them: a
/// typo in any one would have made the export silently find nothing, which
/// reads exactly like a run that captured nothing. `models` was written out
/// twice.
///
/// Every directory here is created if it does not exist, because every
/// caller did that too, and one that forgot would throw on first write.
class AppPaths {
  /// The documents directory, or [docs] when a caller injects its own.
  ///
  /// Services take a provider so a test can point them at a temp directory;
  /// passing it through keeps that working rather than adding global state.
  static Future<Directory> documents([
    Future<Directory> Function()? docs,
  ]) => (docs ?? getApplicationDocumentsDirectory)();

  static Future<Directory> _sub(
    String name,
    Future<Directory> Function()? docs,
  ) async {
    final dir = Directory('${(await documents(docs)).path}/$name');
    if (!dir.existsSync()) await dir.create(recursive: true);
    return dir;
  }

  /// Where a dev screen writes its `.jsonl` and where the export reads them.
  static Future<Directory> debugCaptures([
    Future<Directory> Function()? docs,
  ]) => _sub('debug_captures', docs);

  /// Where downloaded ASR and LLM model files live.
  static Future<Directory> models([
    Future<Directory> Function()? docs,
  ]) => _sub('models', docs);

  /// Where a saved encounter bundle is written and where the export reads it.
  static Future<Directory> encounters([
    Future<Directory> Function()? docs,
  ]) => _sub('encounters', docs);

  /// Where the multipass journal is written, one file per generation.
  static Future<Directory> generationJournal([
    Future<Directory> Function()? docs,
  ]) => _sub('generation_journal', docs);
}
