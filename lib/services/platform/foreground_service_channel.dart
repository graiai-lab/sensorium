import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Starts and stops one Android foreground service over its method channel.
///
/// Both services the app holds — generation and recording — had this
/// written out separately: the same channel call, the same platform check,
/// the same two exceptions caught into [lastError] (call census,
/// 2026-09-22). What differs is the channel and what each asks for before
/// starting, which stays with them.
///
/// Never throws: the work must not fail because its protection did.
class ForegroundServiceChannel {
  ForegroundServiceChannel(String channel, {required this.tag})
    : _channel = MethodChannel(channel);

  final MethodChannel _channel;

  /// Names this channel in the log and in [lastError].
  final String tag;

  /// Why the last [start] or [stop] failed; null when it did not.
  String? lastError;

  /// Overrides the platform check; null means ask the platform. Set only
  /// through the wrappers' `debugIsAndroid`, which tests use.
  bool? isAndroidOverride;

  bool get _onAndroid => isAndroidOverride ?? Platform.isAndroid;

  /// True when the platform accepted the start. False off Android.
  Future<bool> start() => _onAndroid ? _call('start') : Future.value(false);

  /// True when a running service was stopped. False off Android.
  Future<bool> stop() => _onAndroid ? _call('stop') : Future.value(false);

  Future<bool> _call(String method) async {
    try {
      lastError = null;
      return (await _channel.invokeMethod<bool>(method)) ?? false;
    } on PlatformException catch (e) {
      lastError = '$method: ${e.code} ${e.message}';
      debugPrint('[$tag] $lastError');
      return false;
    } on MissingPluginException catch (e) {
      lastError = '$method: $e';
      debugPrint('[$tag] $lastError');
      return false;
    }
  }
}
