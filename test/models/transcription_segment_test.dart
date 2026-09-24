import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/models/transcription_segment.dart';

void main() {
  group('TranscriptionSegment rawHypotheses', () {
    test('round-trips per-model hypotheses through JSON', () {
      final segment =
          TranscriptionSegment(
              id: 'seg_0',
              startTime: Duration.zero,
              endTime: const Duration(seconds: 12),
            )
            ..rawHypotheses = {
              'parakeet': 'patient denies chest pain',
              'medasr': 'patient denies chest pane',
              'paraformer-en': 'patient denies chest pain',
            }
            ..setFusedText('patient denies chest pain', 0.85)
            ..finalize();

      final restored = TranscriptionSegment.fromJson(segment.toJson());

      expect(restored.rawHypotheses, hasLength(3));
      expect(restored.rawHypotheses['parakeet'], 'patient denies chest pain');
      expect(restored.rawHypotheses['medasr'], 'patient denies chest pane');
      expect(
        restored.rawHypotheses['paraformer-en'],
        'patient denies chest pain',
      );
      expect(restored.fusedText, 'patient denies chest pain');
    });

    test('tolerates old saves without rawHypotheses', () {
      final restored = TranscriptionSegment.fromJson({
        'id': 'seg_old',
        'startTime': 0,
        'endTime': 5000,
        'stream1Text': 'legacy text',
        'fusedText': 'legacy text',
      });

      expect(restored.rawHypotheses, isEmpty);
      expect(restored.fusedText, 'legacy text');
    });
  });
}
