import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/services/note_editing/spot_weld_service.dart';

/// Build a SpotWeldService whose generator ignores its prompt and
/// returns the given canned response. Lets tests exercise the service
/// composition without booting a real model.
SpotWeldService _fakeService(String cannedResponse) {
  return SpotWeldService(generator: (_) async => cannedResponse);
}

void main() {
  group('SpotWeldService.applyDictationEdit', () {
    test('passes the formatted v4 prompt to the generator', () async {
      String? seenPrompt;
      final svc = SpotWeldService(
        generator: (p) async {
          seenPrompt = p;
          return 'X';
        },
      );
      await svc.applyDictationEdit(
        priorNote: 'prior contents',
        dictation: 'do something',
      );
      expect(seenPrompt, isNotNull);
      expect(seenPrompt, contains('<task>'));
      expect(seenPrompt, contains('<medication_changes>'));
      expect(seenPrompt, contains('prior contents'));
      expect(seenPrompt, contains('do something'));
    });

    test('returns hunks + findings on a clean successful edit', () async {
      const prior =
          '**1. Constipation**\n'
          '*   Miralax 17 g PO daily.\n'
          '*   Senna 8.6 mg PO BID PRN.\n';
      const edited =
          '**1. Constipation**\n'
          '*   Miralax 17 g PO BID.\n'
          '*   Senna 8.6 mg PO BID PRN.\n';

      final svc = _fakeService(edited);
      final result = await svc.applyDictationEdit(
        priorNote: prior,
        dictation: 'increase miralax to BID',
      );

      expect(result.priorNote, prior.trim());
      expect(result.editedNote, edited.trim());
      expect(result.hunks, hasLength(1));
      expect(result.hunks.first.priorLines, ['*   Miralax 17 g PO daily.']);
      expect(result.hunks.first.editedLines, ['*   Miralax 17 g PO BID.']);
      expect(result.findings, isEmpty);
      expect(result.isNoop, isFalse);
    });

    test('surfaces dose_sanity finding on a regression-shaped edit', () async {
      // Mirrors ward_1_v5: Gemma interpreted "twice a day" as dose doubling.
      const prior = '**1. Constipation**\n*   Miralax 17 g PO daily.\n';
      const edited = '**1. Constipation**\n*   Miralax 34 g PO daily.\n';

      final svc = _fakeService(edited);
      final result = await svc.applyDictationEdit(
        priorNote: prior,
        dictation: 'increase miralax to twice a day',
      );

      expect(result.findings, hasLength(1));
      expect(result.findings.first.type, 'dose_sanity');
      expect(result.findings.first.severity, 'warning');
    });

    test('surfaces dropped_dictation when the edit ignores a chunk', () async {
      const prior = '**1. GI bleed**\n*   Serial Hgb q6h.\n';
      const edited = '**1. GI bleed**\n*   Serial Hgb q6h.\n';

      final svc = _fakeService(edited);
      final result = await svc.applyDictationEdit(
        priorNote: prior,
        dictation: 'transfuse one unit of packed cells',
      );

      expect(
        result.findings.any((f) => f.type == 'dropped_dictation'),
        isTrue,
      );
      expect(result.hunks, isEmpty);
      expect(result.isNoop, isTrue);
    });

    test('strips leading "Here is the edited note:" preface', () async {
      const edited = '## Plan\n*   Miralax 17 g PO BID.\n';
      const wrapped = 'Here is the edited note:\n$edited';

      final svc = _fakeService(wrapped);
      final result = await svc.applyDictationEdit(
        priorNote: '## Plan\n*   Miralax 17 g PO daily.\n',
        dictation: 'increase miralax to BID',
      );

      expect(result.editedNote, isNot(contains('Here is the edited')));
      expect(result.editedNote, contains('Miralax 17 g PO BID'));
    });

    test('strips ``` code fence wrapping', () async {
      const edited = '## Plan\n*   Miralax 17 g PO BID.';
      const wrapped = '```markdown\n$edited\n```';

      final svc = _fakeService(wrapped);
      final result = await svc.applyDictationEdit(
        priorNote: '## Plan\n*   Miralax 17 g PO daily.',
        dictation: 'increase miralax to BID',
      );

      expect(result.editedNote, isNot(contains('```')));
      expect(result.editedNote, contains('Miralax 17 g PO BID'));
    });
  });
}
