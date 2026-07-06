// See sensorium_silero_shim.h for the design rationale.
//
// Feeding contract (port of faster_whisper/vad.py SileroVADModel.__call__,
// fw 1.2.1): audio zero-padded to a multiple of 512; each window becomes a
// 576-sample row = [64-sample context | 512-sample window] where the
// context is the PREVIOUS window's last 64 samples (zeros for window 0);
// rows run through the model in batches of <=10000 with the LSTM h/c
// state (1x1x128 each) carried across batches. The graph scans the batch
// dimension as time internally.
#include "sensorium_silero_shim.h"

#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "ort/onnxruntime_c_api.h" // PINNED vendored header (API version 23)

#define SS_WINDOW 512
#define SS_CONTEXT 64
#define SS_ROW (SS_WINDOW + SS_CONTEXT)
#define SS_STATE 128
#define SS_BATCH 10000 // fw's encoder_batch_size

static char g_last_error[1024] = "";

static void set_error(const char * msg) {
    snprintf(g_last_error, sizeof(g_last_error), "%s", msg);
}

const char * ss_last_error(void) { return g_last_error; }

static const OrtApi * g_api = NULL;

// Resolve the OrtApi from the ALREADY-SHIPPED runtime (sherpa's), trying
// our compiled API version first, then progressively older ones — the
// lens_ort compatibility pattern. Never dlclose'd: process lifetime.
static const OrtApi * get_api(const char * ort_lib_path) {
    if (g_api != NULL) {
        return g_api;
    }
    void * lib = dlopen(ort_lib_path, RTLD_NOW | RTLD_LOCAL);
    if (lib == NULL) {
        set_error(dlerror());
        return NULL;
    }
    const OrtApiBase * (*get_base)(void) =
        (const OrtApiBase * (*)(void)) dlsym(lib, "OrtGetApiBase");
    if (get_base == NULL) {
        set_error("OrtGetApiBase not found in ONNX Runtime library");
        return NULL;
    }
    const OrtApiBase * base = get_base();
    const OrtApi * api = base->GetApi(ORT_API_VERSION);
    for (uint32_t v = ORT_API_VERSION - 1; api == NULL && v >= 11; v--) {
        api = base->GetApi(v);
    }
    if (api == NULL) {
        set_error("no compatible ORT API version (tried 23 down to 11)");
        return NULL;
    }
    g_api = api;
    return g_api;
}

static int check(const OrtApi * api, OrtStatus * status) {
    if (status != NULL) {
        set_error(api->GetErrorMessage(status));
        api->ReleaseStatus(status);
        return -1;
    }
    return 0;
}

