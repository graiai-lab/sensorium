import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:sensorium/services/asr/model_paths.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

String get _provider => Platform.isAndroid ? 'nnapi' : 'cpu';

/// Minimum audio length for reliable speaker embedding (0.5s at 16kHz).
const int _minSamplesForEmbedding = 8000;

/// Cosine similarity threshold for speaker matching.
const double _similarityThreshold = 0.6;

/// Per-chunk speaker identification using embedding extraction and
/// cosine-similarity matching.
///
/// Each audio chunk is converted to a fixed-dimensional embedding via
/// [sherpa.SpeakerEmbeddingExtractor], then matched against known
/// speakers in a [sherpa.SpeakerEmbeddingManager]. If no match is
/// found, a new speaker is registered.
class SpeakerDiarizationService {
  sherpa.SpeakerEmbeddingExtractor? _extractor;
  sherpa.SpeakerEmbeddingManager? _manager;
  int _nextSpeakerId = 0;
  final Map<String, int> _nameToId = {};
  bool _isInitialized = false;

  bool get isInitialized => _isInitialized;

  /// Load the speaker embedding model and prepare the manager.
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

      _manager = sherpa.SpeakerEmbeddingManager(_extractor!.dim);
      _isInitialized = true;
      debugPrint(
        'SpeakerDiarization: initialized '
        '(dim=${_extractor!.dim})',
      );
    } on Exception catch (e) {
      debugPrint('SpeakerDiarization: init failed: $e');
      _extractor?.free();
      _extractor = null;
      _manager?.free();
      _manager = null;
      _isInitialized = false;
    }
  }

  /// Identify the speaker for an audio chunk.
  ///
  /// Returns a stable speaker ID (0-indexed) that is consistent
  /// across the conversation, or `null` if identification fails.
  int? assignSpeaker(Float32List samples) {
    if (!_isInitialized || _extractor == null || _manager == null) {
      return null;
    }

    if (samples.length < _minSamplesForEmbedding) {
      return null;
    }

    try {
      final stream = _extractor!.createStream()
        ..acceptWaveform(samples: samples, sampleRate: 16000)
        ..inputFinished();

      final embedding = _extractor!.compute(stream);
      stream.free();

      if (embedding.isEmpty) return null;

      // Search for a matching known speaker.
      final match = _manager!.search(
        embedding: embedding,
        threshold: _similarityThreshold,
      );

      if (match.isNotEmpty) {
        // Improve the speaker profile with this new sample.
        _manager!.add(name: match, embedding: embedding);
        return _nameToId[match];
      }

      // Register a new speaker.
      final id = _nextSpeakerId++;
      final name = 'spk_$id';
      _manager!.add(name: name, embedding: embedding);
      _nameToId[name] = id;
      return id;
    } on Exception catch (e) {
      debugPrint('SpeakerDiarization: assignSpeaker failed: $e');
      return null;
    }
  }

  void dispose() {
    _extractor?.free();
    _extractor = null;
    _manager?.free();
    _manager = null;
    _isInitialized = false;
    _nameToId.clear();
    _nextSpeakerId = 0;
  }
}
