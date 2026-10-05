// Runs the guard over all 80 generated notes on disk. Not a unit test: it
// needs thalamus/, which CI does not check out.
import 'dart:convert';
import 'dart:io';
import 'package:sensorium/services/note/risk_denial_guard.dart';

void main() {
  const sets = {
    '../thalamus/harness/runs/linux_admission40_examsaid.jsonl':
        '../thalamus/harness/cases_admission40.jsonl',
    '../thalamus/harness/runs/linux_multipass_group.jsonl':
        '../thalamus/harness/cases_holdout.jsonl',
  };
  var notes = 0;
  var flagged = 0;
  for (final e in sets.entries) {
    final tx = <String, String>{};
    for (final l in File(e.value).readAsLinesSync()) {
      if (l.trim().isEmpty) continue;
      final r = jsonDecode(l) as Map<String, dynamic>;
      tx[r['id'] as String] = r['transcript'] as String;
    }
    for (final l in File(e.key).readAsLinesSync()) {
      if (l.trim().isEmpty) continue;
      final r = jsonDecode(l) as Map<String, dynamic>;
      final id = r['id'] as String;
      final note = (r['output'] ?? r['note']) as String;
      notes++;
      final f = RiskDenialGuard.check(note: note, transcript: tx[id]!);
      if (f.isNotEmpty) {
        flagged++;
        for (final x in f) {
          stdout.writeln('FLAG $id | ${x.section} | ${x.context}');
        }
      }
    }
  }
  stdout.writeln('$notes notes, $flagged flagged');
}
