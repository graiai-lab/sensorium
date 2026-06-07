import 'dart:typed_data';

/// Word-level alignment equivalent to
/// `jiwer.process_words(...).alignments[0]` (which delegates to
/// `rapidfuzz.distance.Levenshtein.opcodes`).
///
/// The backtrace follows rapidfuzz's recovery order — **delete**, then
/// **substitute** (mismatch diagonal), then **insert**, then **match** (equal
/// diagonal) — verified against rapidfuzz opcodes on the aligner fixtures and
/// the chunk-level golden parity tests. On very long whole transcripts a few
/// equal-cost ties can still resolve differently, but that is not the app's
/// code path (it fuses short per-VAD-chunk utterances).

/// The kind of an alignment chunk between reference and hypothesis word spans.
enum AlignType { equal, substitute, insert, delete }

/// A contiguous run of a single [AlignType] between the reference span
/// `[refStart, refEnd)` and the hypothesis span `[hypStart, hypEnd)`.
class AlignChunk {
  /// Creates an alignment chunk.
  const AlignChunk(
    this.type,
    this.refStart,
    this.refEnd,
    this.hypStart,
    this.hypEnd,
  );

  /// The operation this chunk represents.
  final AlignType type;

  /// Start word index (inclusive) in the reference.
  final int refStart;

  /// End word index (exclusive) in the reference.
  final int refEnd;

  /// Start word index (inclusive) in the hypothesis.
  final int hypStart;

  /// End word index (exclusive) in the hypothesis.
  final int hypEnd;

  /// Number of reference words spanned (used for anchor checks).
  int get refWords => refEnd - refStart;
}

/// Aligns [ref] against [hyp] at the word level and returns merged chunks,
/// equivalent to `jiwer.process_words(ref, hyp).alignments[0]`.
List<AlignChunk> alignWords(List<String> ref, List<String> hyp) {
  final m = ref.length;
  final n = hyp.length;
  if (m == 0 && n == 0) return const <AlignChunk>[];

  // Flat (m+1) x (n+1) Levenshtein cost matrix.
  final width = n + 1;
  final d = Int32List((m + 1) * width);
  for (var j = 0; j <= n; j++) {
    d[j] = j;
  }
  for (var i = 1; i <= m; i++) {
    d[i * width] = i;
    final ri = ref[i - 1];
    final rowAbove = (i - 1) * width;
    final row = i * width;
    for (var j = 1; j <= n; j++) {
      final cost = ri == hyp[j - 1] ? 0 : 1;
      final del = d[rowAbove + j] + 1;
      final ins = d[row + j - 1] + 1;
      final sub = d[rowAbove + j - 1] + cost;
      var best = del < ins ? del : ins;
      if (sub < best) best = sub;
      d[row + j] = best;
    }
  }

  // Backtrace from (m, n) in RapidFuzz's recovery order:
  // delete > substitute (mismatch diagonal) > insert > match (equal diagonal).
  // Verified against rapidfuzz opcodes on tie-heavy inputs (word swaps,
  // duplicate deletions, and insert-before-near-match — e.g. a drug mention
  // following filler tokens, where this order keeps the clean substitution).
  final rev = <AlignType>[];
  var i = m;
  var j = n;
  while (i > 0 || j > 0) {
    if (i > 0 && (j == 0 || d[i * width + j] == d[(i - 1) * width + j] + 1)) {
      rev.add(AlignType.delete);
      i--;
    } else if (i > 0 &&
        j > 0 &&
        ref[i - 1] != hyp[j - 1] &&
        d[i * width + j] == d[(i - 1) * width + j - 1] + 1) {
      rev.add(AlignType.substitute);
      i--;
      j--;
    } else if (j > 0 &&
        (i == 0 || d[i * width + j] == d[i * width + j - 1] + 1)) {
      rev.add(AlignType.insert);
      j--;
    } else {
      rev.add(AlignType.equal);
      i--;
      j--;
    }
  }

  // Reverse to forward order and merge consecutive same-type ops into chunks.
  final chunks = <AlignChunk>[];
  var ri = 0;
  var hj = 0;
  var k = rev.length - 1;
  while (k >= 0) {
    final t = rev[k];
    final rs = ri;
    final hs = hj;
    while (k >= 0 && rev[k] == t) {
      switch (t) {
        case AlignType.equal:
        case AlignType.substitute:
          ri++;
          hj++;
        case AlignType.delete:
          ri++;
        case AlignType.insert:
          hj++;
      }
      k--;
    }
    chunks.add(AlignChunk(t, rs, ri, hs, hj));
  }
  return chunks;
}
