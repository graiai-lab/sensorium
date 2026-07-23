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

import 'package:sensorium/services/llm/clinical_prompts.dart';

void main(List<String> args) {
  final outDir = Directory(
    args.isNotEmpty ? args[0] : '../thalamus/harness/prompts',
  )..createSync(recursive: true);

  const t = '{{TRANSCRIPT}}';
  final files = <String, String>{
    'note_outpatientFollowup.txt': ClinicalPrompts.outpatientFollowup(t),
    'note_outpatientInitial.txt': ClinicalPrompts.outpatientInitial(t),
    'note_erInitial.txt': ClinicalPrompts.erInitial(t),
    'note_admissionHp.txt': ClinicalPrompts.admissionHp(t),
    'note_inpatientSoap.txt': ClinicalPrompts.inpatientSoap(t),
    'note_consultSpecialty.txt': ClinicalPrompts.consultSpecialty(t),
    'mapreduce_chunk.txt': ClinicalPrompts.chunkNote(
      chunkIdx: -111,
      totalChunks: -222,
      chunk: '{{CHUNK}}',
    )
        .replaceAll('-111', '{{CHUNK_IDX}}')
        .replaceAll('-222', '{{TOTAL_CHUNKS}}'),
    'mapreduce_merge.txt': ClinicalPrompts.mergeChunks(
      totalChunks: -222,
      partialNotesBlock: '{{PARTIALS}}',
    ).replaceAll('-222', '{{TOTAL_CHUNKS}}'),
  };

  for (final entry in files.entries) {
    File('${outDir.path}/${entry.key}').writeAsStringSync(entry.value);
    stdout.writeln(
      'wrote ${outDir.path}/${entry.key} (${entry.value.length} chars)',
    );
  }
}
