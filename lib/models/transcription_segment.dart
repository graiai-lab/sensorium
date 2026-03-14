import 'package:flutter/foundation.dart';

/// Represents a segment of transcribed audio with dual-stream processing
class TranscriptionSegment {
  final String id;
  final DateTime timestamp;
  final Duration startTime;
  final Duration endTime;

  // Raw outputs from both streams
  String _stream1Text;
  String _stream2Text;

  // Confidence scores
  List<double> _stream1Confidences;
  List<double> _stream2Confidences;

  // Fused result
  String _fusedText;
  bool _isFusionComplete;

  // Processing flags
  bool _isStream1Complete;
  bool _isStream2Complete;
  bool _isFinalized;
  bool _hasSafetyWarning;

  // Quality metrics
  double _fusionConfidence;
  bool _isPotentialHallucination;

  // Medical processing flags
  bool _hasMedicalTerms;
  bool _hasDosageInfo;
  bool _hasHighAlertMedication;

  TranscriptionSegment({
    String? id,
    required this.startTime,
    required this.endTime,
    String? initialText,
  })  : id = id ?? _generateId(),
        timestamp = DateTime.now(),
        _stream1Text = initialText ?? '',
        _stream2Text = '',
        _fusedText = '',
        _stream1Confidences = [],
        _stream2Confidences = [],
        _isFusionComplete = false,
        _isStream1Complete = false,
        _isStream2Complete = false,
        _isFinalized = false,
        _hasSafetyWarning = false,
        _fusionConfidence = 0.0,
        _isPotentialHallucination = false,
        _hasMedicalTerms = false,
        _hasDosageInfo = false,
        _hasHighAlertMedication = false;

  // Getters
  String get stream1Text => _stream1Text;
  String get stream2Text => _stream2Text;
  String get fusedText => _fusedText;
  String get displayText => _isFusionComplete ? _fusedText : _stream1Text;

  bool get isComplete => _isStream1Complete && _isStream2Complete;
  bool get isFusionComplete => _isFusionComplete;
  bool get isFinalized => _isFinalized;
  bool get hasSafetyWarning => _hasSafetyWarning;
  bool get isPotentialHallucination => _isPotentialHallucination;

  double get confidence => _fusionConfidence;
  Duration get duration => endTime - startTime;

  List<double> get stream1Confidences => List.unmodifiable(_stream1Confidences);
  List<double> get stream2Confidences => List.unmodifiable(_stream2Confidences);

  bool get hasMedicalContent =>
      _hasMedicalTerms || _hasDosageInfo || _hasHighAlertMedication;

  void updateFromStream1(String text, {List<double>? confidences}) {
    if (_isFinalized) {
      debugPrint('Warning: Attempting to update finalized segment $id');
      return;
    }

    _stream1Text = text;
    if (confidences != null) {
      _stream1Confidences = List.from(confidences);
    }

    _analyzeMedicalContent(text);
  }

  void completeStream1() {
    _isStream1Complete = true;
  }

  void updateFromStream2(String text, {List<double>? confidences}) {
    if (_isFinalized) {
      debugPrint('Warning: Attempting to update finalized segment $id');
      return;
    }

    if (_isStream2Complete && _stream2Text == text) {
      debugPrint('Duplicate stream2 update ignored for segment $id');
      return;
    }

    _stream2Text = text;
    if (confidences != null) {
      _stream2Confidences = List.from(confidences);
    }

    _analyzeMedicalContent(text);
    _isStream2Complete = true;
  }

  void setFusedText(String fusedText, double confidence) {
    if (_isFinalized) {
      debugPrint('Warning: Attempting to set fused text on finalized segment $id');
      return;
    }

    _fusedText = fusedText;
    _fusionConfidence = confidence;
    _isFusionComplete = true;

    _analyzeMedicalContent(fusedText);
    _checkSafetyIssues(fusedText);
  }

  void finalize() {
    _isFinalized = true;
    if (!_isStream2Complete && _isStream1Complete) {
      _fusedText = _stream1Text;
      _isFusionComplete = true;
    }
  }

