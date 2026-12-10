// Fuses each piece of a phone-style cut the way ConversationAsrService does,
// from three ossicles result files decoded on that cut (run_matrix
// --segments): Parakeet, MedASR and paraformer-en. Each piece goes through
// the app's own fuseAllText with the bundled drug vocabulary, and the pieces
// are joined as _updateTranscript joins them. Nothing here is a copy of app
// logic except that four-line join, which is checked against the service's
// source before anything runs.
//
// Run from the sensorium root:
//   FUSE_PARAKEET=<json> FUSE_MEDASR=<json> FUSE_PARAFORMER=<json> \
//   FUSE_OUT=<jsonl> flutter test tool/app_fusion_test.dart
// (ossicles harness/run_matrix.py --fuse-app runs this and writes the result
// file that harness/report.py scores.)
//
// Writes one JSON line per file, flushed as written:
//   file_id, hypothesis (the joined transcript), segment_fused (each piece's
//   fused text), changed_segments (pieces whose words differ from
//   Parakeet's).
// The three inputs must hold the same files with the same number of pieces;
// if not, it writes nothing and fails.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/services/asr/fusion/drug_vocab.dart';
import 'package:sensorium/services/asr/fusion/transcript_fusion.dart';

const _service = 'lib/services/asr/conversation_asr_service.dart';

/// ConversationAsrService._updateTranscript, whole, as it reads there: a
/// change anywhere in it (a trim after the loop, say) fails the check.
const _appJoin = '''
  void _updateTranscript() {
    final buffer = StringBuffer();
    for (final segment in _segments) {
      if (buffer.isNotEmpty) buffer.write(' ');
      buffer.write(segment.displayText);
    }
    _transcript = buffer.toString();
  }
''';

/// ConversationAsrService._updateTranscript over plain texts.
String joinLikeTheApp(List<String> texts) {
  final buffer = StringBuffer();
  for (final text in texts) {
    if (buffer.isNotEmpty) buffer.write(' ');
    buffer.write(text);
  }
  return buffer.toString();
}

/// file_id -> each piece's text, from an ossicles segments result file.
Map<String, List<String>> readPieces(String path) {
  final data =
      jsonDecode(File(path).readAsStringSync()) as Map<String, dynamic>;
  final rows = (data['results'] as List<dynamic>).cast<Map<String, dynamic>>();
  return {
    for (final row in rows)
      row['file_id'] as String: (row['segment_hypotheses'] as List<dynamic>)
          .cast<String>(),
  };
}

/// Why named inputs cannot be fused piece by piece; empty when they can.
/// The first input is the one the others are checked against.
List<String> mismatches(Map<String, Map<String, List<String>>> inputs) {
  final problems = <String>[];
  final first = inputs.entries.first;
  final ref = first.value;
  for (final entry in inputs.entries.skip(1)) {
    final other = entry.value;
    final missing = ref.keys.where((id) => !other.containsKey(id));
    final extra = other.keys.where((id) => !ref.containsKey(id));
    if (missing.isNotEmpty) {
      problems.add('${entry.key} lacks ${missing.join(',')}');
    }
    if (extra.isNotEmpty) {
      problems.add('${entry.key} has extra ${extra.join(',')}');
    }
    for (final id in ref.keys.where(other.containsKey)) {
      if (ref[id]!.length != other[id]!.length) {
        problems.add(
          '$id: ${first.key} ${ref[id]!.length} pieces, '
          '${entry.key} ${other[id]!.length}',
        );
      }
    }
  }
  return problems;
}

/// A setup's rules from its sweep entry; every switch must be given.
FusionRules rulesFrom(Map<String, dynamic> setup) {
  T need<T>(String key) => setup.containsKey(key)
      ? setup[key] as T
      : throw ArgumentError('setup ${setup['label']} lacks $key');
  return FusionRules(
    policy: InsertPolicy.values.byName(need<String>('policy')),
    negationVotes: need<int>('negation_votes'),
    numberVotes: need<int>('number_votes'),
    skipBesideNegation: need<bool>('skip_beside_negation'),
    dropQuoted: need<bool>('drop_quoted'),
    emptyPrimary: EmptyPrimary.values.byName(need<String>('empty_primary')),
  );
}

String _words(String text) => tokenize(text).map((t) => t.text).join(' ');

