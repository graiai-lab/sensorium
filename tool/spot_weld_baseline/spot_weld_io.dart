// Spot-weld (PLAN 9.7): the app's half of the thalamus/harness spot_weld suite.
//
// Four modes, all calling the PRODUCTION code so nothing is re-implemented:
//
//   prompts <fixtures_dir> <out.jsonl>
//     For every ward_N_vN fixture, build the exact prompt
//     SpotWeldService.applyDictationEdit sends (ClinicalPrompts.spotWeld on
//     the trimmed prior note), and record whether LlmService would split it
//     into a system turn (it splits on the literal 'Transcript:').
//
//   cases <cases.jsonl> <out.jsonl> [variant]
//     The same for the ADD cases (thalamus/harness/spot_weld/build_adds.py).
//
//   prompts and cases take an optional last argument, a SpotWeldPrompt
//   name (base, everyFact); the default is base, the shipped prompt.
//
//   sections <cases.jsonl> <out.jsonl>
//     For every ADD case, the by-section edit (spot_weld_sections.dart):
//     the first turn's context and every turn's edit ask, from the case's
//     note type file. thalamus/harness/spot_weld/run.py asks them.
//
//   apply <raw.jsonl> <out.jsonl>
//     Feed each raw model output back through SpotWeldService with a
//     generator that returns it verbatim, and record what the app would
//     show: the stripped editedNote, the diff hunks, the scanner findings.
//     A row with 'sections' (one answer per turn) is assembled first by
//     assembleEdit, the app's own assembly.
//
// Usage: dart run tool/spot_weld_baseline/spot_weld_io.dart <mode> ...
// Writes one line per fixture and flushes after each.
import 'dart:convert';
import 'dart:io';

import 'package:sensorium/services/llm/clinical_prompts.dart';
import 'package:sensorium/services/llm/note_renderer.dart';
import 'package:sensorium/services/note_editing/spot_weld_sections.dart';
import 'package:sensorium/services/note_editing/spot_weld_service.dart';

// LlmService._systemSplitMark; private there, so restated and checked here.
const String _systemSplitMark = 'Transcript:';

