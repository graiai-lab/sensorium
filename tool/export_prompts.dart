// Exports the SHIPPED clinical prompt templates to text fixtures for the
// thalamus/harness SLM test suite (prompt-parity requirement: the harness
// must benchmark exactly the prompts sensorium ships, never copies).
//
// Placeholders are literal `{{NAME}}` tokens the Python runner substitutes.
// Re-run after ANY clinical_prompts.dart change; the harness parity check
// diffs these fixtures against a fresh export.
//
// Usage: dart run tool/export_prompts.dart [output_dir]
// Default output: ../thalamus/harness/prompts/

import 'dart:io';

import 'package:sensorium/models/note_type.dart';
import 'package:sensorium/services/llm/clinical_prompts.dart';

String _singlePass(NoteType t, String transcript) => switch (t) {
  NoteType.outpatientFollowup => ClinicalPrompts.outpatientFollowup(transcript),
  NoteType.outpatientInitial => ClinicalPrompts.outpatientInitial(transcript),
  NoteType.erInitial => ClinicalPrompts.erInitial(transcript),
  NoteType.admissionHp => ClinicalPrompts.admissionHp(transcript),
  NoteType.inpatientSoap => ClinicalPrompts.inpatientSoap(transcript),
  NoteType.consultSpecialty => ClinicalPrompts.consultSpecialty(transcript),
};

void main(List<String> args) {
  final outDir = Directory(
    args.isNotEmpty ? args[0] : '../thalamus/harness/prompts',
  )..createSync(recursive: true);

  const t = '{{TRANSCRIPT}}';
  final files = <String, String>{};

  // Map-reduce fixtures are PER NOTE TYPE as of 2026-08-03: both stages now
  // take a NoteType, so a single mapreduce_chunk/merge pair would benchmark a
  // shape the app no longer produces. Sentinel ints survive prompt assembly
  // and are swapped for the runner's placeholders afterwards.
  for (final type in NoteType.values) {
    files['note_${type.name}.txt'] = _singlePass(type, t);
    files['mapreduce_chunk_${type.name}.txt'] =
        ClinicalPrompts.chunkNote(
              chunkIdx: -111,
              totalChunks: -222,
              chunk: '{{CHUNK}}',
              noteType: type,
            )
            .replaceAll('-111', '{{CHUNK_IDX}}')
            .replaceAll('-222', '{{TOTAL_CHUNKS}}');
    files['mapreduce_merge_${type.name}.txt'] = ClinicalPrompts.mergeChunks(
      totalChunks: -222,
      partialNotesBlock: '{{PARTIALS}}',
      noteType: type,
    ).replaceAll('-222', '{{TOTAL_CHUNKS}}');
  }

  for (final entry in files.entries) {
    File('${outDir.path}/${entry.key}').writeAsStringSync(entry.value);
    stdout.writeln(
      'wrote ${outDir.path}/${entry.key} (${entry.value.length} chars)',
    );
  }
  stdout.writeln('${files.length} fixtures exported');
}
