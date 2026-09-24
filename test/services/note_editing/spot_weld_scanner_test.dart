import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/services/note_editing/spot_weld_scanner.dart';

/// Load a fixture triple (prior, dictation, edited) from the committed
/// test fixtures extracted from thalamus outputs.
({String prior, String dictation, String edited}) _loadFixture(String caseId) {
  final root = Directory('test/fixtures/spot_weld/$caseId');
  return (
    prior: File('${root.path}/prior.md').readAsStringSync().trim(),
    dictation: File('${root.path}/dictation.txt').readAsStringSync().trim(),
    edited: File('${root.path}/edited.md').readAsStringSync().trim(),
  );
}

/// Extract the set of finding types produced for a given fixture case.
Set<String> _findingTypesForCase(String caseId) {
  final f = _loadFixture(caseId);
  return scanSpotWeldEdit(
    prior: f.prior,
    dictation: f.dictation,
    edited: f.edited,
  ).map((f) => f.type).toSet();
}

void main() {
  group('splitChunks', () {
    test('splits on commas', () {
      expect(
        splitChunks('increase miralax to BID, change Zosyn to meropenem'),
        ['increase miralax to BID', 'change Zosyn to meropenem'],
      );
    });

    test('splits on " and "', () {
      expect(
        splitChunks('consult ID and consult IR'),
        ['consult ID', 'consult IR'],
      );
    });

    test('strips trailing period', () {
      expect(splitChunks('stop lisinopril.'), ['stop lisinopril']);
    });

    test('drops empty fragments', () {
      expect(splitChunks('a, , b'), ['a', 'b']);
    });
  });

  group('distinctiveTokens', () {
    test('filters stopwords and short tokens', () {
      expect(
        distinctiveTokens('need to speak to cardiology'),
        ['need', 'speak', 'cardiology'],
      );
    });

    test('keeps decimal numbers as single tokens', () {
      expect(distinctiveTokens('Hgb was 7.9 this morning'), contains('7.9'));
    });

    test('keeps service acronyms despite length < 3', () {
      expect(distinctiveTokens('consult ID'), contains('id'));
      expect(distinctiveTokens('consult GI'), contains('gi'));
      expect(distinctiveTokens('consult IR'), contains('ir'));
    });
  });

  group('diffAdditions', () {
    test('returns only lines present in edited but not prior', () {
      const prior = 'a\nb\nc';
      const edited = 'a\nx\nb\ny\nc';
      expect(diffAdditions(prior, edited), 'x\ny');
    });

    test('ignores blank lines', () {
      const prior = 'a';
      const edited = 'a\n\nb';
      expect(diffAdditions(prior, edited), 'b');
    });
  });

  group('detectDroppedDictation', () {
    test('flags when a chunk has no tokens in the added content', () {
      final findings = detectDroppedDictation(
        prior: '## Plan\n- continue X',
        dictation: 'transfuse one unit of packed cells',
        edited: '## Plan\n- continue X',
      );
      expect(findings, hasLength(1));
      expect(findings.first.type, 'dropped_dictation');
      expect(findings.first.severity, 'warning');
      expect(findings.first.evidence, contains('transfuse'));
    });

    test('does not flag when the chunk appears in added content', () {
      final findings = detectDroppedDictation(
        prior: '## Plan\n- continue X',
        dictation: 'transfuse one unit of packed cells',
        edited: '## Plan\n- continue X\n- Transfuse one unit of packed cells.',
      );
      expect(findings, isEmpty);
    });

    test('stop-verb chunk counts as applied when mention count drops', () {
      final findings = detectDroppedDictation(
        prior: '## Meds\n- Lisinopril 20 mg PO daily',
        dictation: 'stop the lisinopril',
        edited: '## Meds',
      );
      expect(findings, isEmpty);
    });

    test(
      'stop-verb chunk counts as applied when drug moves to a '
      'new Discontinue bullet',
      () {
        final findings = detectDroppedDictation(
          prior: '## Plan\n- Continue ticagrelor 90 mg PO BID.',
          dictation: 'hold ticagrelor',
          edited: '## Plan\n- Discontinue ticagrelor.',
        );
        expect(findings, isEmpty);
      },
    );

    test('short service acronym (ID) matches across the diff', () {
      final findings = detectDroppedDictation(
        prior: '## Plan\n- continue X',
        dictation: 'need to speak to ID',
        edited: '## Plan\n- continue X\n- Consult ID.',
      );
      expect(findings, isEmpty);
    });
  });

  group('detectDoseSanity', () {
    test(
      'flags when frequency-only dictation causes the edited dose '
      'number to change',
      () {
        final findings = detectDoseSanity(
          prior: '## Plan\n- Miralax 17 g PO daily.',
          dictation: 'increase miralax to twice a day',
          edited: '## Plan\n- Miralax 34 g PO daily.',
        );
        expect(findings, hasLength(1));
        expect(findings.first.type, 'dose_sanity');
        expect(findings.first.message, contains('miralax'));
      },
    );

    test('does not flag when dose number is preserved', () {
      final findings = detectDoseSanity(
        prior: '## Plan\n- Miralax 17 g PO daily.',
        dictation: 'increase miralax to BID',
        edited: '## Plan\n- Miralax 17 g PO BID.',
      );
      expect(findings, isEmpty);
    });

    test('does not flag when dictation gives a bare number like "40 BID"', () {
      final findings = detectDoseSanity(
        prior: '## Meds\n- Furosemide 20 mg PO daily',
        dictation: 'increase the furosemide to 40 BID',
        edited: '## Meds\n- Furosemide 40 mg PO BID',
      );
      expect(findings, isEmpty);
    });

    test('does not flag when dictation gives an explicit dose+unit', () {
      final findings = detectDoseSanity(
        prior: '## Meds\n- Aspirin 81 mg PO daily',
        dictation: 'increase aspirin to 325 mg daily',
        edited: '## Meds\n- Aspirin 325 mg PO daily',
      );
      expect(findings, isEmpty);
    });
  });

  group('detectDuplicateServices', () {
    test('flags a service appearing in more sections than the prior', () {
      const prior = '## Plan\n**1. Anemia**\n- GI consult pending.\n';
      const edited =
          '## Plan\n**1. Anemia**\n- GI consult pending.\n'
          '## Pending consults / tasks\n- GI scope tomorrow.\n';
      final findings = detectDuplicateServices(prior: prior, edited: edited);
      expect(findings, hasLength(1));
      expect(findings.first.type, 'duplicate_service');
      expect(findings.first.evidence, 'GI');
    });

    test('does not flag when service count is unchanged', () {
      const prior = '## Plan\n**1. GI bleed**\n- GI consult pending.';
      const edited = '## Plan\n**1. GI bleed**\n- GI is going to scope him.';
      final findings = detectDuplicateServices(prior: prior, edited: edited);
      expect(findings, isEmpty);
    });
  });

  group('detectContradictions', () {
    test('flags when DNR/DNI coexists with "full code"', () {
      const edited = '''
## PMH
Code status: full code

## Pending
- DNR/DNI confirmed with patient and wife.
''';
      final findings = detectContradictions(edited: edited);
      expect(findings, isNotEmpty);
      expect(
        findings.any(
          (f) =>
              f.type == 'contradiction' &&
              f.message.contains('DNR/DNI and "full code"'),
        ),
        isTrue,
      );
    });

    test('flags two Code status: lines', () {
      const edited = '''
Code status: full code
Code status: DNR/DNI (confirmed)
''';
      final findings = detectContradictions(edited: edited);
      expect(
        findings.any(
          (f) =>
              f.type == 'contradiction' &&
              f.message.contains('Multiple "Code status:"'),
        ),
        isTrue,
      );
    });

    test('does not flag a single Code status line', () {
      const edited = 'Code status: DNR/DNI (confirmed)';
      final findings = detectContradictions(edited: edited);
      expect(findings, isEmpty);
    });
  });

  // ------------------------------------------------------------------
  // End-to-end corpus: mirrors the thalamus Python scanner's behavior
  // across all 15 ward_N_vN fixtures. Each case asserts the exact set
  // of finding types produced. Regression coverage for the full v1..v5
  // prompt-iteration history.
  // ------------------------------------------------------------------
  group('end-to-end corpus', () {
    final expected = <String, Set<String>>{
      // All ward_1 except v5 are clean runs.
      'ward_1_v1': <String>{},
      'ward_1_v2': <String>{},
      'ward_1_v3': <String>{},
      'ward_1_v4': <String>{},
      // v5 regressed: "twice a day" parsed as dose doubling.
      'ward_1_v5': <String>{'dose_sanity'},
      // v2/v3 double-documented GI consult.
      'ward_2_v2': <String>{'duplicate_service'},
      'ward_2_v3': <String>{'duplicate_service'},
      'ward_2_v4': <String>{},
      // v5 dropped the GI-scope update from the dictation.
      'ward_2_v5': <String>{'dropped_dictation'},
      // v3 dropped the syncopal-episode history.
      'ward_3_v3': <String>{'dropped_dictation'},
      'ward_3_v4': <String>{},
      'ward_3_v5': <String>{},
      // v3 added DNR/DNI but kept the "full code" line.
      'ward_4_v3': <String>{'contradiction'},
      // v4 dropped the transfusion order.
      'ward_4_v4': <String>{'dropped_dictation'},
      'ward_4_v5': <String>{},
    };

    for (final entry in expected.entries) {
      test('${entry.key} scanner findings match expected set', () {
        expect(_findingTypesForCase(entry.key), entry.value);
      });
    }
  });
}
