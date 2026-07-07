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
  );

  test('copies every jsonl sidecar to the external export dir', () async {
    final captures = Directory('${docs.path}/debug_captures')..createSync();
    File('${captures.path}/enc1.jsonl').writeAsStringSync('{"a":1}\n');
    File('${captures.path}/enc2.jsonl').writeAsStringSync('{"b":2}\n');
    // A non-jsonl file must be ignored.
    File('${captures.path}/notes.txt').writeAsStringSync('skip me');

    final result = await service().exportCaptures();

    expect(result.count, 2);
    final dest = Directory(result.destDir);
    expect(dest.existsSync(), isTrue);
    final names =
        dest.listSync().map((e) => e.uri.pathSegments.last).toSet();
    expect(names, {'enc1.jsonl', 'enc2.jsonl'});
    expect(
      File('${dest.path}/enc1.jsonl').readAsStringSync(),
      '{"a":1}\n',
    );
  });

  test('succeeds with zero count when no captures exist', () async {
    final result = await service().exportCaptures();
    expect(result.count, 0);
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
