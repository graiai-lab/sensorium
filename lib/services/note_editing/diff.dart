/// Line-based diff for spot-weld review.
///
/// Given a prior note and an edited note, produce a list of [DiffHunk]s
/// representing contiguous runs of changed lines. Each hunk has a list
/// of "prior" lines (removed or replaced) and a list of "edited" lines
/// (added or replacing). A pure-deletion hunk has empty `editedLines`;
/// a pure-addition hunk has empty `priorLines`; a change has both.
///
/// The algorithm is classic LCS (longest common subsequence) on lines.
/// O(N*M) time, O(N*M) space. Fine for clinical notes in the hundreds
/// of lines. No external dependency.
library;

/// A contiguous run of changed lines between two versions of a note.
class DiffHunk {
  const DiffHunk({
    required this.priorLines,
    required this.editedLines,
    required this.priorStart,
    required this.editedStart,
  });

  /// Lines from the prior note that are being removed or replaced.
  /// Empty for a pure addition.
  final List<String> priorLines;

  /// Lines in the edited note that are new or replace prior lines.
  /// Empty for a pure deletion.
  final List<String> editedLines;

  /// Zero-based line index where this hunk begins in the prior note.
  final int priorStart;

  /// Zero-based line index where this hunk begins in the edited note.
  final int editedStart;

  bool get isAddition => priorLines.isEmpty && editedLines.isNotEmpty;
  bool get isDeletion => editedLines.isEmpty && priorLines.isNotEmpty;
  bool get isChange => priorLines.isNotEmpty && editedLines.isNotEmpty;
}

/// Compute the diff between `prior` and `edited` as a list of hunks.
///
/// Lines are separated by `\n`. The output is in note order. Unchanged
/// runs are collapsed (not emitted as hunks).
List<DiffHunk> computeDiffHunks(String prior, String edited) {
  final priorLines = prior.split('\n');
  final editedLines = edited.split('\n');
  final anchors = _lcsAnchors(priorLines, editedLines);

  final hunks = <DiffHunk>[];
  var i = 0;
  var j = 0;
  for (final anchor in anchors) {
    final pi = anchor.$1;
    final ej = anchor.$2;
    if (pi > i || ej > j) {
      hunks.add(
        DiffHunk(
          priorLines: priorLines.sublist(i, pi),
          editedLines: editedLines.sublist(j, ej),
          priorStart: i,
          editedStart: j,
        ),
      );
    }
    i = pi + 1;
    j = ej + 1;
  }
  if (i < priorLines.length || j < editedLines.length) {
    hunks.add(
      DiffHunk(
        priorLines: priorLines.sublist(i),
        editedLines: editedLines.sublist(j),
        priorStart: i,
        editedStart: j,
      ),
    );
  }
  return hunks;
}

/// Find anchor lines — pairs of line indices `(i, j)` where `a[i] == b[j]`
/// forming a longest common subsequence. Returns anchors in increasing
/// order of both indices.
List<(int, int)> _lcsAnchors(List<String> a, List<String> b) {
  final m = a.length;
  final n = b.length;
  final dp = List.generate(m + 1, (_) => List<int>.filled(n + 1, 0));
  for (var i = 0; i < m; i++) {
    for (var j = 0; j < n; j++) {
      if (a[i] == b[j]) {
        dp[i + 1][j + 1] = dp[i][j] + 1;
      } else {
        final top = dp[i][j + 1];
        final left = dp[i + 1][j];
        dp[i + 1][j + 1] = top > left ? top : left;
      }
    }
  }
  final result = <(int, int)>[];
  var i = m;
  var j = n;
  while (i > 0 && j > 0) {
    if (a[i - 1] == b[j - 1]) {
      result.add((i - 1, j - 1));
      i--;
      j--;
    } else if (dp[i - 1][j] >= dp[i][j - 1]) {
      i--;
    } else {
      j--;
    }
  }
  return result.reversed.toList();
}

/// Rebuild the note applying only the accepted hunks: accepted hunks take
/// their edited lines, rejected hunks keep the prior lines, everything
/// between hunks is the unchanged prior text. Pure function — the review
/// sheet calls this with the clinician's accept/reject choices.
String applyAcceptedHunks(
  String prior,
  List<DiffHunk> hunks,
  Set<int> acceptedIndices,
) {
  final priorLines = prior.split('\n');
  final out = <String>[];
  var cursor = 0;
  for (var i = 0; i < hunks.length; i++) {
    final hunk = hunks[i];
    while (cursor < hunk.priorStart && cursor < priorLines.length) {
      out.add(priorLines[cursor]);
      cursor++;
    }
    if (acceptedIndices.contains(i)) {
      out.addAll(hunk.editedLines);
    } else {
      out.addAll(hunk.priorLines);
    }
    cursor += hunk.priorLines.length;
  }
  while (cursor < priorLines.length) {
    out.add(priorLines[cursor]);
    cursor++;
  }
  return out.join('\n');
}
