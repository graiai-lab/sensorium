import 'dart:io' show Platform;
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:sensorium/services/asr/model_paths.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

String get _provider => Platform.isAndroid ? 'nnapi' : 'cpu';

/// Minimum audio length for a reliable speaker embedding.
/// Clips below the threshold inherit the previous segment's speaker during
/// live recording. On final K-means re-clustering, those segments have no
/// embedding and keep their inherited ID.
const int _minSamplesForEmbedding = 24000; // 1.5s at 16kHz

/// Online cosine-similarity threshold for the live-pass speaker decisions.
/// Only used for the in-progress UI labels during recording — the final
/// K-means pass on Stop replaces all labels with cluster-based ones, which
/// is vastly more accurate.
const double _newSpeakerThreshold = 0.55;

/// Hard cap on speaker count per encounter. Conversation mode is
/// effectively always K=2 (clinician + patient).
const int _maxSpeakers = 2;

/// Per-segment speaker identification using TitanNet-Large embeddings.
///
/// **Two-pass design** (2026-04-20):
///
/// 1. **Live pass** (`assignSpeaker`): online per-segment decision using
///    centroid matching. Fast, used for immediate UI labels. Imperfect on
///    conversational audio where speakers' utterances vary.
///
/// 2. **Final pass** (`kmeansK2`): on Stop, re-cluster every stored
///    embedding into K=2 groups via cosine k-means with max-distance
///    seeding + Lloyd iterations. Returns a list of cluster labels in
///    embedding-insertion order so the caller can map back to segments
///    and overwrite their `speakerId`s.
///
/// Short segments (<1.5s) don't get a stored embedding — they're
/// represented as nulls in the parallel list; caller should keep their
/// live-pass assignment or inherit from neighbors.
class SpeakerDiarizationService {
  sherpa.SpeakerEmbeddingExtractor? _extractor;
  final List<Float32List> _centroids = [];
  final List<Float32List?> _segmentEmbeddings = [];
  bool _isInitialized = false;
  int? _lastAssignedId;

  bool get isInitialized => _isInitialized;
  int get speakerCount => _centroids.length;
  int get storedEmbeddingCount => _segmentEmbeddings.length;

  Future<void> initialize() async {
    try {
      final modelPath = await AsrModelPaths.speakerEmbeddingModel;

      _extractor = sherpa.SpeakerEmbeddingExtractor(
        config: sherpa.SpeakerEmbeddingExtractorConfig(
          model: modelPath,
          provider: _provider,
          debug: false,
        ),
      );

      _isInitialized = true;
      debugPrint(
        'SpeakerDiarization: initialized '
        '(dim=${_extractor!.dim}, maxSpeakers=$_maxSpeakers)',
      );
    } on Exception catch (e) {
      debugPrint('SpeakerDiarization: init failed: $e');
      _extractor?.free();
      _extractor = null;
      _isInitialized = false;
    }
  }

  /// Live per-segment speaker ID. Also appends the embedding (or null)
  /// to `_segmentEmbeddings` so that [kmeansK2] can re-cluster on Stop.
  int? assignSpeaker(Float32List samples) {
    if (!_isInitialized || _extractor == null) return null;

    if (samples.length < _minSamplesForEmbedding) {
      _segmentEmbeddings.add(null);
      return _lastAssignedId;
    }

    try {
      final stream = _extractor!.createStream()
        ..acceptWaveform(samples: samples, sampleRate: 16000)
        ..inputFinished();
      final embedding = _extractor!.compute(stream);
      stream.free();

      if (embedding.isEmpty) {
        _segmentEmbeddings.add(null);
        return _lastAssignedId;
      }

      final stored = Float32List.fromList(embedding);
      _segmentEmbeddings.add(stored);

      if (_centroids.isEmpty) {
        _centroids.add(stored);
        _lastAssignedId = 0;
        return 0;
      }

      var bestIdx = 0;
      var bestSim = _cosine(embedding, _centroids[0]);
      for (var i = 1; i < _centroids.length; i++) {
        final sim = _cosine(embedding, _centroids[i]);
        if (sim > bestSim) {
          bestSim = sim;
          bestIdx = i;
        }
      }

      if (bestSim >= _newSpeakerThreshold) {
        _lastAssignedId = bestIdx;
        return bestIdx;
      }

      if (_centroids.length < _maxSpeakers) {
        final id = _centroids.length;
        _centroids.add(stored);
        _lastAssignedId = id;
        return id;
      }

      _lastAssignedId = bestIdx;
      return bestIdx;
    } on Exception catch (e) {
      debugPrint('SpeakerDiarization: assignSpeaker failed: $e');
      _segmentEmbeddings.add(null);
      return _lastAssignedId;
    }
  }

