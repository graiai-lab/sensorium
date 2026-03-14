import 'package:flutter/material.dart';
import 'package:flutter_gemma/flutter_gemma.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;
import 'screens/home_screen.dart';
import 'screens/settings_screen.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  try {
    sherpa.initBindings();
  } catch (e) {
    debugPrint('sherpa_onnx init failed (non-fatal): $e');
  }

  try {
    await FlutterGemma.initialize();
  } catch (e) {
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
      },
    );
  }
}
