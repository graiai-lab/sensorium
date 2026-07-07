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

  /// Copy the live capture sidecars (`debug_captures/*.jsonl`) AND the
  /// authoritative saved encounter bundles (`encounters/*.json`) to
  /// `<external>/sensorium_debug/`. The JSONL sidecars go in the root; the
  /// saved bundles go in an `encounters/` subfolder so the two are easy to
  /// tell apart after an `adb pull`. Returns the destination directory path
  /// and a count of each. Throws [StateError] if the platform exposes no
  /// external storage.
  ///
  /// The saved bundles matter because a *reopened* sim (or any note reviewed
  /// after the session that produced it) is only fully reconstructable from
  /// `encounters/<id>.json` — the JSONL sidecar only exists for the run that
  /// generated it. Exporting both means every on-device sim is inspectable
  /// off-device on a release build.
  Future<({String destDir, int captureCount, int encounterCount})>
      exportCaptures() async {
    final docs = await _documentsDirProvider();
    final external = await _externalDirProvider();
    if (external == null) {
      throw StateError('no external storage dir on this platform');
    }
    final dest = Directory('${external.path}/sensorium_debug');
    await dest.create(recursive: true);

    final captureCount = await _copyMatching(
      Directory('${docs.path}/debug_captures'),
      dest,
      '.jsonl',
    );
    final encounterCount = await _copyMatching(
      Directory('${docs.path}/encounters'),
      Directory('${dest.path}/encounters'),
      '.json',
    );

    return (
      destDir: dest.path,
      captureCount: captureCount,
      encounterCount: encounterCount,
    );
  }

  /// Copy every file in [src] whose path ends with [extension] into [dest],
  /// creating [dest] if needed. Returns the number of files copied; a missing
  /// [src] copies nothing.
  Future<int> _copyMatching(
    Directory src,
    Directory dest,
    String extension,
  ) async {
    if (!src.existsSync()) return 0;
    await dest.create(recursive: true);
    var count = 0;
    for (final entity in src.listSync()) {
      if (entity is File && entity.path.endsWith(extension)) {
        final name = entity.uri.pathSegments.last;
        await entity.copy('${dest.path}/$name');
        count++;
      }
    }
    return count;
  }
}
