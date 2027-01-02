// portrait_ort_bridge.cpp
// Minimal MIT-licensed ORT 1.24.4 DirectML C API bridge for the HaloLab
// portrait engine. Mirrors the probe_dml preload strategy: DirectML.dll is
// loaded first by absolute path, then onnxruntime.dll (DirectML build).
// All API entry points are resolved with GetProcAddress — this translation
// unit is compiled with /c and never links against onnxruntime.lib, keeping
// the engine process fully isolated from the host app's ORT 1.32.0.

#ifdef _WIN32
#  define NOMINMAX
#  include <windows.h>
#  include <objbase.h>
#  define PORTRAIT_STRDUP _strdup
#else
#  include <dlfcn.h>
#  include <limits.h>
#  include <sys/stat.h>
#  include <unistd.h>
#  if defined(__APPLE__)
#    include <mach-o/dyld.h>
#  endif
#  define PORTRAIT_STRDUP strdup
#endif

#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <mutex>
#include <new>
#include <string>
#include <vector>

#include "portrait_ort_bridge.h"

#include "onnxruntime_c_api.h"

#ifdef _WIN32
#  if ORT_API_VERSION != 24
#    error "This bridge targets ORT API 24 (Microsoft.ML.OnnxRuntime.DirectML 1.24.4). Point build.rs at the matching header."
#  endif
#else
#  if ORT_API_VERSION < 20
#    error "macOS/POSIX portrait bridge requires ONNX Runtime C API >= 20."
#  endif
#endif

