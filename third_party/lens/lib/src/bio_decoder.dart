import 'dart:typed_data';

/// A clinical entity extracted from text.
class AnnotatedEntity {
  /// The entity text span from the original document.
  final String text;

  /// Entity type: PROBLEM, DATA, or RISK.
  final String type;

  /// Subtype/severity: e.g., HIGH, MODERATE, LOW, MINIMAL, CAT1, CAT2, CAT3.
  final String subtype;

  /// Start character offset in the original text.
  final int startChar;

  /// End character offset in the original text.
  final int endChar;

  /// MDM label string (e.g., "PROBLEM:HIGH").
  String get label => '$type:$subtype';

  AnnotatedEntity({
    required this.text,
    required this.type,
    required this.subtype,
    required this.startChar,
    required this.endChar,
  });

  @override
  String toString() => '[$text]$label';
}

/// Decodes BIO-tagged model output into entity spans.
class BioDecoder {
  /// Mapping from label index to label string
  /// (e.g., 0 -> "O", 1 -> "B-PROBLEM_MINIMAL").
  final Map<int, String> idToLabel;

  /// Mapping from model label to MDM display format.
  /// e.g., "PROBLEM_HIGH" -> ("PROBLEM", "HIGH")
  final Map<String, (String, String)> _labelToMdm;

  /// CRF transition scores `[numLabels][numLabels]`.
  /// `transitions[i][j]` = score for transitioning from
  /// label i to label j.
  final List<List<double>>? _crfTransitions;

  /// CRF start transition scores `[numLabels]`. Score for
  /// starting with label i.
  final List<double>? _crfStartTransitions;

  /// CRF end transition scores `[numLabels]`. Score for
  /// ending with label i.
  final List<double>? _crfEndTransitions;

  BioDecoder({
    required this.idToLabel,
    Map<String, (String, String)>? labelToMdm,
    List<List<double>>? crfTransitions,
    List<double>? crfStartTransitions,
    List<double>? crfEndTransitions,
  }) : _labelToMdm = labelToMdm ?? _defaultLabelToMdm,
       _crfTransitions = crfTransitions,
       _crfStartTransitions = crfStartTransitions,
       _crfEndTransitions = crfEndTransitions;

  /// Whether this decoder has CRF transitions for Viterbi decoding.
  bool get hasCrf => _crfTransitions != null;

  /// Create a decoder with the standard MDM label scheme (21 labels).
  factory BioDecoder.mdm() {
    return BioDecoder(idToLabel: mdmIdToLabel);
  }

  /// Decode model logits into entity spans.
  ///
  /// If CRF transitions are provided, uses Viterbi decoding to find
  /// the optimal label sequence. Otherwise falls back to argmax +
  /// BIO fixing.
  ///
  /// [logits] raw model output, shape [seqLen * numLabels] flattened.
  /// [seqLen] number of tokens.
  /// [numLabels] number of label classes (21 for MDM).
  /// [tokenOffsets] character offsets for each token, null for
  /// special tokens.
  /// [originalText] the original input text.
  List<AnnotatedEntity> decode({
    required Float32List logits,
    required int seqLen,
    required int numLabels,
    required List<(int, int)?> tokenOffsets,
    required String originalText,
  }) {
    List<int> predictions;

    if (_crfTransitions != null) {
      // The CRF was trained on [CLS] plus every real token, with the
      // trailing [SEP] masked OUT (clinical_mdm_crf.py forward():
      // crf_mask = labels != -100, position 0 forced on). Decoding over
      // [SEP] as well applies the end transition at a position the model
      // never scored there, on an emission that was excluded from the loss
      // and is therefore unconstrained. Measured effect on real notes is
      // small — [SEP] took a non-O label in 428/500 notes but changed a
      // real token's label in 0/500 — but it is not the sequence the CRF
      // was trained on, and a garbage emission there can only ever pull
      // the path in a direction training never sanctioned.
      var crfLen = 0;
      for (var i = 0; i < seqLen && i < tokenOffsets.length; i++) {
        if (tokenOffsets[i] != null) crfLen = i + 1;
      }
      if (crfLen == 0) return [];

      // Spread into a growable list: _viterbi returns a fixed-length one.
      // Positions past the CRF sequence ([SEP], any padding) carry no entity.
      predictions = [
        ..._viterbi(logits, crfLen, numLabels),
        ...List.filled(seqLen - crfLen, 0),
      ];
    } else {
      // Fallback: argmax + BIO sequence fixing
      predictions = _argmax(logits, seqLen, numLabels);
      _fixBioSequence(predictions);
    }

    return _extractEntities(
      predictions,
      tokenOffsets,
      originalText,
    );
  }

