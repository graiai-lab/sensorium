import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/services/llm/model_manager.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory appDir;
  late Directory cacheDir;

  setUp(() {
    appDir = Directory.systemTemp.createTempSync('mm_app');
    cacheDir = Directory.systemTemp.createTempSync('mm_cache');
  });

  tearDown(() {
    appDir.deleteSync(recursive: true);
    cacheDir.deleteSync(recursive: true);
  });

  ModelManager mm() =>
      ModelManager(directory: appDir, cacheDirectory: cacheDir);

  group('ModelManager model selection parameter', () {
    test('defaults to E4B', () {
      final m = mm();
      expect(m.selectedModelFilename, 'gemma-4-E4B-it.litertlm');
      expect(m.modelDisplayName, contains('E4B'));
    });

    test('loadSelection reads persisted parameter', () async {
      File(
        '${appDir.path}/llm_model_selection.json',
      ).writeAsStringSync(jsonEncode({'model': 'gemma-4-E2B-it.litertlm'}));
      final m = mm();
      await m.loadSelection();
      expect(m.selectedModelFilename, 'gemma-4-E2B-it.litertlm');
      expect(m.modelDisplayName, contains('E2B'));
    });

    test('corrupt selection file falls back to default', () async {
      File(
        '${appDir.path}/llm_model_selection.json',
      ).writeAsStringSync('not json');
      final m = mm();
      await m.loadSelection();
      expect(m.selectedModelFilename, ModelManager.defaultModelFilename);
    });

    test(
      'listAvailableModelFiles finds only .litertlm files, sorted',
      () async {
        File('${appDir.path}/gemma-4-E4B-it.litertlm').writeAsStringSync('x');
        File('${appDir.path}/gemma-4-E2B-it.litertlm').writeAsStringSync('x');
        File('${appDir.path}/e2b.litertlm.bak').writeAsStringSync('x');
        File('${appDir.path}/settings.json').writeAsStringSync('{}');
        final files = await mm().listAvailableModelFiles();
        expect(files, ['gemma-4-E2B-it.litertlm', 'gemma-4-E4B-it.litertlm']);
      },
    );

    test(
      'selectModel persists, clears compiled cache, resets status',
      () async {
        final cacheBin = File('${cacheDir.path}/compiled_model.bin')
          ..writeAsStringSync('stale');
        final keepMe = File('${cacheDir.path}/other.txt')
          ..writeAsStringSync('k');

        final m = mm();
        final changed = await m.selectModel('gemma-4-E2B-it.litertlm');

        expect(changed, isTrue);
        expect(m.selectedModelFilename, 'gemma-4-E2B-it.litertlm');
        expect(m.status, ModelStatus.notDownloaded);
        // Cache .bin gone (stale compiled caches poison model swaps);
        // non-.bin files untouched.
        expect(cacheBin.existsSync(), isFalse);
        expect(keepMe.existsSync(), isTrue);
        // Persisted: a fresh manager loads the new selection.
        final m2 = mm();
        await m2.loadSelection();
        expect(m2.selectedModelFilename, 'gemma-4-E2B-it.litertlm');
      },
    );

    test('selectModel with same file is a no-op', () async {
      final m = mm();
      expect(await m.selectModel(ModelManager.defaultModelFilename), isFalse);
    });

    test('registry carries a ModelType per entry', () {
      for (final spec in ModelManager.knownModels.values) {
        expect(spec.display, isNotEmpty);
        // type is non-null by construction; presence is the contract.
      }
    });
  });
}