namespace {

const OrtApi* g_api = nullptr;
OrtEnv* g_env = nullptr;
OrtMemoryInfo* g_mem = nullptr;
#ifdef _WIN32
HMODULE g_h_dml = nullptr;
HMODULE g_h_ort = nullptr;
#else
void* g_h_ort = nullptr;
#endif
std::mutex g_mutex;

typedef const OrtApiBase* (ORT_API_CALL* OrtGetApiBaseFn)(void);
#ifdef _WIN32
typedef OrtStatus* (ORT_API_CALL* AppendDmlFn)(OrtSessionOptions*, int);
#else
typedef OrtStatus* (*AppendCoreMlFn)(OrtSessionOptions*, uint32_t);
#endif

thread_local char g_last_error[1024] = {0};

void set_last_error(const char* msg) {
  if (!msg) return;
  snprintf(g_last_error, sizeof(g_last_error), "%s", msg);
}

const char* null_str(const char* s) { return s ? s : ""; }

bool check_status(const char* what, OrtStatus* st) {
  if (!st) return true;
  const char* msg = g_api->GetErrorMessage(st);
  snprintf(g_last_error, sizeof(g_last_error), "%s: %s", what, msg ? msg : "(no message)");
  g_api->ReleaseStatus(st);
  return false;
}

#ifdef _WIN32
std::wstring env_wstring(const wchar_t* name) {
  const DWORD len = GetEnvironmentVariableW(name, nullptr, 0);
  if (len == 0) return L"";
  std::wstring buf(len, L'\0');
  DWORD n = GetEnvironmentVariableW(name, &buf[0], len);
  if (n == 0 || n >= len) return L"";
  buf.resize(n);
  return buf;
}

std::wstring join_path(const std::wstring& dir, const wchar_t* file) {
  if (dir.empty()) return std::wstring(file);
  std::wstring p = dir;
  if (p.back() != L'\\' && p.back() != L'/') p.push_back(L'\\');
  p += file;
  return p;
}

bool file_exists(const std::wstring& path) {
  DWORD attrs = GetFileAttributesW(path.c_str());
  return attrs != INVALID_FILE_ATTRIBUTES && !(attrs & FILE_ATTRIBUTE_DIRECTORY);
}

// Locate onnxruntime.dll: explicit dir -> HALOLAB_PORTRAIT_RUNTIME -> exeDir\runtime
// -> E:\HaloLabModels\runtime\probe_dml -> E:\HaloLabModels\runtime\ort_dml\1.24.4.
HMODULE load_ort_dll(const std::wstring& explicit_dir) {
  std::vector<std::wstring> candidates;
  if (!explicit_dir.empty() && file_exists(join_path(explicit_dir, L"onnxruntime.dll"))) {
    candidates.push_back(join_path(explicit_dir, L"onnxruntime.dll"));
  }
  {
    std::wstring d = env_wstring(L"HALOLAB_PORTRAIT_RUNTIME");
    if (!d.empty() && file_exists(join_path(d, L"onnxruntime.dll"))) {
      candidates.push_back(join_path(d, L"onnxruntime.dll"));
    }
  }
  wchar_t exe_buf[MAX_PATH] = {0};
  if (GetModuleFileNameW(nullptr, exe_buf, MAX_PATH) > 0) {
    std::wstring exe(exe_buf);
    size_t slash = exe.find_last_of(L"\\/");
    if (slash != std::wstring::npos) {
      std::wstring exe_dir = exe.substr(0, slash);
      if (file_exists(join_path(exe_dir, L"runtime\\onnxruntime.dll"))) {
        candidates.push_back(join_path(exe_dir, L"runtime\\onnxruntime.dll"));
      }
    }
  }
  if (file_exists(L"E:\\HaloLabModels\\runtime\\ort_dml\\1.24.4\\runtimes\\win-x64\\native\\onnxruntime.dll")) {
    candidates.push_back(
        L"E:\\HaloLabModels\\runtime\\ort_dml\\1.24.4\\runtimes\\win-x64\\native\\onnxruntime.dll");
  }
  if (file_exists(L"E:\\HaloLabModels\\runtime\\probe_dml\\onnxruntime.dll")) {
    candidates.push_back(L"E:\\HaloLabModels\\runtime\\probe_dml\\onnxruntime.dll");
  }

  for (const auto& p : candidates) {
    size_t slash = p.find_last_of(L"\\/");
    if (slash != std::wstring::npos) {
      std::wstring prov = p.substr(0, slash + 1) + L"onnxruntime_providers_shared.dll";
      if (file_exists(prov)) LoadLibraryExW(prov.c_str(), nullptr, LOAD_WITH_ALTERED_SEARCH_PATH);
    }
    HMODULE h = LoadLibraryExW(p.c_str(), nullptr, LOAD_WITH_ALTERED_SEARCH_PATH);
    if (h) return h;
  }
  set_last_error("onnxruntime.dll not found in search path");
  return nullptr;
}

// Locate DirectML.dll: runtimeDir -> HALOLAB_DIRECTML ->
// E:\HaloLabModels\runtime\directml\1.15.4.
HMODULE load_directml_dll(const std::wstring& runtime_dir) {
  std::vector<std::wstring> candidates;
  if (!runtime_dir.empty() && file_exists(join_path(runtime_dir, L"DirectML.dll"))) {
    candidates.push_back(join_path(runtime_dir, L"DirectML.dll"));
  }
  {
    std::wstring d = env_wstring(L"HALOLAB_DIRECTML");
    if (!d.empty() && file_exists(join_path(d, L"DirectML.dll"))) {
      candidates.push_back(join_path(d, L"DirectML.dll"));
    }
  }
  wchar_t exe_buf[MAX_PATH] = {0};
  if (GetModuleFileNameW(nullptr, exe_buf, MAX_PATH) > 0) {
    std::wstring exe(exe_buf);
    size_t slash = exe.find_last_of(L"\\/");
    if (slash != std::wstring::npos) {
      std::wstring p = exe.substr(0, slash) + L"\\runtime\\DirectML.dll";
      if (file_exists(p)) candidates.push_back(p);
    }
  }
  if (file_exists(L"E:\\HaloLabModels\\runtime\\directml\\1.15.4\\bin\\x64-win\\DirectML.dll")) {
    candidates.push_back(L"E:\\HaloLabModels\\runtime\\directml\\1.15.4\\bin\\x64-win\\DirectML.dll");
  }
  if (file_exists(L"E:\\HaloLabModels\\runtime\\probe_dml\\DirectML.dll")) {
    candidates.push_back(L"E:\\HaloLabModels\\runtime\\probe_dml\\DirectML.dll");
  }
  for (const auto& p : candidates) {
    HMODULE h = LoadLibraryExW(p.c_str(), nullptr, LOAD_WITH_ALTERED_SEARCH_PATH);
    if (h) return h;
  }
  // DirectML is optional when running on CPU.
  return nullptr;
}

AppendDmlFn resolve_append_dml() {
  if (!g_h_ort) return nullptr;
  return reinterpret_cast<AppendDmlFn>(
      GetProcAddress(g_h_ort, "OrtSessionOptionsAppendExecutionProvider_DML"));
}
#else
std::string env_string(const char* name) {
  const char* v = std::getenv(name);
  return v ? std::string(v) : std::string();
}

std::string join_path(const std::string& dir, const char* file) {
  if (dir.empty()) return std::string(file);
  std::string p = dir;
  if (p.back() != '/') p.push_back('/');
  p += file;
  return p;
}

bool file_exists(const std::string& path) {
  struct stat st {};
  return stat(path.c_str(), &st) == 0 && S_ISREG(st.st_mode);
}

std::string executable_dir() {
#if defined(__APPLE__)
  uint32_t size = 0;
  _NSGetExecutablePath(nullptr, &size);
  if (size == 0) return "";
  std::string buf(size, '\0');
  if (_NSGetExecutablePath(&buf[0], &size) != 0) return "";
  char resolved[PATH_MAX] = {0};
  const char* real = realpath(buf.c_str(), resolved);
  std::string exe = real ? std::string(real) : std::string(buf.c_str());
#else
  char buf[PATH_MAX] = {0};
  ssize_t n = readlink("/proc/self/exe", buf, sizeof(buf) - 1);
  if (n <= 0) return "";
  std::string exe(buf, static_cast<size_t>(n));
#endif
  size_t slash = exe.find_last_of('/');
  return slash == std::string::npos ? "" : exe.substr(0, slash);
}

void* load_ort_dylib(const std::string& explicit_dir) {
  const char* lib_name =
#if defined(__APPLE__)
      "libonnxruntime.dylib";
#else
      "libonnxruntime.so";
#endif
  std::vector<std::string> candidates;
  if (!explicit_dir.empty()) {
    candidates.push_back(join_path(explicit_dir, lib_name));
  }
  {
    std::string d = env_string("HALOLAB_PORTRAIT_RUNTIME");
    if (!d.empty()) candidates.push_back(join_path(d, lib_name));
  }
  std::string exe_dir = executable_dir();
  if (!exe_dir.empty()) {
    candidates.push_back(join_path(exe_dir, std::string("runtime/").append(lib_name).c_str()));
    candidates.push_back(join_path(exe_dir, std::string("../Frameworks/").append(lib_name).c_str()));
    candidates.push_back(join_path(exe_dir, std::string("../../Frameworks/").append(lib_name).c_str()));
    candidates.push_back(join_path(exe_dir, lib_name));
  }
  for (const auto& p : candidates) {
    if (!file_exists(p)) continue;
    void* h = dlopen(p.c_str(), RTLD_NOW | RTLD_LOCAL);
    if (h) return h;
  }
  // Final fallback: let dyld resolve via @rpath
  void* h = dlopen(lib_name, RTLD_NOW | RTLD_LOCAL);
  if (h) return h;
  const char* err = dlerror();
  snprintf(g_last_error, sizeof(g_last_error),
           "%s not found in search path (%s)", lib_name, err ? err : "unknown");
  return nullptr;
}

AppendCoreMlFn resolve_append_coreml() {
  if (!g_h_ort) return nullptr;
  return reinterpret_cast<AppendCoreMlFn>(
      dlsym(g_h_ort, "OrtSessionOptionsAppendExecutionProvider_CoreML"));
}
#endif

struct SessionCore {
  OrtSession* session = nullptr;
  char used_device[16] = "cpu";
  bool gpu_attached = false;
  std::mutex run_mutex;
};

size_t tensor_elem_count(const int64_t* dims, int rank) {
  size_t n = 1;
  for (int i = 0; i < rank; ++i) {
    if (dims[i] <= 0) return 0;
    n *= static_cast<size_t>(dims[i]);
  }
  return n;
}

} // namespace

