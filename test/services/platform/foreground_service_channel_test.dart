import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/services/platform/foreground_service_channel.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const name = 'test/fgs_channel';
  const channel = MethodChannel(name);
  late ForegroundServiceChannel service;
  final calls = <String>[];

  setUp(() {
    calls.clear();
    service = ForegroundServiceChannel(name, tag: 'test')
      ..isAndroidOverride = true;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call.method);
          return true;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('start and stop reach the channel', () async {
    expect(await service.start(), isTrue);
    expect(await service.stop(), isTrue);
    expect(calls, ['start', 'stop']);
    expect(service.lastError, isNull);
  });

  test('a platform error is reported, not thrown', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          throw PlatformException(code: 'START_FAILED', message: 'bg start');
        });
    expect(await service.start(), isFalse);
    expect(service.lastError, contains('START_FAILED'));
  });

  test('a missing plugin is reported, not thrown', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          throw MissingPluginException('no implementation');
        });
    expect(await service.stop(), isFalse);
    expect(service.lastError, contains('stop'));
  });

  test('a null answer is false, not an exception', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async => null);
    expect(await service.start(), isFalse);
    expect(service.lastError, isNull);
  });

  test('off Android nothing reaches the channel', () async {
    service.isAndroidOverride = false;
    expect(await service.start(), isFalse);
    expect(await service.stop(), isFalse);
    expect(calls, isEmpty);
  });
}
