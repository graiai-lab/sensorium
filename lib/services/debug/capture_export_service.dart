import 'dart:io';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sensorium/services/app_paths.dart';

/// Copies on-device debug artifacts to a location that `adb pull` can read.
///
/// Two classes of artifact are exported: the live capture sidecars
/// (`debug_captures/*.jsonl`) and the authoritative saved encounter bundles
/// (`encounters/*.json`). The saved bundles matter because a *reopened* sim (or
/// any note reviewed after the session that produced it) is only fully
/// reconstructable from `encounters/<id>.json` — the JSONL sidecar only exists
/// for the run that generated it.
///
/// Why the platform split: capture/bundle files live in app-private internal
/// storage, and on a release build `adb run-as` is refused. On Android the
/// export therefore goes through MediaStore into shared `Download/` (via the
/// `exportToDownloads` platform channel) — the app's own `Android/data/` dir
/// is walled off from `adb` on some OEMs (e.g. OxygenOS), so copying there
/// left the files unreadable off-device. On desktop/tests there is no such
/// wall, so the files are copied straight into the provided external directory.
class CaptureExportService {
  /// Creates the service. Providers/flags are injectable for tests.
  CaptureExportService({
    Future<Directory> Function()? documentsDirProvider,
    Future<Directory?> Function()? externalDirProvider,
    MethodChannel? platformChannel,
    bool? useMediaStore,
  }) : _documentsDirProvider = documentsDirProvider ?? AppPaths.documents,
       _externalDirProvider =
           externalDirProvider ?? getExternalStorageDirectory,
       _channel =
           platformChannel ??
           const MethodChannel('ai.graiai.sensorium/debug_export'),
       _useMediaStore = useMediaStore ?? Platform.isAndroid;

  final Future<Directory> Function() _documentsDirProvider;
  final Future<Directory?> Function() _externalDirProvider;
  final MethodChannel _channel;
  final bool _useMediaStore;

  /// Export the capture sidecars and saved encounter bundles. Returns the
  /// destination directory and a count of each. Throws [StateError] if the
  /// platform exposes no writable destination.
  Future<({String destDir, int captureCount, int encounterCount})>
  exportCaptures() async {
    final captureFiles = _listMatching(
      await AppPaths.debugCaptures(_documentsDirProvider),
      '.jsonl',
    );
    final encounterFiles = _listMatching(
      await AppPaths.encounters(_documentsDirProvider),
      '.json',
    );

    if (_useMediaStore) {
      final res = await _channel.invokeMapMethod<String, dynamic>(
        'exportToDownloads',
        {
          'subdir': 'sensorium_debug',
          'rootFiles': captureFiles.map((f) => f.path).toList(),
          'encounterFiles': encounterFiles.map((f) => f.path).toList(),
        },
      );
      if (res == null) {
        throw StateError('debug_export channel returned no result');
      }
      return (
        destDir: res['destDir'] as String,
        captureCount: res['captureCount'] as int,
        encounterCount: res['encounterCount'] as int,
      );
    }

    // Desktop / test path: copy into the provided external directory.
    final external = await _externalDirProvider();
    if (external == null) {
      throw StateError('no external storage dir on this platform');
    }
    final dest = Directory('${external.path}/sensorium_debug');
    await dest.create(recursive: true);
    final captureCount = await _copyInto(captureFiles, dest);
    final encounterCount = await _copyInto(
      encounterFiles,
      Directory('${dest.path}/encounters'),
    );
    return (
      destDir: dest.path,
      captureCount: captureCount,
      encounterCount: encounterCount,
    );
  }

  /// Files in [src] ending with [extension]; empty if [src] is missing.
  List<File> _listMatching(Directory src, String extension) {
    if (!src.existsSync()) return const [];
    return src
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith(extension))
        .toList();
  }

  /// Copy [files] into [dest] (created if needed). Returns the count copied.
  Future<int> _copyInto(List<File> files, Directory dest) async {
    if (files.isEmpty) return 0;
    await dest.create(recursive: true);
    for (final f in files) {
      await f.copy('${dest.path}/${f.uri.pathSegments.last}');
    }
    return files.length;
  }
}
