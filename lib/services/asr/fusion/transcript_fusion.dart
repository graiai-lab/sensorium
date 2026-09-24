import 'package:sensorium/services/asr/fusion/drug_vocab.dart';
import 'package:sensorium/services/asr/fusion/fusion_tokens.dart';
import 'package:sensorium/services/asr/fusion/word_aligner.dart';

/// Multi-ASR transcript fusion, ported from the ossicles R&D scripts
/// `measure_targeted_fusion_v3.py` (drugs) and `measure_structural_fusion.py`
/// (negation/numeric). Parakeet is the primary; MedASR and paraformer-en are
/// surgical correctors. Pure Dart so it can be pinned to the measured Python
/// behavior with golden tests.

final RegExp _nonWord = RegExp(r"[^\w\s'\-]");
final RegExp _whitespace = RegExp(r'\s+');

/// Normalizes a raw model hypothesis the same way the Python R&D does before
/// fusing: lowercase, replace non-(word/space/apostrophe/hyphen) with a space,
/// collapse whitespace, trim.
String normalize(String text) {
  return text
      .toLowerCase()
      .replaceAll(_nonWord, ' ')
      .replaceAll(_whitespace, ' ')
      .trim();
}

List<String> _words(String text) {
  final t = text.trim();
  return t.isEmpty ? <String>[] : t.split(_whitespace);
}

/// A word token carrying its original surface form ([text]) and a normalized
/// comparison [key]. Fusion aligns and matches on [key] but emits the
/// transcript from [text], so decimals ("3.2"), casing, and punctuation the ASR
/// produced survive instead of being flattened by the WER-style [normalize].
/// See ASR_TRANSCRIPT_NORMALIZATION_SPEC.md.
class FusionToken {
  const FusionToken(this.text, this.key);

  /// Original surface form, e.g. `3.2`, `Celsius.`, `152/94`.
  final String text;

  /// Normalized comparison key, e.g. `3.2`, `celsius`, `152/94`.
  final String key;
}

/// Leading/trailing non-word characters (sentence punctuation, quotes,
/// brackets). Internal punctuation (decimals, slashes, hyphens, apostrophes) is
/// kept, so `3.2` and `32` stay distinct keys.
final RegExp _edgePunct = RegExp(r'^[^\w]+|[^\w]+$');

/// Normalized comparison key for one word: lowercase with leading/trailing
/// non-word characters trimmed. Unlike [normalize] it never splits a token, so
/// `3.2` stays one token (key `3.2`) rather than two (`3`, `2`).
String tokenKey(String word) => word.toLowerCase().replaceAll(_edgePunct, '');

/// Splits [text] into [FusionToken]s (whitespace-delimited; original form +
/// key). One input word maps to exactly one token.
List<FusionToken> tokenize(String text) =>
    _words(text).map((w) => FusionToken(w, tokenKey(w))).toList();

/// Levenshtein edit distance between two strings (character level).
int levenshtein(String a, String b) {
  if (a.isEmpty) return b.length;
  if (b.isEmpty) return a.length;
  var s1 = a;
  var s2 = b;
  if (s1.length < s2.length) {
    final tmp = s1;
    s1 = s2;
    s2 = tmp;
  }
  var prev = List<int>.generate(s2.length + 1, (i) => i, growable: false);
  for (var i = 0; i < s1.length; i++) {
    final curr = List<int>.filled(s2.length + 1, 0)..[0] = i + 1;
    final ca = s1.codeUnitAt(i);
    for (var j = 0; j < s2.length; j++) {
      final cost = ca == s2.codeUnitAt(j) ? 0 : 1;
      final del = curr[j] + 1;
      final ins = prev[j + 1] + 1;
      final sub = prev[j] + cost;
      var best = del < ins ? del : ins;
      if (sub < best) best = sub;
      curr[j + 1] = best;
    }
    prev = curr;
  }
  return prev.last;
}

/// Result of an acoustic-similarity check between a Parakeet span and a vocab
/// drug phrase.
typedef AcousticMatch = ({bool similar, int dist, int maxLen});