extern "C" {

const char* portrait_ort_init(const portrait_path_char_t* runtime_dir_override) {
  std::lock_guard<std::mutex> lock(g_mutex);
  if (g_env) return nullptr; // already initialized

#ifdef _WIN32
  std::wstring explicit_dir = runtime_dir_override ? runtime_dir_override : L"";
  if (explicit_dir.empty()) {
    explicit_dir = env_wstring(L"HALOLAB_PORTRAIT_RUNTIME");
  }

  // Preload DirectML 1.15.4 by absolute path BEFORE onnxruntime.dll so ORT's
  // DirectML provider binds to the preloaded 1.15.4 module.
  g_h_dml = load_directml_dll(explicit_dir);
  g_h_ort = load_ort_dll(explicit_dir);
  if (!g_h_ort) return g_last_error;

  auto get_base = reinterpret_cast<OrtGetApiBaseFn>(
      GetProcAddress(g_h_ort, "OrtGetApiBase"));
#else
  std::string explicit_dir = runtime_dir_override ? runtime_dir_override : "";
  if (explicit_dir.empty()) {
    explicit_dir = env_string("HALOLAB_PORTRAIT_RUNTIME");
  }
  g_h_ort = load_ort_dylib(explicit_dir);
  if (!g_h_ort) return g_last_error;

  auto get_base = reinterpret_cast<OrtGetApiBaseFn>(
      dlsym(g_h_ort, "OrtGetApiBase"));
#endif
  if (!get_base) {
    set_last_error("OrtGetApiBase export missing from onnxruntime library");
    return g_last_error;
  }
  const OrtApiBase* base = get_base();
  g_api = base->GetApi(ORT_API_VERSION);
  if (!g_api) {
    snprintf(g_last_error, sizeof(g_last_error),
             "GetApi(%d) returned null (ORT build mismatch)", ORT_API_VERSION);
    return g_last_error;
  }
  if (!check_status("CreateEnv", g_api->CreateEnv(ORT_LOGGING_LEVEL_ERROR, "halolab_portrait", &g_env))) {
    return g_last_error;
  }
  if (!check_status("CreateCpuMemoryInfo",
                    g_api->CreateCpuMemoryInfo(OrtArenaAllocator, OrtMemTypeDefault, &g_mem))) {
    return g_last_error;
  }
  g_last_error[0] = '\0';
  return nullptr;
}

const char* portrait_ort_version(void) {
  if (!g_api || !g_h_ort) return "(uninitialized)";
  static char buf[64];
#ifdef _WIN32
  auto get_base = reinterpret_cast<OrtGetApiBaseFn>(GetProcAddress(g_h_ort, "OrtGetApiBase"));
#else
  auto get_base = reinterpret_cast<OrtGetApiBaseFn>(dlsym(g_h_ort, "OrtGetApiBase"));
#endif
  if (!get_base) return "(uninitialized)";
  const OrtApiBase* base = get_base();
  snprintf(buf, sizeof(buf), "%s (api %d)", base->GetVersionString(), ORT_API_VERSION);
  return buf;
}

PortraitOrtSession* portrait_ort_create_session(const portrait_path_char_t* model_path,
                                                const char* device,
                                                char* used_device,
                                                int used_device_len) {
  if (!g_api || !g_env || !model_path) {
    set_last_error("Bridge not initialized or bad model path");
    return nullptr;
  }
  const char* dev = device ? device : "auto";
  std::lock_guard<std::mutex> lock(g_mutex);

  auto core = std::make_unique<SessionCore>();
  OrtSessionOptions* opts = nullptr;
  if (!check_status("CreateSessionOptions", g_api->CreateSessionOptions(&opts))) {
    return nullptr;
  }
  g_api->SetIntraOpNumThreads(opts, 0);
  g_api->SetSessionGraphOptimizationLevel(opts, ORT_ENABLE_ALL);

#ifdef _WIN32
  const char* gpu_name = "directml";
  bool want_gpu = (std::strcmp(dev, "directml") == 0) || (std::strcmp(dev, "auto") == 0);
  bool strict_gpu = (std::strcmp(dev, "directml") == 0);
  if (want_gpu) {
    AppendDmlFn append_dml = resolve_append_dml();
    if (!append_dml || !g_h_dml) {
      if (strict_gpu) {
        g_api->ReleaseSessionOptions(opts);
        set_last_error("DirectML requested but unavailable (onnxruntime.dll DirectML export "
                       "or DirectML.dll missing)");
        return nullptr;
      }
    } else {
      OrtStatus* st = append_dml(opts, 0);
      if (st) {
        g_api->ReleaseStatus(st);
        if (strict_gpu) {
          g_api->ReleaseSessionOptions(opts);
          set_last_error("OrtSessionOptionsAppendExecutionProvider_DML failed");
          return nullptr;
        }
      } else {
        // DirectML EP requires sequential execution and disabled memory pattern.
        OrtStatus* st_mp = g_api->DisableMemPattern(opts);
        if (st_mp) g_api->ReleaseStatus(st_mp);
        OrtStatus* st_em = g_api->SetSessionExecutionMode(opts, ORT_SEQUENTIAL);
        if (st_em) g_api->ReleaseStatus(st_em);
        core->gpu_attached = true;
      }
    }
  }
#else
  const char* gpu_name = "coreml";
  bool want_gpu = (std::strcmp(dev, "coreml") == 0) ||
                  (std::strcmp(dev, "directml") == 0) ||
                  (std::strcmp(dev, "gpu") == 0) ||
                  (std::strcmp(dev, "auto") == 0);
  bool strict_gpu = (std::strcmp(dev, "coreml") == 0);
  if (want_gpu) {
    AppendCoreMlFn append_coreml = resolve_append_coreml();
    if (!append_coreml) {
      if (strict_gpu) {
        g_api->ReleaseSessionOptions(opts);
        set_last_error("CoreML requested but OrtSessionOptionsAppendExecutionProvider_CoreML is missing");
        return nullptr;
      }
    } else {
      // coreml_flags = 0 (allow CPU/GPU/ANE default dispatch with subgraphs).
      OrtStatus* st = append_coreml(opts, 0);
      if (st) {
        g_api->ReleaseStatus(st);
        if (strict_gpu) {
          g_api->ReleaseSessionOptions(opts);
          set_last_error("OrtSessionOptionsAppendExecutionProvider_CoreML failed");
          return nullptr;
        }
      } else {
        core->gpu_attached = true;
      }
    }
  }
#endif

  if (!check_status("CreateSession", g_api->CreateSession(g_env, model_path, opts, &core->session))) {
    g_api->ReleaseSessionOptions(opts);
    if (core->gpu_attached && !strict_gpu) {
      // auto mode: retry with pure CPU options when GPU/CoreML session creation fails.
      core->gpu_attached = false;
      OrtSessionOptions* cpu_opts = nullptr;
      if (check_status("CreateSessionOptions(cpu)", g_api->CreateSessionOptions(&cpu_opts))) {
        g_api->SetIntraOpNumThreads(cpu_opts, 0);
        g_api->SetSessionGraphOptimizationLevel(cpu_opts, ORT_ENABLE_ALL);
        bool ok_cpu = check_status("CreateSession(cpu)",
                                   g_api->CreateSession(g_env, model_path, cpu_opts, &core->session));
        g_api->ReleaseSessionOptions(cpu_opts);
        if (ok_cpu) {
          core->gpu_attached = false;
        } else {
          return nullptr;
        }
      } else {
        return nullptr;
      }
    } else {
      return nullptr;
    }
  }
  g_api->ReleaseSessionOptions(opts);

  std::snprintf(core->used_device, sizeof(core->used_device), "%s",
                core->gpu_attached ? gpu_name : "cpu");
  if (used_device && used_device_len > 0) {
    std::snprintf(used_device, used_device_len, "%s", core->used_device);
  }
  return reinterpret_cast<PortraitOrtSession*>(core.release());
}

void portrait_ort_destroy_session(PortraitOrtSession* session) {
  if (!session || !g_api) return;
  std::lock_guard<std::mutex> lock(g_mutex);
  auto core = reinterpret_cast<SessionCore*>(session);
  if (core->session) g_api->ReleaseSession(core->session);
  delete core;
}

int portrait_ort_input_info(PortraitOrtSession* session, char* name_buf, int name_len,
                            int64_t* dims, int max_dims, int* out_rank, int* out_is_float) {
  return portrait_ort_input_info_at(session, 0, name_buf, name_len, dims, max_dims, out_rank, out_is_float);
}

int portrait_ort_input_info_at(PortraitOrtSession* session, int input_index, char* name_buf, int name_len,
                               int64_t* dims, int max_dims, int* out_rank, int* out_is_float) {
  if (!session || !g_api || input_index < 0) return 2;
  auto core = reinterpret_cast<SessionCore*>(session);
  OrtAllocator* alloc = nullptr;
  if (!check_status("GetAllocatorWithDefaultOptions", g_api->GetAllocatorWithDefaultOptions(&alloc))) {
    return 1;
  }
  char* name = nullptr;
  if (!check_status("SessionGetInputName", g_api->SessionGetInputName(core->session, input_index, alloc, &name))) {
    return 1;
  }
  if (name_buf && name_len > 0) {
    snprintf(name_buf, name_len, "%s", name);
  }
  g_api->AllocatorFree(alloc, name);

  OrtTypeInfo* type = nullptr;
  if (!check_status("SessionGetInputTypeInfo", g_api->SessionGetInputTypeInfo(core->session, input_index, &type))) {
    return 1;
  }
  const OrtTensorTypeAndShapeInfo* tensor = nullptr;
  if (!check_status("CastTypeInfoToTensorInfo",
                    g_api->CastTypeInfoToTensorInfo(type, &tensor))) {
    g_api->ReleaseTypeInfo(type);
    return 1;
  }
  size_t rank = 0;
  if (!check_status("GetDimensionsCount", g_api->GetDimensionsCount(tensor, &rank))) {
    g_api->ReleaseTypeInfo(type);
    return 1;
  }
  if (out_rank) *out_rank = static_cast<int>(rank);
  if (dims && max_dims > 0) {
    size_t n = std::min<size_t>(rank, max_dims);
    if (!check_status("GetDimensions", g_api->GetDimensions(tensor, dims, n))) {
      g_api->ReleaseTypeInfo(type);
      return 1;
    }
  }
  ONNXTensorElementDataType dtype = ONNX_TENSOR_ELEMENT_DATA_TYPE_UNDEFINED;
  if (!check_status("GetTensorElementType", g_api->GetTensorElementType(tensor, &dtype))) {
    g_api->ReleaseTypeInfo(type);
    return 1;
  }
  if (out_is_float) *out_is_float = (dtype == ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT);
  g_api->ReleaseTypeInfo(type);
  return 0;
}

int portrait_ort_run(PortraitOrtSession* session, const char* input_name, const float* data,
                     size_t data_bytes, const int64_t* dims, int rank, char*** out_names,
                     float*** out_data, int64_t** out_dims, int** out_ranks, int* out_count) {
  return portrait_ort_run_multi(session, &input_name, &data, &data_bytes, &dims, &rank, 1,
                                out_names, out_data, out_dims, out_ranks, out_count);
}

int portrait_ort_run_multi(PortraitOrtSession* session,
                           const char** input_names,
                           const float** datas, const size_t* data_bytes,
                           const int64_t** dims_arr, const int* ranks,
                           int input_count,
                           char*** out_names, float*** out_data, int64_t** out_dims,
                           int** out_ranks, int* out_count) {
  if (!session || !g_api || !input_names || !datas || !data_bytes || !dims_arr || !ranks || input_count <= 0) return 2;
  if (!out_names || !out_data || !out_dims || !out_ranks || !out_count) return 2;
  auto core = reinterpret_cast<SessionCore*>(session);

  std::vector<std::string> in_name_strs;
  std::vector<const char*> in_names_c;
  std::vector<OrtValue*> input_values(input_count, nullptr);
  for (int i = 0; i < input_count; ++i) {
    if (!input_names[i] || !datas[i] || !dims_arr[i] || ranks[i] <= 0) {
      for (auto* prev : input_values) if (prev) g_api->ReleaseValue(prev);
      set_last_error("Invalid input tensor descriptor");
      return 2;
    }
    size_t elems = tensor_elem_count(dims_arr[i], ranks[i]);
    if (elems == 0 || elems * sizeof(float) != data_bytes[i]) {
      for (auto* prev : input_values) if (prev) g_api->ReleaseValue(prev);
      set_last_error("Input tensor byte size does not match dims");
      return 2;
    }
    in_name_strs.emplace_back(input_names[i]);
    OrtValue* v = nullptr;
    if (!check_status("CreateTensorWithDataAsOrtValue",
                      g_api->CreateTensorWithDataAsOrtValue(g_mem, const_cast<float*>(datas[i]),
                                                            data_bytes[i], const_cast<int64_t*>(dims_arr[i]),
                                                            ranks[i], ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT,
                                                            &v))) {
      for (auto* prev : input_values) if (prev) g_api->ReleaseValue(prev);
      return 1;
    }
    input_values[i] = v;
  }
  for (auto& s : in_name_strs) in_names_c.push_back(s.c_str());

  size_t num_outputs = 0;
  if (!check_status("SessionGetOutputCount", g_api->SessionGetOutputCount(core->session, &num_outputs)) ||
      num_outputs == 0) {
    for (auto* v : input_values) g_api->ReleaseValue(v);
    return 1;
  }

  std::vector<char*> names(num_outputs, nullptr);
  {
    OrtAllocator* alloc = nullptr;
    if (!check_status("GetAllocatorWithDefaultOptions", g_api->GetAllocatorWithDefaultOptions(&alloc))) {
      for (auto* v : input_values) g_api->ReleaseValue(v);
      return 1;
    }
    for (size_t i = 0; i < num_outputs; ++i) {
      char* nm = nullptr;
      if (!check_status("SessionGetOutputName", g_api->SessionGetOutputName(core->session, i, alloc, &nm))) {
        for (size_t k = 0; k < i; ++k) free(names[k]);
        for (auto* v : input_values) g_api->ReleaseValue(v);
        return 1;
      }
      names[i] = PORTRAIT_STRDUP(nm);
      g_api->AllocatorFree(alloc, nm);
      if (!names[i]) {
        for (size_t k = 0; k <= i; ++k) free(names[k]);
        for (auto* v : input_values) g_api->ReleaseValue(v);
        return 1;
      }
    }
  }

  std::vector<OrtValue*> outputs(num_outputs, nullptr);
  {
    std::unique_lock<std::mutex> gpu_lock(core->run_mutex, std::defer_lock);
    if (core->gpu_attached) gpu_lock.lock();
    if (!check_status("Run",
                      g_api->Run(core->session, nullptr, in_names_c.data(), input_values.data(),
                                 static_cast<size_t>(input_count), names.data(), num_outputs, outputs.data()))) {
      for (auto* o : outputs) if (o) g_api->ReleaseValue(o);
      for (auto* n : names) free(n);
      for (auto* v : input_values) g_api->ReleaseValue(v);
      return 1;
    }
  }
  for (auto* v : input_values) g_api->ReleaseValue(v);

  std::vector<float*> data_bufs(num_outputs, nullptr);
  std::vector<int64_t> flat_dims;
  std::vector<int> out_ranks_vec;
  bool ok = true;
  for (size_t i = 0; i < num_outputs; ++i) {
    OrtTensorTypeAndShapeInfo* tsi = nullptr;
    if (!check_status("GetTensorTypeAndShape", g_api->GetTensorTypeAndShape(outputs[i], &tsi))) {
      ok = false;
      break;
    }
    ONNXTensorElementDataType out_dtype = ONNX_TENSOR_ELEMENT_DATA_TYPE_UNDEFINED;
    if (!check_status("GetTensorElementType", g_api->GetTensorElementType(tsi, &out_dtype)) ||
        out_dtype != ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT) {
      set_last_error("Output tensor element type is not float32");
      g_api->ReleaseTensorTypeAndShapeInfo(tsi);
      ok = false;
      break;
    }
    size_t r = 0;
    if (!check_status("GetDimensionsCount", g_api->GetDimensionsCount(tsi, &r))) {
      g_api->ReleaseTensorTypeAndShapeInfo(tsi);
      ok = false;
      break;
    }
    int64_t d[8] = {0};
    size_t n = std::min<size_t>(r, 8);
    if (r > 8 || !check_status("GetDimensions", g_api->GetDimensions(tsi, d, n))) {
      g_api->ReleaseTensorTypeAndShapeInfo(tsi);
      ok = false;
      break;
    }
    size_t total = 1;
    for (size_t k = 0; k < n; ++k) {
      if (d[k] <= 0) { total = 0; break; }
      total *= static_cast<size_t>(d[k]);
    }

    float* copy = nullptr;
    if (total > 0) {
      float* ptr = nullptr;
      if (!check_status("GetTensorMutableData", g_api->GetTensorMutableData(outputs[i], (void**)&ptr)) ||
          !ptr) {
        g_api->ReleaseTensorTypeAndShapeInfo(tsi);
        ok = false;
        break;
      }
      copy = static_cast<float*>(malloc(total * sizeof(float)));
      if (!copy) {
        g_api->ReleaseTensorTypeAndShapeInfo(tsi);
        ok = false;
        break;
      }
      memcpy(copy, ptr, total * sizeof(float));
    }
    g_api->ReleaseTensorTypeAndShapeInfo(tsi);
    out_ranks_vec.push_back(static_cast<int>(r));
    for (size_t k = 0; k < n; ++k) flat_dims.push_back(d[k]);
    data_bufs[i] = copy;
  }

  if (!ok) {
    for (size_t i = 0; i < num_outputs; ++i) free(data_bufs[i]);
    for (auto* o : outputs) {
      if (o) g_api->ReleaseValue(o);
    }
    for (auto* n : names) free(n);
    return 1;
  }

  char** names_arr = static_cast<char**>(malloc(sizeof(char*) * num_outputs));
  float** data_arr = static_cast<float**>(malloc(sizeof(float*) * num_outputs));
  int64_t* out_dims_arr = static_cast<int64_t*>(malloc(sizeof(int64_t) * (flat_dims.empty() ? 1 : flat_dims.size())));
  int* ranks_arr = static_cast<int*>(malloc(sizeof(int) * num_outputs));
  if (!names_arr || !data_arr || !out_dims_arr || !ranks_arr) {
    free(names_arr); free(data_arr); free(out_dims_arr); free(ranks_arr);
    for (size_t i = 0; i < num_outputs; ++i) free(data_bufs[i]);
    for (auto* o : outputs) { if (o) g_api->ReleaseValue(o); }
    for (auto* n : names) free(n);
    set_last_error("out of memory allocating output arrays");
    return 1;
  }
  for (size_t i = 0; i < num_outputs; ++i) {
    names_arr[i] = names[i];
    data_arr[i] = data_bufs[i];
  }
  memcpy(out_dims_arr, flat_dims.data(), sizeof(int64_t) * flat_dims.size());
  memcpy(ranks_arr, out_ranks_vec.data(), sizeof(int) * num_outputs);

  *out_names = names_arr;
  *out_data = data_arr;
  *out_dims = out_dims_arr;
  *out_ranks = ranks_arr;
  *out_count = static_cast<int>(num_outputs);

  for (auto* o : outputs) {
    if (o) g_api->ReleaseValue(o);
  }
  g_last_error[0] = '\0';
  return 0;
}

void portrait_ort_free_buffer(void* ptr) { free(ptr); }

void portrait_ort_free_string(char* ptr) { free(ptr); }

void portrait_ort_free_string_array(char** arr, int count) {
  if (!arr) return;
  for (int i = 0; i < count; ++i) free(arr[i]);
  free(arr);
}

const char* portrait_ort_last_error(void) { return g_last_error; }

void portrait_ort_shutdown(void) {
  std::lock_guard<std::mutex> lock(g_mutex);
  if (g_mem && g_api) g_api->ReleaseMemoryInfo(g_mem);
  g_mem = nullptr;
  if (g_env && g_api) g_api->ReleaseEnv(g_env);
  g_env = nullptr;
  g_api = nullptr;
#ifdef _WIN32
  if (g_h_dml) FreeLibrary(g_h_dml);
  if (g_h_ort) FreeLibrary(g_h_ort);
  g_h_dml = nullptr;
#else
  if (g_h_ort) dlclose(g_h_ort);
#endif
  g_h_ort = nullptr;
}

} // extern "C"
