import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/services/app_paths.dart';
import 'package:sensorium/services/capture/pipeline_capture_log.dart';
import 'package:sensorium/services/debug/capture_export_service.dart';

void main() {
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('app_paths_test');
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  Future<Directory> docs() async => tmp;

  test('a directory is created rather than thrown at on first write', () async {
    final dir = await AppPaths.debugCaptures(docs);
    expect(dir.existsSync(), isTrue);
    expect(dir.path, '${tmp.path}/debug_captures');
  });

  test('models and the journal are named once each', () async {
    expect((await AppPaths.models(docs)).path, '${tmp.path}/models');
    expect(
      (await AppPaths.generationJournal(docs)).path,
      '${tmp.path}/generation_journal',
    );
  });

  test('what a capture writes is what the export finds', () async {
    // The writer and the reader built this path out of separate string
    // literals. A typo in either made the export find nothing, which reads
    // exactly like a run that captured nothing.
    final log = PipelineCaptureLog(
      encounterId: 'enc_agree',
      documentsDirProvider: docs,
    );
    await log.log('transcript', {'text': 'hello'});

    final out = Directory('${tmp.path}/external')..createSync();
    final export = CaptureExportService(
      documentsDirProvider: docs,
      externalDirProvider: () async => out,
      useMediaStore: false,
    );
    final result = await export.exportCaptures();
    expect(result.captureCount, 1);
    expect(
      File('${result.destDir}/enc_agree.jsonl').existsSync(),
      isTrue,
    );
  });
}
