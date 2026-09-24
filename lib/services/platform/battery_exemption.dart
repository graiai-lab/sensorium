import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:permission_handler/permission_handler.dart';

/// Asks the user, once per process, to exempt the app from Android's battery
/// optimisation.
///
/// Why: measured 2026-09-17 on the OnePlus CPH2749, the app generating a note
/// under its foreground service was killed by OxygenOS (`o-kill(79)`,
/// importance 125) 37 s after the USB cable came out. With the app on the
/// device's exemption list and nothing else changed, it ran 13 min 41 s
/// unplugged and finished five notes (2026-09-19, PLAN.md 16.4).
/// dontkillmyapp.com/oneplus (read whole 2026-09-18) lists no developer-side
/// fix; the exemption is the user-side lever, so the app asks for it.
///
/// Never throws: a note must not fail because the dialog did. A no-op off
/// Android, and silent when the exemption is already held.
class BatteryExemption {
  /// Why the last ask failed; null when it did not.
  static String? lastError;

  /// Whether the app already holds the exemption. Replaceable in tests.
  static Future<bool> Function() isExempt = _isExempt;

  /// Shows the system dialog. Replaceable in tests.
  static Future<void> Function() requestExemption = _request;

  /// Overrides the platform check in tests; null means ask the platform.
  @visibleForTesting
  static bool? debugIsAndroid;

  static bool _asked = false;

  /// Forget that it was asked this process. Tests only.
  @visibleForTesting
  static void debugReset() {
    _asked = false;
    lastError = null;
  }

  static bool get _onAndroid => debugIsAndroid ?? Platform.isAndroid;

  /// Ask at most once per process, and only when not already exempt.
  static Future<void> askOnce() async {
    if (!_onAndroid || _asked) return;
    _asked = true;
    try {
      if (await isExempt()) return;
      await requestExemption();
      // A platform channel is a boundary: a missing activity, a plugin not
      // registered, a permission the OEM removed. Which of those arrive as
      // Error rather than Exception is unverified, so this catches both. A
      // battery prompt must never be the reason a note fails.
    } on Object catch (e) {
      lastError = '$e';
      debugPrint('[battery_exemption] $lastError');
    }
  }

  static Future<bool> _isExempt() async =>
      Permission.ignoreBatteryOptimizations.isGranted;

  static Future<void> _request() async {
    await Permission.ignoreBatteryOptimizations.request();
  }
}
