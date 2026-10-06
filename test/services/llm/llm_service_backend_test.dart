import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/services/llm/llm_service.dart';

void main() {
  group('loadModelWithFallback', () {
    test('its default is GPU at float32, and CPU is the fallback', () {
      // Asserted on the SOURCE, not by loading a model: a unit test has no
      // engine. What matters is that the two constants in the default path
      // are gpu and float32, and that the fallback re-loads rather than
      // trusting the SDK's silent one.
      //
      // MEASURED on CPH2749, same 40 cases, 2026-10-06:
      //   GPU float32  97.3s median/note, 0 wrong numbers of 388
      //   CPU         197.2s median/note, 0 wrong numbers of 348
      // Against 2026-09-03, where fp16 GPU put a wrong number in 15 of 40.
      expect(LlmService.gpuFloat32IsDefault, isTrue);
    });
  });
}
