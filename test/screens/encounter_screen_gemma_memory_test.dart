import 'dart:async';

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

/// The conversation speech models and Gemma are never loaded side by side.
///
/// Kept beside Gemma, Parakeet unified + MedASR + Qwen3-ASR ran a Pixel 7
/// (8 GB) out of memory and swap: Android killed 54 processes and Gemma
/// wrote about 9x slower. Freed first, a follow-up note took 175 s
/// (2026-12-10, ossicles harness/phone/pixel7_note_*). Both places the
/// encounter starts Gemma, Generate and Edit note, are checked.
///
/// The other way round, Record after a note loaded the speech models beside
/// a Gemma holding 4.35 GB, and Android killed 49 processes in 3 s
/// (2026-12-12, ossicles harness/phone/pixel7_note_free_again_*). Record
/// closes Gemma first.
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
  Future<bool> initialize() async {
    events.add('load speech models');
    return true;
  }

  @override
  Future<void> releaseModels() async => events.add('release speech models');
}

class _RecordingLlm extends LlmService {
  _RecordingLlm(super.modelManager, this.events);
  final List<String> events;

  /// What unloadModel answers: false is a Gemma that is still writing.
  bool unloads = true;

  @override
  bool get isGenerating => !unloads;

  @override
  Future<bool> unloadModel() async {
    events.add('close Gemma');
    return unloads;
  }

  /// Makes the Gemma load throw, as a note that fails does.
  bool loadThrows = false;

  /// Holds the Gemma load until completed, as a load in progress does.
  Completer<void>? loading;

  @override
  Future<bool> loadDefaultModel() async {
    events.add('load Gemma');
    await loading?.future;
    if (loadThrows) throw Exception('the engine would not start');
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

  Future<void> pumpScreen(
    WidgetTester tester,
    List<String> events,
    _RecordingLlm llm, {
    String? initialTranscript,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: EncounterScreen(
          mode: EncounterMode.conversation,
          initialTranscript: initialTranscript,
          resumeNoteType: initialTranscript == null
              ? null
              : NoteType.outpatientFollowup,
          modelManagerOverride: llm.modelManager,
          llmServiceOverride: llm,
          conversationAsrOverride: _RecordingAsr(events),
        ),
      ),
    );
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> pressRecord(WidgetTester tester) async {
    await tester.tap(find.text('Rec'));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  testWidgets('Record closes Gemma before loading the speech models', (
    tester,
  ) async {
    final events = <String>[];
    final llm = _RecordingLlm(_ReadyModelManager(), events);
    await pumpScreen(tester, events, llm);
    events.clear();

    await pressRecord(tester);

    // The microphone needs a platform plugin a test does not have, so
    // recording itself then fails; the order before it is what is checked.
    expect(events.take(2), ['close Gemma', 'load speech models']);
  });

  testWidgets('Record loads nothing while Gemma is still writing', (
    tester,
  ) async {
    final events = <String>[];
    final llm = _RecordingLlm(_ReadyModelManager(), events)..unloads = false;
    await pumpScreen(tester, events, llm);
    events.clear();

    await pressRecord(tester);

    expect(events, ['close Gemma']);
    expect(
      find.text('Gemma is still writing. Record when it has finished.'),
      findsOneWidget,
    );
  });

  testWidgets('Record loads nothing while Gemma loads for a note', (
    tester,
  ) async {
    final events = <String>[];
    final llm = _RecordingLlm(_ReadyModelManager(), events)
      ..loading = Completer<void>();
    await pumpScreen(tester, events, llm, initialTranscript: 'DOCTOR: hello');
    expect(events.last, 'load Gemma');
    events.clear();

    await pressRecord(tester);

    expect(events, isEmpty);
    expect(
      find.text('Gemma is still writing. Record when it has finished.'),
      findsOneWidget,
    );
  });

  testWidgets('after a note fails, Record still records', (tester) async {
    final events = <String>[];
    final llm = _RecordingLlm(_ReadyModelManager(), events)..loadThrows = true;
    await pumpScreen(tester, events, llm, initialTranscript: 'DOCTOR: hello');
    expect(
      find.text('Note failed: Exception: the engine would not start'),
      findsOneWidget,
    );
    events.clear();

    await pressRecord(tester);

    expect(events.take(2), ['close Gemma', 'load speech models']);
  });
}
