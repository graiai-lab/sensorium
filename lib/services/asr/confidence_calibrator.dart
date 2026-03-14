import 'dart:math';

/// Calibrates raw confidence scores from ASR models to improve reliability.
/// Uses temperature scaling and isotonic regression techniques.
class ConfidenceCalibrator {
  static const double defaultStreamingTemperature = 2.3;
  static const double defaultBatchTemperature = 1.5;
  static const double entropyThreshold = 2.5;
  static const double tsallisAlpha = 0.333;

  final double streamingTemp;
  final double batchTemp;

  final List<_CalibrationBin> _calibrationBins = [];

  ConfidenceCalibrator({
    this.streamingTemp = defaultStreamingTemperature,
    this.batchTemp = defaultBatchTemperature,
  }) {
    _initializeCalibrationBins();
  }

  void _initializeCalibrationBins() {
    _calibrationBins.addAll([
      _CalibrationBin(0.0, 0.1, 0.05),
      _CalibrationBin(0.1, 0.2, 0.12),
      _CalibrationBin(0.2, 0.3, 0.22),
      _CalibrationBin(0.3, 0.4, 0.31),
      _CalibrationBin(0.4, 0.5, 0.42),
      _CalibrationBin(0.5, 0.6, 0.54),
      _CalibrationBin(0.6, 0.7, 0.67),
      _CalibrationBin(0.7, 0.8, 0.78),
      _CalibrationBin(0.8, 0.9, 0.86),
      _CalibrationBin(0.9, 1.0, 0.94),
    ]);
  }

  List<double> calibrateBatchConfidences(List<double> rawScores) {
    return rawScores
        .map((score) => _calibrateScore(score, batchTemp))
        .toList();
  }

  double _calibrateScore(double rawScore, double temperature) {
    rawScore = rawScore.clamp(0.0, 1.0);
    double scaledScore = _temperatureScale(rawScore, temperature);
    scaledScore = _isotonicCalibration(scaledScore);
    return scaledScore.clamp(0.0, 1.0);
  }

  double _temperatureScale(double score, double temperature) {
    if (score <= 0.0 || score >= 1.0) return score;
    final logit = log(score / (1 - score));
    final scaledLogit = logit / temperature;
    return 1.0 / (1.0 + exp(-scaledLogit));
  }

  double _isotonicCalibration(double score) {
    for (final bin in _calibrationBins) {
      if (score >= bin.minScore && score < bin.maxScore) {
        return bin.calibratedValue;
      }
    }
    return score;
  }

  double calculateTsallisEntropy(List<double> probabilities) {
    if (probabilities.isEmpty) return 0.0;
    double sum = 0.0;
    for (final p in probabilities) {
      if (p > 0) {
        sum += pow(p, tsallisAlpha).toDouble();
      }
    }
    return (1.0 - sum) / (tsallisAlpha - 1.0);
  }

  bool isPotentialHallucination(List<double> wordConfidences) {
    if (wordConfidences.isEmpty) return false;

    final entropy = calculateTsallisEntropy(wordConfidences);
    final avgConfidence =
        wordConfidences.reduce((a, b) => a + b) / wordConfidences.length;
    final allHighConfidence = wordConfidences.every((c) => c > 0.9);

    int indicatorCount = 0;

    if (entropy > entropyThreshold) indicatorCount++;
    if (entropy < 0.05 && avgConfidence > 0.85) indicatorCount++;
    if (allHighConfidence && avgConfidence > 0.85) indicatorCount++;

    return indicatorCount >= 2;
  }

  double aggregateConfidences(List<double> wordConfidences) {
    if (wordConfidences.isEmpty) return 0.0;
    final minConfidence = wordConfidences.reduce((a, b) => a < b ? a : b);
    final avgConfidence =
        wordConfidences.reduce((a, b) => a + b) / wordConfidences.length;
    return (minConfidence * 0.7 + avgConfidence * 0.3).clamp(0.0, 1.0);
  }
}

class _CalibrationBin {
  final double minScore;
  final double maxScore;
  final double calibratedValue;
  _CalibrationBin(this.minScore, this.maxScore, this.calibratedValue);
}
