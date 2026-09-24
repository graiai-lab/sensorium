import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/services/asr/conversation_asr_service.dart';
import 'package:sensorium/services/asr/dictation_asr_service.dart';

/// A failed init must not be remembered as the answer.
///
/// Both services memoize the in-flight future so parallel callers share one
/// model load (Parakeet's encoder is ~650MB and loading it twice leaks
/// recognizers). If a FAILED attempt stays in that memo, every later call
/// gets the failure back without trying again and the service is dead for
/// the life of the process, with the model files sitting right there.
///
/// Both services clear the memo in their catch. Neither had a test saying
/// so, and the two catches are separate copies, so one could lose the line
/// without the other noticing (call census, 2026-09-22: `_initializeOnce`
/// declared in two files).
///
/// Observed without reaching inside: `initialize()` returns the memoized
/// future, so a second call after a failure must hand back a DIFFERENT
/// future. If the memo were kept it would be the identical object.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;

  setUp(() {
    // An empty documents directory: no model files, so init fails the way
    // a fresh install does before the download finishes.
    tmp = Directory.systemTemp.createTempSync('init_retry_test');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (call) async => call.method == 'getApplicationDocumentsDirectory'
              ? tmp.path
              : null,
        );
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  test('dictation ASR tries again after a failed init', () async {
    final service = DictationAsrService();
    addTearDown(service.dispose);

    final first = service.initialize();
    expect(await first, isFalse, reason: 'no model files in a temp dir');

    final second = service.initialize();
    expect(
      identical(first, second),
      isFalse,
      reason: 'the failed future was kept, so the service can never recover',
    );
    expect(await second, isFalse);
  });

  test('conversation ASR tries again after a failed init', () async {
    final service = ConversationAsrService();
    addTearDown(service.dispose);

    final first = service.initialize();
    expect(await first, isFalse, reason: 'no model files in a temp dir');

    final second = service.initialize();
    expect(
      identical(first, second),
      isFalse,
      reason: 'the failed future was kept, so the service can never recover',
    );
    expect(await second, isFalse);
  });
}
