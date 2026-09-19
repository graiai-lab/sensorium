import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Starts and stops the Android `microphone` foreground service that keeps
/// the microphone live while a recording runs and the app is not visible
/// (`RecordingService.kt`).
///
/// Why: backgrounded with no service, the recorder kept delivering bytes but
/// every sample was zero for the whole 4 min 50 s (2026-09-19, PLAN.md 16.3).
/// Android will not create this service from the background, so it is
/// started when recording starts, from the Rec tap. A no-op off Android.
/// Never throws: a recording must not fail because its protection did; the
/// reason goes to the log and to [lastError].
class RecordingForegroundService {
  static const MethodChannel _channel = MethodChannel(
    'ai.graiai.sensorium/recording_service',
  );

  /// Why the last [start] or [stop] failed; null when it did not.
  static String? lastError;

  /// Overrides the platform check in tests; null means ask the platform.
  @visibleForTesting
  static bool? debugIsAndroid;

  static bool get _onAndroid => debugIsAndroid ?? Platform.isAndroid;

  /// True when the service was asked to start and the platform accepted.
  static Future<bool> start() async {
    if (!_onAndroid) return false;
    return _call('start');
  }

  /// True when a running service was stopped.
  static Future<bool> stop() async {
    if (!_onAndroid) return false;
    return _call('stop');
  }

  static Future<bool> _call(String method) async {
    try {
      lastError = null;
      return (await _channel.invokeMethod<bool>(method)) ?? false;
    } on PlatformException catch (e) {
      lastError = '$method: ${e.code} ${e.message}';
      debugPrint('[recording_service] $lastError');
      return false;
    } on MissingPluginException catch (e) {
      lastError = '$method: $e';
      debugPrint('[recording_service] $lastError');
      return false;
    }
  }
}
