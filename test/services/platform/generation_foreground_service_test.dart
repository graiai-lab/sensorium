import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/services/platform/generation_foreground_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('ai.graiai.sensorium/generation_service');
  final calls = <String>[];
  var asked = 0;

  setUp(() {
    calls.clear();
    asked = 0;
    GenerationForegroundService.debugIsAndroid = true;
    GenerationForegroundService.debugResetAsked();
    GenerationForegroundService.requestNotificationPermission = () async {
      asked++;
    };
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call.method);
          return true;
        });
  });

  tearDown(() {
    GenerationForegroundService.debugIsAndroid = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('start and stop reach the platform channel', () async {
    expect(await GenerationForegroundService.start(), isTrue);
    expect(await GenerationForegroundService.stop(), isTrue);
    expect(calls, ['start', 'stop']);
  });

  test('the notification permission is asked for once per process', () async {
    await GenerationForegroundService.start();
    await GenerationForegroundService.start();
    expect(asked, 1);
  });

  test('a permission request that throws does not stop the service', () async {
    GenerationForegroundService.requestNotificationPermission = () async {
      throw StateError('no activity');
    };
    expect(await GenerationForegroundService.start(), isTrue);
    expect(calls, ['start']);
  });

  test('a platform error is reported, not thrown', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          throw PlatformException(code: 'START_FAILED', message: 'bg start');
        });
    expect(await GenerationForegroundService.start(), isFalse);
    expect(GenerationForegroundService.lastError, contains('START_FAILED'));
  });

  test('off Android it does nothing', () async {
    GenerationForegroundService.debugIsAndroid = false;
    expect(await GenerationForegroundService.start(), isFalse);
    expect(calls, isEmpty);
    expect(asked, 0);
  });
}
