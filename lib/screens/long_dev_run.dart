import 'package:wakelock_plus/wakelock_plus.dart';

/// Holds the screen on for the length of a long dev run.
///
/// With the screen off, OxygenOS killed the app mid-run: 2026-09-13 at
/// 21:24, `has died: fg BKUP`, 16 of 40 rows in. Only two of the four dev
/// screens took the wakelock (call census follow-up, 2026-09-23); the bench
/// screen, which has no resume, would lose a whole run that way.
///
/// The release is in a `finally` here so a caller cannot leave the screen
/// pinned on after a run throws.
class LongDevRun {
  /// Run [body] with the screen held on, releasing it however [body] ends.
  ///
  /// [enable] and [disable] exist so the pairing can be tested without a
  /// platform channel; production passes neither.
  static Future<void> holdScreenOn(
    Future<void> Function() body, {
    Future<void> Function()? enable,
    Future<void> Function()? disable,
  }) async {
    await (enable ?? WakelockPlus.enable)();
    try {
      await body();
    } finally {
      await (disable ?? WakelockPlus.disable)();
    }
  }
}
