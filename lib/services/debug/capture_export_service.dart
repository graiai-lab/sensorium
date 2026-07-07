import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// Copies the on-disk pipeline capture sidecars out of app-private internal
/// storage into the app's EXTERNAL files dir, where `adb pull` can reach
/// them without root or a debuggable build.
///
/// Why this exists: capture JSONL is written to
/// `<AppDocuments>/debug_captures/` (internal, app-private). On a release
/// build `adb run-as` is refused and there is no other route in, so an
/// on-device run's transcript/feedback is otherwise unreadable off-device.
/// The external files dir (`/sdcard/Android/data/<pkg>/files/…`) is
/// world-readable to adb and needs no runtime permission.
class CaptureExportService {
  /// Creates the service. Providers are injectable for tests.
  CaptureExportService({
    Future<Directory> Function()? documentsDirProvider,
    Future<Directory?> Function()? externalDirProvider,
  }) : _documentsDirProvider =
           documentsDirProvider ?? getApplicationDocumentsDirectory,
       _externalDirProvider =
           externalDirProvider ?? getExternalStorageDirectory;

  final Future<Directory> Function() _documentsDirProvider;
  final Future<Directory?> Function() _externalDirProvider;

  /// Copy every `debug_captures/*.jsonl` sidecar to
  /// `<external>/sensorium_debug/`. Returns the destination directory path
  /// and the number of files copied. Throws [StateError] if the platform
  /// exposes no external storage.
  Future<({String destDir, int count})> exportCaptures() async {
    final docs = await _documentsDirProvider();
    final src = Directory('${docs.path}/debug_captures');
    final external = await _externalDirProvider();
    if (external == null) {
      throw StateError('no external storage dir on this platform');
    }
    final dest = Directory('${external.path}/sensorium_debug');
    await dest.create(recursive: true);

    var count = 0;
    if (src.existsSync()) {
      for (final entity in src.listSync()) {
        if (entity is File && entity.path.endsWith('.jsonl')) {
          final name = entity.uri.pathSegments.last;
          await entity.copy('${dest.path}/$name');
          count++;
        }
      }
    }
    return (destDir: dest.path, count: count);
  }
}
