import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:lens/lens.dart';

import 'package:sensorium/models/mdm_result.dart';
import 'package:sensorium/services/asr/model_paths.dart';

/// MDM NER service — analyzes clinical notes for billing level feedback.
///
/// Uses BioClinical-ModernBERT + CRF model trained on MDM entities.
/// Entity types: PROBLEM (4 severities), DATA (3 categories), RISK (3 levels).
///
/// EDUCATIONAL FEEDBACK ONLY: shows what billing level the documentation
/// supports. NEVER suggests note changes.
class MdmNerService extends ChangeNotifier {
  OrtBridge? _ort;
  BpeTokenizer? _tokenizer;
  BioDecoder? _decoder;
  int? _sessionHandle;

  bool _isInitialized = false;
  bool _isProcessing = false;
  String _statusMessage = '';

  static const int _numLabels = 21;

  /// MDM model trained/exported context. The deployed model was exported at
  /// max_length 4096 (lens/server/models/onnx_metadata.json: "max_length":
  /// 4096) with a dynamic sequence axis. Match that: real notes (a few hundred
  /// tokens) never truncate, and we don't feed positions beyond what the model
  /// was trained on. NOT 512 (that's the per-utterance conversation NER) and
  /// NOT 8192 (ModernBERT's architectural ceiling, not this model's export).
  static const int _mdmMaxTokens = 4096;

  bool get isInitialized => _isInitialized;
  bool get isProcessing => _isProcessing;
  String get statusMessage => _statusMessage;

  Future<bool> initialize() async {
    try {
      _statusMessage = 'Loading MDM NER model...';
      notifyListeners();

      final modelPath = await AsrModelPaths.mdmNerModel;
      final tokenizerPath = await AsrModelPaths.mdmNerTokenizer;

      // Load ORT bridge
      _ort = OrtBridge();
      _ort!.init();

      // Create session
      _sessionHandle = _ort!.createSession(modelPath, 2);

      // Load BPE tokenizer
      _tokenizer = BpeTokenizer.fromFile(tokenizerPath);

      // Load MDM label mapping + CRF transitions
      final crfPath = await AsrModelPaths.mdmNerCrf;
      _decoder = _loadMdmDecoder(crfPath);

      _isInitialized = true;
      _statusMessage = 'Ready';
      notifyListeners();
      return true;
      // Catch Object, not Exception, because FFI failures surface as
      // Error subclasses (ArgumentError from DynamicLibrary.open,
      // LateInitializationError, etc.) that bypass `on Exception`.
      // ignore: avoid_catches_without_on_clauses
    } catch (e, st) {
      _statusMessage = 'Init failed: $e';
      debugPrint('MDM NER init failed: $e\n$st');
      notifyListeners();
      return false;
    }
  }

  /// Analyze a clinical note and return MDM billing level feedback.
  ///
  /// The model reads the note without the markdown its training text never
  /// had (lens `stripMarkdown`: every `**`, `### ` and `## `; with it left
  /// in, strict F1 fell 0.656 -> 0.629 on 600 test notes). Entity offsets
  /// and text are on [noteText] as written.
  Future<MdmResult?> analyzeNote(String noteText) async {
    if (!_isInitialized ||
        _ort == null ||
        _tokenizer == null ||
        _decoder == null) {
      return null;
    }

    _isProcessing = true;
    notifyListeners();

    try {
      // Tokenize at the MDM model's exported context (4096, dynamic axis), so
      // full notes aren't truncated. Do NOT cap this at 512 — that value
      // belongs to the per-utterance conversation NER (not in the production
      // pipeline); using it here silently truncates real notes and drops
      // Assessment/Plan entities, corrupting the billing level.
      final note = stripMarkdown(noteText);
      final encoded = _tokenizer!.encode(note.text, maxLength: _mdmMaxTokens);

      // Run inference
      final logits = _ort!.run(
        _sessionHandle!,
        encoded.inputIds,
        encoded.attentionMask,
        numLabels: _numLabels,
      );

      // Decode BIO tags to MDM entities
      final annotated = _decoder!
          .decode(
            logits: logits,
            seqLen: encoded.inputIds.length,
            numLabels: _numLabels,
            tokenOffsets: encoded.offsets,
            originalText: note.text,
          )
          .map(note.entityToOriginal);

      // Convert to MdmEntity list and compute billing level
      final mdmEntities = annotated
          .map(
            (ae) => MdmEntity(
              text: ae.text,
              type: MdmEntity.typeFromBioLabel('B-${ae.type}_${ae.subtype}'),
              startOffset: ae.startChar,
              endOffset: ae.endChar,
            ),
          )
          .toList();

      return MdmResult.fromEntities(mdmEntities);
    } on Exception catch (e) {
      debugPrint('MDM NER error: $e');
      return null;
    } finally {
      _isProcessing = false;
      notifyListeners();
    }
  }

  BioDecoder _loadMdmDecoder(String crfPath) {
    final crfFile = File(crfPath);
    if (!crfFile.existsSync()) {
      debugPrint('MDM CRF not found at $crfPath, using argmax fallback');
      return BioDecoder.mdm();
    }

    final crf = jsonDecode(crfFile.readAsStringSync()) as Map<String, dynamic>;
    final transitions = (crf['transitions'] as List)
        .map(
          (row) => (row as List).map((v) => (v as num).toDouble()).toList(),
        )
        .toList();
    final startTransitions = (crf['start_transitions'] as List)
        .map((v) => (v as num).toDouble())
        .toList();
    final endTransitions = (crf['end_transitions'] as List)
        .map((v) => (v as num).toDouble())
        .toList();
    debugPrint(
      'MDM CRF loaded: '
      '${transitions.length}x${transitions[0].length}',
    );

    return BioDecoder(
      idToLabel: BioDecoder.mdmIdToLabel,
      crfTransitions: transitions,
      crfStartTransitions: startTransitions,
      crfEndTransitions: endTransitions,
    );
  }

  @override
  void dispose() {
    if (_sessionHandle != null) {
      _ort?.releaseSession(_sessionHandle!);
    }
    _ort?.cleanup();
    super.dispose();
  }
}