/// Whether [parakeetSpan] and [medasrPhrase] are acoustically similar enough to
/// treat as the same (mis-heard) drug. Mirrors `acoustic_similar`: similar iff
/// edit distance <= 1, or ratio < 0.3 and distance <= 4, on space/hyphen-
/// stripped lowercased forms.
AcousticMatch acousticSimilar(String parakeetSpan, String medasrPhrase) {
  final p = parakeetSpan.replaceAll(' ', '').replaceAll('-', '').toLowerCase();
  final m = medasrPhrase.replaceAll(' ', '').replaceAll('-', '').toLowerCase();
  if (p.isEmpty || m.isEmpty) return (similar: false, dist: 0, maxLen: 0);
  final dist = levenshtein(p, m);
  final maxLen = p.length > m.length ? p.length : m.length;
  final ratio = maxLen > 0 ? dist / maxLen : 1.0;
  final similar = dist <= 1 || (ratio < 0.3 && dist <= 4);
  return (similar: similar, dist: dist, maxLen: maxLen);
}

/// Greedy longest vocab-phrase match within `words[start:end]`. Returns the
/// matched phrase, or null if none. Mirrors `find_longest_vocab_phrase`.
String? findLongestVocabPhrase(
  List<String> words,
  int start,
  int end,
  Set<String> vocab,
  int maxN,
) {
  String? best;
  var bestN = 0;
  for (var s = start; s < end; s++) {
    final limit = maxN < end - s ? maxN : end - s;
    for (var n = limit; n >= 1; n--) {
      final phrase = words.sublist(s, s + n).join(' ');
      if (vocab.contains(phrase)) {
        if (best == null || n > bestN) {
          best = phrase;
          bestN = n;
        }
        break;
      }
    }
  }
  return best;
}

bool _isAnchor(AlignChunk? chunk, int minWords) =>
    chunk != null &&
    chunk.type == AlignType.equal &&
    chunk.refWords >= minWords;

/// Refined sub-spans may be at most this many words longer than the matched
/// vocab phrase. Bounds the search and rejects degenerate long-span matches.
/// Matches `measure_targeted_fusion_v4.SUBSPAN_EXTRA_WORDS`.
const int _subspanExtraWords = 2;

String _joinKey(String s) =>
    s.replaceAll(' ', '').replaceAll('-', '').toLowerCase();

/// A located vocab phrase on the MedASR side of a region.
typedef _VocabHit = ({int start, int end, String phrase});

/// All greedy-longest, left-to-right, non-overlapping vocab phrases within
/// `words[start:end]`. Ports `measure_targeted_fusion_v4.find_vocab_phrases`.
List<_VocabHit> _findVocabPhrases(
  List<String> words,
  int start,
  int end,
  Set<String> vocab,
  int maxN,
) {
  final found = <_VocabHit>[];
  var s = start;
  while (s < end) {
    _VocabHit? hit;
    final limit = maxN < end - s ? maxN : end - s;
    for (var n = limit; n >= 1; n--) {
      final phrase = words.sublist(s, s + n).join(' ');
      if (vocab.contains(phrase)) {
        hit = (start: s, end: s + n, phrase: phrase);
        break;
      }
    }
    if (hit != null) {
      found.add(hit);
      s = hit.end;
    } else {
      s++;
    }
  }
  return found;
}

/// Best contiguous sub-span of [pWords] (the error region) matching [phrase] by
/// joined character edit distance. Only sub-spans whose every word index is in
/// [allowed] are considered, and at most [maxWords] long. Tie-break (matches
/// Python's `key = (dist, abs(lenDiff), i)`): lower distance, then smaller
/// length difference, then earliest start. Ports `v4.best_subspan`.
({int i, int j, int dist, int maxLen})? _bestSubspan(
  List<String> pWords,
  Set<int> allowed,
  String phrase,
  int maxWords,
) {
  final target = _joinKey(phrase);
  var has = false;
  var bestDist = 0;
  var bestLenDiff = 0;
  var bestI = 0;
  var bestJ = 0;
  var bestMaxLen = 0;
  for (var i = 0; i < pWords.length; i++) {
    if (!allowed.contains(i)) continue;
    final jMax = pWords.length < i + maxWords ? pWords.length : i + maxWords;
    for (var j = i + 1; j <= jMax; j++) {
      if (!allowed.contains(j - 1)) break;
      final joined = _joinKey(pWords.sublist(i, j).join());
      final dist = levenshtein(joined, target);
      final maxLen = joined.length > target.length
          ? joined.length
          : target.length;
      final lenDiff = (joined.length - target.length).abs();
      final better =
          !has ||
          dist < bestDist ||
          (dist == bestDist && lenDiff < bestLenDiff) ||
          (dist == bestDist && lenDiff == bestLenDiff && i < bestI);
      if (better) {
        has = true;
        bestDist = dist;
        bestLenDiff = lenDiff;
        bestI = i;
        bestJ = j;
        bestMaxLen = maxLen;
      }
    }
  }
  if (!has) return null;
  return (i: bestI, j: bestJ, dist: bestDist, maxLen: bestMaxLen);
}

