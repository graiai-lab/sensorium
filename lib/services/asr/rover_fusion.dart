import 'dart:math';

/// Implements the Recognizer Output Voting Error Reduction (ROVER) algorithm
/// for combining multiple ASR hypotheses with confidence weighting.
///
/// For conversation mode: both models are batch (whisper-distil + sensevoice),
/// so weights are 50/50 per benchmarking results.
class ROVERFusion {
  static const double minConfidenceThreshold = 0.1;

  // Configurable weights — 50/50 for conversation mode
  final double model1Weight;
  final double model2Weight;

  ROVERFusion({
    this.model1Weight = 0.5,
    this.model2Weight = 0.5,
  });

  /// Fuse two ASR outputs with confidence scores.
  String fuse({
    required String text1,
    required String text2,
    List<double>? confidences1,
    List<double>? confidences2,
  }) {
    final words1 = _tokenize(text1);
    final words2 = _tokenize(text2);

    final conf1 = confidences1 ?? List.filled(words1.length, 0.8);
    final conf2 = confidences2 ?? List.filled(words2.length, 0.9);

    final wtn = _buildWordTransitionNetwork(words1, words2, conf1, conf2);
    final bestPath = _findBestPath(wtn);

    return _postProcessMedical(bestPath.join(' '));
  }

  List<String> _tokenize(String text) {
    final normalized = text.replaceAllMapped(
      RegExp(r'(\d+\.?\d*)\s*(mg|mcg|ml|cc|units?|IU|mEq|g|kg|L)'),
      (m) => '${m.group(1)}${m.group(2)}',
    );
    return normalized.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
  }

  List<_WordSlot> _buildWordTransitionNetwork(
    List<String> words1,
    List<String> words2,
    List<double> conf1,
    List<double> conf2,
  ) {
    final alignment = _alignSequences(words1, words2);
    final network = <_WordSlot>[];

    for (final pair in alignment) {
      final slot = _WordSlot();

      if (pair.word1 != null) {
        final confidence = (conf1.length > pair.index1)
            ? conf1[pair.index1] * model1Weight
            : 0.8 * model1Weight;
        slot.addCandidate(pair.word1!, confidence);
      }

      if (pair.word2 != null) {
        final confidence = (conf2.length > pair.index2)
            ? conf2[pair.index2] * model2Weight
            : 0.9 * model2Weight;
        slot.addCandidate(pair.word2!, confidence);
      }

      if (slot.candidates.isNotEmpty) {
        network.add(slot);
      }
    }

    return network;
  }

  List<_AlignedPair> _alignSequences(List<String> seq1, List<String> seq2) {
    final m = seq1.length;
    final n = seq2.length;

    final dp = List.generate(m + 1, (_) => List<double>.filled(n + 1, 0));
    final backtrack = List.generate(m + 1, (_) => List.filled(n + 1, ''));

    for (var i = 1; i <= m; i++) {
      dp[i][0] = dp[i - 1][0] - 1;
      backtrack[i][0] = 'D';
    }

    for (var j = 1; j <= n; j++) {
      dp[0][j] = dp[0][j - 1] - 1;
      backtrack[0][j] = 'I';
    }

    for (var i = 1; i <= m; i++) {
      for (var j = 1; j <= n; j++) {
        final matchScore = _wordSimilarity(seq1[i - 1], seq2[j - 1]);
        final scores = [
          dp[i - 1][j - 1] + matchScore,
          dp[i - 1][j] - 1,
          dp[i][j - 1] - 1,
        ];

        final maxScore = scores.reduce(max);
        dp[i][j] = maxScore;

        if (maxScore == scores[0]) {
          backtrack[i][j] = 'M';
        } else if (maxScore == scores[1]) {
          backtrack[i][j] = 'D';
        } else {
          backtrack[i][j] = 'I';
        }
      }
    }

    final alignment = <_AlignedPair>[];
    var i = m;
    var j = n;

    while (i > 0 || j > 0) {
      if (i == 0) {
        alignment.add(_AlignedPair(null, seq2[j - 1], -1, j - 1));
        j--;
      } else if (j == 0) {
        alignment.add(_AlignedPair(seq1[i - 1], null, i - 1, -1));
        i--;
      } else {
        final op = backtrack[i][j];
        if (op == 'M') {
          alignment.add(_AlignedPair(seq1[i - 1], seq2[j - 1], i - 1, j - 1));
          i--;
          j--;
        } else if (op == 'D') {
          alignment.add(_AlignedPair(seq1[i - 1], null, i - 1, -1));
          i--;
        } else {
          alignment.add(_AlignedPair(null, seq2[j - 1], -1, j - 1));
          j--;
        }
      }
    }

    return alignment.reversed.toList();
  }

  double _wordSimilarity(String word1, String word2) {
    if (word1 == word2) return 2;
    if (_areMedicalSynonyms(word1, word2)) return 1.8;
    if (_areEquivalentDosages(word1, word2)) return 1.9;

    final distance = _levenshteinDistance(word1, word2);
    final maxLen = max(word1.length, word2.length);
    final similarity = 1.0 - (distance / maxLen);

    return similarity > 0.7 ? similarity : -1.0;
  }