  void _analyzeMedicalContent(String text) {
    final lowerText = text.toLowerCase();

    final medicalTermPatterns = [
      r'\b(diagnosis|prognosis|symptom|syndrome|chronic|acute)\b',
      r'\b(hypertension|diabetes|pneumonia|asthma|bronchitis)\b',
      r'\b(anterior|posterior|lateral|medial|proximal|distal)\b',
      r'\b(bilateral|unilateral|superior|inferior)\b',
    ];

    for (final pattern in medicalTermPatterns) {
      if (RegExp(pattern).hasMatch(lowerText)) {
        _hasMedicalTerms = true;
        break;
      }
    }

    if (RegExp(r'\d+\.?\d*\s*(mg|mcg|ml|cc|units?|IU|mEq|g|kg|L)')
        .hasMatch(text)) {
      _hasDosageInfo = true;
    }

    final highAlertMeds = [
      'insulin', 'heparin', 'warfarin', 'morphine', 'fentanyl',
      'oxycodone', 'hydromorphone', 'chemotherapy', 'potassium', 'epinephrine',
    ];

    for (final med in highAlertMeds) {
      if (lowerText.contains(med)) {
        _hasHighAlertMedication = true;
        _hasSafetyWarning = true;
        break;
      }
    }
  }

  void _checkSafetyIssues(String text) {
    final lowerText = text.toLowerCase();

    if (lowerText.contains('allerg')) {
      _hasSafetyWarning = true;
    }

    final criticalPatterns = [
      r'critical', r'emergency', r'urgent', r'stat',
      r'immediately', r'life.?threatening',
    ];

    for (final pattern in criticalPatterns) {
      if (RegExp(pattern, caseSensitive: false).hasMatch(text)) {
        _hasSafetyWarning = true;
        break;
      }
    }
  }

  void setHallucinationFlag(bool isHallucination) {
    _isPotentialHallucination = isHallucination;
    if (isHallucination) _hasSafetyWarning = true;
  }

  void setSafetyWarning(bool hasWarning) {
    _hasSafetyWarning = hasWarning;
  }

  static String _generateId() {
    return '${DateTime.now().millisecondsSinceEpoch}_${_randomString(6)}';
  }

  static String _randomString(int length) {
    const chars = 'abcdefghijklmnopqrstuvwxyz0123456789';
    final random = DateTime.now().millisecondsSinceEpoch;
    String result = '';
    for (int i = 0; i < length; i++) {
      result += chars[(random + i) % chars.length];
    }
    return result;
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'timestamp': timestamp.toIso8601String(),
        'startTime': startTime.inMilliseconds,
        'endTime': endTime.inMilliseconds,
        'stream1Text': _stream1Text,
        'stream2Text': _stream2Text,
        'fusedText': _fusedText,
        'confidence': _fusionConfidence,
        'isComplete': isComplete,
        'isFusionComplete': _isFusionComplete,
        'isFinalized': _isFinalized,
        'hasSafetyWarning': _hasSafetyWarning,
        'isPotentialHallucination': _isPotentialHallucination,
      };

  factory TranscriptionSegment.fromJson(Map<String, dynamic> json) {
    final segment = TranscriptionSegment(
      id: json['id'],
      startTime: Duration(milliseconds: json['startTime']),
      endTime: Duration(milliseconds: json['endTime']),
      initialText: json['fusedText'] ?? json['stream1Text'],
    );

    segment._stream1Text = json['stream1Text'] ?? '';
    segment._stream2Text = json['stream2Text'] ?? '';
    segment._fusedText = json['fusedText'] ?? '';
    segment._fusionConfidence = (json['confidence'] ?? 0.0).toDouble();
    segment._isStream1Complete = json['isComplete'] ?? false;
    segment._isStream2Complete = json['isComplete'] ?? false;
    segment._isFusionComplete = json['isFusionComplete'] ?? false;
    segment._isFinalized = json['isFinalized'] ?? false;
    segment._hasSafetyWarning = json['hasSafetyWarning'] ?? false;
    segment._isPotentialHallucination =
        json['isPotentialHallucination'] ?? false;

    return segment;
  }

  @override
  String toString() {
    return 'TranscriptionSegment('
        'id: $id, '
        'duration: ${duration.inSeconds}s, '
        'complete: $isComplete, '
        'fusion: $_isFusionComplete, '
        'confidence: ${(_fusionConfidence * 100).toStringAsFixed(1)}%)';
  }
}
