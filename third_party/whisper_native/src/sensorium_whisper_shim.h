// Sensorium whisper shim — flat C surface over the whisper.cpp fork.
//
// WHY THIS EXISTS: whisper_full_params is a ~50-field by-value struct and the
// fork inserts fields MID-STRUCT (dtw_seek, compression_ratio_thold). A Dart
// struct mirror silently corrupts every later field when the fork moves. This
// shim compiles against the PINNED vendored whisper.h (third_party/
// whisper_native/include, refreshed atomically with the .so files by
// build_whisper.sh), obtains params via whisper_full_default_params(), and
// mutates named fields — layout-proof at the C level.
//
// The validated sim-mode decode config lives HERE and only here (see
// SPEC.md Stage 8): beam 5, en, context ON, dtw_seek ON, flash-attn OFF.
#ifndef SENSORIUM_WHISPER_SHIM_H
#define SENSORIUM_WHISPER_SHIM_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct sw_ctx sw_ctx;

// Called on the whisper_full caller thread (the worker isolate's own thread)
// once per finalized segment. t0/t1 are centiseconds from the start of the
// (compacted) audio. Keep the callback body minimal — it runs on the decode
// critical path.
typedef void (*sw_segment_cb)(int32_t seg_index, int32_t n_segments,
                              int64_t t0, int64_t t1,
                              const char * text, void * user_data);

// Load the model with the validated context config (CPU, flash-attn off,
// DTW token timestamps + large-v3 alignment-head preset).
// Returns NULL on failure; sw_last_error() describes it.
sw_ctx * sw_init(const char * model_path);

// Last init/transcribe failure message (static buffer; not thread-safe across
// concurrent failures — sensorium runs one shim context at a time).
const char * sw_last_error(void);

// Blocking batch transcription with the validated decode params.
// Clears the cancel flag on entry. on_segment/user_data may be NULL.
// Returns 0 = ok, 1 = cancelled via sw_cancel, negative = whisper_full error.
int32_t sw_transcribe(sw_ctx * c, const float * pcm, int32_t n_samples,
                      int32_t n_threads, sw_segment_cb on_segment,
                      void * user_data);

// Full transcript (segments joined by '\n'). Owned by the shim; valid until
// the next sw_transcribe/sw_free on this context.
const char * sw_result_text(sw_ctx * c);

// Request abort of an in-flight sw_transcribe. Thread-safe (atomic store);
// callable from ANY thread/isolate while sw_transcribe is blocked.
void sw_cancel(sw_ctx * c);

// Free the context. Only call after sw_transcribe has returned.
// NOTE: VAD probabilities intentionally do NOT live here — whisper.cpp's
// ggml silero v5 was measured to diverge from faster-whisper inside real
// silence gaps (1 segment where fw cuts 4; 2026-07-06). The fw-exact
// source is sensorium_silero_shim.h (silero v6 via the sherpa-bundled
// ONNX Runtime).
void sw_free(sw_ctx * c);

#ifdef __cplusplus
}
#endif

#endif // SENSORIUM_WHISPER_SHIM_H
