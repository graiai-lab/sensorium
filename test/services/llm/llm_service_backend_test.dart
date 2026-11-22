import 'package:flutter_edge_ai/flutter_edge_ai.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/services/llm/llm_service.dart';

void main() {
  group('loadDefaultModel', () {
    test('loads on the CPU', () {
      // Asserted on the SOURCE, not by loading a model: a unit test has no
      // engine. What matters is the backend the app's load path asks for.
      //
      // MEASURED on CPH2749, flutter_edge_ai 2.6.0, 2026-11-21, one run each:
      //   VA follow-up 40:  CPU recall 0.848, GPU float32 0.842; invented or
      //                     wrong lines CPU 2, GPU about 10
      //   Admission 40:     CPU 0.882, GPU 0.888; invented denials CPU 6,
      //                     GPU 9 (flutter_gemma on GPU: 3)
      //   about 150 s a note on CPU, about 95 s on GPU
      // thalamus reports/engine_ab_edgeai26_cpu_verdicts_2026-11-21.md.
      expect(LlmService.defaultBackend, PreferredBackend.cpu);
    });
  });
}
