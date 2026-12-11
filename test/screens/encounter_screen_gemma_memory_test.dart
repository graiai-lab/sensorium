import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_edge_ai/flutter_edge_ai.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/models/encounter.dart';
import 'package:sensorium/models/note_type.dart';
import 'package:sensorium/screens/encounter_screen.dart';
import 'package:sensorium/services/asr/conversation_asr_service.dart';
import 'package:sensorium/services/llm/llm_service.dart';
import 'package:sensorium/services/llm/model_manager.dart';

/// The conversation speech models are freed before Gemma loads.
///
/// Kept beside Gemma, Parakeet unified + MedASR + Qwen3-ASR ran a Pixel 7
/// (8 GB) out of memory and swap: Android killed 54 processes and Gemma
/// wrote about 9x slower. Freed first, a follow-up note took 175 s
/// (2026-12-10, ossicles harness/phone/pixel7_note_*). Both places the
/// encounter starts Gemma, Generate and Edit note, are checked.
class _ReadyModelManager extends ModelManager {
  @override
  ModelStatus get status => ModelStatus.downloaded;

  @override
  Future<void> checkModelExists() async {}

  /// The real one downloads a 4 GB file. Never in a test.
  @override
  Future<void> downloadModel() async {}
}

class _RecordingAsr extends ConversationAsrService {
  _RecordingAsr(this.events);
  final List<String> events;

  @override
  Future<bool> initialize() async => true;

  @override
  Future<void> releaseModels() async => events.add('release speech models');
}

class _RecordingLlm extends LlmService {
  _RecordingLlm(super.modelManager, this.events);
  final List<String> events;

  @override
  Future<bool> loadDefaultModel() async {
    events.add('load Gemma');
    return true;
  }

  @override
  Future<bool> loadModel({
    PreferredBackend? backend,
    ActivationDataType? activationDataType,
  }) async {
    events.add('load Gemma');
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
          (call) async => '/tmp/claude-1000/encounter-gemma-memory-test',
        );
  });

  testWidgets('Generate frees the speech models before loading Gemma', (
    tester,
  ) async {
    final events = <String>[];
    final manager = _ReadyModelManager();
    await tester.pumpWidget(
      MaterialApp(
        home: EncounterScreen(
          mode: EncounterMode.conversation,
          isDemo: true,
          initialTranscript: 'DOCTOR: hello',
          resumeNoteType: NoteType.outpatientFollowup,
          modelManagerOverride: manager,
          llmServiceOverride: _RecordingLlm(manager, events),
          conversationAsrOverride: _RecordingAsr(events),
        ),
      ),
    );
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    // Writing the note needs the Gemma plugin, which a test does not load.
    while (tester.takeException() != null) {}

    expect(events.take(2), ['release speech models', 'load Gemma']);
  });

  testWidgets('Edit note frees the speech models before loading Gemma', (
    tester,
  ) async {
    final events = <String>[];
    final manager = _ReadyModelManager();
    await tester.pumpWidget(
      MaterialApp(
        home: EncounterScreen(
          mode: EncounterMode.conversation,
          isDemo: true,
          initialNote: '## Assessment and Plan\n* Continue miralax daily.',
          modelManagerOverride: manager,
          llmServiceOverride: _RecordingLlm(manager, events),
          conversationAsrOverride: _RecordingAsr(events),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Edit note'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'miralax to BID');
    await tester.tap(find.widgetWithText(FilledButton, 'Apply'));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(events.take(2), ['release speech models', 'load Gemma']);
  });
}
