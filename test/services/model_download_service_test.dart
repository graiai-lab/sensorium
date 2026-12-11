import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/services/llm/model_manager.dart';
import 'package:sensorium/services/model_download_service.dart';

/// Serves [body] at any path from a local server for one test.
Future<HttpServer> _serve(List<int> body) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((req) async {
    req.response.contentLength = body.length;
    req.response.add(body);
    await req.response.close();
  });
  return server;
}

void main() {
  group('downloadVerified', () {
    late Directory dir;
    late HttpServer server;
    final body = utf8.encode('model bytes ' * 1000);
    final good = crypto.sha256.convert(body).toString();

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('dl_test');
      server = await _serve(body);
    });
    tearDown(() async {
      await server.close(force: true);
      await dir.delete(recursive: true);
    });

    String url() => 'http://127.0.0.1:${server.port}/f';

    test('keeps the file when the hash matches', () async {
      final dest = '${dir.path}/f';
      await ModelDownloadService.downloadVerified(url(), dest, sha256: good);
      expect(File(dest).readAsBytesSync(), body);
      expect(File('$dest.part').existsSync(), isFalse);
    });

    test('leaves nothing behind when the hash does not match', () async {
      final dest = '${dir.path}/f';
      await expectLater(
        ModelDownloadService.downloadVerified(url(), dest, sha256: '0' * 64),
        throwsA(isA<Exception>()),
      );
      expect(File(dest).existsSync(), isFalse);
      expect(File('$dest.part').existsSync(), isFalse);
    });
  });

  group('registry', () {
    // The models a fresh phone needs for conversation and dictation. Whisper
    // (sim mode) has no public host and MDM is not public, so they are
    // local-only by design (README "Build from source").
    const downloadable = {'parakeet', 'medasr', 'qwen3-asr'};
    final pinned = RegExp('/resolve/[0-9a-f]{40}/');
    final hex64 = RegExp(r'^[0-9a-f]{64}$');

    test('every downloadable model is in the registry', () {
      final ids = ModelDownloadService.models.map((m) => m.id).toSet();
      expect(ids.containsAll(downloadable), isTrue);
    });

    test('a release build may use the network (main manifest)', () {
      final manifest = File(
        'android/app/src/main/AndroidManifest.xml',
      ).readAsStringSync();
      expect(manifest, contains('android.permission.INTERNET'));
    });

    test('Gemma downloads from a pinned revision', () {
      expect(ModelManager.defaultModelUrl, matches(pinned));
    });

    for (final id in downloadable) {
      test('$id: every file has a pinned URL and a SHA-256', () {
        final model = ModelDownloadService.models.firstWhere((m) => m.id == id);
        for (final f in model.files) {
          expect(f.url, matches(pinned), reason: f.destName);
          expect(f.sha256, matches(hex64), reason: f.destName);
        }
      });
    }
  });

  group('tool/push_models.sh', () {
    // The dev push and the app's download list put files under the same
    // names, so they must be the same files. On 2026-12-09 the push sent
    // MedASR's full model.onnx as medasr.onnx while the download list
    // fetches model.int8.onnx under that name; Grey chose int8.
    final script = File('tool/push_models.sh').readAsStringSync();
    final vars = <String, String>{};
    String expand(String s) => s.replaceAllMapped(
      RegExp(r'\$\{(\w+)\}'),
      (m) => vars[m[1]] ?? m[0]!,
    );
    for (final m in RegExp(
      r'^([A-Z_][A-Z0-9_]*)=([^\s(]\S*)$',
      multiLine: true,
    ).allMatches(script)) {
      vars[m[1]!] = expand(m[2]!);
    }
    final pushed = <String, String>{
      for (final m in RegExp(
        r'^\s*"(\S+) \S+ (\S+)"$',
        multiLine: true,
      ).allMatches(script))
        m[2]!: expand(m[1]!),
    };
    final downloaded = <String, String?>{
      for (final model in ModelDownloadService.models)
        for (final f in model.files) f.destName: f.localSource,
    };

    test('pushes the file the app downloads under each shared name', () {
      final shared = pushed.keys.where(downloaded.containsKey).toList();
      expect(shared, contains('medasr.onnx'));
      expect(shared, hasLength(16));
      for (final name in shared) {
        expect(pushed[name], downloaded[name], reason: name);
      }
    });

    test('pushes every file the app downloads', () {
      expect(
        downloaded.keys.where((n) => !pushed.containsKey(n)),
        isEmpty,
      );
    });

    test('pushes nothing else but the CRF table and Gemma', () {
      expect(
        pushed.keys.where((n) => !downloaded.containsKey(n)).toSet(),
        {'mdm-ner-crf.json', 'gemma-4-E4B-it.litertlm'},
      );
    });
  });
}
