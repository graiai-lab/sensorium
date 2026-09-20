import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/services/platform/battery_exemption.dart';

void main() {
  late List<String> events;

  setUp(() {
    events = <String>[];
    BatteryExemption.debugIsAndroid = true;
    BatteryExemption.debugReset();
    BatteryExemption.isExempt = () async {
      events.add('check');
      return false;
    };
    BatteryExemption.requestExemption = () async => events.add('request');
  });

  tearDown(() {
    BatteryExemption.debugIsAndroid = null;
    BatteryExemption.debugReset();
  });

  test('asks once per process when not already exempt', () async {
    await BatteryExemption.askOnce();
    await BatteryExemption.askOnce();
    expect(events, ['check', 'request']);
  });

  test('does not ask when already exempt', () async {
    BatteryExemption.isExempt = () async {
      events.add('check');
      return true;
    };
    await BatteryExemption.askOnce();
    expect(events, ['check']);
  });

  test('a throwing request never escapes', () async {
    BatteryExemption.requestExemption = () async {
      events.add('request');
      throw StateError('no activity');
    };
    await BatteryExemption.askOnce();
    expect(events, ['check', 'request']);
    expect(BatteryExemption.lastError, contains('no activity'));
  });

  test('off Android it does nothing', () async {
    BatteryExemption.debugIsAndroid = false;
    await BatteryExemption.askOnce();
    expect(events, isEmpty);
  });
}
