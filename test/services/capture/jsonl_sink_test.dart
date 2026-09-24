import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/services/capture/jsonl_sink.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('jsonl_sink_test');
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

  test('a resumed run appends rather than overwriting', () async {
    // The screens that use this are killed mid-run on purpose, so each row
    // must be readable the moment append returns and must not replace the
    // one before it. Verified this goes red when FileMode.append is dropped.
    final sink = await JsonlSink.open('probe_');
    sink.append({'id': 'a', 'n': 1});
    expect(sink.file.readAsLinesSync(), hasLength(1));
    sink.append({'id': 'b', 'n': 2});
    final lines = sink.file.readAsLinesSync();
    expect(lines, hasLength(2));
    expect((jsonDecode(lines[1]) as Map)['id'], 'b');
  });

  test(
    'a resumed run reports what is already done and appends to it',
    () async {
      final first = await JsonlSink.open('arm_')
        ..append({'id': 'case1'})
        ..append({'id': 'case2'});

      final resumed = await JsonlSink.openOrResume('arm_');
      expect(resumed.file.path, first.file.path);
      expect(resumed.done, {'case1', 'case2'});

      resumed.append({'id': 'case3'});
      expect(resumed.file.readAsLinesSync(), hasLength(3));
    },
  );

  test('a resumed run with no earlier file starts an empty one', () async {
    final sink = await JsonlSink.openOrResume('nothing_here_');
    expect(sink.done, isEmpty);
    expect(sink.file.existsSync(), isFalse);
    sink.append({'id': 'x'});
    expect(sink.file.readAsLinesSync(), hasLength(1));
  });

  test('a blank line in a resumed file is skipped, not decoded', () async {
    final sink = await JsonlSink.open('blank_')
      ..append({'id': 'only'});
    sink.file.writeAsStringSync('\n', mode: FileMode.append, flush: true);
    final resumed = await JsonlSink.openOrResume('blank_');
    expect(resumed.done, {'only'});
  });
}