Future<void> main(List<String> args) async {
  final variant = args.length == 4
      ? SpotWeldPrompt.values.where((v) => v.name == args[3]).firstOrNull
      : SpotWeldPrompt.base;
  if (args.length < 3 ||
      args.length > 4 ||
      variant == null ||
      !{'prompts', 'cases', 'sections', 'apply'}.contains(args[0]) ||
      ({'sections', 'apply'}.contains(args[0]) && args.length == 4)) {
    stderr.writeln(
      'usage: prompts <fixtures_dir> <out.jsonl> [variant] | '
      'cases <cases.jsonl> <out.jsonl> [variant] | '
      'sections <cases.jsonl> <out.jsonl> | '
      'apply <raw.jsonl> <out.jsonl>; variant one of '
      '${SpotWeldPrompt.values.map((v) => v.name).join(', ')}',
    );
    exit(2);
  }
  final out = File(args[2]).openWrite();
  if (args[0] == 'cases') {
    // The ADD cases (spot_weld/build_adds.py): one JSON line per case carrying
    // its own prior and dictation. Same prompt construction as 'prompts'.
    for (final line in File(args[1]).readAsLinesSync()) {
      if (line.trim().isEmpty) continue;
      final row = jsonDecode(line) as Map<String, dynamic>;
      final prior = (row['prior'] as String).trim();
      // The app spot-welds the saved note, which renderNote produced. The
      // builder renders with the Python twin; this checks the app's own
      // renderer leaves that prior unchanged, so the prompt carries exactly
      // what the app would hold.
      final spec =
          jsonDecode(
                File(
                  'assets/note_types/${row['noteType']}.json',
                ).readAsStringSync(),
              )
              as Map<String, dynamic>;
      final order = (spec['displayOrder'] as List).cast<String>();
      if (renderNote(prior, order: order).trim() != prior) {
        stderr.writeln('${row['id']}: prior is not what renderNote saves');
        exitCode = 1;
      }
      final dictation = row['dictation'] as String;
      final prompt = ClinicalPrompts.spotWeld(
        priorNote: prior,
        dictation: dictation,
        variant: variant,
      );
      out.writeln(
        jsonEncode({
          'id': row['id'],
          'prior': prior,
          'dictation': dictation,
          'prompt': prompt,
          'systemSplitAt': prompt.indexOf(_systemSplitMark),
          'variant': variant.name,
        }),
      );
      await out.flush();
      stdout.writeln('${row['id']}: prompt ${prompt.length} chars');
    }
  } else if (args[0] == 'prompts') {
    final dirs =
        Directory(args[1])
            .listSync()
            .whereType<Directory>()
            .where((d) => RegExp(r'ward_\d+_v\d+$').hasMatch(d.path))
            .toList()
          ..sort((a, b) => a.path.compareTo(b.path));
    for (final d in dirs) {
      final id = d.uri.pathSegments.where((s) => s.isNotEmpty).last;
      final prior = File('${d.path}/prior.md').readAsStringSync();
      final dictation = File('${d.path}/dictation.txt').readAsStringSync();
      // Same normalisation as applyDictationEdit before it builds the prompt.
      final prompt = ClinicalPrompts.spotWeld(
        priorNote: prior.trim(),
        dictation: dictation,
        variant: variant,
      );
      out.writeln(
        jsonEncode({
          'id': id,
          'prior': prior.trim(),
          'dictation': dictation,
          'prompt': prompt,
          'systemSplitAt': prompt.indexOf(_systemSplitMark),
          'variant': variant.name,
        }),
      );
      await out.flush();
      stdout.writeln('$id: prompt ${prompt.length} chars');
    }
  } else if (args[0] == 'sections') {
    for (final line in File(args[1]).readAsLinesSync()) {
      if (line.trim().isEmpty) continue;
      final row = jsonDecode(line) as Map<String, dynamic>;
      final spec = _typeFile(row['noteType'] as String);
      final prior = (row['prior'] as String).trim();
      final dictation = row['dictation'] as String;
      final turns = editTurns(spec.turns);
      out.writeln(
        jsonEncode({
          'id': row['id'],
          'noteType': row['noteType'],
          'prior': prior,
          'dictation': dictation,
          'context': editContext(priorNote: prior, dictation: dictation),
          'turns': [
            for (final t in turns)
              {
                'section': t.section,
                'variant': t.variant,
                'instruction': t.instruction,
              },
          ],
        }),
      );
      await out.flush();
      stdout.writeln('${row['id']}: ${turns.length} turns');
    }
  } else {
    for (final line in File(args[1]).readAsLinesSync()) {
      if (line.trim().isEmpty) continue;
      final row = jsonDecode(line) as Map<String, dynamic>;
      final String raw;
      if (row.containsKey('sections')) {
        final spec = _typeFile(row['noteType'] as String);
        raw = assembleEdit(
          priorNote: (row['prior'] as String).trim(),
          sections: (row['sections'] as Map).cast<String, String>(),
          turns: editTurns(spec.turns),
          displayOrder: spec.displayOrder,
          grouped: spec.grouped,
        );
      } else {
        raw = row['rawOutput'] as String;
      }
      final service = SpotWeldService.editor(edit: (_, _) async => raw);
      final r = await service.applyDictationEdit(
        priorNote: row['prior'] as String,
        dictation: row['dictation'] as String,
      );
      out.writeln(
        jsonEncode({
          'id': row['id'],
          'editedNote': r.editedNote,
          'isNoop': r.isNoop,
          'hunks': [
            for (final h in r.hunks)
              {
                'priorStart': h.priorStart,
                'editedStart': h.editedStart,
                'priorLines': h.priorLines,
                'editedLines': h.editedLines,
              },
          ],
          'findings': [for (final f in r.findings) f.toJson()],
        }),
      );
      await out.flush();
      stdout.writeln(
        '${row['id']}: ${r.hunks.length} hunks, '
        '${r.findings.length} findings',
      );
    }
  }
  await out.close();
}

/// A note type's file, read straight from assets/: this tool runs under
/// `dart run`, where NoteTypeSpec's rootBundle does not exist.
({List<EditTurn> turns, Set<String> grouped, List<String> displayOrder})
_typeFile(String id) {
  final map =
      jsonDecode(File('assets/note_types/$id.json').readAsStringSync())
          as Map<String, dynamic>;
  return (
    turns: [
      for (final t in (map['turns'] as List).cast<Map<String, dynamic>>())
        (
          section: t['section'] as String,
          variant: t['variant'] as String,
          instruction: t['instruction'] as String,
        ),
    ],
    grouped: (map['grouped'] as List).cast<String>().toSet(),
    displayOrder: (map['displayOrder'] as List).cast<String>(),
  );
}