int32_t ss_vad_probs(const char * ort_lib_path, const char * model_path,
                     const float * pcm, int32_t n_samples,
                     float ** out_probs) {
    if (n_samples <= 0) {
        set_error("n_samples must be positive");
        return -1;
    }
    const OrtApi * api = get_api(ort_lib_path);
    if (api == NULL) {
        return -1;
    }

    const int64_t n_windows = ((int64_t) n_samples + SS_WINDOW - 1) / SS_WINDOW;

    // Batched rows [n_windows][576], fw's context construction.
    float * rows = calloc((size_t) n_windows * SS_ROW, sizeof(float));
    float * probs = malloc((size_t) n_windows * sizeof(float));
    if (rows == NULL || probs == NULL) {
        free(rows);
        free(probs);
        set_error("out of memory for VAD buffers");
        return -1;
    }
    for (int64_t w = 0; w < n_windows; w++) {
        float * row = rows + w * SS_ROW;
        if (w > 0) {
            // Previous window's last 64 samples (that window is always
            // full — only the LAST window is zero-padded).
            memcpy(row, pcm + (w * SS_WINDOW - SS_CONTEXT),
                   SS_CONTEXT * sizeof(float));
        }
        const int64_t start = w * SS_WINDOW;
        const int64_t avail = n_samples - start;
        const int64_t n = avail < SS_WINDOW ? avail : SS_WINDOW;
        memcpy(row + SS_CONTEXT, pcm + start, (size_t) n * sizeof(float));
        // calloc already zero-padded the tail of the last window.
    }

    // fw session config: 1 intra + 1 inter thread, CPU arena off.
    OrtEnv * env = NULL;
    OrtSessionOptions * opts = NULL;
    OrtSession * session = NULL;
    OrtMemoryInfo * mem = NULL;
    int32_t result = -1;

    if (check(api, api->CreateEnv(ORT_LOGGING_LEVEL_ERROR, "sensorium_silero",
                                  &env)) != 0) {
        goto cleanup;
    }
    if (check(api, api->CreateSessionOptions(&opts)) != 0 ||
        check(api, api->SetIntraOpNumThreads(opts, 1)) != 0 ||
        check(api, api->SetInterOpNumThreads(opts, 1)) != 0 ||
        check(api, api->DisableCpuMemArena(opts)) != 0) {
        goto cleanup;
    }
    if (check(api, api->CreateSession(env, model_path, opts, &session)) != 0) {
        goto cleanup;
    }
    if (check(api, api->CreateCpuMemoryInfo(OrtArenaAllocator, OrtMemTypeDefault,
                                            &mem)) != 0) {
        goto cleanup;
    }

    float h[SS_STATE] = {0};
    float c[SS_STATE] = {0};
    const int64_t state_shape[3] = {1, 1, SS_STATE};
    const char * in_names[3] = {"input", "h", "c"};
    const char * out_names[3] = {"speech_probs", "hn", "cn"};

    for (int64_t off = 0; off < n_windows; off += SS_BATCH) {
        const int64_t chunk =
            n_windows - off < SS_BATCH ? n_windows - off : SS_BATCH;
        const int64_t in_shape[2] = {chunk, SS_ROW};

        OrtValue * inputs[3] = {NULL, NULL, NULL};
        OrtValue * outputs[3] = {NULL, NULL, NULL};
        int ok =
            check(api, api->CreateTensorWithDataAsOrtValue(
                           mem, rows + off * SS_ROW,
                           (size_t) chunk * SS_ROW * sizeof(float), in_shape, 2,
                           ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT,
                           &inputs[0])) == 0 &&
            check(api, api->CreateTensorWithDataAsOrtValue(
                           mem, h, sizeof(h), state_shape, 3,
                           ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT,
                           &inputs[1])) == 0 &&
            check(api, api->CreateTensorWithDataAsOrtValue(
                           mem, c, sizeof(c), state_shape, 3,
                           ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT,
                           &inputs[2])) == 0 &&
            check(api, api->Run(session, NULL, in_names,
                                (const OrtValue * const *) inputs, 3, out_names,
                                3, outputs)) == 0;
        if (ok) {
            float * p = NULL;
            float * hn = NULL;
            float * cn = NULL;
            ok = check(api, api->GetTensorMutableData(outputs[0],
                                                      (void **) &p)) == 0 &&
                 check(api, api->GetTensorMutableData(outputs[1],
                                                      (void **) &hn)) == 0 &&
                 check(api, api->GetTensorMutableData(outputs[2],
                                                      (void **) &cn)) == 0;
            if (ok) {
                memcpy(probs + off, p, (size_t) chunk * sizeof(float));
                memcpy(h, hn, sizeof(h));
                memcpy(c, cn, sizeof(c));
            }
        }
        for (int i = 0; i < 3; i++) {
            if (inputs[i] != NULL) {
                api->ReleaseValue(inputs[i]);
            }
            if (outputs[i] != NULL) {
                api->ReleaseValue(outputs[i]);
            }
        }
        if (!ok) {
            goto cleanup;
        }
    }

    *out_probs = probs;
    probs = NULL; // ownership transferred
    result = (int32_t) n_windows;

cleanup:
    if (mem != NULL) {
        api->ReleaseMemoryInfo(mem);
    }
    if (session != NULL) {
        api->ReleaseSession(session);
    }
    if (opts != NULL) {
        api->ReleaseSessionOptions(opts);
    }
    if (env != NULL) {
        api->ReleaseEnv(env);
    }
    free(rows);
    free(probs);
    return result;
}

void ss_probs_free(float * probs) { free(probs); }