/// G1: parakeet already said the drug modulo trailing s/es inflection.
/// Ports `v4.inflection_identity`.
bool _inflectionIdentity(String pSpan, String phrase) {
  final a = _joinKey(pSpan);
  final b = _joinKey(phrase);
  return a == b ||
      a == '${b}s' ||
      b == '${a}s' ||
      a == '${b}es' ||
      b == '${a}es';
}

/// Whether [phraseWords] appears as a contiguous word sequence in [words].
bool _phrasePresent(List<String> words, List<String> phraseWords) {
  final n = phraseWords.length;
  if (n == 0 || words.length < n) return false;
  for (var k = 0; k + n <= words.length; k++) {
    var match = true;
    for (var t = 0; t < n; t++) {
      if (words[k + t] != phraseWords[t]) {
        match = false;
        break;
      }
    }
    if (match) return true;
  }
  return false;
}

/// Drug fusion (v4): Parakeet primary corrected by MedASR against the drug
/// [vocab], using error-REGION span refinement. Ports
/// `measure_targeted_fusion_v4.fuse_v4`.
///
/// Instead of gating on whatever raw alignment chunk jiwer produced (whose
/// boundaries are arbitrary w.r.t. the drug word), v4 groups the alignment into
/// error regions bounded by >=[minAnchor]-word equal runs, finds the vocab
/// phrase on the MedASR side, refines to the best-matching Parakeet sub-span,
/// gates on THAT pair, and replaces only that sub-span. Guards G1 (inflection
/// identity), G2 (positional locality), G3 (already-present) prevent the
/// over-firing the chunk-granularity v3 path was prone to. [maxAnchorEditRatio]
/// caps the anchor (non-acoustic) path; 0.5 matches the measured v4 run.
String fuseDrugs(
  String parakeetText,
  String medasrText,
  Set<String> vocab,
  int maxN, {
  int minAnchor = 2,
  double? maxAnchorEditRatio = 0.5,
}) {
  final p = _words(parakeetText);
  final m = _words(medasrText);
  if (p.isEmpty && m.isEmpty) return '';
  if (p.isEmpty) return medasrText;
  if (m.isEmpty) return parakeetText;

  final chunks = alignWords(p, m);

  bool isAnchorChunk(AlignChunk c) =>
      c.type == AlignType.equal && c.refWords >= minAnchor;

  // Group: anchor chunks stand alone; maximal runs of non-anchor chunks form
  // error regions (short equal runs that can't anchor get absorbed).
  final groups = <({bool isRegion, List<AlignChunk> chunks})>[];
  for (final c in chunks) {
    if (isAnchorChunk(c)) {
      groups.add((isRegion: false, chunks: <AlignChunk>[c]));
    } else if (groups.isNotEmpty && groups.last.isRegion) {
      groups.last.chunks.add(c);
    } else {
      groups.add((isRegion: true, chunks: <AlignChunk>[c]));
    }
  }

  final fused = <String>[];
  for (var gi = 0; gi < groups.length; gi++) {
    final group = groups[gi];
    if (!group.isRegion) {
      final c = group.chunks.first;
      fused.addAll(p.sublist(c.refStart, c.refEnd));
      continue;
    }

    final pStart = group.chunks.first.refStart;
    final pEnd = group.chunks.last.refEnd;
    final mStart = group.chunks.first.hypStart;
    final mEnd = group.chunks.last.hypEnd;
    final regionP = p.sublist(pStart, pEnd);

    // Region-relative parakeet indices eligible for replacement: words jiwer
    // did NOT mark equal (absorbed short equal runs stay verbatim).
    final allowed = <int>{};
    for (final c in group.chunks) {
      if (c.type != AlignType.equal) {
        for (var k = c.refStart; k < c.refEnd; k++) {
          allowed.add(k - pStart);
        }
      }
    }

    final prevAnchored = gi > 0 && !groups[gi - 1].isRegion;
    final nextAnchored = gi + 1 < groups.length && !groups[gi + 1].isRegion;
    final hasAnchor = prevAnchored && nextAnchored;

    // Bounding-anchor words, used by the already-present guard (G3).
    final anchorWords = <String>[];
    if (prevAnchored) {
      final c = groups[gi - 1].chunks.first;
      anchorWords.addAll(p.sublist(c.refStart, c.refEnd));
    }
    if (nextAnchored) {
      final c = groups[gi + 1].chunks.first;
      anchorWords.addAll(p.sublist(c.refStart, c.refEnd));
    }

    final phrases = _findVocabPhrases(m, mStart, mEnd, vocab, maxN);
    final claims = <({int i, int j, String phrase})>[];

    for (final ph in phrases) {
      final phraseWords = ph.phrase.split(' ');
      final nPhraseWords = phraseWords.length;

      // G3: parakeet already has this drug verbatim in the region or a bounding
      // anchor — never move or duplicate it.
      if (_phrasePresent(regionP, phraseWords) ||
          _phrasePresent(anchorWords, phraseWords)) {
        continue;
      }

      if (regionP.isNotEmpty && allowed.isNotEmpty) {
        // G2: positional locality. Map the phrase's MedASR indices through its
        // chunk(s) to an estimated Parakeet range, then only search sub-spans
        // near it.
        int? lo;
        int? hi;
        for (final c in group.chunks) {
          final hs = c.hypStart;
          final he = c.hypEnd;
          if (he <= ph.start || hs >= ph.end) continue;
          final rlen = c.refEnd - c.refStart;
          final hlen = he - hs;
          int cLo;
          int cHi;
          if (hlen > 0 && rlen > 0) {
            final a = (ph.start > hs ? ph.start : hs) - hs;
            final b = (ph.end < he ? ph.end : he) - hs;
            cLo = c.refStart + (a * rlen) ~/ hlen;
            cHi = c.refStart + (b * rlen + hlen - 1) ~/ hlen;
          } else {
            cLo = c.refStart;
            cHi = c.refStart;
          }
          lo = lo == null ? cLo : (cLo < lo ? cLo : lo);
          hi = hi == null ? cHi : (cHi > hi ? cHi : hi);
        }
        if (lo == null || hi == null) continue;
        final window = nPhraseWords + 3;
        final local = <int>{};
        for (final k in allowed) {
          if (lo - pStart - window <= k && k < hi - pStart + window) {
            local.add(k);
          }
        }
        if (local.isEmpty) continue;

        final found = _bestSubspan(
          regionP,
          local,
          ph.phrase,
          nPhraseWords + _subspanExtraWords,
        );
        if (found == null) continue;
        final pSpanText = regionP.sublist(found.i, found.j).join(' ');

        // G1: same drug modulo inflection — leave parakeet alone.
        if (_inflectionIdentity(pSpanText, ph.phrase)) continue;

        final ac = acousticSimilar(pSpanText, ph.phrase);
        final ratio = found.maxLen > 0 ? found.dist / found.maxLen : 1.0;
        final fire =
            ac.similar ||
            (hasAnchor &&
                (maxAnchorEditRatio == null || ratio <= maxAnchorEditRatio));
        if (!fire) continue;
        claims.add((i: found.i, j: found.j, phrase: ph.phrase));
        allowed.removeWhere((k) => k >= found.i && k < found.j);
      } else if (regionP.isEmpty) {
        // Pure insert region: anchored insert of the phrase only.
        if (hasAnchor) {
          claims.add((i: 0, j: 0, phrase: ph.phrase));
        }
      }
    }

    // Emit region: parakeet words with claimed sub-spans replaced.
    claims.sort((a, b) => a.i.compareTo(b.i));
    var pos = 0;
    for (final cl in claims) {
      fused
        ..addAll(regionP.sublist(pos, cl.i))
        ..addAll(cl.phrase.split(' '));
      pos = pos > cl.j ? pos : cl.j;
    }
    fused.addAll(regionP.sublist(pos));
  }
  return fused.join(' ');
}

