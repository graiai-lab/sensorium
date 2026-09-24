import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/services/note_editing/diff.dart';

void main() {
  group('computeDiffHunks', () {
    test('returns empty list for identical input', () {
      expect(computeDiffHunks('a\nb\nc', 'a\nb\nc'), isEmpty);
    });

    test('single insertion between unchanged lines', () {
      final hunks = computeDiffHunks('a\nb\nc', 'a\nx\nb\nc');
      expect(hunks, hasLength(1));
      expect(hunks.first.isAddition, isTrue);
      expect(hunks.first.editedLines, ['x']);
      expect(hunks.first.priorStart, 1);
      expect(hunks.first.editedStart, 1);
    });

    test('single deletion between unchanged lines', () {
      final hunks = computeDiffHunks('a\nb\nc', 'a\nc');
      expect(hunks, hasLength(1));
      expect(hunks.first.isDeletion, isTrue);
      expect(hunks.first.priorLines, ['b']);
    });

    test('replacement (prior and edited both non-empty)', () {
      final hunks = computeDiffHunks('a\nold\nc', 'a\nnew\nc');
      expect(hunks, hasLength(1));
      expect(hunks.first.isChange, isTrue);
      expect(hunks.first.priorLines, ['old']);
      expect(hunks.first.editedLines, ['new']);
    });

    test('two non-contiguous changes emit two hunks', () {
      final hunks = computeDiffHunks(
        'a\nold1\nb\nold2\nc',
        'a\nnew1\nb\nnew2\nc',
      );
      expect(hunks, hasLength(2));
      expect(hunks[0].priorLines, ['old1']);
      expect(hunks[0].editedLines, ['new1']);
      expect(hunks[1].priorLines, ['old2']);
      expect(hunks[1].editedLines, ['new2']);
    });

    test('addition at end of note', () {
      final hunks = computeDiffHunks('a\nb', 'a\nb\nc');
      expect(hunks, hasLength(1));
      expect(hunks.first.isAddition, isTrue);
      expect(hunks.first.editedLines, ['c']);
    });

    test('realistic ward_1_v4 medication change lands as one hunk', () {
      const prior =
          '**1. Aspiration pneumonia**\n'
          '*   Continue Zosyn 3.375 g IV q8h, day 3.\n'
          '*   Incentive spirometry.\n';
      const edited =
          '**1. Aspiration pneumonia**\n'
          '*   Discontinue Zosyn.\n'
          '*   Start meropenem.\n'
          '*   Incentive spirometry.\n';
      final hunks = computeDiffHunks(prior, edited);
      expect(hunks, hasLength(1));
      final h = hunks.first;
      expect(h.priorLines, ['*   Continue Zosyn 3.375 g IV q8h, day 3.']);
      expect(h.editedLines, [
        '*   Discontinue Zosyn.',
        '*   Start meropenem.',
      ]);
    });
  });
}