  bool _areMedicalSynonyms(String word1, String word2) {
    const synonyms = {
      'mg': ['milligram', 'milligrams'],
      'mcg': ['microgram', 'micrograms'],
      'ml': ['milliliter', 'milliliters', 'cc'],
      'bid': ['twice', 'daily', 'b.i.d.'],
      'tid': ['three', 'times', 't.i.d.'],
      'qid': ['four', 'times', 'q.i.d.'],
      'prn': ['as', 'needed', 'p.r.n.'],
      'po': ['by', 'mouth', 'p.o.'],
      'iv': ['intravenous', 'i.v.'],
      'im': ['intramuscular', 'i.m.'],
    };

    for (final entry in synonyms.entries) {
      if ((word1 == entry.key && entry.value.contains(word2)) ||
          (word2 == entry.key && entry.value.contains(word1))) {
        return true;
      }
    }
    return false;
  }

  bool _areEquivalentDosages(String word1, String word2) {
    final dosagePattern =
        RegExp(r'^(\d+\.?\d*)(mg|mcg|ml|cc|units?|IU|mEq|g|kg|L)$');
    final match1 = dosagePattern.firstMatch(word1);
    final match2 = dosagePattern.firstMatch(word2);

    if (match1 != null && match2 != null) {
      final num1 = double.tryParse(match1.group(1)!);
      final num2 = double.tryParse(match2.group(1)!);
      final unit1 = match1.group(2);
      final unit2 = match2.group(2);

      if (num1 == num2 && unit1 == unit2) return true;

      if (unit1 == 'g' && unit2 == 'mg' && num1 != null && num2 != null) {
        return (num1 * 1000 - num2).abs() < 0.01;
      }
      if (unit1 == 'mg' && unit2 == 'mcg' && num1 != null && num2 != null) {
        return (num1 * 1000 - num2).abs() < 0.01;
      }
    }
    return false;
  }

  int _levenshteinDistance(String s1, String s2) {
    final m = s1.length;
    final n = s2.length;
    final dp = List.generate(m + 1, (_) => List.filled(n + 1, 0));

    for (var i = 0; i <= m; i++) {
      dp[i][0] = i;
    }
    for (var j = 0; j <= n; j++) {
      dp[0][j] = j;
    }

    for (var i = 1; i <= m; i++) {
      for (var j = 1; j <= n; j++) {
        if (s1[i - 1] == s2[j - 1]) {
          dp[i][j] = dp[i - 1][j - 1];
        } else {
          dp[i][j] = 1 +
              [dp[i - 1][j], dp[i][j - 1], dp[i - 1][j - 1]]
                  .reduce((a, b) => a < b ? a : b);
        }
      }
    }
    return dp[m][n];
  }

  List<String> _findBestPath(List<_WordSlot> network) {
    final bestPath = <String>[];
    for (final slot in network) {
      final bestWord = slot.getBestWord();
      if (bestWord != null && bestWord.isNotEmpty) {
        bestPath.add(bestWord);
      }
    }
    return bestPath;
  }

  String _postProcessMedical(String text) {
    var result = text.replaceAllMapped(
      RegExp(r'(\d+\.?\d*)\s*(mg|mcg|ml|cc|units?|IU|mEq|g|kg|L)'),
      (m) => '${m.group(1)} ${m.group(2)}',
    );

    result = result.replaceAllMapped(
      RegExp(r'\b\.(\d+)\s*(mg|mcg|ml|cc|units?|IU|mEq|g|kg|L)'),
      (m) => '0.${m.group(1)} ${m.group(2)}',
    );

    result = result.replaceAllMapped(
      RegExp(
          r'\b(aspirin|acetaminophen|ibuprofen|metformin|lisinopril|atorvastatin|levothyroxine|amlodipine|metoprolol|omeprazole)\b',
          caseSensitive: false),
      (m) =>
          m.group(0)!.substring(0, 1).toUpperCase() +
          m.group(0)!.substring(1).toLowerCase(),
    );

    return result.trim();
  }
}

class _WordSlot {
  final Map<String, double> candidates = {};

  void addCandidate(String word, double confidence) {
    if (candidates.containsKey(word)) {
      candidates[word] = candidates[word]! + confidence;
    } else {
      candidates[word] = confidence;
    }
  }

  String? getBestWord() {
    if (candidates.isEmpty) return null;
    var maxConfidence = -1.0;
    String? bestWord;
    for (final entry in candidates.entries) {
      if (entry.value > maxConfidence) {
        maxConfidence = entry.value;
        bestWord = entry.key;
      }
    }
    return bestWord;
  }
}

class _AlignedPair {
  final String? word1;
  final String? word2;
  final int index1;
  final int index2;

  _AlignedPair(this.word1, this.word2, this.index1, this.index2);
}
