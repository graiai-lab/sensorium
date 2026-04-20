import 'dart:io' show Platform;
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:sensorium/services/asr/model_paths.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

String get _provider => Platform.isAndroid ? 'nnapi' : 'cpu';

/// Minimum audio length for reliable speaker embedding.
/// Shorter than this produces very noisy embeddings (short "yeah", "okay"
/// turns). Clips below the threshold inherit the previous segment's speaker
/// rather than being re-classified.
const int _minSamplesForEmbedding = 24000; // 1.5s at 16kHz

/// Cosine similarity above which we match to an existing speaker — below
/// it we spawn a new speaker (while under the cap). Once the cap is
/// reached, every segment gets forced to its best match regardless.
///
/// TitanNet-Large typical values on conversational English:
///   - Same speaker, clean audio: 0.65 - 0.85
///   - Same speaker, mixed conditions: 0.5 - 0.7
///   - Different speakers: 0.15 - 0.5
///
/// 0.55 sits at the "probably same" / "probably different" boundary. A
/// previous 0.45 value under-spawned (everyone became speaker 0); 0.6+
/// over-spawns. Revisit if logs show the actual distribution clusters
/// differently for our microphones / speakers.
const double _newSpeakerThreshold = 0.55;

/// Maximum number of distinct speakers per encounter. Doctor-patient
/// conversations are effectively always K=2; locking the cap prevents the
/// common failure mode of spawning 4-6 speakers for the same two people
/// speaking with varied volume / intonation / emotion.
const int _maxSpeakers = 2;

/// Per-chunk speaker identification using TitanNet-Large embeddings.
///
/// **Design choices** (2026-04-20 rewrite):
///
/// * Centroids are fixed after first registration — we do NOT update them
///   on each match. sherpa-onnx's `SpeakerEmbeddingManager.add()` on every
///   match drifted centroids toward the average of assigned clips, which
///   over a long conversation broke same-speaker matching.
///
/// * Hard cap at [_maxSpeakers]. Once we've seen K people, every new clip
///   is assigned to its nearest known centroid regardless of similarity.
///   Prevents the "4-6 speakers" failure mode.
///
/// * Minimum segment length 1.5s. Short segments (≤1s) inherit the last
///   assigned speaker ID rather than being re-classified — their
///   embeddings are too noisy to trust.
class SpeakerDiarizationService {
  sherpa.SpeakerEmbeddingExtractor? _extractor;
  final List<Float32List> _centroids = [];
  bool _isInitialized = false;
  int? _lastAssignedId;

  bool get isInitialized => _isInitialized;
  int get speakerCount => _centroids.length;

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
        '(dim=${_extractor!.dim}, maxSpeakers=$_maxSpeakers, '
        'newSpeakerThreshold=$_newSpeakerThreshold)',
      );
    } on Exception catch (e) {
      debugPrint('SpeakerDiarization: init failed: $e');
      _extractor?.free();
      _extractor = null;
      _isInitialized = false;
    }
  }

  /// Assign a stable speaker ID (0-indexed) to an audio chunk.
  ///
  /// Returns `null` if diarization isn't initialized. Short segments
  /// inherit the previously assigned ID.
  int? assignSpeaker(Float32List samples) {
    if (!_isInitialized || _extractor == null) return null;

    // Too short for reliable embedding — inherit previous speaker.
    if (samples.length < _minSamplesForEmbedding) {
      return _lastAssignedId;
    }

    try {
      final stream = _extractor!.createStream()
        ..acceptWaveform(samples: samples, sampleRate: 16000)
        ..inputFinished();
      final embedding = _extractor!.compute(stream);
      stream.free();

      if (embedding.isEmpty) return _lastAssignedId;

      // First speaker ever: register and return 0.
      if (_centroids.isEmpty) {
        _centroids.add(Float32List.fromList(embedding));
        _lastAssignedId = 0;
        debugPrint('Diarization: registered S0 (first speaker)');
        return 0;
      }

      // Find nearest existing centroid.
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
        debugPrint(
          'Diarization: matched S$bestIdx '
          '(sim=${bestSim.toStringAsFixed(3)})',
        );
        return bestIdx;
      }

      // Below threshold: spawn a new speaker if we haven't hit the cap.
      if (_centroids.length < _maxSpeakers) {
        final id = _centroids.length;
        _centroids.add(Float32List.fromList(embedding));
        _lastAssignedId = id;
        debugPrint(
          'Diarization: registered S$id '
          '(sim to S$bestIdx=${bestSim.toStringAsFixed(3)} '
          '< $_newSpeakerThreshold)',
        );
        return id;
      }

      // At cap — force to best match regardless of similarity.
      _lastAssignedId = bestIdx;
      debugPrint(
        'Diarization: forced S$bestIdx (cap reached, '
        'sim=${bestSim.toStringAsFixed(3)})',
      );
      return bestIdx;
    } on Exception catch (e) {
      debugPrint('SpeakerDiarization: assignSpeaker failed: $e');
      return _lastAssignedId;
    }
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
    _isInitialized = false;
    _lastAssignedId = null;
  }
}
