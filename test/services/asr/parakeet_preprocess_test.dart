import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/services/asr/parakeet_preprocess.dart';

double _rms(Float32List x) {
  if (x.isEmpty) return 0;
  var s = 0.0;
  for (final v in x) {
    s += v * v;
  }
  return math.sqrt(s / x.length);
}

/// A quiet sine tone (rms ~0.014) unless [amp] overrides it.
Float32List _sine({int n = 16000, double amp = 0.02, double freq = 220}) {
  final out = Float32List(n);
  for (var i = 0; i < n; i++) {
    out[i] = amp * math.sin(2 * math.pi * freq * i / 16000);
  }
  return out;
}

void main() {
  group('rmsDitherPreprocess', () {
    test('lifts a quiet signal to the target RMS', () {
      final out = rmsDitherPreprocess(_sine()); // rms ~0.014 -> 0.1
      expect(_rms(out), closeTo(0.1, 0.01));
    });

    test('is deterministic — identical audio yields identical output', () {
      final a = _sine();
      final b = Float32List.fromList(a); // same content, different buffer
      final o1 = rmsDitherPreprocess(a);
      final o2 = rmsDitherPreprocess(b);
      expect(o1.length, o2.length);
      for (var i = 0; i < o1.length; i++) {
        expect(o1[i], o2[i], reason: 'sample $i not deterministic');
      }
    });

    test('adds dither — output differs from a pure gain', () {
      final x = _sine(amp: 0.1); // already at target, gain ~= 1
      final out = rmsDitherPreprocess(x);
      var anyDiff = false;
      for (var i = 0; i < x.length; i++) {
        if ((out[i] - x[i]).abs() > 1e-9) {
          anyDiff = true;
          break;
        }
      }
      expect(anyDiff, isTrue, reason: 'dither should perturb the samples');
    });

    test('dither is small — output stays close to the gained signal', () {
      final x = _sine(amp: 0.1);
      final out = rmsDitherPreprocess(x);
      var maxDev = 0.0;
      for (var i = 0; i < x.length; i++) {
        maxDev = math.max(maxDev, (out[i] - x[i]).abs());
      }
      expect(maxDev, lessThan(0.05)); // ~1e-3 stddev, a few sigma at most
    });

    test('output stays within [-1, 1] even for loud input', () {
      final out = rmsDitherPreprocess(_sine(amp: 0.9));
      for (final v in out) {
        expect(v, inInclusiveRange(-1.0, 1.0));
      }
    });

    test('empty input returns empty output', () {
      expect(rmsDitherPreprocess(Float32List(0)).length, 0);
    });

    test('near-silent input does not divide by zero or produce NaN', () {
      final out = rmsDitherPreprocess(Float32List(16000)); // all zeros
      for (final v in out) {
        expect(v.isNaN, isFalse);
        expect(v.isFinite, isTrue);
        expect(v, inInclusiveRange(-1.0, 1.0));
      }
    });
  });
}
