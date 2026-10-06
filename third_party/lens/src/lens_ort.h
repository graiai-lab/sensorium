#ifndef LENS_ORT_H
#define LENS_ORT_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Initialize the ORT environment.
/// lib_path: path to libonnxruntime.so (NULL to use already-loaded library).
/// Returns 0 on success, non-zero on error.
int lens_ort_init(const char* lib_path);

/// Create a session from an ONNX model file.
/// Returns a session handle (>0) on success, 0 on error.
int64_t lens_ort_create_session(const char* model_path, int intra_op_threads);

/// Run NER inference.
/// input_ids, attention_mask: int64 arrays of length seq_len.
/// output_logits: pre-allocated float array of size seq_len * num_labels.
/// Returns 0 on success.
int lens_ort_run(int64_t session_handle,
                 const int64_t* input_ids,
                 const int64_t* attention_mask,
                 int seq_len,
                 float* output_logits,
                 int num_labels);

/// Release a session.
void lens_ort_release_session(int64_t session_handle);

/// Clean up the ORT environment.
// Drops the reference taken by one lens_ort_init. The shared env (and any
// session left unreleased) is freed only when the last reference goes.
void lens_ort_cleanup(void);

/// Get the last error message.
const char* lens_ort_get_error(void);

#ifdef __cplusplus
}
#endif

#endif // LENS_ORT_H
