import 'dart:math' as math;
import 'dart:typed_data';

/// Waveform frontend that guards parakeet against the quiet-audio decode
/// collapse.
///
/// parakeet (sherpa `nemo_transducer`) blank-collapses entire windows of quiet
/// / far-field audio — a deletion-heavy failure that fires at the ~20-60s
/// window lengths sensorium's VAD segments reach. The fix, validated
/// full-corpus in ossicles (figshare-osce WER 22.93 -> 17.5 with zero collapse,
/// drug recall 61.5 -> 69.7, negation/numeric/laterality all up; healthy quiet
/// and loud audio unaffected), is a two-step waveform transform applied BEFORE
/// `acceptWaveform`:
///   1. RMS-normalize the signal to [targetRms] (deterministic amplitude lift),
///   2. add low-level gaussian dither (stddev [dither]) to break the feature
///      degeneracy that triggers the collapse.
///
/// Neither step alone suffices: RMS-only still collapses ~14% of hard files;
/// dither-only degrades already-quiet audio. Together they fix the collapse
/// with no regression.
///
/// The dither RNG is SEEDED from the sample content, so identical audio always
/// yields identical output — fully deterministic. This matters because the
/// downstream MDM billing level can flip on small transcript changes, so the
/// transcript must be reproducible.
///
/// Apply to parakeet ONLY. medasr and paraformer are unaffected by the collapse
/// and were validated on raw audio — do not run this on their inputs.
Float32List rmsDitherPreprocess(
  Float32List samples, {
  double targetRms = 0.1,
  double dither = 1e-3,
}) {
  final n = samples.length;
  if (n == 0) return Float32List(0);

  // Content-addressed seed (FNV-1a over the raw sample bytes): identical audio
  // -> identical dither realization -> deterministic transcript.
  final bytes = samples.buffer.asUint8List(
    samples.offsetInBytes,
    samples.lengthInBytes,
  );
  var h = 0x811c9dc5;
  for (final b in bytes) {
    h = ((h ^ b) * 0x01000193) & 0xffffffff;
  }
  final rng = math.Random(h);

  // Deterministic amplitude lift to the target RMS (skip on near-silence to
  // avoid dividing by ~0).
  var sumSq = 0.0;
  for (var i = 0; i < n; i++) {
    final s = samples[i];
    sumSq += s * s;
  }
  final rms = math.sqrt(sumSq / n);
  final gain = rms > 1e-6 ? targetRms / rms : 1.0;

  final out = Float32List(n);
  for (var i = 0; i < n; i++) {
    // Clip after gain, then add dither, then clip again — matches the validated
    // ossicles pipeline (np.clip(x*gain), then np.clip(x + dither*noise)).
    var v = samples[i] * gain;
    if (v > 1.0) {
      v = 1.0;
    } else if (v < -1.0) {
      v = -1.0;
    }
    v += dither * _nextGaussian(rng);
    if (v > 1.0) {
      v = 1.0;
    } else if (v < -1.0) {
      v = -1.0;
    }
    out[i] = v;
  }
  return out;
}

/// One sample from a standard normal distribution via the Box-Muller transform.
double _nextGaussian(math.Random rng) {
  final u1 = rng.nextDouble();
  final u2 = rng.nextDouble();
  return math.sqrt(-2.0 * math.log(u1 <= 0 ? 1e-12 : u1)) *
      math.cos(2 * math.pi * u2);
}
