// portrait_ort_bridge.h
// Minimal MIT-licensed ORT 1.24.4 (API 24) DirectML C API bridge for the
// HaloLab portrait engine. Loads DirectML.dll + onnxruntime.dll strictly by
// absolute path (process-level isolation from the host app's ORT 1.32.0).
// Compile-only: never links against onnxruntime.lib — all entry points are
// resolved via GetProcAddress at runtime.

#ifndef PORTRAIT_ORT_BRIDGE_H
#define PORTRAIT_ORT_BRIDGE_H

#include <stddef.h>
#include <stdint.h>

#ifdef _WIN32
typedef wchar_t portrait_path_char_t;
#else
typedef char portrait_path_char_t;
#endif

#ifdef __cplusplus
extern "C" {
#endif

typedef struct PortraitOrtSession PortraitOrtSession;

// Load ORT runtime library by absolute path (DirectML + onnxruntime.dll on Windows;
// libonnxruntime.dylib with optional CoreML EP on macOS).
// `runtime_dir_override` may be NULL/empty (use search order) or an explicit dir.
// Returns NULL on success, or a bridge-owned error string on failure.
const char* portrait_ort_init(const portrait_path_char_t* runtime_dir_override);

// Returns bridge-owned string like "1.24.4 (api 24)" or "(uninitialized)".
const char* portrait_ort_version(void);

// Create a session for `model_path` with device "auto" | "directml" | "coreml" | "cpu".
// On success `used_device` receives "directml", "coreml", or "cpu" (NUL-terminated,
// buffer of `used_device_len` bytes). Returns NULL on failure.
PortraitOrtSession* portrait_ort_create_session(const portrait_path_char_t* model_path,
                                                const char* device,
                                                char* used_device,
                                                int used_device_len);

void portrait_ort_destroy_session(PortraitOrtSession* session);

// Query the (possibly symbolic) input tensor shape of a session.
// Returns 0 on success; dims may contain -1 for dynamic axes.
int portrait_ort_input_info(PortraitOrtSession* session,
                            char* name_buf, int name_len,
                            int64_t* dims, int max_dims,
                            int* out_rank, int* out_is_float);

int portrait_ort_input_info_at(PortraitOrtSession* session,
                               int input_index,
                               char* name_buf, int name_len,
                               int64_t* dims, int max_dims,
                               int* out_rank, int* out_is_float);

// Run a model with N float32 inputs (e.g. LaMa image + mask).
int portrait_ort_run_multi(PortraitOrtSession* session,
                           const char** input_names,
                           const float** datas, const size_t* data_bytes,
                           const int64_t** dims_arr, const int* ranks,
                           int input_count,
                           char*** out_names,
                           float*** out_data,
                           int64_t** out_dims,
                           int** out_ranks,
                           int* out_count);

// Run a single-input float32 model.
//   data        : CPU float32 tensor bytes (row-major, dims order asgiven)
//   dims/rank   : concrete input shape (symbolic axes must be resolved)
// Outputs (all bridge-owned, release with the free functions):
//   out_names   : char** array of output names
//   out_data    : float** array of output buffers
//   out_dims    : int64_t* flat concatenated per-output dims
//   out_ranks   : int* per-output rank
//   out_count   : number of outputs
// Returns 0 on success, 1 on ORT failure (incl. GPU OOM), 2 on bad args.
int portrait_ort_run(PortraitOrtSession* session,
                    const char* input_name,
                    const float* data, size_t data_bytes,
                    const int64_t* dims, int rank,
                    char*** out_names,
                    float*** out_data,
                    int64_t** out_dims,
                    int** out_ranks,
                    int* out_count);

void portrait_ort_free_buffer(void* ptr);
void portrait_ort_free_string(char* ptr);
void portrait_ort_free_string_array(char** arr, int count);

const char* portrait_ort_last_error(void);

// Release everything (sessions, env). Safe to call twice.
void portrait_ort_shutdown(void);

#ifdef __cplusplus
}
#endif

#endif // PORTRAIT_ORT_BRIDGE_H
