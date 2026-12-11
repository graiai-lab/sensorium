import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/services/asr/conversation_asr_service.dart';
import 'package:sensorium/services/asr/isolated_offline_recognizer.dart';

/// ConversationAsrService.releaseModels frees the speech models before
/// Gemma works (Pixel 7, 2026-12-10). Stopping a recording commits its last
/// segment, which may still be decoding when Generate is pressed: release
/// must let it finish, or the note loses the last words.
void main() {
  late Directory dir;

  setUp(() => dir = Directory.systemTemp.createTempSync('release_test'));
  tearDown(() => dir.deleteSync(recursive: true));

  IsolatedOfflineRecognizer worker(String name, {int delayMs = 0}) =>
      IsolatedOfflineRecognizer(
        initPayload: FakeRecognizerInitPayload(
          echoPrefix: '$name:',
          delayMs: delayMs,
          disposeMarkerPath: '${dir.path}/$name',
          disposeDelayMs: 300,
        ),
        handleBuilder: buildFakeRecognizerHandle,
        displayName: name,
      );

  test(
    'a segment still decoding is finished, then every model is freed',
    () async {
      final parakeet = worker('parakeet', delayMs: 300);
      final medasr = worker('medasr', delayMs: 300);
      final qwen3 = worker('qwen3', delayMs: 300);
      await Future.wait([parakeet.spawn(), medasr.spawn(), qwen3.spawn()]);
      final service = ConversationAsrService()
        ..useWorkersForTest(parakeet: parakeet, medasr: medasr, qwen3: qwen3);
      addTearDown(service.dispose);

      final segment = service.processSegment(
        Float32List(1600),
        Duration.zero,
        const Duration(milliseconds: 100),
      );
      await service.releaseModels();

      // Checked the moment release returns: each model takes 300 ms to free.
      for (final name in ['parakeet', 'medasr', 'qwen3']) {
        expect(File('${dir.path}/$name').existsSync(), isTrue, reason: name);
      }
      expect(service.isInitialized, isFalse);
      expect((await segment).rawHypotheses, {
        'parakeet': 'parakeet:1600',
        'medasr': 'medasr:1600',
        'qwen3-asr': 'qwen3:1600',
      });
    },
  );
}
