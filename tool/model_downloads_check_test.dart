// Downloads every file a fresh phone downloads, through the app's own
// ModelDownloadService.downloadVerified, and checks each against the hash the
// app pins. Run before refreshing a release: a moved, deleted or re-exported
// file on Hugging Face fails here instead of on a user's phone.
//
// Gemma is downloaded by ModelManager, which pins a revision but no hash, so
// its file is hashed here and compared with GEMMA_SHA256 (the file every
// measurement used).
//
// Run from the sensorium root (needs network, ~5 GB free in DL_DIR):
//   DL_DIR=<scratch dir> DL_LOG=<log file> GEMMA_SHA256=<hex> \
//   flutter test tool/model_downloads_check_test.dart
// Each file is deleted as soon as it is checked. DL_LOG gets one line per
// file, flushed as written: OK|FAIL, model id, file, bytes, seconds, detail.
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/services/llm/model_manager.dart';
import 'package:sensorium/services/model_download_service.dart';

void main() {
  final dir = Platform.environment['DL_DIR'];
  final logPath = Platform.environment['DL_LOG'];
  final gemmaSha = Platform.environment['GEMMA_SHA256'];

  test('every downloadable model file matches its pinned hash', () async {
    expect(dir, isNotNull, reason: 'set DL_DIR');
    expect(logPath, isNotNull, reason: 'set DL_LOG');
    expect(gemmaSha, isNotNull, reason: 'set GEMMA_SHA256');
    Directory(dir!).createSync(recursive: true);
    final log = File(logPath!).openSync(mode: FileMode.append);
    void line(String s) {
      log
        ..writeStringSync('${DateTime.now().toIso8601String()} $s\n')
        ..flushSync();
    }

    final failures = <String>[];
    var checked = 0;
    for (final model in ModelDownloadService.models) {
      for (final file in model.files) {
        if (file.url == null) {
          line('SKIP ${model.id} ${file.destName} no url (not downloadable)');
          continue;
        }
        if (file.sha256 == null) {
          failures.add('${model.id}/${file.destName}: url without sha256');
          line('FAIL ${model.id} ${file.destName} url without sha256');
          continue;
        }
        final dest = '$dir/${file.destName}';
        // A destination may sit in a folder (Qwen3-ASR's tokenizer), as
        // ModelDownloadService.install creates it.
        File(dest).parent.createSync(recursive: true);
        final t = Stopwatch()..start();
        try {
          await ModelDownloadService.downloadVerified(
            file.url!,
            dest,
            sha256: file.sha256,
          );
          final bytes = File(dest).lengthSync();
          line(
            'OK ${model.id} ${file.destName} $bytes '
            '${t.elapsed.inSeconds}s',
          );
          checked++;
        } on Exception catch (e) {
          failures.add('${model.id}/${file.destName}: $e');
          line(
            'FAIL ${model.id} ${file.destName} - '
            '${t.elapsed.inSeconds}s $e',
          );
        } finally {
          final f = File(dest);
          if (f.existsSync()) f.deleteSync();
        }
      }
    }

    // Gemma: same download code, no pinned hash in the app, so hash it here.
    final gemmaDest = '$dir/${ModelManager.defaultModelFilename}';
    final t = Stopwatch()..start();
    try {
      await ModelDownloadService.downloadVerified(
        ModelManager.defaultModelUrl,
        gemmaDest,
      );
      final f = File(gemmaDest);
      final got = (await sha256.bind(f.openRead()).first).toString();
      final ok = got == gemmaSha;
      line(
        '${ok ? 'OK' : 'FAIL'} gemma ${ModelManager.defaultModelFilename} '
        '${f.lengthSync()} ${t.elapsed.inSeconds}s sha256 $got',
      );
      if (ok) {
        checked++;
      } else {
        failures.add('gemma: sha256 $got, expected $gemmaSha');
      }
    } on Exception catch (e) {
      failures.add('gemma: $e');
      line('FAIL gemma - ${t.elapsed.inSeconds}s $e');
    } finally {
      final f = File(gemmaDest);
      if (f.existsSync()) f.deleteSync();
    }

    line('summary checked=$checked failed=${failures.length}');
    log.closeSync();
    expect(failures, isEmpty);
    expect(checked, greaterThan(0));
  }, timeout: const Timeout(Duration(hours: 2)));
}
