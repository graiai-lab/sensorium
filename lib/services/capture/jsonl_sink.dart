import 'dart:convert';
import 'dart:io';

import 'package:sensorium/services/app_paths.dart';

/// Appends one JSON object per line, flushed every time.
///
/// Four dev screens each wrote this out: build the path, `jsonEncode` a map,
/// `writeAsStringSync` with `FileMode.append` and `flush: true` (call census,
/// 2026-09-22). All four did flush, so nothing was losing rows; the point of
/// one copy is that a fifth screen cannot forget, and an unflushed row is
/// lost exactly when the run is killed, which is what these screens exist to
/// survive.
class JsonlSink {
  JsonlSink(this.file, {this.done = const <String>{}});

  /// The newest file matching [prefix], resumed, or a new one stamped now.
  ///
  /// [done] then holds the `id` of every row already in it. A two-hour run
  /// WILL be interrupted: a USB drop killed one at case 22 on 2026-08-29,
  /// and redoing 22 cases at three minutes each to reach case 23 is an hour
  /// of nothing.
  static Future<JsonlSink> openOrResume(
    String prefix, {
    Pattern? match,
  }) async {
    final dir = await AppPaths.debugCaptures();
    final existing =
        dir
            .listSync()
            .whereType<File>()
            .where(
              (f) => match == null
                  ? f.path.split('/').last.startsWith(prefix)
                  : f.path.contains(match),
            )
            .toList()
          ..sort((a, b) => a.path.compareTo(b.path));
    if (existing.isEmpty) return JsonlSink(await _stamped(prefix));
    final file = existing.last;
    final done = <String>{};
    for (final line in file.readAsLinesSync()) {
      if (line.trim().isEmpty) continue;
      final id = (jsonDecode(line) as Map)['id'] as String?;
      if (id != null) done.add(id);
    }
    return JsonlSink(file, done: done);
  }

  /// A new file `<prefix><timestamp>.jsonl`, nothing resumed.
  static Future<JsonlSink> open(String prefix) async =>
      JsonlSink(await _stamped(prefix));

  static Future<File> _stamped(String prefix) async {
    final dir = await AppPaths.debugCaptures();
    final stamp = DateTime.now().toIso8601String().replaceAll(':', '-');
    return File('${dir.path}/$prefix$stamp.jsonl');
  }

  final File file;

  /// The ids already present when this file was resumed; empty for a new one.
  final Set<String> done;

  /// The file's name, for a log line.
  String get name => file.uri.pathSegments.last;

  /// Append [row] to the file, readable the moment this returns.
  ///
  /// `flush: true` is kept from all four originals, but no test here can
  /// tell whether it is present: `writeAsStringSync` closes the handle, so
  /// the bytes land either way. The flag that a test DOES catch is
  /// `FileMode.append` — without it every row overwrites the last, and
  /// `a resumed run appends rather than overwriting` goes red.
  void append(Map<String, dynamic> row) {
    file.writeAsStringSync(
      '${jsonEncode(row)}\n',
      mode: FileMode.append,
      flush: true,
    );
  }
}
