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

/// Drug fusion: Parakeet primary corrected by MedASR against the drug [vocab].
/// Ports `measure_targeted_fusion_v3.fuse` (acoustic + anchor substitution and
/// anchored insertion). [maxAnchorEditRatio] null matches the shipped run.
String fuseDrugs(
  String parakeetText,
  String medasrText,
  Set<String> vocab,
  int maxN, {
  int minAnchor = 2,
  double? maxAnchorEditRatio,
}) {
  final p = _words(parakeetText);
  final m = _words(medasrText);
  if (p.isEmpty && m.isEmpty) return '';
  if (p.isEmpty) return medasrText;
  if (m.isEmpty) return parakeetText;

  final chunks = alignWords(p, m);
  final fused = <String>[];

  for (var i = 0; i < chunks.length; i++) {
    final c = chunks[i];
    switch (c.type) {
      case AlignType.equal:
        fused.addAll(p.sublist(c.refStart, c.refEnd));
      case AlignType.delete:
        fused.addAll(p.sublist(c.refStart, c.refEnd));
      case AlignType.substitute:
        final phrase =
            findLongestVocabPhrase(m, c.hypStart, c.hypEnd, vocab, maxN);
        if (phrase == null) {
          fused.addAll(p.sublist(c.refStart, c.refEnd));
          continue;
        }
        final pSpan = p.sublist(c.refStart, c.refEnd).join(' ');
        final ac = acousticSimilar(pSpan, phrase);
        final prev = i > 0 ? chunks[i - 1] : null;
        final next = i + 1 < chunks.length ? chunks[i + 1] : null;
        final hasAnchor =
            _isAnchor(prev, minAnchor) && _isAnchor(next, minAnchor);
        if (ac.similar) {
          fused.addAll(m.sublist(c.hypStart, c.hypEnd));
        } else if (hasAnchor &&
            (maxAnchorEditRatio == null ||
                (ac.maxLen > 0 &&
                    ac.dist / ac.maxLen <= maxAnchorEditRatio))) {
          fused.addAll(m.sublist(c.hypStart, c.hypEnd));
        } else {
          fused.addAll(p.sublist(c.refStart, c.refEnd));
        }
      case AlignType.insert:
        final phrase =
            findLongestVocabPhrase(m, c.hypStart, c.hypEnd, vocab, maxN);
        if (phrase == null) continue;
        final prev = i > 0 ? chunks[i - 1] : null;
        final next = i + 1 < chunks.length ? chunks[i + 1] : null;
        if (_isAnchor(prev, minAnchor) && _isAnchor(next, minAnchor)) {
          fused.addAll(m.sublist(c.hypStart, c.hypEnd));
        }
    }
  }
  return fused.join(' ');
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
