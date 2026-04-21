import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/services/asr/dictation_asr_service.dart';

/// Tests for [DictationAsrService] that don't require the MedASR model
/// to be loaded. These cover the preview-path early-returns, stream
/// plumbing, and clearPreview semantics. Full decode behavior is
/// covered by Phase 4 on-device validation.
void main() {
  group('DictationAsrService partial hypotheses', () {
    late DictationAsrService service;

    setUp(() {
      service = DictationAsrService();
    });

    tearDown(() {
      service.dispose();
    });

    test('partialTextStream is a broadcast stream', () async {
      // Two subscribers attach to the stream without error.
      final sub1 = service.partialTextStream.listen((_) {});
      final sub2 = service.partialTextStream.listen((_) {});
      await sub1.cancel();
      await sub2.cancel();
    });

    test('processPreview on uninitialized service is a no-op', () async {
      final received = <String>[];
      final sub = service.partialTextStream.listen(received.add);

      // 1 second of silence at 16kHz — well above _minSamples.
      final samples = Float32List(16000);
      await service.processPreview(samples);

      await Future<void>.delayed(Duration.zero);
      expect(received, isEmpty);
      await sub.cancel();
    });

    test(
      'processPreview is a no-op for samples below the 0.5s floor',
      () async {
        final received = <String>[];
        final sub = service.partialTextStream.listen(received.add);

        // 0.25s — below the 8000-sample encoder minimum.
        final samples = Float32List(4000);
        await service.processPreview(samples);

        await Future<void>.delayed(Duration.zero);
        expect(received, isEmpty);
        await sub.cancel();
      },
    );

    test('clearPreview emits an empty string to subscribers', () async {
      final received = <String>[];
      final sub = service.partialTextStream.listen(received.add);

      service.clearPreview();
      await Future<void>.delayed(Duration.zero);

      expect(received, ['']);
      await sub.cancel();
    });

    test('clearPreview is idempotent', () async {
      final received = <String>[];
      final sub = service.partialTextStream.listen(received.add);

      service
        ..clearPreview()
        ..clearPreview()
        ..clearPreview();
      await Future<void>.delayed(Duration.zero);

      expect(received, ['', '', '']);
      await sub.cancel();
    });

    test('clearPreview does not throw after dispose', () async {
      // Should not throw, even though the underlying controller is closed.
      DictationAsrService()
        ..dispose()
        ..clearPreview();
    });

    test('currentText is not affected by preview calls', () async {
      expect(service.currentText, isEmpty);
      final samples = Float32List(16000);
      await service.processPreview(samples);
      expect(service.currentText, isEmpty);
    });
  });
}
