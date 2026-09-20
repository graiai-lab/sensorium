import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:sensorium/services/platform/battery_exemption.dart';

/// Starts and stops the Android foreground service that holds the process
/// in the foreground while a note generates (`GenerationService.kt`).
///
/// Why: backgrounded mid-generation, the app was killed 3.5 and ~5 minutes
/// later; under the service it was alive after 18 minutes not visible, five
/// notes generated (2026-09-17, PLAN.md 16.1). A no-op off Android. Never
/// throws: generation must not fail because its protection did; the reason
/// goes to the log and to [lastError].
class GenerationForegroundService {
  static const MethodChannel _channel = MethodChannel(
    'ai.graiai.sensorium/generation_service',
  );

  /// Why the last [start] or [stop] failed; null when it did not.
  static String? lastError;

  /// Asks for the notification permission the service's ongoing
  /// notification needs. Replaceable so tests need no platform.
  static Future<void> Function() requestNotificationPermission =
      _requestNotifications;

  /// Overrides the platform check in tests; null means ask the platform.
  @visibleForTesting
  static bool? debugIsAndroid;

  static bool _askedForNotifications = false;

  /// Forget that the permission was asked for. Tests only.
  @visibleForTesting
  static void debugResetAsked() => _askedForNotifications = false;

  static bool get _onAndroid => debugIsAndroid ?? Platform.isAndroid;

  /// True when the service was asked to start and the platform accepted.
  ///
  /// The first start of a process also asks for the notification
  /// permission, WITHOUT waiting for the answer: the service runs whether
  /// or not its notification may be shown, and a dialog must never hold up
  /// a note.
  static Future<bool> start() async {
    if (!_onAndroid) return false;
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
    return _call('start');
  }

  /// True when a running service was stopped.
  static Future<bool> stop() async {
    if (!_onAndroid) return false;
    return _call('stop');
  }

  static Future<void> _requestNotifications() async {
    await Permission.notification.request();
  }

  static Future<bool> _call(String method) async {
    try {
      lastError = null;
      return (await _channel.invokeMethod<bool>(method)) ?? false;
    } on PlatformException catch (e) {
      lastError = '$method: ${e.code} ${e.message}';
      debugPrint('[generation_service] $lastError');
      return false;
    } on MissingPluginException catch (e) {
      lastError = '$method: $e';
      debugPrint('[generation_service] $lastError');
      return false;
    }
  }
}
