import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/models/encounter.dart';
import 'package:sensorium/models/note_type.dart';
import 'package:sensorium/screens/encounter_screen.dart';
import 'package:sensorium/services/llm/model_manager.dart';

/// A model manager whose on-disk check takes a moment, like the real one,
/// and which records whether anyone read [status] before it finished.
///
/// That read is the defect this test exists for: the resume auto-start ran
/// on the first frame, read notDownloaded because the check was still in
/// flight, and abandoned the note (measured on the phone 2026-09-19,
/// PLAN.md 16.5f).
class _SlowModelManager extends ModelManager {
  bool checked = false;
  bool statusReadBeforeCheck = false;

  @override
  ModelStatus get status {
    if (!checked) statusReadBeforeCheck = true;
    return checked ? ModelStatus.downloaded : ModelStatus.notDownloaded;
  }

  @override
  Future<void> checkModelExists() async {
    await Future<void>.delayed(const Duration(milliseconds: 50));
    checked = true;
  }

  /// The real one downloads a 4 GB file. Never in a test.
  @override
  Future<void> downloadModel() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (call) async => '/tmp/claude-1000/encounter-screen-test',
        );
  });

  testWidgets('a resumed note waits for the model check before generating', (
    tester,
  ) async {
    final manager = _SlowModelManager();
    await tester.pumpWidget(
      MaterialApp(
        home: EncounterScreen(
          mode: EncounterMode.conversation,
          isDemo: true,
          initialTranscript: 'DOCTOR: hello',
          resumeNoteType: NoteType.outpatientFollowup,
          modelManagerOverride: manager,
        ),
      ),
    );
    // The first frame is where the auto-start fires; then past the check.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump();

    expect(manager.checked, isTrue, reason: 'the check should have run');
    expect(
      manager.statusReadBeforeCheck,
      isFalse,
      reason: 'generation started before the model check finished',
    );
    // Once it does start, generation needs the Gemma plugin, which a test
    // has no business loading. Drain whatever that threw.
    while (tester.takeException() != null) {}
  });
}
