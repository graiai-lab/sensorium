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
      // Tokenize
      final encoded = _tokenizer!.encode(noteText, maxLength: 512);

      // Run inference
      final logits = _ort!.run(
        _sessionHandle!,
        encoded.inputIds,
        encoded.attentionMask,
        numLabels: _numLabels,
      );

      // Decode BIO tags to MDM entities
      final annotated = _decoder!.decode(
        logits: logits,
        seqLen: encoded.inputIds.length,
        numLabels: _numLabels,
        tokenOffsets: encoded.offsets,
        originalText: noteText,
      );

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
