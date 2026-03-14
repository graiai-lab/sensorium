import 'package:flutter/foundation.dart';
import 'package:lens/lens.dart';

import '../../models/mdm_result.dart';
import '../asr/model_paths.dart';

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

      // Use standard MDM label mapping (21 labels)
      _decoder = BioDecoder.mdm();

      _isInitialized = true;
      _statusMessage = 'Ready';
      notifyListeners();
      return true;
    } catch (e) {
      _statusMessage = 'Init failed: $e';
      notifyListeners();
      return false;
    }
  }

  /// Analyze a clinical note and return MDM billing level feedback.
  Future<MdmResult?> analyzeNote(String noteText) async {
    if (!_isInitialized || _ort == null || _tokenizer == null || _decoder == null) {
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
      final mdmEntities = annotated.map((ae) => MdmEntity(
        text: ae.text,
        type: MdmEntity.typeFromBioLabel('B-${ae.type}_${ae.subtype}'),
        startOffset: ae.startChar,
        endOffset: ae.endChar,
      )).toList();

      return MdmResult.fromEntities(mdmEntities);
    } catch (e) {
      debugPrint('MDM NER error: $e');
      return null;
    } finally {
      _isProcessing = false;
      notifyListeners();
    }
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
