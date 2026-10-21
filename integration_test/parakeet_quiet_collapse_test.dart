// On-device validation of the parakeet quiet-audio collapse fix
// (rmsDitherPreprocess, branch parakeet-rms-dither-frontend).
//
// Drives the REAL ConversationAsrService (worker isolates, vendored sherpa,
// int8 parakeet + medasr + paraformer from the app documents dir) on:
//
//   1. Two 20s quiet OSCE windows (rms 0.073 / 0.089) that decode to ZERO
//      words without the fix and 66 / 50 words with it on desktop
//      (ossicles harness/reports/collapse_window_probe.tsv). 20s is
//      sensorium's VAD force-flush cap — exactly the segment length the
//      app feeds parakeet.
//   2. The same quiet window decoded twice — the seeded dither must yield
//      an IDENTICAL transcript (determinism matters: MDM billing levels
//      can flip on transcript changes).
//   3. The first 20s of the healthy/loud primock fixture as the
//      no-regression arm.
//
// Requires the ASR models already installed on the device (Settings ->
// model download, or tool/push_models.sh).
//
// ⚠️ WARNING: `flutter test integration_test/... -d <device>` UNINSTALLS
// the app when the run finishes, which deletes ALL app data — models,
// saved encounters, settings (observed 2026-07-20). Restore models with
// tool/push_models.sh afterwards; encounters are unrecoverable.
//
// Run on the connected device over USB:
//   flutter test integration_test/parakeet_quiet_collapse_test.dart -d <device>
//
// Each arm writes its result line to
// <appDocs>/parakeet_collapse_results.tsv IMMEDIATELY after it finishes
// (adb-pullable) and debugPrints it, so a crash mid-run still leaves the
// completed arms on disk.

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sensorium/services/asr/conversation_asr_service.dart';
import 'package:sensorium/services/audio/wav_reader.dart';

const List<String> _quietFixtures = [
  'assets/test_audio/osce_quiet_collapse_res0023_130s.wav',
  'assets/test_audio/osce_quiet_collapse_res0189_100s.wav',
];
const String _healthyFixture = 'assets/test_audio/primock57_30s.wav';
const int _appSegmentCapSamples = 20 * 16000;

Future<Float32List> _loadFixture(String assetPath) async {
  final data = await rootBundle.load(assetPath);
  return WavReader.read16kMonoPcm(
    data.buffer.asUint8List(
      data.offsetInBytes,
      data.lengthInBytes,
    ),
  );
}

int _wordCount(String text) =>
    text.trim().isEmpty ? 0 : text.trim().split(RegExp(r'\s+')).length;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('quiet OSCE segments decode on device; healthy audio intact', (
    tester,
  ) async {
    final appDir = await getApplicationDocumentsDirectory();
    final results = File('${appDir.path}/parakeet_collapse_results.tsv');
    await results.writeAsString('arm\tparakeet_words\tparakeet_text\n');

    Future<void> record(String arm, int words, String text) async {
      final line = '$arm\t$words\t${text.replaceAll('\t', ' ')}\n';
      await results.writeAsString(line, mode: FileMode.append, flush: true);
      debugPrint('COLLAPSE-TEST $arm: $words words | $text');
    }

    final asr = ConversationAsrService();
    final ok = await asr.initialize();
    expect(ok, isTrue, reason: 'ASR init failed: ${asr.statusMessage}');

    // Arm 1+2: quiet windows that collapse to 0 words without the fix.
    // Desktop fix decodes 66 / 50 words; require >=25 on device — decisive
    // against a 0-word collapse while tolerant of int8/NNAPI variation.
    final quietTexts = <String>[];
    for (final path in _quietFixtures) {
      final audio = await _loadFixture(path);
      expect(
        audio.length,
        _appSegmentCapSamples,
        reason: '$path must be exactly 20s',
      );
      final seg = await asr.processSegment(
        audio,
        Duration.zero,
        const Duration(seconds: 20),
      );
      final parakeet = seg.rawHypotheses['parakeet'] ?? '';
      quietTexts.add(parakeet);
      await record(path.split('/').last, _wordCount(parakeet), parakeet);
      expect(
        _wordCount(parakeet),
        greaterThanOrEqualTo(25),
        reason: 'quiet window still collapsing on device: "$parakeet"',
      );
    }

    // Arm 3: determinism — same audio, identical transcript.
    final repeat = await asr.processSegment(
      await _loadFixture(_quietFixtures[0]),
      Duration.zero,
      const Duration(seconds: 20),
    );
    final repeatText = repeat.rawHypotheses['parakeet'] ?? '';
    await record('determinism_repeat', _wordCount(repeatText), repeatText);
    expect(
      repeatText,
      quietTexts[0],
      reason: 'seeded dither must be deterministic on device',
    );

    // Arm 4: healthy/loud audio no-regression (first 20s, app cap).
    // Opening is "GOOD MORNING SIR, HOW CAN I HELP YOU THIS MORNING" +
    // the diarrhea complaint; a healthy decode has plenty of words and
    // the greeting.
    final healthyFull = await _loadFixture(_healthyFixture);
    final healthy = Float32List.sublistView(
      healthyFull,
      0,
      _appSegmentCapSamples,
    );
    final seg = await asr.processSegment(
      healthy,
      Duration.zero,
      const Duration(seconds: 20),
    );
    final parakeet = seg.rawHypotheses['parakeet'] ?? '';
    await record('healthy_primock_20s', _wordCount(parakeet), parakeet);
    expect(
      _wordCount(parakeet),
      greaterThanOrEqualTo(30),
      reason: 'healthy audio regressed: "$parakeet"',
    );
    expect(
      parakeet.toLowerCase(),
      contains('morning'),
      reason: 'healthy decode lost the opening greeting: "$parakeet"',
    );

    asr.dispose();
  });
}