/// Token-preserving drug fusion: identical error-region / guard / acoustic
/// logic to [fuseDrugs], but aligns and matches on token keys while emitting
/// Parakeet's ORIGINAL surface forms (with corrected drug spans replaced by the
/// canonical vocab phrase). Preserves decimals, casing, and punctuation.
List<FusionToken> fuseDrugsTokens(
  List<FusionToken> p,
  List<FusionToken> m,
  Set<String> vocab,
  int maxN, {
  int minAnchor = 2,
  double? maxAnchorEditRatio = 0.5,
}) {
  if (p.isEmpty && m.isEmpty) return <FusionToken>[];
  if (p.isEmpty) return List.of(m);
  if (m.isEmpty) return List.of(p);

  final pKey = [for (final t in p) t.key];
  final mKey = [for (final t in m) t.key];
  final chunks = alignWords(pKey, mKey);

  bool isAnchorChunk(AlignChunk c) =>
      c.type == AlignType.equal && c.refWords >= minAnchor;

  final groups = <({bool isRegion, List<AlignChunk> chunks})>[];
  for (final c in chunks) {
    if (isAnchorChunk(c)) {
      groups.add((isRegion: false, chunks: <AlignChunk>[c]));
    } else if (groups.isNotEmpty && groups.last.isRegion) {
      groups.last.chunks.add(c);
    } else {
      groups.add((isRegion: true, chunks: <AlignChunk>[c]));
    }
  }

  final fused = <FusionToken>[];
  for (var gi = 0; gi < groups.length; gi++) {
    final group = groups[gi];
    if (!group.isRegion) {
      final c = group.chunks.first;
      fused.addAll(p.sublist(c.refStart, c.refEnd));
      continue;
    }

    final pStart = group.chunks.first.refStart;
    final pEnd = group.chunks.last.refEnd;
    final mStart = group.chunks.first.hypStart;
    final mEnd = group.chunks.last.hypEnd;
    final regionPKey = pKey.sublist(pStart, pEnd); // matching
    final regionPOrig = p.sublist(pStart, pEnd); // emitting

    final allowed = <int>{};
    for (final c in group.chunks) {
      if (c.type != AlignType.equal) {
        for (var k = c.refStart; k < c.refEnd; k++) {
          allowed.add(k - pStart);
        }
      }
    }

    final prevAnchored = gi > 0 && !groups[gi - 1].isRegion;
    final nextAnchored = gi + 1 < groups.length && !groups[gi + 1].isRegion;
    final hasAnchor = prevAnchored && nextAnchored;

    final anchorKeys = <String>[];
    if (prevAnchored) {
      final c = groups[gi - 1].chunks.first;
      anchorKeys.addAll(pKey.sublist(c.refStart, c.refEnd));
    }
    if (nextAnchored) {
      final c = groups[gi + 1].chunks.first;
      anchorKeys.addAll(pKey.sublist(c.refStart, c.refEnd));
    }

    final phrases = _findVocabPhrases(mKey, mStart, mEnd, vocab, maxN);
    final claims = <({int i, int j, String phrase})>[];

    for (final ph in phrases) {
      final phraseWords = ph.phrase.split(' ');
      final nPhraseWords = phraseWords.length;

      if (_phrasePresent(regionPKey, phraseWords) ||
          _phrasePresent(anchorKeys, phraseWords)) {
        continue;
      }

      if (regionPKey.isNotEmpty && allowed.isNotEmpty) {
        int? lo;
        int? hi;
        for (final c in group.chunks) {
          final hs = c.hypStart;
          final he = c.hypEnd;
          if (he <= ph.start || hs >= ph.end) continue;
          final rlen = c.refEnd - c.refStart;
          final hlen = he - hs;
          int cLo;
          int cHi;
          if (hlen > 0 && rlen > 0) {
            final a = (ph.start > hs ? ph.start : hs) - hs;
            final b = (ph.end < he ? ph.end : he) - hs;
            cLo = c.refStart + (a * rlen) ~/ hlen;
            cHi = c.refStart + (b * rlen + hlen - 1) ~/ hlen;
          } else {
            cLo = c.refStart;
            cHi = c.refStart;
          }
          lo = lo == null ? cLo : (cLo < lo ? cLo : lo);
          hi = hi == null ? cHi : (cHi > hi ? cHi : hi);
        }
        if (lo == null || hi == null) continue;
        final window = nPhraseWords + 3;
        final local = <int>{};
        for (final k in allowed) {
          if (lo - pStart - window <= k && k < hi - pStart + window) {
            local.add(k);
          }
        }
        if (local.isEmpty) continue;

        final found = _bestSubspan(
          regionPKey,
          local,
          ph.phrase,
          nPhraseWords + _subspanExtraWords,
        );
        if (found == null) continue;
        final pSpanText = regionPKey.sublist(found.i, found.j).join(' ');

        if (_inflectionIdentity(pSpanText, ph.phrase)) continue;

        final ac = acousticSimilar(pSpanText, ph.phrase);
        final ratio = found.maxLen > 0 ? found.dist / found.maxLen : 1.0;
        final fire =
            ac.similar ||
            (hasAnchor &&
                (maxAnchorEditRatio == null || ratio <= maxAnchorEditRatio));
        if (!fire) continue;
        claims.add((i: found.i, j: found.j, phrase: ph.phrase));
        allowed.removeWhere((k) => k >= found.i && k < found.j);
      } else if (regionPKey.isEmpty) {
        if (hasAnchor) {
          claims.add((i: 0, j: 0, phrase: ph.phrase));
        }
      }
    }

    claims.sort((a, b) => a.i.compareTo(b.i));
    var pos = 0;
    for (final cl in claims) {
      fused
        ..addAll(regionPOrig.sublist(pos, cl.i))
        ..addAll(cl.phrase.split(' ').map((w) => FusionToken(w, tokenKey(w))));
      pos = pos > cl.j ? pos : cl.j;
    }
    fused.addAll(regionPOrig.sublist(pos));
  }
  return fused;
}

