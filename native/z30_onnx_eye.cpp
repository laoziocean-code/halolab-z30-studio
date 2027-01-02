// Minimal MIT-licensed C++ ONNX bridge for HaloLab Z30 Studio.
// Loads YuNet (face + 5 keypoints, MIT) and OCEC-S (open/closed eye, MIT)
// via the official Microsoft ONNX Runtime C API.

#ifdef _WIN32
#  define NOMINMAX
#  include <windows.h>
#  define Z30_EXPORT __declspec(dllexport)
using z30_path_char_t = wchar_t;
#else
#  include <dlfcn.h>
#  define Z30_EXPORT __attribute__((visibility("default")))
using z30_path_char_t = char;
#endif
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <mutex>
#include <string>
#include <vector>

#include "onnxruntime_c_api.h"

namespace {

const OrtApi* g_ort = nullptr;
OrtEnv* g_env = nullptr;
OrtSession* g_yunet = nullptr;
OrtSession* g_ocec = nullptr;
OrtSession* g_nima = nullptr;
OrtMemoryInfo* g_mem = nullptr;
std::mutex g_mutex;

inline float clampf(float v, float lo, float hi) {
    return std::max(lo, std::min(hi, v));
}

struct FaceDet {
    float x0, y0, x1, y1;
    float score;
    float kps[10]; // rx, ry, lx, ly, nose_x, nose_y, mr_x, mr_y, ml_x, ml_y
};

float iou(const FaceDet& a, const FaceDet& b) {
    float xx0 = std::max(a.x0, b.x0);
    float yy0 = std::max(a.y0, b.y0);
    float xx1 = std::min(a.x1, b.x1);
    float yy1 = std::min(a.y1, b.y1);
    float iw = std::max(0.0f, xx1 - xx0);
    float ih = std::max(0.0f, yy1 - yy0);
    float inter = iw * ih;
    float area_a = std::max(0.0f, a.x1 - a.x0) * std::max(0.0f, a.y1 - a.y0);
    float area_b = std::max(0.0f, b.x1 - b.x0) * std::max(0.0f, b.y1 - b.y0);
    float denom = area_a + area_b - inter;
    return denom > 1e-6f ? (inter / denom) : 0.0f;
}

// Bilinear sample RGBA pixel at float coordinates (x, y).
void sample_rgba(const uint8_t* rgba, int w, int h, float x, float y, float out_rgb[3]) {
    x = clampf(x, 0.0f, static_cast<float>(w - 1));
    y = clampf(y, 0.0f, static_cast<float>(h - 1));
    int x0 = static_cast<int>(x);
    int y0 = static_cast<int>(y);
    int x1 = std::min(x0 + 1, w - 1);
    int y1 = std::min(y0 + 1, h - 1);
    float dx = x - x0;
    float dy = y - y0;
    const uint8_t* p00 = rgba + (y0 * w + x0) * 4;
    const uint8_t* p10 = rgba + (y0 * w + x1) * 4;
    const uint8_t* p01 = rgba + (y1 * w + x0) * 4;
    const uint8_t* p11 = rgba + (y1 * w + x1) * 4;
    for (int c = 0; c < 3; ++c) {
        float c0 = p00[c] * (1.0f - dx) + p10[c] * dx;
        float c1 = p01[c] * (1.0f - dx) + p11[c] * dx;
        out_rgb[c] = c0 * (1.0f - dy) + c1 * dy;
    }
}

float face_laplacian_sharpness(const uint8_t* rgba, int w, int h, float x0, float y0, float x1, float y1) {
    int ix0 = std::max(1, static_cast<int>(x0));
    int iy0 = std::max(1, static_cast<int>(y0));
    int ix1 = std::min(w - 2, static_cast<int>(x1));
    int iy1 = std::min(h - 2, static_cast<int>(y1));
    if (ix1 <= ix0 + 2 || iy1 <= iy0 + 2) return 0.0f;
    auto luma = [&](int x, int y) -> float {
        const uint8_t* p = rgba + (y * w + x) * 4;
        return 0.2126f * p[0] + 0.7152f * p[1] + 0.0722f * p[2];
    };
    double sum = 0.0, sq = 0.0;
    int cnt = 0;
    for (int y = iy0; y < iy1; ++y) {
        for (int x = ix0; x < ix1; ++x) {
            float lap = -4.0f * luma(x, y) + luma(x - 1, y) + luma(x + 1, y) + luma(x, y - 1) + luma(x, y + 1);
            sum += lap;
            sq += lap * lap;
            ++cnt;
        }
    }
    if (cnt < 2) return 0.0f;
    double mean = sum / cnt;
    return static_cast<float>(std::max(0.0, sq / cnt - mean * mean));
}

bool check_status(OrtStatus* st) {
    if (!st) return true;
    g_ort->ReleaseStatus(st);
    return false;
}

float run_ocec_eye_crop(const uint8_t* rgba, int w, int h, float cx, float cy, float box_w, float box_h) {
    constexpr int EW = 40;
    constexpr int EH = 24;
    std::vector<float> buf(3 * EH * EW);
    float x0 = cx - box_w * 0.5f;
    float y0 = cy - box_h * 0.5f;
    for (int ty = 0; ty < EH; ++ty) {
        float sy = y0 + (ty + 0.5f) / EH * box_h;
        for (int tx = 0; tx < EW; ++tx) {
            float sx = x0 + (tx + 0.5f) / EW * box_w;
            float rgb[3];
            sample_rgba(rgba, w, h, sx, sy, rgb);
            int idx = ty * EW + tx;
            // OCEC expects RGB float32 in [0, 1], CHW layout
            buf[0 * EH * EW + idx] = rgb[0] / 255.0f;
            buf[1 * EH * EW + idx] = rgb[1] / 255.0f;
            buf[2 * EH * EW + idx] = rgb[2] / 255.0f;
        }
    }
    int64_t shape[4] = {1, 3, EH, EW};
    OrtValue* in_tensor = nullptr;
    if (!check_status(g_ort->CreateTensorWithDataAsOrtValue(
            g_mem, buf.data(), buf.size() * sizeof(float), shape, 4,
            ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &in_tensor))) {
        return -1.0f;
    }
    const char* in_names[] = {"images"};
    const char* out_names[] = {"prob_open"};
    OrtValue* out_tensor = nullptr;
    bool ok = check_status(g_ort->Run(
        g_ocec, nullptr, in_names, &in_tensor, 1, out_names, 1, &out_tensor));
    float prob = -1.0f;
    if (ok && out_tensor) {
        float* ptr = nullptr;
        if (check_status(g_ort->GetTensorMutableData(out_tensor, reinterpret_cast<void**>(&ptr))) && ptr) {
            prob = clampf(ptr[0], 0.0f, 1.0f);
        }
    }
    if (out_tensor) g_ort->ReleaseValue(out_tensor);
    g_ort->ReleaseValue(in_tensor);
    return prob;
}

bool create_session_with_fallback(const z30_path_char_t* model_path, OrtSession** out_session) {
    if (!model_path || !out_session) return false;
    *out_session = nullptr;
    OrtSessionOptions* opts = nullptr;
    if (!check_status(g_ort->CreateSessionOptions(&opts))) return false;
    g_ort->SetIntraOpNumThreads(opts, 2);
    g_ort->SetSessionGraphOptimizationLevel(opts, ORT_ENABLE_BASIC);

#if defined(__APPLE__)
    // Optional CoreML EP opt-in via HALOLAB_ONNX_COREML=1 (default CPU is ~6-15ms on Apple Silicon
    // with zero CoreML graph compilation latency or dynamic-op fallback jitter).
    const char* want_coreml = std::getenv("HALOLAB_ONNX_COREML");
    if (want_coreml && std::strcmp(want_coreml, "1") == 0) {
        using AppendCoreMlFn = OrtStatus* (*)(OrtSessionOptions*, uint32_t);
        auto append_coreml = reinterpret_cast<AppendCoreMlFn>(
            dlsym(RTLD_DEFAULT, "OrtSessionOptionsAppendExecutionProvider_CoreML"));
        if (append_coreml) {
            OrtStatus* st = append_coreml(opts, 0);
            if (st) g_ort->ReleaseStatus(st);
        }
    }
#endif

    bool ok = check_status(g_ort->CreateSession(g_env, model_path, opts, out_session));
    g_ort->ReleaseSessionOptions(opts);
    if (ok) return true;

#if defined(__APPLE__)
    // Retry pure CPU if CoreML EP session creation failed.
    OrtSessionOptions* cpu_opts = nullptr;
    if (!check_status(g_ort->CreateSessionOptions(&cpu_opts))) return false;
    g_ort->SetIntraOpNumThreads(cpu_opts, 2);
    g_ort->SetSessionGraphOptimizationLevel(cpu_opts, ORT_ENABLE_BASIC);
    ok = check_status(g_ort->CreateSession(g_env, model_path, cpu_opts, out_session));
    g_ort->ReleaseSessionOptions(cpu_opts);
    return ok;
#else
    return false;
#endif
}

} // namespace