  /// Re-cluster every stored embedding with K=2 cosine k-means. Call on
  /// Stop. Returns a list parallel to `_segmentEmbeddings` (and therefore
  /// parallel to the segments that called `assignSpeaker`), where each
  /// entry is 0, 1, or null (null = segment had no embedding; caller
  /// should inherit from neighbors).
  ///
  /// Seeding uses max-distance farthest-point: pick the two embeddings
  /// whose pairwise cosine distance is largest. Iterate Lloyd's algorithm
  /// up to [maxIters] or until assignments stop changing.
  List<int?> kmeansK2({int maxIters = 30}) {
    final n = _segmentEmbeddings.length;
    final out = List<int?>.filled(n, null);

    // Collect non-null embeddings with their original indices
    final idxs = <int>[];
    final embs = <Float32List>[];
    for (var i = 0; i < n; i++) {
      final e = _segmentEmbeddings[i];
      if (e != null) {
        idxs.add(i);
        embs.add(e);
      }
    }

    if (embs.isEmpty) return out;
    if (embs.length == 1) {
      out[idxs[0]] = 0;
      return out;
    }

    // Farthest-point seeding
    var seedA = 0;
    var seedB = 1;
    var maxDist = -2.0;
    for (var i = 0; i < embs.length; i++) {
      for (var j = i + 1; j < embs.length; j++) {
        final dist = 1.0 - _cosine(embs[i], embs[j]);
        if (dist > maxDist) {
          maxDist = dist;
          seedA = i;
          seedB = j;
        }
      }
    }

    var centroidA = _copy(embs[seedA]);
    var centroidB = _copy(embs[seedB]);
    final assignments = List<int>.filled(embs.length, 0);

    for (var iter = 0; iter < maxIters; iter++) {
      var changed = false;
      for (var i = 0; i < embs.length; i++) {
        final simA = _cosine(embs[i], centroidA);
        final simB = _cosine(embs[i], centroidB);
        final newAssign = simA >= simB ? 0 : 1;
        if (assignments[i] != newAssign) {
          changed = true;
          assignments[i] = newAssign;
        }
      }
      if (!changed) break;
      centroidA = _meanEmbedding(embs, assignments, 0);
      centroidB = _meanEmbedding(embs, assignments, 1);
    }

    // Degenerate case: all points ended up in one cluster. That means
    // the audio is effectively single-speaker; keep everyone as 0.
    final nInA = assignments.where((a) => a == 0).length;
    if (nInA == 0 || nInA == embs.length) {
      debugPrint(
        'Diarization kmeansK2: single-cluster result '
        '(all $nInA in one group) — effectively one speaker',
      );
    }

    for (var k = 0; k < embs.length; k++) {
      out[idxs[k]] = assignments[k];
    }

    final n0 = assignments.where((a) => a == 0).length;
    final n1 = assignments.where((a) => a == 1).length;
    debugPrint(
      'Diarization kmeansK2: ${embs.length} embeddings -> '
      'S0=$n0  S1=$n1  '
      '(seed dist=${maxDist.toStringAsFixed(3)}, '
      'null segs=${n - embs.length})',
    );
    return out;
  }

  /// Clear all per-encounter state (embeddings + centroids). Call when
  /// starting a new recording.
  void resetEncounter() {
    _centroids.clear();
    _segmentEmbeddings.clear();
    _lastAssignedId = null;
  }

  static Float32List _copy(Float32List src) =>
      Float32List.fromList(src);

  static Float32List _meanEmbedding(
    List<Float32List> embs,
    List<int> assignments,
    int cluster,
  ) {
    if (embs.isEmpty) return Float32List(0);
    final dim = embs[0].length;
    final mean = Float32List(dim);
    var count = 0;
    for (var i = 0; i < embs.length; i++) {
      if (assignments[i] != cluster) continue;
      for (var d = 0; d < dim; d++) {
        mean[d] += embs[i][d];
      }
      count++;
    }
    if (count == 0) return mean; // zero vector; no points in cluster
    for (var d = 0; d < dim; d++) {
      mean[d] /= count;
    }
    return mean;
  }

  static double _cosine(Float32List a, Float32List b) {
    if (a.length != b.length) return -1;
    var dot = 0.0;
    var na = 0.0;
    var nb = 0.0;
    for (var i = 0; i < a.length; i++) {
      dot += a[i] * b[i];
      na += a[i] * a[i];
      nb += b[i] * b[i];
    }
    final denom = math.sqrt(na) * math.sqrt(nb);
    return denom == 0 ? 0 : dot / denom;
  }

  void dispose() {
    _extractor?.free();
    _extractor = null;
    _centroids.clear();
    _segmentEmbeddings.clear();
    _isInitialized = false;
    _lastAssignedId = null;
  }
}
