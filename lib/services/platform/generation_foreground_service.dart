import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Starts and stops the Android foreground service that holds the process
/// in the foreground while a note generates (`GenerationService.kt`).
///
/// Why: backgrounded mid-generation, the app was killed by OxygenOS 3.5 min
/// later (2026-09-17). Whether the service prevents that is PLAN.md 16.1.
/// A no-op off Android. Never throws: generation must not fail because its
/// protection did; the reason goes to the log and to [lastError].
class GenerationForegroundService {
  static const MethodChannel _channel = MethodChannel(
    'ai.graiai.sensorium/generation_service',
  );

  /// Why the last [start] or [stop] failed; null when it did not.
  static String? lastError;

  /// True when the service was asked to start and the platform accepted.
  static Future<bool> start() => _call('start');

  /// True when a running service was stopped.
  static Future<bool> stop() => _call('stop');

  static Future<bool> _call(String method) async {
    if (!Platform.isAndroid) return false;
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
