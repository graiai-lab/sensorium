import 'package:flutter/material.dart';
import 'package:flutter_edge_ai/flutter_edge_ai.dart';
import 'package:flutter_edge_ai_litertlm/flutter_edge_ai_litertlm.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:sensorium/screens/asr_bench_screen.dart';
import 'package:sensorium/screens/cancel_probe_screen.dart';
import 'package:sensorium/screens/gemma_asr_test_screen.dart';
import 'package:sensorium/screens/gen_bench_screen.dart';
import 'package:sensorium/screens/harness_arm_screen.dart';
import 'package:sensorium/screens/home_screen.dart';
import 'package:sensorium/screens/section_probe_screen.dart';
import 'package:sensorium/screens/settings_screen.dart';
import 'package:sensorium/theme.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  try {
    sherpa.initBindings();
  } on Object catch (e) {
    debugPrint('sherpa_onnx init failed (non-fatal): $e');
  }

  try {
    // The engine is opt-in from flutter_gemma 1.x. Without it every
    // load of a .litertlm throws StateError: no engine can handle it.
    await FlutterEdgeAi.initialize(inferenceEngines: const [LiteRtLmEngine()]);
  } on Object catch (e) {
    debugPrint('FlutterGemma init failed (non-fatal): $e');
  }

  runApp(const SensoriumApp());
}

class SensoriumApp extends StatelessWidget {
  const SensoriumApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Sensorium',
      // Demo takes are filmed on a debug build, which keeps run-as for
      // pulling the encounter to check the note against its own
      // transcript; the DEBUG ribbon was in every frame of take12.
      debugShowCheckedModeBanner: false,
      // The note editor (flutter_quill) reads its strings from here.
      localizationsDelegates: const [FlutterQuillLocalizations.delegate],
      theme: sensoriumTheme(Brightness.light),
      darkTheme: sensoriumTheme(Brightness.dark),
      // Normally '/'. A dev build can open straight into a dev screen:
      //   flutter build apk --debug --dart-define=START_ROUTE=/harness-arm
      initialRoute: const String.fromEnvironment(
        'START_ROUTE',
        defaultValue: '/',
      ),
      routes: {
        '/': (_) => const HomeScreen(),
        '/settings': (_) => const SettingsScreen(),
        '/gemma-asr-test': (_) => const GemmaAsrTestScreen(),
        '/gen-bench': (_) => const GenBenchScreen(),
        // DEV-ONLY: generate the harness dev set on-device. Reached by
        // building with --dart-define=START_ROUTE=/harness-arm so the
        // run needs no UI driving at all.
        '/harness-arm': (_) => const HarnessArmScreen(),
        // One section at a time, minimal prompt. See
        // services/llm/section_probes.dart for why.
        '/section-probe': (_) => const SectionProbeScreen(),
        // What a conversation returns on the turn after a stop. See
        // screens/cancel_probe_screen.dart.
        '/cancel-probe': (_) => const CancelProbeScreen(),
        // Conversation ASR speed, memory and text on the phone. See
        // screens/asr_bench_screen.dart.
        '/asr-bench': (_) => const AsrBenchScreen(),
      },
    );
  }
}
