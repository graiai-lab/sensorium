import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/services/capture/pipeline_capture_log.dart';

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('capture_log_test');
  });

  tearDown(() {
    tempDir.deleteSync(recursive: true);
  });

  group('PipelineCaptureLog', () {
    test('appends one flushed JSON line per event, incrementally', () async {
      final log = PipelineCaptureLog(
        encounterId: 'enc_1',
        documentsDirProvider: () async => tempDir,
      );

      await log.log('asr_segment', {'fusedText': 'hello'});

      // First event is already on disk before any later event happens —
      // this is the crash-resilience property.
      final file = File('${tempDir.path}/debug_captures/enc_1.jsonl');
      expect(file.existsSync(), isTrue);
      expect(file.readAsLinesSync(), hasLength(1));

      await log.log('mdm_analysis', {'durationMs': 12});

      final lines = file.readAsLinesSync();
      expect(lines, hasLength(2));

      final first = jsonDecode(lines[0]) as Map<String, dynamic>;
      expect(first['kind'], 'asr_segment');
      expect(first['fusedText'], 'hello');
      expect(first['ts'], isNotNull);

      final second = jsonDecode(lines[1]) as Map<String, dynamic>;
      expect(second['kind'], 'mdm_analysis');
      expect(second['durationMs'], 12);
    });

    test('concurrent logs do not interleave lines', () async {
      final log = PipelineCaptureLog(
        encounterId: 'enc_2',
        documentsDirProvider: () async => tempDir,
      );

      await Future.wait([
        for (var i = 0; i < 20; i++) log.log('event', {'i': i}),
      ]);

      final file = File('${tempDir.path}/debug_captures/enc_2.jsonl');
      final lines = file.readAsLinesSync();
      expect(lines, hasLength(20));
      // Every line parses cleanly and order is preserved.
      for (var i = 0; i < 20; i++) {
        final parsed = jsonDecode(lines[i]) as Map<String, dynamic>;
        expect(parsed['i'], i);
      }
    });

    test('never throws when the target directory is unwritable', () async {
      final log = PipelineCaptureLog(
        encounterId: 'enc_3',
        documentsDirProvider: () async =>
            Directory('/nonexistent-root-path/nope'),
      );

      // Must not throw — capture failures may not break the pipeline.
      await log.log('event', {'x': 1});
    });
  });
}
