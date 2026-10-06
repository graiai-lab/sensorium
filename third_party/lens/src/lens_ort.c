// lens_ort.c — Minimal C wrapper around ONNX Runtime C API for NER inference.
// Dynamically loads libonnxruntime.so (already bundled by sherpa-onnx).
// Exposes a simple interface: init → create_session → run → cleanup.
//
// One OrtEnv and one session table serve the whole process, and every Dart
// isolate that loads this library shares them. init and cleanup are therefore
// reference-counted: each init is matched by one cleanup, and the env is
// released only by the last. A cleanup never frees another caller's session.
// All shared state is guarded by g_lock. (2026-09-21: cleanup used to free
// every session and the env; parallel `dart test` isolates segfaulted.)

#include "lens_ort.h"
#include "onnxruntime_c_api.h"
#include <dlfcn.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <stdio.h>

static const OrtApi* g_api = NULL;
static OrtEnv* g_env = NULL;
static int g_refs = 0;  // outstanding lens_ort_init calls
static pthread_mutex_t g_lock = PTHREAD_MUTEX_INITIALIZER;
// Per thread, so one caller's failure cannot overwrite another's message.
static _Thread_local char g_error[1024] = {0};

static void set_error(const char* msg) {
    strncpy(g_error, msg, sizeof(g_error) - 1);
    g_error[sizeof(g_error) - 1] = '\0';
}

static int check_status(OrtStatus* status) {
    if (status != NULL) {
        set_error(g_api->GetErrorMessage(status));
        g_api->ReleaseStatus(status);
        return -1;
    }
    return 0;
}

// Simple session storage (max 8 concurrent sessions)
#define MAX_SESSIONS 8
static OrtSession* g_sessions[MAX_SESSIONS] = {0};

static int init_locked(void) {
    if (g_env) {
        g_refs++;
        return 0;
    }

    // Get the API - try the compiled version first, fall back to older versions.
    // sherpa-onnx may bundle an older ORT (e.g., 1.17 = API 18) while desktop
    // has a newer one (e.g., 1.23 = API 23). We only use basic APIs so any works.
    const OrtApiBase* api_base = OrtGetApiBase();
    g_api = api_base->GetApi(ORT_API_VERSION);
    if (!g_api) {
        // Try progressively older API versions
        for (int v = ORT_API_VERSION - 1; v >= 11; v--) {
            g_api = api_base->GetApi(v);
            if (g_api) break;
        }
    }
    if (!g_api) {
        set_error("Failed to get ORT API for requested version");
        return -1;
    }

    OrtStatus* status = g_api->CreateEnv(ORT_LOGGING_LEVEL_WARNING, "lens", &g_env);
    if (check_status(status) != 0) return -2;

    g_refs = 1;
    return 0;
}

int lens_ort_init(const char* lib_path) {
    (void)lib_path;
    pthread_mutex_lock(&g_lock);
    int rc = init_locked();
    pthread_mutex_unlock(&g_lock);
    return rc;
}

int64_t lens_ort_create_session(const char* model_path, int intra_op_threads) {
    // The caller holds an init reference, so g_env stays alive while unlocked.
    pthread_mutex_lock(&g_lock);
    int ready = g_api && g_env;
    pthread_mutex_unlock(&g_lock);
    if (!ready) {
        set_error("ORT not initialized");
        return 0;
    }

    OrtSessionOptions* opts = NULL;
    OrtStatus* status = g_api->CreateSessionOptions(&opts);
    if (check_status(status) != 0) return 0;

    if (intra_op_threads > 0) {
        status = g_api->SetIntraOpNumThreads(opts, intra_op_threads);
        if (check_status(status) != 0) { g_api->ReleaseSessionOptions(opts); return 0; }
    }

    status = g_api->SetSessionGraphOptimizationLevel(opts, ORT_ENABLE_ALL);
    if (check_status(status) != 0) { g_api->ReleaseSessionOptions(opts); return 0; }

    OrtSession* session = NULL;
    status = g_api->CreateSession(g_env, model_path, opts, &session);
    g_api->ReleaseSessionOptions(opts);
    if (check_status(status) != 0) return 0;

    // Store session, return 1-indexed handle
    pthread_mutex_lock(&g_lock);
    for (int i = 0; i < MAX_SESSIONS; i++) {
        if (g_sessions[i] == NULL) {
            g_sessions[i] = session;
            pthread_mutex_unlock(&g_lock);
            return i + 1;
        }
    }
    pthread_mutex_unlock(&g_lock);

    set_error("Max sessions reached");
    g_api->ReleaseSession(session);
    return 0;
}

