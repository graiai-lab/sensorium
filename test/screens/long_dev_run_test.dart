import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/screens/long_dev_run.dart';

void main() {
  test('the screen is released when the run throws', () async {
    // A dev run that throws must not leave the phone pinned awake. Two of
    // the four screens hand-rolled this pairing and two did not have it at
    // all, which is how the bench screen lost a run to a screen-off kill.
    var held = 0;
    var released = 0;
    await expectLater(
      LongDevRun.holdScreenOn(
        () async => throw StateError('boom'),
        enable: () async => held++,
        disable: () async => released++,
      ),
      throwsStateError,
    );
    expect(held, 1);
    expect(released, 1);
  });

  test('the screen is released when the run finishes', () async {
    var released = 0;
    await LongDevRun.holdScreenOn(
      () async {},
      enable: () async {},
      disable: () async => released++,
    );
    expect(released, 1);
  });
}
