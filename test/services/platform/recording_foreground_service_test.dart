import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/services/platform/recording_foreground_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('ai.graiai.sensorium/recording_service');
  final calls = <String>[];

  setUp(() {
    calls.clear();
    RecordingForegroundService.debugIsAndroid = true;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call.method);
          return true;
        });
  });

  tearDown(() {
    RecordingForegroundService.debugIsAndroid = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('start and stop reach the recording channel', () async {
    expect(await RecordingForegroundService.start(), isTrue);
    expect(await RecordingForegroundService.stop(), isTrue);
    expect(calls, ['start', 'stop']);
  });

  test('a platform error is reported, not thrown', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          throw PlatformException(code: 'START_FAILED', message: 'bg start');
        });
    expect(await RecordingForegroundService.start(), isFalse);
    expect(RecordingForegroundService.lastError, contains('START_FAILED'));
  });

  test('off Android it does nothing', () async {
    RecordingForegroundService.debugIsAndroid = false;
    expect(await RecordingForegroundService.start(), isFalse);
    expect(await RecordingForegroundService.stop(), isFalse);
    expect(calls, isEmpty);
  });
}
