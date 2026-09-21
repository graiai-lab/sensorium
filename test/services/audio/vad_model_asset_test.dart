import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

/// The voice-activity detector loads silero_vad_legacy.onnx from
/// assets/vad/ (AudioCaptureService passes baseAssetPath). Without the file
/// the vad package falls back to downloading it, and recording fails with
/// no network (phone, 2026-09-21). This pins the file and its bytes: the
/// CDN copy the default fetched, so detection is unchanged.
void main() {
  test('the bundled VAD model is the CDN file the package defaulted to', () {
    final f = File('assets/vad/silero_vad_legacy.onnx');
    expect(f.existsSync(), isTrue, reason: 'bundle the model; see test doc');
    expect(
      sha256.convert(f.readAsBytesSync()).toString(),
      'a35ebf52fd3ce5f1469b2a36158dba761bc47b973ea3382b3186ca15b1f5af28',
    );
  });

  test('assets/vad/ is declared in pubspec so the file ships', () {
    expect(File('pubspec.yaml').readAsStringSync(), contains('- assets/vad/'));
  });
}
