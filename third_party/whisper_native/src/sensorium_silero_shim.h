// Sensorium silero shim — faster-whisper-exact VAD probabilities via the
// ONNX Runtime that sherpa-onnx ALREADY ships in this app.
//
// WHY THIS EXISTS: sim-mode compaction must reproduce faster-whisper's
// segmentation (the validated recipe). Three silero implementations were
// measured and rejected (2026-07-06, see whisper SPEC Stage 8 + the DTW
// port record): whisper.cpp's ggml silero v5 diverges in silence gaps
// (1 segment where fw cuts 4), the `vad` pub package is ~45ms/frame and
// deletes real speech on quiet audio, and both are v5 — faster-whisper
// ships silero v6. This shim runs fw's OWN silero_vad_v6.onnx with fw's
// exact feeding (64-sample carry-over context per 512-sample window,
// LSTM h/c state threaded across batches).
//
// ORT COUPLING RULE (lens_ort precedent): the ONNX Runtime inside
// sherpa-onnx is not always aligned with the newest ORT, so this shim has
// NO link-time ORT dependency. It dlopen()s the libonnxruntime.so that
// sherpa already bundles (Android: APK native dir; Linux: caller-supplied
// path), resolves OrtGetApiBase, and falls back through older API
// versions — exactly like lens/dart/src/lens_ort.c.
#ifndef SENSORIUM_SILERO_SHIM_H
#define SENSORIUM_SILERO_SHIM_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Last failure message (static buffer; one VAD pass runs at a time).
const char * ss_last_error(void);

// Run silero v6 over [pcm] (16kHz mono float32) and return per-window
// speech probabilities — one per 512-sample window, zero-padded tail:
// n_probs = ceil(n_samples / 512). Bit-parity contract with
// faster_whisper.vad.SileroVADModel.__call__.
//
// ort_lib_path: libonnxruntime.so to dlopen (bare soname OK on Android).
// model_path:   silero_vad_v6.onnx on the filesystem.
// *out_probs is malloc'd (free via ss_probs_free).
// Returns n_probs, or -1 on failure (ss_last_error() describes it).
int32_t ss_vad_probs(const char * ort_lib_path, const char * model_path,
                     const float * pcm, int32_t n_samples,
                     float ** out_probs);

void ss_probs_free(float * probs);

#ifdef __cplusplus
}
#endif

#endif // SENSORIUM_SILERO_SHIM_H