/// Single-secondary structural fusion: anchored insert-only of negation/numeric
/// tokens the secondary supplies but Parakeet lacks. Ports
/// `fuse_structural_single`.
String fuseStructuralSingle(
  String parakeetText,
  String secondaryText, {
  int minAnchor = 2,
}) {
  final p = _words(parakeetText);
  final s = _words(secondaryText);
  if (p.isEmpty && s.isEmpty) return '';
  if (p.isEmpty) return secondaryText;
  if (s.isEmpty) return parakeetText;

  final chunks = alignWords(p, s);
  final fused = <String>[];

  for (var i = 0; i < chunks.length; i++) {
    final c = chunks[i];
    switch (c.type) {
      case AlignType.equal:
      case AlignType.delete:
      case AlignType.substitute:
        fused.addAll(p.sublist(c.refStart, c.refEnd));
      case AlignType.insert:
        final prev = i > 0 ? chunks[i - 1] : null;
        final next = i + 1 < chunks.length ? chunks[i + 1] : null;
        if (!(_isAnchor(prev, minAnchor) && _isAnchor(next, minAnchor))) {
          continue;
        }
        for (final t in s.sublist(c.hypStart, c.hypEnd)) {
          if (negationTokens.contains(t) || isNumericToken(t)) {
            fused.add(t);
          }
        }
    }
  }
  return fused.join(' ');
}

