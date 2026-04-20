import 'package:flutter/material.dart';
import 'package:flutter_gemma/flutter_gemma.dart';
import 'package:sensorium/screens/gemma_asr_test_screen.dart';
import 'package:sensorium/screens/home_screen.dart';
import 'package:sensorium/screens/settings_screen.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  try {
    sherpa.initBindings();
  } on Object catch (e) {
    debugPrint('sherpa_onnx init failed (non-fatal): $e');
  }

  try {
    await FlutterGemma.initialize();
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
      theme: ThemeData(
        colorSchemeSeed: Colors.teal,
        useMaterial3: true,
        brightness: Brightness.light,
      ),
      darkTheme: ThemeData(
        colorSchemeSeed: Colors.teal,
        useMaterial3: true,
        brightness: Brightness.dark,
      ),
      initialRoute: '/',
      routes: {
        '/': (_) => const HomeScreen(),
        '/settings': (_) => const SettingsScreen(),
        '/gemma-asr-test': (_) => const GemmaAsrTestScreen(),
      },
    );
  }
}
