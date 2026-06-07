import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/services/asr/fusion/drug_vocab.dart';
import 'package:sensorium/services/asr/fusion/transcript_fusion.dart';

void main() {
  group('normalize', () {
    test('lowercases, strips punctuation, collapses whitespace', () {
      expect(normalize('Hello,   WORLD!'), 'hello world');
    });

    test('keeps apostrophes and hyphens', () {
      expect(normalize("Don't co-exist."), "don't co-exist");
    });

    test('is idempotent', () {
      const messy = 'Patient: NOT allergic -- 5mg, BID.';
      expect(normalize(normalize(messy)), normalize(messy));
    });
  });

  group('levenshtein', () {
    test('classic case', () {
      expect(levenshtein('kitten', 'sitting'), 3);
    });
    test('empty operands', () {
      expect(levenshtein('', 'abc'), 3);
      expect(levenshtein('abc', ''), 3);
    });
  });

  group('acousticSimilar', () {
    test('clonopin ~ klonopin (distance 1)', () {
      expect(acousticSimilar('clonopin', 'klonopin').similar, isTrue);
    });

    test('asthma is NOT acoustically similar to aspirin', () {
      expect(acousticSimilar('asthma', 'aspirin').similar, isFalse);
    });

    test('empty operands are not similar', () {
      expect(acousticSimilar('', 'aspirin').similar, isFalse);
    });
  });

  group('findLongestVocabPhrase', () {
    final vocab = {'aspirin', 'rosuvastatin', 'beta blocker'};
    test('finds a single-word drug', () {
      final words = 'take the aspirin daily'.split(' ');
      expect(
        findLongestVocabPhrase(words, 0, words.length, vocab, 2),
        'aspirin',
      );
    });
    test('prefers the longer multi-word phrase', () {
      final words = 'a beta blocker helps'.split(' ');
      expect(
        findLongestVocabPhrase(words, 0, words.length, vocab, 2),
        'beta blocker',
      );
    });
    test('returns null when nothing matches', () {
      final words = 'no drugs here'.split(' ');
      expect(findLongestVocabPhrase(words, 0, words.length, vocab, 2), isNull);
    });
  });

  group('golden parity with Python R&D (chunk level)', () {
    // The app fuses per VAD chunk (a single utterance), so parity is pinned at
    // chunk granularity. Each fixture's alignment was verified to match jiwer
    // exactly when generated (see export_chunk_fixtures.py), so byte parity is
    // the right assertion here. Whole-transcript alignment has equal-cost
    // tie-breaking that rapidfuzz resolves differently and is not the app's
    // code path, so it is intentionally not asserted.
    late DrugVocab vocab;

    setUpAll(() {
      vocab = DrugVocab.parse(
        File('assets/vocab/drug-vocabulary.tsv').readAsStringSync(),
      );
    });

    test('vocab loaded with expected size', () {
      expect(vocab.terms.length, 2538);
      expect(vocab.maxN, 5);
    });

    test('fuseAll reproduces every chunk fixture byte-for-byte', () {
      final file = File('test/services/asr/fusion/chunk_fixtures.jsonl');
      final lines =
          file.readAsLinesSync().where((l) => l.trim().isNotEmpty).toList();
      expect(lines.length, 7);

      for (final line in lines) {
        final rec = jsonDecode(line) as Map<String, dynamic>;
        final got = fuseAll(
          rec['parakeet'] as String,
          rec['medasr'] as String,
          rec['paraformer'] as String,
          vocab,
        );
        expect(
          got,
          rec['fused'] as String,
          reason: 'fusion diverged on chunk ${rec['label']}',
        );
      }
    });

    test('drug corrections actually fire (clinical behavior)', () {
      final file = File('test/services/asr/fusion/chunk_fixtures.jsonl');
      final byLabel = <String, Map<String, dynamic>>{};
      for (final line in file.readAsLinesSync()) {
        if (line.trim().isEmpty) continue;
        final r = jsonDecode(line) as Map<String, dynamic>;
        byLabel[r['label'] as String] = r;
      }
      String fuseLabel(String label) {
        final r = byLabel[label]!;
        return fuseAll(
          r['parakeet'] as String,
          r['medasr'] as String,
          r['paraformer'] as String,
          vocab,
        );
      }

      expect(fuseLabel('drug_clonopin'), contains('klonopin'));
      expect(fuseLabel('drug_clonopin'), isNot(contains('clonopin')));
      expect(fuseLabel('drug_acoustic_two'), contains('rosuvastatin'));
      expect(fuseLabel('drug_acoustic_two'), contains('lisinopril'));
      expect(fuseLabel('negation_not'), contains('not allergic'));
      expect(fuseLabel('numeric_five'), contains('five times'));
      // No-op chunk must be left untouched.
      expect(
        fuseLabel('noop_clean'),
        'the patient reports mild chest pain today',
      );
    });

    test('MedASR control tokens do not leak into the fused transcript', () {
      // On-device MedASR emits tokens like {new line}; normalize turns them
      // into "new line" words. Those are neither drug nor negation/numeric
      // tokens, so they must not appear in the Parakeet-driven fused output.
      final fused = fuseAll(
        'patient takes clonopin daily',
        'patient takes {new line} klonopin daily',
        'patient takes clonopin daily',
        vocab,
      );
      expect(fused, contains('klonopin'));
      expect(fused, isNot(contains('new')));
      expect(fused, isNot(contains('line')));
    });
  });
}
