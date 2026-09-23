import 'package:flutter/foundation.dart';

/// The running log a dev screen shows: a status line and the last lines,
/// capped.
///
/// The four dev screens (cancel probe, generation bench, harness arm,
/// section probe) each wrote this out: the same debugPrint with the
/// screen's tag, the same status line, the same 200-line cap (call census,
/// 2026-09-22: `_say` declared in four files). Three capped, one did not.
class DevLog extends ChangeNotifier {
  DevLog(this.tag, {this.maxLines = 200});

  /// Prefixes every line in the device log, e.g. `harnessarm`.
  final String tag;

  /// How many lines are kept; the oldest go first.
  final int maxLines;

  final List<String> _lines = [];

  /// The most recent line, or 'Idle' before the first.
  String status = 'Idle';

  /// The kept lines, oldest first.
  List<String> get lines => List.unmodifiable(_lines);

  /// Print [line] to the device log, make it the status, and keep it.
  void say(String line) {
    debugPrint('[$tag] $line');
    status = line;
    _lines.add(line);
    while (_lines.length > maxLines) {
      _lines.removeAt(0);
    }
    notifyListeners();
  }

  /// Forget every line and go back to Idle.
  void clear() {
    _lines.clear();
    status = 'Idle';
    notifyListeners();
  }
}
