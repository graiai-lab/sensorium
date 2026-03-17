import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/services/settings_service.dart';

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('settings_test_');
  });

  tearDown(() {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  group('SettingsService', () {
    test('default is false before load', () {
      final service = SettingsService(directory: tempDir);
      expect(service.isDemoMode, isFalse);
    });

    test('toggle on notifies listeners', () async {
      final service = SettingsService(directory: tempDir);
      await service.load();

      var notified = false;
      service.addListener(() => notified = true);

      await service.setDemoMode(value: true);
      expect(service.isDemoMode, isTrue);
      expect(notified, isTrue);
    });

    test('toggle off notifies listeners', () async {
      final service = SettingsService(directory: tempDir);
      await service.load();
      await service.setDemoMode(value: true);

      var notified = false;
      service.addListener(() => notified = true);

      await service.setDemoMode(value: false);
      expect(service.isDemoMode, isFalse);
      expect(notified, isTrue);
    });

    test('round-trip: write true, new instance reads true', () async {
      final service1 = SettingsService(directory: tempDir);
      await service1.load();
      await service1.setDemoMode(value: true);

      final service2 = SettingsService(directory: tempDir);
      await service2.load();
      expect(service2.isDemoMode, isTrue);
    });

    test('missing file defaults to false', () async {
      final service = SettingsService(directory: tempDir);
      await service.load();
      expect(service.isDemoMode, isFalse);
    });

    test('corrupted file defaults to false', () async {
      final file = File('${tempDir.path}/settings.json');
      await file.writeAsString('not valid json!!!');

      final service = SettingsService(directory: tempDir);
      await service.load();
      expect(service.isDemoMode, isFalse);
    });

    test('setting same value does not notify', () async {
      final service = SettingsService(directory: tempDir);
      await service.load();

      var notifyCount = 0;
      service.addListener(() => notifyCount++);

      await service.setDemoMode(value: false); // already false
      expect(notifyCount, 0);
    });
  });
}