  /// Viterbi algorithm: find the best label sequence using emission
  /// scores (logits) and CRF transition scores.
  ///
  /// [nSteps] is how many leading positions form the CRF sequence — not
  /// necessarily the full tensor length. See the caller.
  List<int> _viterbi(
    Float32List logits,
    int nSteps,
    int numLabels,
  ) {
    if (nSteps == 0) return [];

    final trans = _crfTransitions!;
    final startTrans = _crfStartTransitions;
    final endTrans = _crfEndTransitions;

    // viterbi[t][j] = best score reaching label j at time t
    final viterbi = List.generate(
      nSteps,
      (_) => List.filled(numLabels, double.negativeInfinity),
    );
    // backpointer[t][j] = which label at t-1 led to best score
    // at j at time t
    final backpointer = List.generate(
      nSteps,
      (_) => List.filled(numLabels, 0),
    );

    // Initialize: start transitions + first token emissions
    for (var j = 0; j < numLabels; j++) {
      final emission = logits[0 * numLabels + j];
      final start = startTrans != null ? startTrans[j] : 0.0;
      viterbi[0][j] = emission + start;
    }

    // Forward pass
    for (var t = 1; t < nSteps; t++) {
      for (var j = 0; j < numLabels; j++) {
        final emission = logits[t * numLabels + j];
        var bestScore = double.negativeInfinity;
        var bestPrev = 0;

        for (var i = 0; i < numLabels; i++) {
          final score = viterbi[t - 1][i] + trans[i][j];
          if (score > bestScore) {
            bestScore = score;
            bestPrev = i;
          }
        }

        viterbi[t][j] = bestScore + emission;
        backpointer[t][j] = bestPrev;
      }
    }

    // Find best final state
    var bestFinalScore = double.negativeInfinity;
    var bestFinalLabel = 0;
    for (var j = 0; j < numLabels; j++) {
      final endScore = endTrans != null ? endTrans[j] : 0.0;
      final score = viterbi[nSteps - 1][j] + endScore;
      if (score > bestFinalScore) {
        bestFinalScore = score;
        bestFinalLabel = j;
      }
    }

    // Backtrack
    final path = List.filled(nSteps, 0);
    path[nSteps - 1] = bestFinalLabel;
    for (var t = nSteps - 2; t >= 0; t--) {
      path[t] = backpointer[t + 1][path[t + 1]];
    }

    return path;
  }

  /// Get the argmax label index for each token position
  /// (fallback when no CRF).
  List<int> _argmax(
    Float32List logits,
    int seqLen,
    int numLabels,
  ) {
    final predictions = <int>[];
    for (var t = 0; t < seqLen; t++) {
      var bestIdx = 0;
      var bestScore = logits[t * numLabels];
      for (var l = 1; l < numLabels; l++) {
        final score = logits[t * numLabels + l];
        if (score > bestScore) {
          bestScore = score;
          bestIdx = l;
        }
      }
      predictions.add(bestIdx);
    }
    return predictions;
  }

  /// Fix BIO sequence violations:
  /// - Orphan I- tags (I- without preceding B- or I- of same
  ///   type) become B-
  void _fixBioSequence(List<int> predictions) {
    for (var i = 0; i < predictions.length; i++) {
      final label = idToLabel[predictions[i]];
      if (label == null || !label.startsWith('I-')) continue;

      // e.g., "PROBLEM_HIGH"
      final entityType = label.substring(2);

      // Check if previous token has matching B- or I-
      if (i == 0) {
        // First token can't be I-
        predictions[i] = _labelToId('B-$entityType');
        continue;
      }

      final prevLabel = idToLabel[predictions[i - 1]];
      if (prevLabel == null) {
        predictions[i] = _labelToId('B-$entityType');
        continue;
      }

      final prevType = prevLabel.length > 2 ? prevLabel.substring(2) : '';
      if (prevType != entityType) {
        // Previous token is a different type -- convert I- to B-
        predictions[i] = _labelToId('B-$entityType');
      }
    }
  }

  int _labelToId(String label) {
    for (final entry in idToLabel.entries) {
      if (entry.value == label) return entry.key;
    }
    return 0; // O
  }

