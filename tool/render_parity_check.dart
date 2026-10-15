// One-off cross-check: does note_renderer.dart produce byte-identical output
// to thalamus/harness/render_note.py on the same notes? A re-implementation
// that merely "looks right" is not a port.
//
// Usage: <flutter-dart> run tool/render_parity_check.dart <raw_run_dir> <python_clean_dir> <note_type>
// The note type sets section order (displayOrder in assets/note_types/).
import 'dart:convert';
import 'dart:io';

import 'package:sensorium/services/llm/note_renderer.dart';

void main(List<String> args) {
  final order =
      ((jsonDecode(
                    File(
                      'assets/note_types/${args[2]}.json',
                    ).readAsStringSync(),
                  )
                  as Map)['displayOrder']!
              as List)
          .cast<String>();
  final raw = Directory(args[0]);
  final ref = Directory(args[1]);
  var same = 0;
  final differing = <String>[];

  final files =
      raw
          .listSync()
          .whereType<File>()
          .where(
            (f) => f.path.endsWith('.json'),
          )
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));

  for (final f in files) {
    final name = f.uri.pathSegments.last;
    final refFile = File('${ref.path}/$name');
    if (!refFile.existsSync()) continue;
    final mine = renderNote(
      (jsonDecode(f.readAsStringSync()) as Map)['note'] as String? ?? '',
      order: order,
    );
    final theirs =
        ((jsonDecode(refFile.readAsStringSync()) as Map)['note'] as String? ??
                '')
            .trim();
    if (mine.trim() == theirs) {
      same++;
    } else {
      differing.add(name);
    }
  }
  stdout.writeln('identical: $same / ${same + differing.length}');
  if (differing.isNotEmpty) {
    stdout.writeln('differing: ${differing.take(6).join(", ")}');
  }
}
