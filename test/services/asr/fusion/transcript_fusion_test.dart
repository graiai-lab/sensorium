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
      final lines = file
          .readAsLinesSync()
          .where((l) => l.trim().isNotEmpty)
          .toList();
      expect(lines.length, 9);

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
      // v4: span pollution — only the drug sub-span is corrected, the adjacent
      // word ("tablet") stays Parakeet's; v3 would have failed the whole span.
      expect(fuseLabel('drug_span_pollution'), contains('lisinopril'));
      expect(fuseLabel('drug_span_pollution'), isNot(contains('lysinoprol')));
      expect(fuseLabel('drug_span_pollution'), contains('tablet'));
      // v4 G1: inflection-only difference must NOT be substituted.
      expect(fuseLabel('drug_inflection_noop'), contains('tylenols'));
    });

    test('v4 guards block clinically wrong substitutions', () {
      // G1 inflection identity: "tylenols" must not become "tylenol".
      expect(
        fuseAll(
          'i took a couple tylenols this morning',
          'i took a couple tylenol this morning',
          'i took a couple tylenols this morning',
          vocab,
        ),
        contains('tylenols'),
      );
      // asthma must never be "corrected" to aspirin (acoustic gate rejects,
      // anchor ratio 0.5 also rejects).
      final asthma = fuseAll(
        'she has asthma and uses an inhaler',
        'she has aspirin and uses an inhaler',
        'she has asthma and uses an inhaler',
        vocab,
      );
      expect(asthma, contains('asthma'));
      expect(asthma, isNot(contains('aspirin')));
      // G3 already-present: parakeet already has the drug verbatim next to a
      // noisy region; fusion must not duplicate it.
      final present = fuseAll(
        'take the lisinopril every single day',
        'take lisinopril every single day',
        'take the lisinopril every single day',
        vocab,
      );
      expect('lisinopril'.allMatches(present).length, 1);
    });

    test(
      'v4 refines drug span out of a merged substitute (span pollution)',
      () {
        // Parakeet merges the drug with an adjacent error; v4 must recover the
        // drug alone without dragging MedASR's other rewording in.
        final fused = fuseAll(
          'patient takes lysinoprol tablet daily',
          'patient takes lisinopril tablets daily',
          'patient takes lysinoprol tablet daily',
          vocab,
        );
        expect(fused, 'patient takes lisinopril tablet daily');
      },
    );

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

    test("the token path makes fuseAll's decisions under its roles", () {
      // The token path must correct exactly what the Python-parity string path
      // corrects when given the same roles (drugs from MedASR; negations and
      // numbers from MedASR then paraformer-en). On the (punctuation-free)
      // golden fixtures the only difference the token path could introduce is
      // formatting, so normalize() of the token output must equal the string
      // output byte-for-byte.
      final file = File('test/services/asr/fusion/chunk_fixtures.jsonl');
      for (final line in file.readAsLinesSync()) {
        if (line.trim().isEmpty) continue;
        final r = jsonDecode(line) as Map<String, dynamic>;
        final m = tokenize(r['medasr'] as String);
        final f = tokenize(r['paraformer'] as String);
        final tokenText = fuseSources(
          primary: tokenize(r['parakeet'] as String),
          drugSources: [m],
          structuralSources: [m, f],
          fallbacks: [m, f],
          vocab: vocab,
        ).map((t) => t.text).join(' ');
        expect(
          normalize(tokenText),
          r['fused'] as String,
          reason: 'token path diverged from string fusion on ${r['label']}',
        );
      }
    });

    test(
      'fuseAllText preserves decimals, slash, casing while correcting drug',
      () {
        // Full three-model pipeline on a realistic utterance: Parakeet has the
        // rich form (BP 152/94, LDL 6.2, TSH 3.2, misspelled drug); the token
        // path corrects the drug and keeps every number/format intact, where the
        // string fuseAll would emit "152 94", "6 2", "3 2", "tsh".
        final out = fuseAllText(
          'BP 152/94 and LDL 6.2, takes lysinoprol, TSH 3.2 today',
          'bp 152/94 and ldl 6.2 takes lisinopril tsh 3.2 today',
          'bp 152/94 and ldl 6.2 takes lisinopril tsh 3.2 today',
          vocab,
        );
        expect(out, contains('152/94'));
        expect(out, contains('6.2'));
        expect(out, contains('3.2'));
        expect(out, contains('TSH'));
        expect(out, contains('lisinopril'));
        expect(out, isNot(contains('lysinoprol')));
      },
    );

    test('token drug fusion corrects the drug but keeps decimal + casing', () {
      // Same acoustic drug correction as the string path, but a decimal (3.2)
      // and an uppercase abbreviation (TSH) in the same utterance survive
      // instead of being flattened to "3 2" / "tsh".
      final out = fuseDrugsTokens(
        tokenize('Patient takes lysinoprol and TSH was 3.2 today'),
        tokenize('patient takes lisinopril and tsh was 3.2 today'),
        vocab.terms,
        vocab.maxN,
      ).map((t) => t.text).join(' ');
      expect(out, contains('lisinopril'));
      expect(out, isNot(contains('lysinoprol')));
      expect(out, contains('3.2'));
      expect(out, contains('TSH'));
    });
  });

  group('token-preserving structural fusion', () {
    // Emit original surface forms while aligning/inserting on keys. Proves the
    // per-token-key approach preserves decimals, casing, and punctuation the
    // WER-style normalize() would flatten. See the normalization spec doc.
    String fuse(String primary, String secondary) => fuseStructuralSingleTokens(
      tokenize(primary),
      tokenize(secondary),
    ).map((t) => t.text).join(' ');

    test('tokenKey keeps internal punctuation but trims edges', () {
      expect(tokenKey('3.2,'), '3.2'); // decimal kept, trailing comma trimmed
      expect(tokenKey('152/94'), '152/94'); // BP slash kept
      expect(tokenKey('Celsius.'), 'celsius'); // case-folded, period trimmed
      expect(tokenKey("don't"), "don't"); // internal apostrophe kept
    });

    test('preserves decimals, casing, and punctuation with no insertion', () {
      expect(
        fuse(
          'Your TSH was 3.2, so the dose looks fine.',
          'your tsh was 3.2 so the dose looks fine',
        ),
        'Your TSH was 3.2, so the dose looks fine.',
      );
    });

    test('keeps a blood-pressure slash and a decimal intact', () {
      expect(
        fuse('BP 152/94 and LDL 6.2 today', 'bp 152/94 and ldl 6.2 today'),
        'BP 152/94 and LDL 6.2 today',
      );
    });

    test('inserts a missed negation while preserving primary formatting', () {
      expect(
        fuse(
          'Patient is allergic to Penicillin.',
          'patient is not allergic to penicillin',
        ),
        'Patient is not allergic to Penicillin.',
      );
    });
  });

  group('fuseSources rules', () {
    // Real pieces from the PriMock57 app-fusion run of 2026-12-09
    // (ossicles harness/explain/app-fusion@phonevad+so2.0.3-t2__primock57__
    // edits.tsv): Parakeet, MedASR int8 and paraformer-en on the phone cut.
    late DrugVocab vocab;

    setUpAll(() {
      vocab = DrugVocab.parse(
        File('assets/vocab/drug-vocabulary.tsv').readAsStringSync(),
      );
    });

    String fuse(
      String p,
      String m,
      String f, [
      FusionRules rules = const FusionRules(),
    ]) {
      final mt = tokenize(m);
      final ft = tokenize(f);
      return fuseSources(
        primary: tokenize(p),
        drugSources: [mt],
        structuralSources: [mt, ft],
        fallbacks: [mt, ft],
        vocab: vocab,
        rules: rules,
      ).map((t) => t.text).join(' ');
    }

    /// The app's pipeline as it read before fuseSources existed.
    String before(String p, String m, String f) {
      final mt = tokenize(m);
      final ft = tokenize(f);
      return fuseStructuralTokens(
        fuseDrugsTokens(tokenize(p), mt, vocab.terms, vocab.maxN),
        [mt, ft],
      ).map((t) => t.text).join(' ');
    }

    // day2_consultation06 piece 53.
    const p53 =
        'Up to about six times a day, okay? Or you can just take a one-a-day '
        "one, whichever is your preference, that's absolutely fine. There's "
        'no issue. That should be enough to control this.';
    const m53 =
        'uh up to about six times a day okay or you can just take one a day '
        'one [unintelligible]referst as that absolutend there is no no issue '
        'that should be enough to control this.';
    const f53 =
        'up to about six times a day okay or you can just take a one a day '
        "one whichever is your preference that's absolutely fine there's "
        "'no' 'no' issue that should be enough to control this";
    // day5_consultation12 piece 21 (MedASR heard nothing).
    const p21 =
        'Yes, yes. Like normal. Are you feeling sick or vomiting or anything? '
        'No, nothing like that. Any heart fever? Were you feeling shivery, '
        'sweaty? No, no fever. Any rashes at all? No.';
    const f21 =
        "'yes' 'yes' like now you feel safe or vomiting or anything 'no' "
        "nothing like that any how even feeling shivery thirty 'no' 'no' "
        "fever 'no' should any rashes at all";
    // day1_consultation04 piece 41.
    const p41 =
        "And they're not always there, but every now and then they would "
        'come and go. Okay. And with these headaches, if you have any '
        'problems with your eyesight, your vision.';
    const m41 = 'not not alwaysvisualol .';
    const f41 =
        "and they're not they're not always there but you know every now and "
        'then they would come and go okay and we just head if you get any '
        'problems with with your own right your vision';

    test('the default rules are the chain fusion as it was', () {
      final cases = [
        (p53, m53, f53),
        (p21, '', f21),
        (p41, m41, f41),
        ('', m41, f41),
        ('', '', f41),
        ('', '', ''),
      ];
      final fixtures = File('test/services/asr/fusion/chunk_fixtures.jsonl')
          .readAsLinesSync()
          .where((l) => l.trim().isNotEmpty)
          .map((l) => jsonDecode(l) as Map<String, dynamic>)
          .map(
            (r) => (
              r['parakeet'] as String,
              r['medasr'] as String,
              r['paraformer'] as String,
            ),
          );
      for (final (p, m, f) in [...cases, ...fixtures]) {
        expect(fuse(p, m, f), before(p, m, f), reason: p);
      }
    });

    test('chain inserts a negation either source heard alone', () {
      expect(fuse(p21, '', f21), contains("No, no fever. 'no' Any"));
    });

    test('a vote of two keeps out a negation only one corrector heard', () {
      const rules = FusionRules(policy: InsertPolicy.vote, negationVotes: 2);
      expect(fuse(p21, '', f21, rules), p21);
    });

    test('a vote of two keeps a negation both correctors heard', () {
      const rules = FusionRules(policy: InsertPolicy.vote, negationVotes: 2);
      expect(
        fuse(
          'Patient is allergic to penicillin today.',
          'patient is not allergic to penicillin today',
          'patient is not allergic to penicillin today',
          rules,
        ),
        'Patient is not allergic to penicillin today.',
      );
    });

    test('a vote counts negations and numbers apart', () {
      const rules = FusionRules(
        policy: InsertPolicy.vote,
        negationVotes: 2,
      );
      expect(
        fuse(
          'I take the tablets every day now.',
          'i take the two tablets every day now',
          'i do not take the tablets every day now',
          rules,
        ),
        'I take the two tablets every day now.',
      );
    });

    test('a vote of one inserts what any corrector heard, once', () {
      const rules = FusionRules(policy: InsertPolicy.vote);
      expect(
        fuse(
          'Patient is allergic to penicillin today.',
          'patient is not allergic to penicillin today',
          'patient is not allergic to penicillin today',
          rules,
        ),
        'Patient is not allergic to penicillin today.',
      );
    });

    test('chain doubles a negation already there', () {
      expect(fuse(p53, m53, f53), contains("There's no 'no' issue."));
      expect(fuse(p41, m41, f41), startsWith("And they're not not always"));
    });

    test('skipBesideNegation does not double a negation', () {
      const rules = FusionRules(skipBesideNegation: true);
      expect(fuse(p53, m53, f53, rules), p53);
      expect(fuse(p41, m41, f41, rules), p41);
    });

    test('dropQuoted leaves out a word the corrector quoted', () {
      const rules = FusionRules(dropQuoted: true);
      expect(fuse(p21, '', f21, rules), p21);
      expect(
        fuse(
          'Patient is allergic to penicillin today.',
          '',
          'patient is not allergic to penicillin today',
          rules,
        ),
        'Patient is not allergic to penicillin today.',
      );
    });

    test('fallback fills an empty piece from the first source with words', () {
      expect(fuse('', m41, f41), m41);
      expect(fuse('', '', f41), f41);
    });

    test('EmptyPrimary.empty leaves an empty piece empty', () {
      const rules = FusionRules(emptyPrimary: EmptyPrimary.empty);
      expect(fuse('', m41, f41, rules), '');
    });

    test('the fallbacks are tried in the order given', () {
      final ft = tokenize(f41);
      final out = fuseSources(
        primary: const [],
        drugSources: [tokenize(m41)],
        structuralSources: const [],
        fallbacks: [ft, tokenize(m41)],
        vocab: vocab,
      );
      expect(out.map((t) => t.text).join(' '), f41);
    });
  });

  group('the app fusion (fuseAllText)', () {
    // The measured winner of 2026-12-10 (ossicles fusion sweep label
    // pu~dm~sq~fm.q~nomstruct): Parakeet unified leads, MedASR corrects drug
    // names only, Qwen3-ASR supplies negations and numbers, and an empty piece
    // takes MedASR's words, else Qwen3-ASR's.
    late DrugVocab vocab;

    setUpAll(() {
      vocab = DrugVocab.parse(
        File('assets/vocab/drug-vocabulary.tsv').readAsStringSync(),
      );
    });

    const allergic = 'Patient is allergic to penicillin today.';
    const heardNot = 'patient is not allergic to penicillin today';

    test('takes no negation from MedASR', () {
      expect(fuseAllText(allergic, heardNot, '', vocab), allergic);
    });

    test('takes a negation Qwen3-ASR heard', () {
      expect(
        fuseAllText(allergic, '', heardNot, vocab),
        'Patient is not allergic to penicillin today.',
      );
    });

    test('takes a number Qwen3-ASR heard, not one only MedASR heard', () {
      const p = 'I take the tablets every day now.';
      const withTwo = 'i take the two tablets every day now';
      expect(fuseAllText(p, withTwo, '', vocab), p);
      expect(
        fuseAllText(p, '', withTwo, vocab),
        'I take the two tablets every day now.',
      );
    });

    test('corrects a drug name from MedASR, not from Qwen3-ASR', () {
      const p = 'She takes lysinoprol daily for her pressure.';
      const heard = 'she takes lisinopril daily for her pressure';
      expect(fuseAllText(p, heard, '', vocab), contains('lisinopril'));
      expect(fuseAllText(p, '', heard, vocab), p);
    });

    test('fills an empty piece from MedASR, else Qwen3-ASR', () {
      expect(
        fuseAllText('', 'the patient is well', 'patient is well', vocab),
        'the patient is well',
      );
      expect(fuseAllText('', '', 'patient is well', vocab), 'patient is well');
      expect(fuseAllText('', '', '', vocab), '');
    });
  });
}
