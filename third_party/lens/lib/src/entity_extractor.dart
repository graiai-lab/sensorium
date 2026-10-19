import 'dart:convert';
import 'dart:io';

import 'package:lens/src/bio_decoder.dart';
import 'package:lens/src/note_text.dart';
import 'package:lens/src/ort_bridge.dart';
import 'package:lens/src/tokenizer.dart';
import 'package:path/path.dart' as p;

/// Abstract interface for clinical entity extraction.
/// Implementations can use ONNX Runtime, TFLite, or any other
/// backend.
abstract class EntityExtractor {
  List<AnnotatedEntity> extract(String text);
  void dispose();
}

/// ONNX Runtime-based entity extractor using
/// BioClinical-ModernBERT.
class LensEntityExtractor implements EntityExtractor {
  final OrtBridge _ort;
  final BpeTokenizer _tokenizer;
  final BioDecoder _decoder;
  final int _sessionHandle;

  LensEntityExtractor._(
    this._ort,
    this._tokenizer,
    this._decoder,
    this._sessionHandle,
  );

  /// Create a new entity extractor.
  ///
  /// [modelPath] path to the ONNX model file.
  /// [tokenizerPath] path to the HuggingFace tokenizer.json.
  /// [metadataPath] optional path to onnx_metadata.json for
  /// label mappings.
  /// [crfPath] path to crf_transitions.json. Defaults to the file of
  /// that name sitting beside [modelPath]. REQUIRED — see below.
  /// [libPath] optional path to liblens_ort.so (auto-detected
  /// if null).
  /// [ortLibPath] optional path to libonnxruntime.so (uses
  /// sherpa-onnx's if null).
  /// [numThreads] number of inference threads (default 2).
  static Future<LensEntityExtractor> create({
    required String modelPath,
    required String tokenizerPath,
    String? metadataPath,
    String? crfPath,
    String? libPath,
    String? ortLibPath,
    int numThreads = 2,
  }) async {
    // Load native library
    final ort = OrtBridge(libPath: libPath)..init(ortLibPath: ortLibPath);

    // Create session
    final handle = ort.createSession(modelPath, numThreads);

    // Load tokenizer
    final tokenizer = BpeTokenizer.fromFile(tokenizerPath);

    // Decode with the CRF, never plain argmax.
    //
    // This used to build BioDecoder.mdm(), which carries no transitions and
    // therefore decodes with argmax + BIO repair. The model is a CRF: its
    // ONNX graph emits only emission scores and the training objective is
    // the likelihood of the whole sequence. Argmax scored 0.639 strict
    // entity F1 against Viterbi's 0.662 on 500 held-out notes
    // (lens/results/mdm_decode_study). sensorium happened to wire the
    // transitions in itself, so this path's silence never showed up in
    // production — any other consumer of this package was quietly getting
    // the worse decode.
    final resolvedCrfPath =
        crfPath ?? p.join(p.dirname(modelPath), 'crf_transitions.json');
    final crfFile = File(resolvedCrfPath);
    if (!crfFile.existsSync()) {
      throw ArgumentError.value(
        resolvedCrfPath,
        'crfPath',
        'CRF transitions not found. The MDM model cannot be decoded without '
            'them; export them with training/convert_to_onnx.py.',
      );
    }
    final crf = jsonDecode(crfFile.readAsStringSync()) as Map<String, dynamic>;
    final decoder = BioDecoder(
      idToLabel: BioDecoder.mdmIdToLabel,
      crfTransitions: (crf['transitions'] as List)
          .map(
            (row) => (row as List).map((v) => (v as num).toDouble()).toList(),
          )
          .toList(),
      crfStartTransitions: (crf['start_transitions'] as List)
          .map((v) => (v as num).toDouble())
          .toList(),
      crfEndTransitions: (crf['end_transitions'] as List)
          .map((v) => (v as num).toDouble())
          .toList(),
    );

    return LensEntityExtractor._(
      ort,
      tokenizer,
      decoder,
      handle,
    );
  }

  /// Entities in [text], with offsets into [text] as written. The model
  /// reads it with the training text's markdown removed ([stripMarkdown]).
  @override
  List<AnnotatedEntity> extract(String text) {
    final note = stripMarkdown(text);
    // Tokenize
    final encoded = _tokenizer.encode(note.text);

    // Run inference
    final logits = _ort.run(
      _sessionHandle,
      encoded.inputIds,
      encoded.attentionMask,
      numLabels: 21,
    );

    // Decode BIO tags to entities
    return _decoder
        .decode(
          logits: logits,
          seqLen: encoded.inputIds.length,
          numLabels: 21,
          tokenOffsets: encoded.offsets,
          originalText: note.text,
        )
        .map(note.entityToOriginal)
        .toList();
  }

  @override
  void dispose() {
    _ort
      ..releaseSession(_sessionHandle)
      ..cleanup();
  }
}