int lens_ort_run(int64_t session_handle,
                 const int64_t* input_ids,
                 const int64_t* attention_mask,
                 int seq_len,
                 float* output_logits,
                 int num_labels) {
    if (session_handle < 1 || session_handle > MAX_SESSIONS) {
        set_error("Invalid session handle");
        return -1;
    }

    // Only the owner releases its session, and not while it is running it,
    // so the pointer stays valid after the lock is dropped.
    pthread_mutex_lock(&g_lock);
    OrtSession* session = g_sessions[session_handle - 1];
    pthread_mutex_unlock(&g_lock);
    if (!session) {
        set_error("Session not found");
        return -2;
    }

    OrtStatus* status;

    // Create memory info for CPU
    OrtMemoryInfo* mem_info = NULL;
    status = g_api->CreateCpuMemoryInfo(OrtDeviceAllocator, OrtMemTypeDefault, &mem_info);
    if (check_status(status) != 0) return -3;

    // Create input tensors [1, seq_len]
    int64_t input_shape[] = {1, (int64_t)seq_len};
    size_t input_data_len = (size_t)seq_len * sizeof(int64_t);

    OrtValue* input_ids_tensor = NULL;
    status = g_api->CreateTensorWithDataAsOrtValue(
        mem_info, (void*)input_ids, input_data_len,
        input_shape, 2, ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64,
        &input_ids_tensor);
    if (check_status(status) != 0) {
        g_api->ReleaseMemoryInfo(mem_info);
        return -4;
    }

    OrtValue* attn_mask_tensor = NULL;
    status = g_api->CreateTensorWithDataAsOrtValue(
        mem_info, (void*)attention_mask, input_data_len,
        input_shape, 2, ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64,
        &attn_mask_tensor);
    if (check_status(status) != 0) {
        g_api->ReleaseValue(input_ids_tensor);
        g_api->ReleaseMemoryInfo(mem_info);
        return -5;
    }

    // Run
    const char* input_names[] = {"input_ids", "attention_mask"};
    const char* output_names[] = {"logits"};
    const OrtValue* inputs[] = {input_ids_tensor, attn_mask_tensor};
    OrtValue* output_tensor = NULL;

    status = g_api->Run(session, NULL, input_names, inputs, 2,
                        output_names, 1, &output_tensor);

    g_api->ReleaseValue(input_ids_tensor);
    g_api->ReleaseValue(attn_mask_tensor);
    g_api->ReleaseMemoryInfo(mem_info);

    if (check_status(status) != 0) return -6;

    // Copy output logits
    float* output_data = NULL;
    status = g_api->GetTensorMutableData(output_tensor, (void**)&output_data);
    if (check_status(status) != 0) {
        g_api->ReleaseValue(output_tensor);
        return -7;
    }

    memcpy(output_logits, output_data, (size_t)seq_len * (size_t)num_labels * sizeof(float));
    g_api->ReleaseValue(output_tensor);

    return 0;
}

void lens_ort_release_session(int64_t session_handle) {
    if (session_handle < 1 || session_handle > MAX_SESSIONS) return;
    pthread_mutex_lock(&g_lock);
    OrtSession* session = g_sessions[session_handle - 1];
    g_sessions[session_handle - 1] = NULL;
    pthread_mutex_unlock(&g_lock);
    if (session) g_api->ReleaseSession(session);
}

// Drops one init reference. Only the last one releases the env, together
// with any session its owner never released.
void lens_ort_cleanup(void) {
    pthread_mutex_lock(&g_lock);
    if (g_refs > 0 && --g_refs == 0) {
        for (int i = 0; i < MAX_SESSIONS; i++) {
            if (g_sessions[i]) {
                g_api->ReleaseSession(g_sessions[i]);
                g_sessions[i] = NULL;
            }
        }
        if (g_env) {
            g_api->ReleaseEnv(g_env);
            g_env = NULL;
        }
        g_api = NULL;
    }
    pthread_mutex_unlock(&g_lock);
}

const char* lens_ort_get_error(void) {
    return g_error;
}
