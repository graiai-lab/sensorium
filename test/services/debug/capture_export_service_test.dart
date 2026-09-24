import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/services/debug/capture_export_service.dart';

void main() {
  late Directory tmp;
  late Directory docs;
  late Directory external;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('capture_export_test');
    docs = Directory('${tmp.path}/docs')..createSync();
    external = Directory('${tmp.path}/external')..createSync();
  });

  tearDown(() => tmp.deleteSync(recursive: true));

  CaptureExportService service() => CaptureExportService(
    documentsDirProvider: () async => docs,
    externalDirProvider: () async => external,
    useMediaStore: false,
  );

  test('copies every jsonl sidecar to the external export dir', () async {
    final captures = Directory('${docs.path}/debug_captures')..createSync();
    File('${captures.path}/enc1.jsonl').writeAsStringSync('{"a":1}\n');
    File('${captures.path}/enc2.jsonl').writeAsStringSync('{"b":2}\n');
    // A non-jsonl file must be ignored.
    File('${captures.path}/notes.txt').writeAsStringSync('skip me');

    final result = await service().exportCaptures();

    expect(result.captureCount, 2);
    final dest = Directory(result.destDir);
    expect(dest.existsSync(), isTrue);
    final names = dest
        .listSync()
        .whereType<File>()
        .map((e) => e.uri.pathSegments.last)
        .toSet();
    expect(names, {'enc1.jsonl', 'enc2.jsonl'});
    expect(
      File('${dest.path}/enc1.jsonl').readAsStringSync(),
      '{"a":1}\n',
    );
  });

  test(
    'copies saved encounter bundles into an encounters/ subfolder',
    () async {
      final encounters = Directory('${docs.path}/encounters')..createSync();
      File('${encounters.path}/sim1.json').writeAsStringSync('{"id":"sim1"}');
      File('${encounters.path}/sim2.json').writeAsStringSync('{"id":"sim2"}');
      // A non-json file must be ignored.
      File('${encounters.path}/index.tmp').writeAsStringSync('skip me');

      final result = await service().exportCaptures();

      expect(result.encounterCount, 2);
      final encDest = Directory('${result.destDir}/encounters');
      expect(encDest.existsSync(), isTrue);
      final names = encDest
          .listSync()
          .whereType<File>()
          .map((e) => e.uri.pathSegments.last)
          .toSet();
      expect(names, {'sim1.json', 'sim2.json'});
      expect(
        File('${encDest.path}/sim1.json').readAsStringSync(),
        '{"id":"sim1"}',
      );
    },
  );

  test('exports both sidecars and saved bundles in one pass', () async {
    Directory('${docs.path}/debug_captures').createSync();
    File(
      '${docs.path}/debug_captures/enc1.jsonl',
    ).writeAsStringSync('{"a":1}\n');
    Directory('${docs.path}/encounters').createSync();
    File('${docs.path}/encounters/sim1.json').writeAsStringSync('{"id":"1"}');

    final result = await service().exportCaptures();

    expect(result.captureCount, 1);
    expect(result.encounterCount, 1);
  });

  test('succeeds with zero counts when nothing exists', () async {
    final result = await service().exportCaptures();
    expect(result.captureCount, 0);
    expect(result.encounterCount, 0);
    expect(Directory(result.destDir).existsSync(), isTrue);
  });

  test('throws when the platform has no external storage', () async {
    final noExternal = CaptureExportService(
      documentsDirProvider: () async => docs,
      externalDirProvider: () async => null,
    );
    await expectLater(noExternal.exportCaptures(), throwsStateError);
  });
}
