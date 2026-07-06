// See sensorium_whisper_shim.h for the design rationale.
#include "sensorium_whisper_shim.h"

#include <stdatomic.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "whisper.h" // PINNED fork header (third_party/whisper_native/include)

#ifdef __ANDROID__
#include <android/log.h>
#endif

struct sw_ctx {
    struct whisper_context * wctx;
    atomic_int cancel;
    char * result; // joined transcript, owned
};

static char g_last_error[512] = "";

static void set_error(const char * msg) {
    snprintf(g_last_error, sizeof(g_last_error), "%s", msg);
}

const char * sw_last_error(void) { return g_last_error; }

static void sw_log_cb(enum ggml_log_level level, const char * text, void * user_data) {
    (void) user_data;
#ifdef __ANDROID__
    int prio = level >= GGML_LOG_LEVEL_ERROR ? ANDROID_LOG_ERROR : ANDROID_LOG_INFO;
    __android_log_print(prio, "whisper_shim", "%s", text);
#else
    (void) level;
    fputs(text, stderr);
#endif
}

sw_ctx * sw_init(const char * model_path) {
    whisper_log_set(sw_log_cb, NULL);

    struct whisper_context_params cparams = whisper_context_default_params();
    cparams.use_gpu              = false;
    cparams.flash_attn           = false; // DTW requires materialized attention
    cparams.dtw_token_timestamps = true;  // required by dtw_seek
    cparams.dtw_aheads_preset    = WHISPER_AHEADS_LARGE_V3;

    struct whisper_context * wctx =
        whisper_init_from_file_with_params(model_path, cparams);
    if (wctx == NULL) {
        set_error("whisper_init_from_file_with_params failed (bad path or model)");
        return NULL;
    }

    sw_ctx * c = calloc(1, sizeof(sw_ctx));
    if (c == NULL) {
        whisper_free(wctx);
        set_error("out of memory allocating sw_ctx");
        return NULL;
    }
    c->wctx = wctx;
    atomic_store(&c->cancel, 0);
    return c;
}

typedef struct {
    sw_segment_cb cb;
    void * user_data;
} segment_relay;

static void on_new_segment(struct whisper_context * wctx,
                           struct whisper_state * state, int n_new,
                           void * user_data) {
    (void) state;
    segment_relay * relay = user_data;
    if (relay == NULL || relay->cb == NULL) {
        return;
    }
    const int n_segments = whisper_full_n_segments(wctx);
    for (int i = n_segments - n_new; i < n_segments; i++) {
        relay->cb(i, n_segments,
                  whisper_full_get_segment_t0(wctx, i),
                  whisper_full_get_segment_t1(wctx, i),
                  whisper_full_get_segment_text(wctx, i), relay->user_data);
    }
}

static bool should_abort(void * user_data) {
    sw_ctx * c = user_data;
    return atomic_load(&c->cancel) != 0;
}

int32_t sw_transcribe(sw_ctx * c, const float * pcm, int32_t n_samples,
                      int32_t n_threads, sw_segment_cb on_segment,
                      void * user_data) {
    atomic_store(&c->cancel, 0);
    free(c->result);
    c->result = NULL;

    // The validated sim-mode decode config (SPEC.md Stage 8). Named-field
    // mutation on default params — never a struct literal.
    struct whisper_full_params params =
        whisper_full_default_params(WHISPER_SAMPLING_BEAM_SEARCH);
    params.beam_search.beam_size = 5;
    params.language              = "en";
    params.no_context            = false; // cross-window conditioning ON
    params.dtw_seek              = true;  // fork: DTW word-boundary window advance
    params.n_threads             = n_threads;
    params.print_progress        = false;
    params.print_realtime        = false;
    params.print_special         = false;
    params.print_timestamps      = false;

    segment_relay relay = { on_segment, user_data };
    params.new_segment_callback           = on_new_segment;
    params.new_segment_callback_user_data = &relay;
    params.abort_callback                 = should_abort;
    params.abort_callback_user_data       = c;

    const int ret = whisper_full(c->wctx, params, pcm, n_samples);
    if (atomic_load(&c->cancel) != 0) {
        return 1;
    }
    if (ret != 0) {
        set_error("whisper_full failed");
        return ret < 0 ? ret : -ret;
    }
    return 0;
}

const char * sw_result_text(sw_ctx * c) {
    free(c->result);
    c->result = NULL;

    const int n = whisper_full_n_segments(c->wctx);
    size_t total = 1;
    for (int i = 0; i < n; i++) {
        total += strlen(whisper_full_get_segment_text(c->wctx, i)) + 1;
    }
    c->result = malloc(total);
    if (c->result == NULL) {
        set_error("out of memory joining transcript");
        return "";
    }
    char * p = c->result;
    for (int i = 0; i < n; i++) {
        const char * text = whisper_full_get_segment_text(c->wctx, i);
        const size_t len = strlen(text);
        memcpy(p, text, len);
        p += len;
        *p++ = i + 1 < n ? '\n' : '\0';
    }
    if (n == 0) {
        c->result[0] = '\0';
    }
    return c->result;
}

void sw_cancel(sw_ctx * c) {
    if (c != NULL) {
        atomic_store(&c->cancel, 1);
    }
}

void sw_free(sw_ctx * c) {
    if (c == NULL) {
        return;
    }
    whisper_free(c->wctx);
    free(c->result);
    free(c);
}
