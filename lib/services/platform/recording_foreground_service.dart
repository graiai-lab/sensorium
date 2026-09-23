import 'package:flutter/foundation.dart';
import 'package:sensorium/services/platform/foreground_service_channel.dart';

/// Starts and stops the Android `microphone` foreground service that keeps
/// the microphone live while a recording runs and the app is not visible
/// (`RecordingService.kt`).
///
/// Why: backgrounded with no service, the recorder kept delivering bytes but
/// every sample was zero for the whole 4 min 50 s (2026-09-19, PLAN.md 16.3).
/// Android will not create this service from the background, so it is
/// started when recording starts, from the Rec tap.
class RecordingForegroundService {
  static final ForegroundServiceChannel _service = ForegroundServiceChannel(
    'ai.graiai.sensorium/recording_service',
    tag: 'recording_service',
  );

  /// Why the last [start] or [stop] failed; null when it did not.
  static String? get lastError => _service.lastError;

  /// Overrides the platform check in tests; null means ask the platform.
  @visibleForTesting
  static bool? get debugIsAndroid => _service.isAndroidOverride;

  @visibleForTesting
  static set debugIsAndroid(bool? value) =>
      _service.isAndroidOverride = value;

  /// True when the service was asked to start and the platform accepted.
  static Future<bool> start() => _service.start();

  /// True when a running service was stopped.
  static Future<bool> stop() => _service.stop();
}
