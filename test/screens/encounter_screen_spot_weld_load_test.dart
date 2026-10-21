import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_edge_ai/flutter_edge_ai.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/models/encounter.dart';
import 'package:sensorium/screens/encounter_screen.dart';
import 'package:sensorium/services/llm/llm_service.dart';
import 'package:sensorium/services/llm/model_manager.dart';

/// Spot-weld must load the model before it generates.
///
/// `LlmService.generate` returns '' when `_model` is null
/// (llm_service.dart:466). SpotWeldService then reports isNoop and the user
/// is told "No changes were produced — try rephrasing", when the real cause
/// is that nothing was ever loaded. Edit note on a fresh app launch did
/// nothing at all. Found 2026-10-06 while setting up the 9.6 on-device
/// smoke test, which could not have passed.
class _ReadyModelManager extends ModelManager {
  @override
  ModelStatus get status => ModelStatus.downloaded;

  @override
  Future<void> checkModelExists() async {}

  /// The real one downloads a 4 GB file. Never in a test.
  @override
  Future<void> downloadModel() async {}
}

/// Records the load and answers generate() without any plugin.
class _RecordingLlmService extends LlmService {
  _RecordingLlmService(super.modelManager);

  int loads = 0;

  @override
  Future<bool> loadModelWithFallback() async {
    loads++;
    return true;
  }

  @override
  Future<bool> loadModel({
    PreferredBackend? backend,
    ActivationDataType? activationDataType,
  }) async {
    loads++;
    return true;
  }

  @override
  Future<String> generate(String prompt) async => 'edited note';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (call) async => '/tmp/claude-1000/encounter-spot-weld-test',
        );
  });

  testWidgets('Edit note loads the model before generating', (tester) async {
    final llm = _RecordingLlmService(_ReadyModelManager());
    await tester.pumpWidget(
      MaterialApp(
        home: EncounterScreen(
          mode: EncounterMode.conversation,
          isDemo: true,
          initialNote: '## Assessment and Plan\n* Continue miralax daily.',
          modelManagerOverride: _ReadyModelManager(),
          llmServiceOverride: llm,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Edit note'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'miralax to BID');
    await tester.tap(find.widgetWithText(FilledButton, 'Apply'));
    // Not pumpAndSettle: the review sheet that opens on success animates
    // and the progress indicator spins, so settling never completes.
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(
      llm.loads,
      greaterThan(0),
      reason:
          'spot-weld generated without ever loading the model; '
          'generate() would have returned the empty string',
    );
  });
}