/// Token-preserving structural fusion: the same anchored, insert-only
/// negation/numeric logic as [fuseStructuralSingle], but it aligns and matches
/// on token keys while emitting the primary's ORIGINAL surface forms — so the
/// conversation transcript keeps its decimals, casing, and punctuation. Never
/// substitutes or deletes primary words (insert-only).
List<FusionToken> fuseStructuralSingleTokens(
  List<FusionToken> primary,
  List<FusionToken> secondary, {
  int minAnchor = 2,
}) {
  if (primary.isEmpty) return List.of(secondary);
  if (secondary.isEmpty) return List.of(primary);

  final chunks = alignWords(
    [for (final t in primary) t.key],
    [for (final t in secondary) t.key],
  );
  final fused = <FusionToken>[];
  for (var i = 0; i < chunks.length; i++) {
    final c = chunks[i];
    switch (c.type) {
      case AlignType.equal:
      case AlignType.delete:
      case AlignType.substitute:
        fused.addAll(primary.sublist(c.refStart, c.refEnd));
      case AlignType.insert:
        final prev = i > 0 ? chunks[i - 1] : null;
        final next = i + 1 < chunks.length ? chunks[i + 1] : null;
        if (!(_isAnchor(prev, minAnchor) && _isAnchor(next, minAnchor))) {
          continue;
        }
        for (final t in secondary.sublist(c.hypStart, c.hypEnd)) {
          if (negationTokens.contains(t.key) || isNumericToken(t.key)) {
            fused.add(t);
          }
        }
    }
  }
  return fused;
}

