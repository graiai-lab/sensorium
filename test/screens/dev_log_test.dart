import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/screens/dev_log.dart';

void main() {
  test('a line is kept, becomes the status, and notifies', () {
    final log = DevLog('probe');
    var notified = 0;
    log.addListener(() => notified++);

    log.say('loading model');

    expect(log.status, 'loading model');
    expect(log.lines, ['loading model']);
    expect(notified, 1);
  });

  test('the oldest lines go when the cap is reached', () {
    final log = DevLog('probe', maxLines: 3);
    for (final line in ['a', 'b', 'c', 'd']) {
      log.say(line);
    }
    expect(log.lines, ['b', 'c', 'd']);
    expect(log.status, 'd');
  });

  test('clear empties the log and resets the status', () {
    final log = DevLog('probe')..say('one');
    log.clear();
    expect(log.lines, isEmpty);
    expect(log.status, 'Idle');
  });

  test('the lines cannot be changed from outside', () {
    final log = DevLog('probe')..say('one');
    expect(() => log.lines.add('two'), throwsUnsupportedError);
  });
}