  /// Extract entities from BIO predictions using token offsets.
  List<AnnotatedEntity> _extractEntities(
    List<int> predictions,
    List<(int, int)?> tokenOffsets,
    String originalText,
  ) {
    final entities = <AnnotatedEntity>[];
    int? entityStart;
    String? entityType;

    for (var i = 0; i < predictions.length; i++) {
      final label = idToLabel[predictions[i]] ?? 'O';
      final offset = i < tokenOffsets.length ? tokenOffsets[i] : null;

      if (label.startsWith('B-')) {
        // Save previous entity if any
        if (entityStart != null && entityType != null) {
          _addEntity(
            entities,
            entityStart,
            _findEntityEnd(i - 1, tokenOffsets),
            entityType,
            originalText,
          );
        }
        // Start new entity
        entityType = label.substring(2);
        entityStart = offset?.$1;
      } else if (label.startsWith('I-') && entityType == label.substring(2)) {
        // Continue current entity -- nothing to do
      } else {
        // O tag or mismatched I- tag: close current entity
        if (entityStart != null && entityType != null) {
          _addEntity(
            entities,
            entityStart,
            _findEntityEnd(i - 1, tokenOffsets),
            entityType,
            originalText,
          );
        }
        entityStart = null;
        entityType = null;
      }
    }

    // Close final entity if still open
    if (entityStart != null && entityType != null) {
      _addEntity(
        entities,
        entityStart,
        _findEntityEnd(
          predictions.length - 1,
          tokenOffsets,
        ),
        entityType,
        originalText,
      );
    }

    return entities;
  }

  int _findEntityEnd(
    int tokenIdx,
    List<(int, int)?> offsets,
  ) {
    // Walk backwards to find the last token with a valid offset
    for (var i = tokenIdx; i >= 0; i--) {
      final offset = i < offsets.length ? offsets[i] : null;
      if (offset != null) return offset.$2;
    }
    return 0;
  }

  void _addEntity(
    List<AnnotatedEntity> entities,
    int start,
    int end,
    String bioType,
    String originalText,
  ) {
    if (start >= end || start >= originalText.length) return;

    final mdm = _labelToMdm[bioType];
    if (mdm == null) return; // Unknown entity type

    final clampedEnd = end.clamp(0, originalText.length);
    final text = originalText.substring(start, clampedEnd);
    entities.add(
      AnnotatedEntity(
        text: text.trim(),
        type: mdm.$1,
        subtype: mdm.$2,
        startChar: start,
        endChar: end,
      ),
    );
  }

  // Default MDM label scheme (public for use by services
  // that load CRF separately)
  static const mdmIdToLabel = {
    0: 'O',
    1: 'B-PROBLEM_MINIMAL',
    2: 'I-PROBLEM_MINIMAL',
    3: 'B-PROBLEM_LOW',
    4: 'I-PROBLEM_LOW',
    5: 'B-PROBLEM_MODERATE',
    6: 'I-PROBLEM_MODERATE',
    7: 'B-PROBLEM_HIGH',
    8: 'I-PROBLEM_HIGH',
    9: 'B-DATA_CAT1',
    10: 'I-DATA_CAT1',
    11: 'B-DATA_CAT2',
    12: 'I-DATA_CAT2',
    13: 'B-DATA_CAT3',
    14: 'I-DATA_CAT3',
    15: 'B-RISK_HIGH',
    16: 'I-RISK_HIGH',
    17: 'B-RISK_MODERATE',
    18: 'I-RISK_MODERATE',
    19: 'B-RISK_LOW',
    20: 'I-RISK_LOW',
  };

  static const _defaultLabelToMdm = {
    'PROBLEM_MINIMAL': ('PROBLEM', 'MINIMAL'),
    'PROBLEM_LOW': ('PROBLEM', 'LOW'),
    'PROBLEM_MODERATE': ('PROBLEM', 'MODERATE'),
    'PROBLEM_HIGH': ('PROBLEM', 'HIGH'),
    'DATA_CAT1': ('DATA', 'CAT1'),
    'DATA_CAT2': ('DATA', 'CAT2'),
    'DATA_CAT3': ('DATA', 'CAT3'),
    'RISK_HIGH': ('RISK', 'HIGH'),
    'RISK_MODERATE': ('RISK', 'MODERATE'),
    'RISK_LOW': ('RISK', 'LOW'),
  };
}