extern "C" {

Z30_EXPORT int z30_onnx_init(const z30_path_char_t* yunet_path, const z30_path_char_t* ocec_path) {
    std::lock_guard<std::mutex> lock(g_mutex);
    if (!yunet_path || !ocec_path) return -1;
    if (!g_ort) {
        const OrtApiBase* base = OrtGetApiBase();
        if (!base) return -2;
        g_ort = base->GetApi(ORT_API_VERSION);
        if (!g_ort) return -3;
    }
    if (!g_env) {
        if (!check_status(g_ort->CreateEnv(ORT_LOGGING_LEVEL_ERROR, "halolab_z30", &g_env))) {
            return -4;
        }
    }
    if (!g_mem) {
        if (!check_status(g_ort->CreateCpuMemoryInfo(OrtArenaAllocator, OrtMemTypeDefault, &g_mem))) {
            return -5;
        }
    }

    if (g_yunet) { g_ort->ReleaseSession(g_yunet); g_yunet = nullptr; }
    if (g_ocec) { g_ort->ReleaseSession(g_ocec); g_ocec = nullptr; }

    bool ok1 = create_session_with_fallback(yunet_path, &g_yunet);
    bool ok2 = ok1 && create_session_with_fallback(ocec_path, &g_ocec);
    if (!ok2) {
        if (g_yunet) { g_ort->ReleaseSession(g_yunet); g_yunet = nullptr; }
        if (g_ocec) { g_ort->ReleaseSession(g_ocec); g_ocec = nullptr; }
        return -7;
    }
    return 1;
}

Z30_EXPORT int z30_onnx_is_ready() {
    std::lock_guard<std::mutex> lock(g_mutex);
    return (g_yunet && g_ocec) ? 1 : 0;
}

// Initializes optional NIMA MobileNet aesthetic scoring model (NHWC [1,224,224,3] -> [1,10] softmax).
Z30_EXPORT int z30_onnx_init_aesthetic(const z30_path_char_t* nima_path) {
    std::lock_guard<std::mutex> lock(g_mutex);
    if (!nima_path) return -1;
    if (!g_ort) {
        const OrtApiBase* base = OrtGetApiBase();
        if (!base) return -2;
        g_ort = base->GetApi(ORT_API_VERSION);
        if (!g_ort) return -3;
    }
    if (!g_env) {
        if (!check_status(g_ort->CreateEnv(ORT_LOGGING_LEVEL_ERROR, "halolab_z30", &g_env))) {
            return -4;
        }
    }
    if (!g_mem) {
        if (!check_status(g_ort->CreateCpuMemoryInfo(OrtArenaAllocator, OrtMemTypeDefault, &g_mem))) {
            return -5;
        }
    }
    if (g_nima) { g_ort->ReleaseSession(g_nima); g_nima = nullptr; }
    bool ok = create_session_with_fallback(nima_path, &g_nima);
    if (!ok) {
        g_nima = nullptr;
        return -7;
    }
    return 1;
}

Z30_EXPORT int z30_onnx_aesthetic_ready() {
    std::lock_guard<std::mutex> lock(g_mutex);
    return g_nima ? 1 : 0;
}

// Scores an RGBA8888 image using NIMA MobileNet (AVA 1..10 distribution).
// Writes weighted mean (1.0..10.0) to out_mean and standard deviation to out_std.
// Returns 1 on success or negative error code.
Z30_EXPORT int z30_onnx_score_aesthetic_rgba(
    const uint8_t* rgba,
    int width,
    int height,
    float* out_mean,
    float* out_std
) {
    std::lock_guard<std::mutex> lock(g_mutex);
    if (!g_nima || !rgba || width < 4 || height < 4 || !out_mean || !out_std) return -1;

    constexpr int S = 224;
    // NHWC float32 normalized to [-1, 1] per MobileNet-NIMA convention.
    std::vector<float> input(S * S * 3);
    for (int y = 0; y < S; ++y) {
        float sy = (y + 0.5f) / S * height - 0.5f;
        for (int x = 0; x < S; ++x) {
            float sx = (x + 0.5f) / S * width - 0.5f;
            float rgb[3];
            sample_rgba(rgba, width, height, sx, sy, rgb);
            int idx = (y * S + x) * 3;
            input[idx + 0] = (rgb[0] / 127.5f) - 1.0f;
            input[idx + 1] = (rgb[1] / 127.5f) - 1.0f;
            input[idx + 2] = (rgb[2] / 127.5f) - 1.0f;
        }
    }

    int64_t in_shape[4] = {1, S, S, 3};
    OrtValue* in_tensor = nullptr;
    if (!check_status(g_ort->CreateTensorWithDataAsOrtValue(
            g_mem, input.data(), input.size() * sizeof(float), in_shape, 4,
            ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &in_tensor))) {
        return -2;
    }

    const char* in_names[] = {"input"};
    const char* out_names[] = {"dense"};
    OrtValue* out_tensor = nullptr;
    bool ok = check_status(g_ort->Run(
        g_nima, nullptr, in_names, &in_tensor, 1, out_names, 1, &out_tensor));
    g_ort->ReleaseValue(in_tensor);
    if (!ok || !out_tensor) {
        if (out_tensor) g_ort->ReleaseValue(out_tensor);
        return -3;
    }

    float* probs = nullptr;
    if (!check_status(g_ort->GetTensorMutableData(out_tensor, reinterpret_cast<void**>(&probs))) || !probs) {
        g_ort->ReleaseValue(out_tensor);
        return -4;
    }
    double sum_p = 0.0;
    double mean = 0.0;
    for (int i = 0; i < 10; ++i) {
        double p = std::max(0.0f, probs[i]);
        sum_p += p;
        mean += p * (i + 1);
    }
    if (sum_p > 1e-6) mean /= sum_p;
    double var = 0.0;
    for (int i = 0; i < 10; ++i) {
        double p = std::max(0.0f, probs[i]);
        double d = (i + 1) - mean;
        var += p * d * d;
    }
    if (sum_p > 1e-6) var /= sum_p;
    g_ort->ReleaseValue(out_tensor);

    *out_mean = static_cast<float>(clampf(static_cast<float>(mean), 1.0f, 10.0f));
    *out_std = static_cast<float>(std::sqrt(std::max(0.0, var)));
    return 1;
}

// Analyzes an RGBA8888 image using YuNet (640x640 letterbox) + OCEC-S (40x24 RGB eye crops).
// out_faces_data writes 8 floats per face:
//   [x0, y0, x1, y1 (normalized 0..1), det_score, right_eye_open, left_eye_open, face_sharpness]
// Returns number of detected faces (>=0) or negative error code.
Z30_EXPORT int z30_onnx_analyze_rgba(
    const uint8_t* rgba,
    int width,
    int height,
    float score_thresh,
    float* out_min_open_prob,
    float* out_faces_data,
    int max_faces
) {
    std::lock_guard<std::mutex> lock(g_mutex);
    if (!g_yunet || !g_ocec || !rgba || width < 4 || height < 4) return -1;
    if (out_min_open_prob) *out_min_open_prob = -1.0f;

    constexpr int S = 640;
    float scale = std::min(static_cast<float>(S) / width, static_cast<float>(S) / height);
    int nw = std::max(1, static_cast<int>(std::round(width * scale)));
    int nh = std::max(1, static_cast<int>(std::round(height * scale)));
    int pad_x = (S - nw) / 2;
    int pad_y = (S - nh) / 2;

    // OpenCV YuNet expects BGR float32 [0..255] in CHW layout
    std::vector<float> input(3 * S * S, 0.0f);
    for (int y = 0; y < nh; ++y) {
        float sy = (y + 0.5f) / scale - 0.5f;
        for (int x = 0; x < nw; ++x) {
            float sx = (x + 0.5f) / scale - 0.5f;
            float rgb[3];
            sample_rgba(rgba, width, height, sx, sy, rgb);
            int idx = (y + pad_y) * S + (x + pad_x);
            input[0 * S * S + idx] = rgb[2]; // B
            input[1 * S * S + idx] = rgb[1]; // G
            input[2 * S * S + idx] = rgb[0]; // R
        }
    }

    int64_t in_shape[4] = {1, 3, S, S};
    OrtValue* in_tensor = nullptr;
    if (!check_status(g_ort->CreateTensorWithDataAsOrtValue(
            g_mem, input.data(), input.size() * sizeof(float), in_shape, 4,
            ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &in_tensor))) {
        return -2;
    }

    const char* in_names[] = {"input"};
    const char* out_names[] = {
        "cls_8", "cls_16", "cls_32",
        "obj_8", "obj_16", "obj_32",
        "bbox_8", "bbox_16", "bbox_32",
        "kps_8", "kps_16", "kps_32"
    };
    OrtValue* outs[12] = {nullptr};
    bool ok = check_status(g_ort->Run(
        g_yunet, nullptr, in_names, &in_tensor, 1, out_names, 12, outs));
    g_ort->ReleaseValue(in_tensor);
    if (!ok) {
        for (auto* o : outs) if (o) g_ort->ReleaseValue(o);
        return -3;
    }

    std::vector<FaceDet> cands;
    const int strides[3] = {8, 16, 32};
    for (int li = 0; li < 3; ++li) {
        int st = strides[li];
        int grid = S / st;
        float *cls = nullptr, *obj = nullptr, *bbox = nullptr, *kps = nullptr;
        g_ort->GetTensorMutableData(outs[li], reinterpret_cast<void**>(&cls));
        g_ort->GetTensorMutableData(outs[3 + li], reinterpret_cast<void**>(&obj));
        g_ort->GetTensorMutableData(outs[6 + li], reinterpret_cast<void**>(&bbox));
        g_ort->GetTensorMutableData(outs[9 + li], reinterpret_cast<void**>(&kps));
        if (!cls || !obj || !bbox || !kps) continue;

        for (int r = 0; r < grid; ++r) {
            for (int c = 0; c < grid; ++c) {
                int idx = r * grid + c;
                float cv = clampf(cls[idx], 0.0f, 1.0f);
                float ov = clampf(obj[idx], 0.0f, 1.0f);
                float score = std::sqrt(cv * ov);
                if (score < score_thresh) continue;

                float cx = (c + bbox[idx * 4 + 0]) * st;
                float cy = (r + bbox[idx * 4 + 1]) * st;
                float bw = std::exp(bbox[idx * 4 + 2]) * st;
                float bh = std::exp(bbox[idx * 4 + 3]) * st;

                FaceDet f;
                f.x0 = (cx - bw * 0.5f - pad_x) / scale;
                f.y0 = (cy - bh * 0.5f - pad_y) / scale;
                f.x1 = (cx + bw * 0.5f - pad_x) / scale;
                f.y1 = (cy + bh * 0.5f - pad_y) / scale;
                f.score = score;
                for (int k = 0; k < 5; ++k) {
                    f.kps[k * 2 + 0] = ((c + kps[idx * 10 + k * 2 + 0]) * st - pad_x) / scale;
                    f.kps[k * 2 + 1] = ((r + kps[idx * 10 + k * 2 + 1]) * st - pad_y) / scale;
                }
                cands.push_back(f);
            }
        }
    }
    for (auto* o : outs) if (o) g_ort->ReleaseValue(o);

    std::sort(cands.begin(), cands.end(), [](const FaceDet& a, const FaceDet& b) {
        return a.score > b.score;
    });
    std::vector<FaceDet> kept;
    for (const auto& d : cands) {
        bool dup = false;
        for (const auto& k : kept) {
            if (iou(d, k) > 0.35f) { dup = true; break; }
        }
        if (!dup) kept.push_back(d);
    }

    int count = static_cast<int>(kept.size());
    float min_open = 2.0f;
    int write_n = std::min(count, max_faces);
    for (int i = 0; i < count; ++i) {
        const auto& f = kept[i];
        float rx = f.kps[0], ry = f.kps[1];
        float lx = f.kps[2], ly = f.kps[3];
        float eye_dist = std::hypot(lx - rx, ly - ry);
        float fw = std::max(1.0f, f.x1 - f.x0);
        float crop_w = std::max(eye_dist * 0.62f, fw * 0.28f);
        float crop_h = crop_w * (24.0f / 40.0f);

        float r_open = run_ocec_eye_crop(rgba, width, height, rx, ry, crop_w, crop_h);
        float l_open = run_ocec_eye_crop(rgba, width, height, lx, ly, crop_w, crop_h);
        if (r_open >= 0.0f) min_open = std::min(min_open, r_open);
        if (l_open >= 0.0f) min_open = std::min(min_open, l_open);

        if (out_faces_data && i < write_n) {
            float sharp = face_laplacian_sharpness(rgba, width, height, f.x0, f.y0, f.x1, f.y1);
            out_faces_data[i * 8 + 0] = clampf(f.x0 / width, 0.0f, 1.0f);
            out_faces_data[i * 8 + 1] = clampf(f.y0 / height, 0.0f, 1.0f);
            out_faces_data[i * 8 + 2] = clampf(f.x1 / width, 0.0f, 1.0f);
            out_faces_data[i * 8 + 3] = clampf(f.y1 / height, 0.0f, 1.0f);
            out_faces_data[i * 8 + 4] = f.score;
            out_faces_data[i * 8 + 5] = r_open;
            out_faces_data[i * 8 + 6] = l_open;
            out_faces_data[i * 8 + 7] = sharp;
        }
    }
    if (out_min_open_prob) {
        *out_min_open_prob = (min_open <= 1.0f) ? min_open : -1.0f;
    }
    return count;
}

} // extern "C"
