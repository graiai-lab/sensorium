import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/models/pipeline_capture.dart';
import 'package:sensorium/services/asr/isolated_whisper_transcriber.dart';
import 'package:sensorium/services/asr/sim_asr_service.dart';

void main() {
  Float32List audioSeconds(double s) => Float32List((s * 16000).round());

  Future<List<double>> allSpeech(Float32List audio) async =>
      List.filled((audio.length + 511) ~/ 512, 0.9);

  Future<List<double>> allSilence(Float32List audio) async =>
      List.filled((audio.length + 511) ~/ 512, 0.05);

  SimAsrService service({
    Future<List<double>> Function(Float32List)? probsFn,
    List<String> segmentTexts = const ['seg one', 'seg two'],
  }) => SimAsrService(
    probsFn: probsFn ?? allSpeech,
    modelPathProvider: () async => '/fake/model.bin',
    transcriberFactory: (payload) => IsolatedWhisperTranscriber(
      initPayload: FakeWhisperInitPayload(segmentTexts: segmentTexts),
      handleBuilder: buildFakeWhisperHandle,
      cancelNative: (_) {},
    ),
  );

  group('SimAsrService', () {
    test('happy path: compact → transcribe → done with capture', () async {
      final s = service();
      final captures = <SimTranscriptionCapture>[];
      s.onCaptured = captures.add;

      final statuses = <SimAsrStatus>[];
      s.addListener(() => statuses.add(s.status));

      final text = await s.transcribe(audioSeconds(10), source: 'import');

      // Lines carry [mm:ss] anchors (fake segments start at 0s and 30s).
      expect(text, '[00:00] seg one\n[00:30] seg two');
      expect(s.status, SimAsrStatus.done);
      expect(s.transcript, text);
      expect(s.segmentsDone, 2);
      expect(
        statuses,
        containsAllInOrder([
          SimAsrStatus.compacting,
          SimAsrStatus.loadingModel,
          SimAsrStatus.transcribing,
          SimAsrStatus.done,
        ]),
      );

      expect(captures, hasLength(1));
      final c = captures.single;
      expect(c.transcript, text);
      expect(c.source, 'import');
      expect(c.cancelled, isFalse);
      expect(c.segmentCount, 2);
      expect(c.audioSeconds, closeTo(10, 0.01));
      expect(c.compactedSeconds, greaterThan(0));
      expect(s.lastCapture, same(c));
    });

    test('progress advances as segments arrive', () async {
      final s = service(segmentTexts: ['a', 'b', 'c']);
      final fractions = <double>[];
      s.addListener(() {
        if (s.status == SimAsrStatus.transcribing) {
          fractions.add(s.progressFraction);
        }
      });
      await s.transcribe(audioSeconds(10));
      expect(fractions, isNotEmpty);
      expect(fractions.last, greaterThanOrEqualTo(fractions.first));
    });

    test('all-silence audio yields a clear error, no crash', () async {
      final s = service(probsFn: allSilence);
      final text = await s.transcribe(audioSeconds(5));
      expect(text, isEmpty);
      expect(s.status, SimAsrStatus.error);
      expect(s.errorMessage, contains('No speech'));
    });

    test('concurrent transcribe is rejected', () async {
      final s = SimAsrService(
        probsFn: allSpeech,
        modelPathProvider: () async => '/fake/model.bin',
        transcriberFactory: (payload) => IsolatedWhisperTranscriber(
          initPayload: const FakeWhisperInitPayload(delayMs: 300),
          handleBuilder: buildFakeWhisperHandle,
          cancelNative: (_) {},
        ),
      );
      final first = s.transcribe(audioSeconds(5));
      // Wait until the run is past compaction and in a busy state.
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(
        () => s.transcribe(audioSeconds(5)),
        throwsA(isA<StateError>()),
      );
      await first;
    });

    test('worker init failure surfaces as error status', () async {
      final s = SimAsrService(
        probsFn: allSpeech,
        modelPathProvider: () async => '/fake/model.bin',
        transcriberFactory: (payload) => IsolatedWhisperTranscriber(
          initPayload: const FakeWhisperInitPayload(throwOnInit: true),
          handleBuilder: buildFakeWhisperHandle,
          cancelNative: (_) {},
        ),
      );
      await expectLater(
        s.transcribe(audioSeconds(5)),
        throwsA(isA<StateError>()),
      );
      expect(s.status, SimAsrStatus.error);
      expect(s.errorMessage, contains('init failed'));
    });
  });
}