void main() {
  test('the join matches ConversationAsrService', () {
    expect(File(_service).readAsStringSync(), contains(_appJoin));
    expect(joinLikeTheApp(['', 'a', '', 'b']), 'a  b');
  });

  test('mismatched inputs are refused', () {
    expect(
      mismatches({
        'parakeet': {
          'x': ['a', 'b'],
        },
        'medasr': {
          'x': ['a'],
        },
        'paraformer': {
          'x': ['a', 'b'],
          'y': ['c'],
        },
      }),
      ['x: parakeet 2 pieces, medasr 1', 'paraformer has extra y'],
    );
    expect(
      mismatches({
        'parakeet': {
          'x': ['a'],
          'y': ['b'],
        },
        'medasr': {
          'x': ['a'],
        },
        'paraformer': {
          'x': ['a'],
          'y': ['b'],
        },
      }),
      ['medasr lacks y'],
    );
  });

  test('fuse a cut the way conversation mode does', () {
    final env = Platform.environment;
    String need(String key) => env[key] ?? (throw StateError('set $key'));
    if (!env.containsKey('FUSE_OUT')) {
      markTestSkipped('FUSE_OUT not set: nothing to fuse');
      return;
    }
    final parakeet = readPieces(need('FUSE_PARAKEET'));
    final medasr = readPieces(need('FUSE_MEDASR'));
    final paraformer = readPieces(need('FUSE_PARAFORMER'));
    final problems = mismatches({
      'parakeet': parakeet,
      'medasr': medasr,
      'paraformer': paraformer,
    });
    expect(problems, isEmpty, reason: problems.join('\n'));

    final vocab = DrugVocab.parse(
      File(DrugVocab.assetPath).readAsStringSync(),
    );
    final out = File(need('FUSE_OUT')).openSync(mode: FileMode.write);
    for (final id in parakeet.keys) {
      final fused = <String>[];
      var changed = 0;
      for (var i = 0; i < parakeet[id]!.length; i++) {
        final text = fuseAllText(
          parakeet[id]![i],
          medasr[id]![i],
          paraformer[id]![i],
          vocab,
        );
        if (text != _words(parakeet[id]![i])) changed++;
        fused.add(text);
      }
      out
        ..writeStringSync(
          '${jsonEncode({
            'file_id': id,
            'hypothesis': joinLikeTheApp(fused),
            'segment_fused': fused,
            'changed_segments': changed,
          })}\n',
        )
        ..flushSync();
    }
    out.closeSync();
  });

  test('a sweep setup names every rule', () {
    final setup = <String, dynamic>{
      'label': 'x',
      'policy': 'vote',
      'negation_votes': 2,
      'number_votes': 1,
      'skip_beside_negation': true,
      'drop_quoted': false,
      'empty_primary': 'empty',
    };
    final rules = rulesFrom(setup);
    expect(rules.policy, InsertPolicy.vote);
    expect(rules.negationVotes, 2);
    expect(rules.numberVotes, 1);
    expect(rules.skipBesideNegation, isTrue);
    expect(rules.dropQuoted, isFalse);
    expect(rules.emptyPrimary, EmptyPrimary.empty);
    expect(
      () => rulesFrom({...setup}..remove('drop_quoted')),
      throwsArgumentError,
    );
  });

  test('fuse every setup in a sweep', () {
    // FUSE_SWEEP names a JSON file: inputs (name -> result file), out_dir,
    // and setups, each with label, primary, drug, structural and fallbacks
    // (input names) and every FusionRules switch (see rulesFrom). Writes
    // <out_dir>/<label>.jsonl per setup, rows as the app-fusion run writes
    // them; a setup whose file is already there is skipped, so a stopped
    // sweep resumes.
    final path = Platform.environment['FUSE_SWEEP'];
    if (path == null) {
      markTestSkipped('FUSE_SWEEP not set: no sweep to run');
      return;
    }
    final spec =
        jsonDecode(File(path).readAsStringSync()) as Map<String, dynamic>;
    final inputs = spec['inputs'] as Map<String, dynamic>;
    final names = inputs.keys.toList();
    final pieces = {
      for (final name in names) name: readPieces(inputs[name] as String),
    };
    final problems = mismatches(pieces);
    expect(problems, isEmpty, reason: problems.join('\n'));
    final tokens = {
      for (final name in names)
        name: {
          for (final e in pieces[name]!.entries)
            e.key: [for (final t in e.value) tokenize(t)],
        },
    };
    final vocab = DrugVocab.parse(
      File(DrugVocab.assetPath).readAsStringSync(),
    );
    final outDir = Directory(spec['out_dir'] as String)
      ..createSync(recursive: true);
    final ids = pieces[names.first]!.keys.toList();
    for (final setup
        in (spec['setups'] as List<dynamic>).cast<Map<String, dynamic>>()) {
      final label = setup['label'] as String;
      final done = File('${outDir.path}/$label.jsonl');
      if (done.existsSync()) continue;
      final rules = rulesFrom(setup);
      List<String> roles(String key) =>
          (setup[key] as List<dynamic>).cast<String>();
      final primary = setup['primary'] as String;
      for (final name in [
        primary,
        ...roles('drug'),
        ...roles('structural'),
        ...roles('fallbacks'),
      ]) {
        if (!tokens.containsKey(name)) {
          throw ArgumentError('setup $label names no input $name');
        }
      }
      final part = File('${done.path}.part');
      final out = part.openSync(mode: FileMode.write);
      for (final id in ids) {
        final fused = <String>[];
        var changed = 0;
        for (var i = 0; i < pieces[primary]![id]!.length; i++) {
          List<List<FusionToken>> of(String key) => [
            for (final name in roles(key)) tokens[name]![id]![i],
          ];
          final text = fuseSources(
            primary: tokens[primary]![id]![i],
            drugSources: of('drug'),
            structuralSources: of('structural'),
            fallbacks: of('fallbacks'),
            vocab: vocab,
            rules: rules,
          ).map((t) => t.text).join(' ');
          if (text != _words(pieces[primary]![id]![i])) changed++;
          fused.add(text);
        }
        out
          ..writeStringSync(
            '${jsonEncode({
              'file_id': id,
              'hypothesis': joinLikeTheApp(fused),
              'segment_fused': fused,
              'changed_segments': changed,
            })}\n',
          )
          ..flushSync();
      }
      out.closeSync();
      part.renameSync(done.path);
    }
  });
}
