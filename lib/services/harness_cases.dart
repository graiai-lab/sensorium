import 'package:flutter/services.dart' show AssetManifest, rootBundle;

/// Thrown when no bundled case matches: a screen that runs zero cases and
/// says "done" reads exactly like a screen that ran them.
class NoHarnessCases implements Exception {
  const NoHarnessCases(this.message);

  final String message;

  @override
  String toString() => 'NoHarnessCases: $message';
}

/// The transcripts bundled for the dev harness screens.
///
/// Both the harness-arm screen and the section-probe screen listed these
/// themselves (call census, 2026-09-22: `_caseIds` declared in two files),
/// so a change to how a case set is chosen had to be made twice.
///
/// DEV-ONLY, like the assets: `assets/harness_cases/` holds real clinical
/// transcripts and is removed before a release build (pubspec.yaml).
class HarnessCases {
  /// [ids] unless it is empty, which stops the caller: a screen that runs
  /// zero cases and says "done" reads exactly like a screen that ran them.
  static List<String> require(List<String> ids, {String prefix = ''}) {
    if (ids.isEmpty) {
      throw NoHarnessCases(
        'no bundled cases start with "$prefix" — is assets/harness_cases/ '
        'in pubspec.yaml, and does anything match?',
      );
    }
    return ids;
  }

  /// Every bundled case id, sorted, keeping those starting with [prefix].
  ///
  /// [limit] of 0 means all of them. An empty result is possible; callers
  /// pass it through [require], which is where the failure is raised. (The
  /// throw cannot live here: an exception raised after
  /// AssetManifest.loadFromAssetBundle is reported by the Flutter test
  /// binding even when the caller catches it, so it could not be tested.)
  static Future<List<String>> ids({
    String prefix = '',
    int limit = 0,
  }) async {
    // AssetManifest.json was removed in newer Flutter; the binary manifest
    // is read through this API instead.
    final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
    final ids =
        manifest
            .listAssets()
            .where(
              (k) =>
                  k.startsWith('assets/harness_cases/') && k.endsWith('.txt'),
            )
            .map((k) => k.split('/').last.replaceAll('.txt', ''))
            .where((id) => id.startsWith(prefix))
            .toList()
          ..sort();
    return limit > 0 ? ids.take(limit).toList() : ids;
  }
}