/// Chains [fuseStructuralSingle] over each secondary, feeding the fused output
/// forward. Ports `fuse_structural`.
String fuseStructural(
  String primary,
  List<String> secondaries, {
  int minAnchor = 2,
}) {
  var fused = primary;
  for (final sec in secondaries) {
    if (sec.isEmpty) continue;
    fused = fuseStructuralSingle(fused, sec, minAnchor: minAnchor);
  }
  return fused;
}

/// Full per-chunk fusion: normalize all three model outputs, apply drug
/// correction (MedASR) then structural negation/numeric inserts
/// (MedASR + paraformer-en). Returns the fused transcript chunk.
String fuseAll(
  String parakeet,
  String medasr,
  String paraformer,
  DrugVocab vocab,
) {
  final p = normalize(parakeet);
  final m = normalize(medasr);
  final f = normalize(paraformer);
  final drugFused = fuseDrugs(p, m, vocab.terms, vocab.maxN);
  return fuseStructural(drugFused, [m, f]);
}

/// Chains [fuseStructuralSingleTokens] over each secondary, feeding the fused
/// tokens forward. Token-preserving analogue of [fuseStructural].
List<FusionToken> fuseStructuralTokens(
  List<FusionToken> primary,
  List<List<FusionToken>> secondaries, {
  int minAnchor = 2,
}) {
  var fused = primary;
  for (final sec in secondaries) {
    if (sec.isEmpty) continue;
    fused = fuseStructuralSingleTokens(fused, sec, minAnchor: minAnchor);
  }
  return fused;
}

/// Token-preserving full fusion: same pipeline and fusion decisions as
/// [fuseAll] (drug correction from MedASR, then negation/numeric inserts from
/// MedASR + paraformer-en), but it tokenizes the ORIGINAL model outputs and
/// matches on per-token keys, so the returned tokens keep Parakeet's decimals
/// ("3.2"), casing, and punctuation. `normalize` of the joined result equals
/// [fuseAll] on the same inputs — the fusion is identical, only formatting is
/// preserved. Use [fuseAllText] for the displayed transcript.
List<FusionToken> fuseAllTokens(
  String parakeet,
  String medasr,
  String paraformer,
  DrugVocab vocab,
) {
  final p = tokenize(parakeet);
  final m = tokenize(medasr);
  final f = tokenize(paraformer);
  final drugFused = fuseDrugsTokens(p, m, vocab.terms, vocab.maxN);
  return fuseStructuralTokens(drugFused, [m, f]);
}

/// Convenience wrapper over [fuseAllTokens] returning the joined, formatting-
/// preserving transcript string for display.
String fuseAllText(
  String parakeet,
  String medasr,
  String paraformer,
  DrugVocab vocab,
) => fuseAllTokens(
  parakeet,
  medasr,
  paraformer,
  vocab,
).map((t) => t.text).join(' ');
