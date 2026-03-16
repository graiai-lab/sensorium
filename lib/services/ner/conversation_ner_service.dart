import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:lens/lens.dart';

import 'package:sensorium/models/clinical_entity.dart';
import 'package:sensorium/services/asr/model_paths.dart';

/// Conversation NER service — extracts clinical entities from transcripts.
///
/// Uses BioClinical-ModernBERT + CRF model via ORT FFI (lens package).
/// Entity types: SYMPTOM, MEDICATION, CONDITION, FINDING, ALLERGY,
/// FAMILY_HISTORY, PROCEDURE, TEST, PLAN_ITEM, SOCIAL_HISTORY.
/// Each entity includes an assertion: present, absent,
/// possible, historical, etc.
class ConversationNerService extends ChangeNotifier {
  OrtBridge? _ort;
  BpeTokenizer? _tokenizer;
  BioDecoder? _decoder;
  int? _sessionHandle;

  bool _isInitialized = false;
  bool _isProcessing = false;
  String _statusMessage = '';

  static const int _numLabels = 152;

  bool get isInitialized => _isInitialized;
  bool get isProcessing => _isProcessing;
  String get statusMessage => _statusMessage;

  Future<bool> initialize() async {
    try {
      _statusMessage = 'Loading conversation NER model...';
      notifyListeners();

      final modelPath = await AsrModelPaths.conversationNerModel;
      final tokenizerPath = await AsrModelPaths.conversationNerTokenizer;
      final labelsPath = await AsrModelPaths.conversationNerLabels;

      // Load ORT bridge
      _ort = OrtBridge();
      _ort!.init();

      // Create session
      _sessionHandle = _ort!.createSession(modelPath, 2);

      // Load BPE tokenizer from tokenizer.json
      _tokenizer = BpeTokenizer.fromFile(tokenizerPath);

      // Load BIO decoder with conversation label mapping + CRF transitions
      final crfPath = await AsrModelPaths.conversationNerCrf;
      _decoder = _loadDecoder(labelsPath, crfPath);

      _isInitialized = true;
      _statusMessage = 'Ready';
      notifyListeners();
      return true;
    } on Exception catch (e) {
      _statusMessage = 'Init failed: $e';
      notifyListeners();
      return false;
    }
  }

  /// Extract clinical entities from a transcript.
  Future<List<ClinicalEntity>> extractEntities(String text) async {
    if (!_isInitialized ||
        _ort == null ||
        _tokenizer == null ||
        _decoder == null) {
      return [];
    }

    _isProcessing = true;
    notifyListeners();

    try {
      // Tokenize
      final encoded = _tokenizer!.encode(text, maxLength: 512);

      // Run inference
      final logits = _ort!.run(
        _sessionHandle!,
        encoded.inputIds,
        encoded.attentionMask,
        numLabels: _numLabels,
      );

      // Decode BIO tags to AnnotatedEntity (lens type)
      final annotated = _decoder!.decode(
        logits: logits,
        seqLen: encoded.inputIds.length,
        numLabels: _numLabels,
        tokenOffsets: encoded.offsets,
        originalText: text,
      );

      // Convert to ClinicalEntity
      return annotated.map(_toClinicalEntity).toList();
    } on Exception catch (e) {
      debugPrint('NER error: $e');
      return [];
    } finally {
      _isProcessing = false;
      notifyListeners();
    }
  }

  /// Convert lens AnnotatedEntity → sensorium ClinicalEntity.
  ClinicalEntity _toClinicalEntity(AnnotatedEntity ae) {
    // ae.type is e.g. "SYMPTOM", ae.subtype is e.g. "present"
    return ClinicalEntity(
      text: ae.text,
      type: ClinicalEntity.typeFromLabel(ae.type),
      assertion: ae.subtype,
      startOffset: ae.startChar,
      endOffset: ae.endChar,
    );
  }

  // Known assertions in the conversation NER label scheme.
  // Must check multi-word assertions first (ruled_out before out).
  static const _knownAssertions = [
    'ruled_out', // must be before single-word entries
    'present', 'absent', 'possible', 'historical',
    'hypothetical', 'family', 'working',
  ];

  /// Load BIO decoder from id2label.json + optional CRF transitions.
  BioDecoder _loadDecoder(String labelsPath, String crfPath) {
    final json =
        jsonDecode(File(labelsPath).readAsStringSync())
            as Map<String, dynamic>;
    final idToLabel = json.map(
      (k, v) => MapEntry(int.parse(k), v as String),
    );

    // Build labelToMdm map: "TYPE_assertion" → ("TYPE", "assertion")
    final labelToDisplay = <String, (String, String)>{};
    for (final label in idToLabel.values) {
      if (label == 'O' || label.startsWith('I-')) continue;
      if (!label.startsWith('B-')) continue;
      // e.g. "SYMPTOM_present" or "PROCEDURE_ruled_out"
      final bioType = label.substring(2);
      final parsed = _splitTypeAssertion(bioType);
      if (parsed != null) {
        labelToDisplay[bioType] = parsed;
      }
    }

    // Load CRF transition matrix if available
    List<List<double>>? transitions;
    List<double>? startTransitions;
    List<double>? endTransitions;

    final crfFile = File(crfPath);
    if (crfFile.existsSync()) {
      final crf =
          jsonDecode(crfFile.readAsStringSync())
              as Map<String, dynamic>;
      transitions = (crf['transitions'] as List)
          .map(
            (row) => (row as List)
                .map((v) => (v as num).toDouble())
                .toList(),
          )
          .toList();
      startTransitions =
          (crf['start_transitions'] as List)
              .map((v) => (v as num).toDouble())
              .toList();
      endTransitions =
          (crf['end_transitions'] as List)
              .map((v) => (v as num).toDouble())
              .toList();
      debugPrint(
        'CRF loaded: '
        '${transitions.length}x${transitions[0].length}'
        ' transitions',
      );
    }

    return BioDecoder(
      idToLabel: idToLabel,
      labelToMdm: labelToDisplay,
      crfTransitions: transitions,
      crfStartTransitions: startTransitions,
      crfEndTransitions: endTransitions,
    );
  }

  /// Split a BIO label like "PROCEDURE_ruled_out"
  /// into ("PROCEDURE", "ruled_out").
  /// Handles multi-word assertions (ruled_out)
  /// and multi-word types (FAMILY_HISTORY).
  static (String, String)? _splitTypeAssertion(String bioType) {
    for (final assertion in _knownAssertions) {
      if (bioType.endsWith('_$assertion')) {
        final type = bioType.substring(
          0,
          bioType.length - assertion.length - 1,
        );
        if (type.isNotEmpty) return (type, assertion);
      }
    }
    return null;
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
