import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_edge_ai/flutter_edge_ai.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/models/encounter.dart';
import 'package:sensorium/models/note_type.dart';
import 'package:sensorium/screens/encounter_screen.dart';
import 'package:sensorium/services/asr/conversation_asr_service.dart';
import 'package:sensorium/services/audio/audio_capture_service.dart';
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
/// closes Gemma first, and Generate and Edit note wait until the recording
/// is stopped.
///
/// Sim mode keeps whisper (1.65 GB) and Gemma apart the same way (SPEC
/// "Memory choreography (sim mode)"): Record and Import close Gemma first,
/// and Feedback waits for the transcript.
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

  /// Holds the load until completed, as a load in progress does.
  Completer<void>? loading;

  @override
  Future<bool> initialize() async {
    events.add('load speech models');
    await loading?.future;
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

  /// Holds the close until completed, as a close in progress does.
  Completer<void>? closing;

  @override
  Future<bool> unloadModel() async {
    events.add('close Gemma');
    await closing?.future;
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

/// The microphone, without one: recording starts and stops, and a sim
/// recording holds no audio.
class _RecordingCapture extends AudioCaptureService {
  _RecordingCapture(this.events);
  final List<String> events;

  @override
  Future<void> startRecording(EncounterMode mode) async =>
      events.add('start microphone');

  @override
  Future<void> stopRecording() async => events.add('stop microphone');

  @override
  Float32List? takeSimRecording() => null;
}

/// The file picker, without a dialog: it records the pick and answers no
/// file, after [picking] completes if one is set.
class _RecordingPicker extends FilePicker {
  _RecordingPicker(this.events);
  final List<String> events;
  Completer<void>? picking;

  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    void Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = true,
    int compressionQuality = 30,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async {
    events.add('pick file');
    await picking?.future;
    return null;
  }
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
    String? initialNote,
    _RecordingAsr? asr,
    AudioCaptureService? capture,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: EncounterScreen(
          mode: EncounterMode.conversation,
          initialTranscript: initialTranscript,
          initialNote: initialNote,
          resumeNoteType: initialTranscript == null
              ? null
              : NoteType.outpatientFollowup,
          initialNoteType: NoteType.outpatientFollowup,
          modelManagerOverride: llm.modelManager,
          llmServiceOverride: llm,
          conversationAsrOverride: asr ?? _RecordingAsr(events),
          audioCaptureOverride: capture,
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

  group('while a conversation records', () {
    const stopToWrite = 'Stop recording before writing the note.';
    const stopToEdit = 'Stop recording before editing the note.';
    const note = '## Assessment and Plan\n* Continue miralax daily.';

    Future<void> tapAndPump(WidgetTester tester, Finder button) async {
      await tester.tap(button);
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    testWidgets('Generate waits until the recording is stopped', (
      tester,
    ) async {
      final events = <String>[];
      final llm = _RecordingLlm(_ReadyModelManager(), events);
      await pumpScreen(
        tester,
        events,
        llm,
        capture: _RecordingCapture(events),
      );
      events.clear();
      await pressRecord(tester);
      expect(events, ['close Gemma', 'load speech models', 'start microphone']);
      events.clear();

      await tapAndPump(tester, find.byTooltip('Generate'));

      expect(events, isEmpty);
      expect(find.text(stopToWrite), findsOneWidget);

      await tapAndPump(tester, find.text('Stop'));
      await tester.pump(const Duration(seconds: 5));
      await tapAndPump(tester, find.byTooltip('Generate'));
      // Writing the note needs the Gemma plugin, which a test does not load.
      while (tester.takeException() != null) {}

      expect(events.take(3), [
        'stop microphone',
        'release speech models',
        'load Gemma',
      ]);
    });

    testWidgets('Generate waits while Record loads the speech models', (
      tester,
    ) async {
      final events = <String>[];
      final llm = _RecordingLlm(_ReadyModelManager(), events);
      final asr = _RecordingAsr(events)..loading = Completer<void>();
      await pumpScreen(tester, events, llm, asr: asr);
      events.clear();
      await pressRecord(tester);

      await tapAndPump(tester, find.byTooltip('Generate'));

      expect(events, ['close Gemma', 'load speech models']);
      expect(find.text(stopToWrite), findsOneWidget);
    });

    testWidgets('Edit note waits until the recording is stopped', (
      tester,
    ) async {
      final events = <String>[];
      final llm = _RecordingLlm(_ReadyModelManager(), events);
      await pumpScreen(
        tester,
        events,
        llm,
        initialNote: note,
        capture: _RecordingCapture(events),
      );
      await pressRecord(tester);
      events.clear();

      await tapAndPump(tester, find.byTooltip('Edit note'));

      expect(find.text('Dictate changes'), findsNothing);
      expect(find.text(stopToEdit), findsOneWidget);
      expect(events, isEmpty);
    });

    testWidgets('Edit note waits while Record loads the speech models', (
      tester,
    ) async {
      final events = <String>[];
      final llm = _RecordingLlm(_ReadyModelManager(), events);
      final asr = _RecordingAsr(events)..loading = Completer<void>();
      await pumpScreen(tester, events, llm, initialNote: note, asr: asr);
      await pressRecord(tester);

      await tapAndPump(tester, find.byTooltip('Edit note'));

      expect(find.text('Dictate changes'), findsNothing);
      expect(find.text(stopToEdit), findsOneWidget);
    });
  });

  group('sim mode', () {
    const stillWriting = 'Gemma is still writing. Record when it has finished.';
    const waitForTranscript =
        'Wait for the transcript before asking for feedback.';

    Future<void> pumpSim(
      WidgetTester tester,
      List<String> events,
      _RecordingLlm llm, {
      AudioCaptureService? capture,
    }) async {
      FilePicker.platform = _RecordingPicker(events);
      await tester.pumpWidget(
        MaterialApp(
          home: EncounterScreen(
            mode: EncounterMode.sim,
            initialSimTranscript: '[00:00] Start compressions.',
            modelManagerOverride: llm.modelManager,
            llmServiceOverride: llm,
            conversationAsrOverride: _RecordingAsr(events),
            audioCaptureOverride: capture,
          ),
        ),
      );
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      events.clear();
    }

    Future<void> tapAndPump(WidgetTester tester, Finder button) async {
      await tester.tap(button);
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    final feedback = find.byTooltip('Feedback');
    final import = find.byTooltip('Import WAV');

    testWidgets('Record closes Gemma first', (tester) async {
      final events = <String>[];
      final llm = _RecordingLlm(_ReadyModelManager(), events);
      await pumpSim(tester, events, llm);

      await pressRecord(tester);

      // Looking for whisper on disk does not finish under a test's clock;
      // that Gemma closed first is what is checked.
      expect(events, ['close Gemma']);
    });

    testWidgets('Record closes nothing while Gemma writes the debrief', (
      tester,
    ) async {
      final events = <String>[];
      final llm = _RecordingLlm(_ReadyModelManager(), events)
        ..loading = Completer<void>();
      await pumpSim(tester, events, llm);
      await tapAndPump(tester, feedback);
      expect(events, ['load Gemma']);
      events.clear();

      await pressRecord(tester);

      expect(events, isEmpty);
      expect(find.text(stillWriting), findsOneWidget);
    });

    testWidgets('Import closes Gemma before the file is picked', (
      tester,
    ) async {
      final events = <String>[];
      final llm = _RecordingLlm(_ReadyModelManager(), events);
      await pumpSim(tester, events, llm);

      await tapAndPump(tester, import);

      expect(events, ['close Gemma', 'pick file']);
    });

    testWidgets('Import picks nothing while Gemma writes the debrief', (
      tester,
    ) async {
      final events = <String>[];
      final llm = _RecordingLlm(_ReadyModelManager(), events)
        ..loading = Completer<void>();
      await pumpSim(tester, events, llm);
      await tapAndPump(tester, feedback);
      events.clear();

      await tapAndPump(tester, import);

      expect(events, isEmpty);
      expect(
        find.text('Gemma is still writing. Import when it has finished.'),
        findsOneWidget,
      );
    });

    testWidgets('Feedback waits while Record closes Gemma', (tester) async {
      final events = <String>[];
      final llm = _RecordingLlm(_ReadyModelManager(), events)
        ..closing = Completer<void>();
      await pumpSim(tester, events, llm);
      await pressRecord(tester);

      await tapAndPump(tester, feedback);

      expect(events, ['close Gemma']);
      expect(find.text(waitForTranscript), findsOneWidget);
    });

    testWidgets('Feedback waits while Import closes Gemma', (tester) async {
      final events = <String>[];
      final llm = _RecordingLlm(_ReadyModelManager(), events)
        ..closing = Completer<void>();
      await pumpSim(tester, events, llm);
      await tapAndPump(tester, import);

      await tapAndPump(tester, feedback);

      expect(events, ['close Gemma']);
      expect(find.text(waitForTranscript), findsOneWidget);
    });

    testWidgets('Feedback waits while Import picks the file', (tester) async {
      final events = <String>[];
      final llm = _RecordingLlm(_ReadyModelManager(), events);
      await pumpSim(tester, events, llm);
      final picker = FilePicker.platform as _RecordingPicker
        ..picking = Completer<void>();
      await tapAndPump(tester, import);

      await tapAndPump(tester, feedback);

      expect(events, ['close Gemma', 'pick file']);
      expect(find.text(waitForTranscript), findsOneWidget);

      // No file chosen: the import is over, and Feedback goes ahead.
      picker.picking!.complete();
      await tester.pump(const Duration(seconds: 5));
      await tapAndPump(tester, feedback);
      expect(events.last, 'load Gemma');
    });

    testWidgets('Feedback goes ahead after Record fails to start', (
      tester,
    ) async {
      final events = <String>[];
      final llm = _RecordingLlm(_ReadyModelManager(), events)..unloads = false;
      await pumpSim(tester, events, llm);
      await pressRecord(tester);
      expect(find.text(stillWriting), findsOneWidget);
      llm.unloads = true;

      await tapAndPump(tester, feedback);

      expect(events, ['close Gemma', 'load Gemma']);
    });

    testWidgets('a second Rec press while the first starts is ignored', (
      tester,
    ) async {
      final events = <String>[];
      final llm = _RecordingLlm(_ReadyModelManager(), events)
        ..closing = Completer<void>();
      await pumpSim(tester, events, llm);

      await pressRecord(tester);
      await pressRecord(tester);

      expect(events, ['close Gemma']);
    });

    testWidgets('after a debrief fails, Record still records', (tester) async {
      final events = <String>[];
      final llm = _RecordingLlm(_ReadyModelManager(), events)
        ..loadThrows = true;
      await pumpSim(tester, events, llm);
      await tapAndPump(tester, feedback);
      expect(
        find.text(
          'Feedback generation failed: Exception: the engine would not start',
        ),
        findsOneWidget,
      );
      events.clear();

      await pressRecord(tester);

      expect(events, ['close Gemma']);
    });

    // Last in the file: the whisper path it sets up is remembered.
    testWidgets('Feedback goes ahead after a recording that held no audio', (
      tester,
    ) async {
      // Whisper "installed": an empty file where the app looks for it, made
      // before the screen reads the disk, which a test's clock cannot wait
      // on.
      final root = Directory('/tmp/claude-1000/encounter-gemma-memory-test');
      File(
        '${root.path}/models/ggml-large-v3-q8_0.bin',
      ).createSync(recursive: true);
      addTearDown(() => root.deleteSync(recursive: true));
      final events = <String>[];
      final llm = _RecordingLlm(_ReadyModelManager(), events);
      await pumpSim(tester, events, llm, capture: _RecordingCapture(events));
      await pressRecord(tester);
      expect(events, ['close Gemma', 'start microphone']);

      await tapAndPump(tester, find.text('Stop'));
      await tapAndPump(tester, feedback);

      expect(events, [
        'close Gemma',
        'start microphone',
        'stop microphone',
        'load Gemma',
      ]);
    });
  });
}
