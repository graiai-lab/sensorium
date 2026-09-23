import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:sensorium/services/platform/battery_exemption.dart';
import 'package:sensorium/services/platform/foreground_service_channel.dart';

/// Starts and stops the Android foreground service that holds the process
/// in the foreground while a note generates (`GenerationService.kt`).
///
/// Why: backgrounded mid-generation, the app was killed 3.5 and ~5 minutes
/// later; under the service it was alive after 18 minutes not visible, five
/// notes generated (2026-09-17, PLAN.md 16.1).
///
/// The channel work is [ForegroundServiceChannel]; what is here is what
/// only this service does — ask for the notification permission once, and
/// ask for the battery exemption once.
class GenerationForegroundService {
  static final ForegroundServiceChannel _service = ForegroundServiceChannel(
    'ai.graiai.sensorium/generation_service',
    tag: 'generation_service',
  );

  /// Why the last [start] or [stop] failed; null when it did not.
  static String? get lastError => _service.lastError;

  /// Asks for the notification permission the service's ongoing
  /// notification needs. Replaceable so tests need no platform.
  static Future<void> Function() requestNotificationPermission =
      _requestNotifications;

  /// Overrides the platform check in tests; null means ask the platform.
  @visibleForTesting
  static bool? get debugIsAndroid => _service.isAndroidOverride;

  @visibleForTesting
  static set debugIsAndroid(bool? value) =>
      _service.isAndroidOverride = value;

  static bool _askedForNotifications = false;

  /// Forget that the permission was asked for. Tests only.
  @visibleForTesting
  static void debugResetAsked() => _askedForNotifications = false;

  /// True when the service was asked to start and the platform accepted.
  ///
  /// The first start of a process also asks for the notification
  /// permission, WITHOUT waiting for the answer: the service runs whether
  /// or not its notification may be shown, and a dialog must never hold up
  /// a note.
  static Future<bool> start() async {
    if (_service.isAndroidOverride == false) return false;
    if (!_askedForNotifications) {
      _askedForNotifications = true;
      unawaited(
        requestNotificationPermission().catchError((Object e) {
          debugPrint('[generation_service] notification permission: $e');
        }),
      );
    }
    // See BatteryExemption: unplugged, the OEM kills this process in
    // under a minute without the user's exemption (PLAN.md 16.4).
    unawaited(BatteryExemption.askOnce());
    return _service.start();
  }

  /// True when a running service was stopped.
  static Future<bool> stop() => _service.stop();

  static Future<void> _requestNotifications() async {
    await Permission.notification.request();
  }
}
