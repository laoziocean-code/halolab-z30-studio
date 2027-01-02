//! Real portrait engine: model-backed detection, DSP retouch pipeline,
//! cancellation/preemption, binary preview/full-res payloads and metadata-aware export.

use std::borrow::Cow;
use std::collections::{BTreeMap, HashMap};
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Instant;

use image::RgbImage;
use crate::imageio::Rgb16Image;

use crate::dsp::{self, LabImage, Stroke};
use crate::imageio;
use crate::heal;
use crate::json::Value;
use crate::nets::{self, Detection, ModelBundle};
use crate::retouch::{self, WorkCrop};
use crate::protocol::{err_response, event_envelope, ok_response, ErrorCode, PROTOCOL_VERSION};
use crate::sha256::sha256_file_hex;

pub const ENGINE_VERSION: &str = "0.2.0-real";
const PREVIEW_BASE_EDGE: u32 = 2048;
const MAX_RGBA_TILE_BYTES: u64 = 120 * 1024 * 1024;

pub struct DispatchOutcome {
    pub header: Value,
    pub payload: Vec<u8>,
    pub should_exit: bool,
    pub exit_code: i32,
}

impl DispatchOutcome {
    fn json(header: Value) -> Self {
        Self { header, payload: Vec::new(), should_exit: false, exit_code: 0 }
    }
    fn with_payload(header: Value, payload: Vec<u8>) -> Self {
        Self { header, payload, should_exit: false, exit_code: 0 }
    }
    fn shutdown(header: Value) -> Self {
        Self { header, payload: Vec::new(), should_exit: true, exit_code: 0 }
    }
}

#[derive(Debug)]
struct EngineError {
    code: ErrorCode,
    message: String,
    detail: Option<Value>,
}

impl EngineError {
    fn new(code: ErrorCode, message: impl Into<String>) -> Self {
        Self { code, message: message.into(), detail: None }
    }
    fn with_detail(code: ErrorCode, message: impl Into<String>, detail: Value) -> Self {
        Self { code, message: message.into(), detail: Some(detail) }
    }
}

impl From<String> for EngineError {
    fn from(s: String) -> Self { Self::new(ErrorCode::ReadError, s) }
}

pub type EventSink = Arc<dyn Fn(Value, &[u8]) + Send + Sync>;

struct RealSession {
    source_path: String,
    sha256: String,
    revision: i64,
    params: Value,
    masks: BTreeMap<String, Vec<Stroke>>,
    rgb16: Arc<Rgb16Image>,
    rotation_quarter: u8,
    rotated_rgb16: Option<Arc<Rgb16Image>>,
    repair_layers: Vec<heal::RepairLayerSpec>,
    repaired_rgb16: Option<Arc<Rgb16Image>>,
    repair_footprint: Option<Vec<u8>>,
    preview_base: Option<Arc<RgbImage>>,
    preview_base16: Option<Arc<Rgb16Image>>,
    unrotated_preview16: Option<Arc<Rgb16Image>>,
    det: Option<Detection>,
    det_matting: String,
    prev_det: Option<(u8, Detection, String)>,
}

impl RealSession {
    fn effective_dims(&self) -> (u32, u32) {
        let (w, h) = self.rgb16.dimensions();
        if self.rotation_quarter % 2 == 1 { (h, w) } else { (w, h) }
    }

    fn effective_rgb16(&mut self) -> Arc<Rgb16Image> {
        let q = self.rotation_quarter % 4;
        if q == 0 {
            return self.rgb16.clone();
        }
        if let Some(r) = &self.rotated_rgb16 {
            return r.clone();
        }
        let rot = Arc::new(rotate_quarter_rgb16(self.rgb16.as_ref(), q));
        self.rotated_rgb16 = Some(rot.clone());
        rot
    }

    fn effective_sha(&self) -> String {
        let q = self.rotation_quarter % 4;
        if q == 0 {
            self.sha256.clone()
        } else {
            format!("{}_r{q}", self.sha256)
        }
    }
}

fn rotation_quarter_of(params: &Value) -> u8 {
    let raw = params.get("rotationQuarter").and_then(Value::as_i64).unwrap_or(0);
    raw.rem_euclid(4) as u8
}

fn rotate_quarter_rgb16(img: &Rgb16Image, quarter: u8) -> Rgb16Image {
    match quarter % 4 {
        1 => image::imageops::rotate90(img),
        2 => image::imageops::rotate180(img),
        3 => image::imageops::rotate270(img),
        _ => img.clone(),
    }
}

struct RealState {
    initialized: bool,
    models_dir: PathBuf,
    cache_dir: PathBuf,
    active_device: String,
    degraded: bool,
    fallback_code: Option<String>,
    models_ready: bool,
    bundle: Option<ModelBundle>,
    sessions: BTreeMap<String, RealSession>,
}

struct PreviewTracker {
    state: Mutex<(u64, i64)>,
}

struct SessionSnapshot {
    source_path: String,
    revision: i64,
    params: Value,
    masks: BTreeMap<String, Vec<Stroke>>,
    rgb16: Arc<Rgb16Image>,
    original_rgb16: Arc<Rgb16Image>,
}

#[derive(Clone, Copy, Debug)]
struct CropInfo {
    cx: u32,
    cy: u32,
    cw: u32,
    ch: u32,
    full_w: u32,
    full_h: u32,
}

#[derive(Clone, Copy, Debug)]
struct NormRegion {
    x: f64,
    y: f64,
    w: f64,
    h: f64,
}

struct JobGuard {
    jobs: Arc<Mutex<HashMap<String, Arc<AtomicBool>>>>,
    request_id: String,
    job_id: Option<String>,
    flag: Arc<AtomicBool>,
}

impl Drop for JobGuard {
    fn drop(&mut self) {
        if let Ok(mut map) = self.jobs.lock() {
            if map.get(&self.request_id).map(|f| Arc::ptr_eq(f, &self.flag)).unwrap_or(false) {
                map.remove(&self.request_id);
            }
            if let Some(jid) = &self.job_id {
                if map.get(jid).map(|f| Arc::ptr_eq(f, &self.flag)).unwrap_or(false) {
                    map.remove(jid);
                }
            }
        }
    }
}

pub struct RealPortraitEngine {
    state: Mutex<RealState>,
    lama: heal::LamaEngine,
    detect_lock: Mutex<()>,
    repair_lock: Mutex<()>,
    jobs: Arc<Mutex<HashMap<String, Arc<AtomicBool>>>>,
    previews: Arc<Mutex<HashMap<String, Arc<PreviewTracker>>>>,
    events: EventSink,
}

// ORT C sessions are safe for shared concurrent Run calls and ModelBundle is
// Arc-refcounted; all mutable engine state is guarded by Mutexes.
unsafe impl Send for RealPortraitEngine {}
unsafe impl Sync for RealPortraitEngine {}

impl RealPortraitEngine {
    pub fn new(events: EventSink) -> Self {
        Self {
            state: Mutex::new(RealState {
                initialized: false,
                models_dir: imageio::default_models_dir(),
                cache_dir: imageio::default_cache_dir(),
                active_device: "cpu".to_string(),
                degraded: false,
                fallback_code: None,
                models_ready: false,
                bundle: None,
                sessions: BTreeMap::new(),
            }),
            lama: heal::LamaEngine::new(imageio::default_models_dir()),
            detect_lock: Mutex::new(()),
            repair_lock: Mutex::new(()),
            jobs: Arc::new(Mutex::new(HashMap::new())),
            previews: Arc::new(Mutex::new(HashMap::new())),
            events,
        }
    }

    fn emit(&self, event: &str, job_id: Option<&str>, data: Value) {
        (self.events)(event_envelope(event, job_id, data), &[]);
    }

    pub fn emit_ready(&self) {
        let (active, degraded, fallback) = {
            let st = self.state.lock().unwrap();
            (st.active_device.clone(), st.degraded, st.fallback_code.clone())
        };
        let mut data = Value::object();
        data.insert("engineVersion", ENGINE_VERSION.into());
        data.insert("protocol", PROTOCOL_VERSION.into());
        data.insert("activeDevice", active.into());
        data.insert("degraded", degraded.into());
        if let Some(fc) = fallback { data.insert("fallbackCode", fc.into()); }
        data.insert("isMock", false.into());
        self.emit("ready", None, data);
    }

    fn emit_progress(&self, job_id: Option<&str>, stage: &str, frac: f64, msg: &str) {
        let mut d = Value::object();
        d.insert("stage", stage.into());
        d.insert("fraction", frac.into());
        d.insert("message", msg.into());
        self.emit("progress", job_id, d);
    }

    pub fn dispatch(&self, header: &Value, payload: &[u8]) -> DispatchOutcome {
        match std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| self.dispatch_inner(header, payload))) {
            Ok(out) => out,
            Err(_) => DispatchOutcome::json(err_response(
                &request_id_of(header),
                ErrorCode::InternalError,
                "Portrait engine request panicked",
                None,
            )),
        }
    }

    fn dispatch_inner(&self, header: &Value, _payload: &[u8]) -> DispatchOutcome {
        let request_id = request_id_of(header);
        let params = header.get("params").cloned().unwrap_or_else(Value::object);
        let job_id = header
            .get("jobId")
            .and_then(Value::as_str)
            .or_else(|| params.get("jobId").and_then(Value::as_str))
            .map(str::to_string);
        let method = header.get("method").and_then(Value::as_str).unwrap_or("").to_string();

        if let Some(proto) = header.get("protocol").and_then(Value::as_str) {
            let req_major = proto.split('.').next().unwrap_or("");
            let eng_major = PROTOCOL_VERSION.split('.').next().unwrap_or("1");
            if !req_major.is_empty() && req_major != eng_major {
                return DispatchOutcome::json(err_response(
                    &request_id,
                    ErrorCode::ProtocolMismatch,
                    format!("Protocol {proto} incompatible with engine {PROTOCOL_VERSION}"),
                    None,
                ));
            }
        }

        let is_long = matches!(method.as_str(), "generatePreview" | "renderFullResolution" | "exportImage" | "applyRepair");
        let result: Result<(Value, Vec<u8>), EngineError> = match method.as_str() {
            "initialize" => self.handle_initialize(&params).map(|v| (v, Vec::new())),
            "getCapabilities" => Ok((self.handle_get_capabilities(), Vec::new())),
            "verifyModels" => self.handle_verify_models(&params).map(|v| (v, Vec::new())),
            "importImage" => self.handle_import_image(&params).map(|v| (v, Vec::new())),
            "createEditSession" => self.handle_create_session(&params).map(|v| (v, Vec::new())),
            "applyAdjustment" => self.handle_apply_adjustment(&params).map(|v| (v, Vec::new())),
            "updateMask" => self.handle_update_mask(&params).map(|v| (v, Vec::new())),
            "applyRepair" => self.handle_apply_repair(&params),
            "closeSession" => self.handle_close_session(&params).map(|v| (v, Vec::new())),
            "generatePreview" => self.handle_generate_preview(&request_id, job_id.as_deref(), &params),
            "renderFullResolution" => self.handle_render_full_res(&request_id, job_id.as_deref(), &params),
            "exportImage" => self.handle_export_image(&request_id, job_id.as_deref(), &params),
            "detectFaces" => self.handle_detect_faces(&params).map(|v| (v, Vec::new())),
            "cancelJob" => Ok((self.handle_cancel_job(&params, job_id.as_deref()), Vec::new())),
            "shutdown" => self.handle_shutdown().map(|v| (v, Vec::new())),
            _ => Err(EngineError::new(ErrorCode::InvalidParams, format!("Unknown method: {method}"))),
        };

        let out = match result {
            Ok((value, bytes)) => {
                if method == "shutdown" {
                    DispatchOutcome::shutdown(ok_response(&request_id, value))
                } else {
                    DispatchOutcome::with_payload(ok_response(&request_id, value), bytes)
                }
            }
            Err(e) => DispatchOutcome::json(err_response(&request_id, e.code, e.message, e.detail)),
        };

        if is_long {
            let mut data = Value::object();
            data.insert("requestId", request_id.into());
            data.insert("method", method.into());
            data.insert("ok", out.header.get("ok").and_then(Value::as_bool).unwrap_or(false).into());
            if let Some(res) = out.header.get("result") {
                for key in ["width", "height", "bytes", "outputPath", "tempPath", "revision"] {
                    if let Some(v) = res.get(key) { data.insert(key, v.clone()); }
                }
            }
            if let Some(err) = out.header.get("error") {
                data.insert("error", err.clone());
                if let Some(code) = err.get("code") { data.insert("code", code.clone()); }
            }
            self.emit("jobFinished", job_id.as_deref(), data);
        }
        out
    }

    fn gpu_oom_fallback(&self, job_id: Option<&str>) -> bool {
        let models_dir = {
            let st = self.state.lock().unwrap();
            if !is_gpu_device(&st.active_device) { return false; }
            st.models_dir.clone()
        };
        let bundle = match ModelBundle::open(&models_dir, "cpu") {
            Ok(b) => b,
            Err(e) => {
                eprintln!("[portrait-engine] CPU fallback model open failed: {e}");
                return false;
            }
        };
        let prev = {
            let mut st = self.state.lock().unwrap();
            if !is_gpu_device(&st.active_device) { return false; }
            let prev = st.active_device.clone();
            st.bundle = Some(bundle);
            st.active_device = "cpu".to_string();
            st.degraded = true;
            st.fallback_code = Some(ErrorCode::GpuOomFallback.as_str().to_string());
            st.models_ready = true;
            prev
        };
        let code = ErrorCode::GpuOomFallback.as_str();
        let mut warn = Value::object();
        warn.insert("code", code.into());
        warn.insert("message", format!("GPU ({prev}) allocation/inference failed; falling back to CPU.").into());
        warn.insert("fromDevice", prev.into());
        warn.insert("toDevice", "cpu".into());
        self.emit("warning", job_id, warn);
        let mut dev = Value::object();
        dev.insert("activeDevice", "cpu".into());
        dev.insert("reason", code.into());
        self.emit("deviceChanged", job_id, dev);
        true
    }

    fn handle_initialize(&self, params: &Value) -> Result<Value, EngineError> {
        let models_dir = params.get("modelsDir").and_then(Value::as_str).filter(|s| !s.trim().is_empty()).map(PathBuf::from).unwrap_or_else(imageio::default_models_dir);
        let cache_dir = params.get("cacheDir").and_then(Value::as_str).filter(|s| !s.trim().is_empty()).map(PathBuf::from).unwrap_or_else(imageio::default_cache_dir);
        fs::create_dir_all(&cache_dir).map_err(|e| EngineError::new(ErrorCode::InternalError, format!("Failed to create cacheDir: {e}")))?;
        self.lama.set_models_dir(models_dir.clone());

        let preferred_raw = params.get("preferredDevice").and_then(Value::as_str).unwrap_or("auto").to_ascii_lowercase();
        let preferred = match preferred_raw.as_str() {
            "cpu" => "cpu",
            "gpu" | "directml" | "coreml" => platform_gpu_device(),
            _ => "auto",
        };

        let (bundle, active_device, degraded, fallback_code) = match ModelBundle::open(&models_dir, preferred) {
            Ok(b) => {
                let dev = normalize_device(b.yunet.device(), preferred);
                (b, dev, false, None)
            }
            Err(first_err) if preferred != "cpu" => {
                let b = ModelBundle::open(&models_dir, "cpu").map_err(|cpu_err| {
                    let is_runtime = is_runtime_load_error(&cpu_err);
                    let code = if is_runtime { ErrorCode::InternalError } else { ErrorCode::ModelMissing };
                    EngineError::new(code, format!("ModelBundle open failed on {preferred} ({first_err}) and cpu ({cpu_err}); modelsDir={}", models_dir.display()))
                })?;
                (b, "cpu".to_string(), true, Some(ErrorCode::GpuOomFallback.as_str().to_string()))
            }
            Err(err) => {
                let is_runtime = is_runtime_load_error(&err);
                let code = if is_runtime { ErrorCode::InternalError } else { ErrorCode::ModelMissing };
                return Err(EngineError::new(code, format!("ModelBundle open failed on cpu: {err}; modelsDir={}", models_dir.display())));
            }
        };

        {
            let mut st = self.state.lock().unwrap();
            st.models_dir = models_dir.clone();
            st.cache_dir = cache_dir.clone();
            st.bundle = Some(bundle);
            st.active_device = active_device.clone();
            st.degraded = degraded;
            st.fallback_code = fallback_code.clone();
            st.models_ready = true;
            st.initialized = true;
        }

        if degraded {
            let code = ErrorCode::GpuOomFallback.as_str();
            let mut warn = Value::object();
            warn.insert("code", code.into());
            warn.insert("message", "Requested GPU device failed to initialize; CPU fallback active.".into());
            warn.insert("fromDevice", preferred.into());
            warn.insert("toDevice", "cpu".into());
            self.emit("warning", None, warn);
            let mut dev = Value::object();
            dev.insert("activeDevice", "cpu".into());
            dev.insert("reason", code.into());
            self.emit("deviceChanged", None, dev);
        }

        let mut res = Value::object();
        res.insert("engineVersion", ENGINE_VERSION.into());
        res.insert("protocol", PROTOCOL_VERSION.into());
        res.insert("protocolCompatible", true.into());
        res.insert("activeDevice", active_device.into());
        res.insert("degraded", degraded.into());
        if let Some(fc) = fallback_code { res.insert("fallbackCode", fc.into()); }
        res.insert("modelsDir", models_dir.to_string_lossy().into_owned().into());
        res.insert("cacheDir", cache_dir.to_string_lossy().into_owned().into());
        res.insert("isMock", false.into());
        Ok(res)
    }

    fn handle_get_capabilities(&self) -> Value {
        let (active_device, degraded, fallback_code, models_dir, has_bundle, has_ocec, has_lm478, biref_loaded) = {
            let st = self.state.lock().unwrap();
            let b = st.bundle.as_ref();
            let biref_loaded = b.map(|x| x.birefnet.lock().map(|g| g.is_some()).unwrap_or(false)).unwrap_or(false);
            (
                st.active_device.clone(),
                st.degraded,
                st.fallback_code.clone(),
                st.models_dir.clone(),
                b.is_some() && st.models_ready,
                b.map(|x| x.ocec.is_some()).unwrap_or(false),
                b.map(|x| x.landmarker478.is_some()).unwrap_or(false),
                biref_loaded,
            )
        };
        let mut models = Vec::new();
        let biref_path = models_dir.join("BiRefNet_lite_fp16.onnx");
        let specs: [(&str, &str, &str, bool, bool, bool); 5] = [
            ("yunet", "face_detection", "MIT", has_bundle, true, has_bundle),
            ("selfie_multiclass", "face_parsing", "Apache-2.0", has_bundle, true, has_bundle),
            ("birefnet_lite", "subject_matting", "MIT", biref_path.is_file(), false, biref_loaded),
            ("ocec_s", "eye_state", "MIT", has_ocec || models_dir.join("ocec_s.onnx").is_file(), false, has_ocec),
            ("face_landmarks_478", "face_landmarks", "Apache-2.0", has_lm478 || models_dir.join("face_landmarks_478.onnx").is_file(), false, has_lm478),
        ];
        for (id, role, license, ready, required, loaded) in specs {
            let mut m = Value::object();
            m.insert("id", id.into());
            m.insert("version", "1.0".into());
            m.insert("role", role.into());
            m.insert("status", (if ready { "ready" } else { "missing" }).into());
            m.insert("required", required.into());
            m.insert("loaded", loaded.into());
            m.insert("license", license.into());
            models.push(m);
        }
        let lama_path = models_dir.join(heal::LAMA_FILENAME);
        models.push({
            let mut m = Value::object();
            m.insert("id", heal::LAMA_MODEL_ID.into());
            m.insert("version", "1.0-fp32-opset17".into());
            m.insert("role", "inpaint_remove".into());
            m.insert("status", (if lama_path.is_file() { "ready" } else { "missing" }).into());
            m.insert("loaded", self.lama.is_loaded().into());
            m.insert("required", false.into());
            m.insert("license", "Apache-2.0".into());
            m.insert("path", lama_path.to_string_lossy().into_owned().into());
            m
        });
        let mut res = Value::object();
        res.insert("engineVersion", ENGINE_VERSION.into());
        res.insert("protocol", PROTOCOL_VERSION.into());
        res.insert("activeDevice", active_device.into());
        res.insert("degraded", degraded.into());
        if let Some(fc) = fallback_code { res.insert("fallbackCode", fc.into()); }
        res.insert("birefnetMaxEdge", 1024u32.into());
        res.insert("maxPreviewEdge", 2048u32.into());
        res.insert("supportedFormats", string_array(&["jpeg", "png", "tiff", "bmp"]));
        res.insert("supportedModules", string_array(&["tone", "skin", "eyes", "mouth", "backdrop", "dodgeBurn", "shape", "hair", "clothes", "relight"]));
        res.insert("models", Value::Array(models));
        res.insert("isMock", false.into());
        res
    }

    fn handle_verify_models(&self, params: &Value) -> Result<Value, EngineError> {
        let default_dir = self.state.lock().unwrap().models_dir.clone();
        let models_dir = params.get("modelsDir").and_then(Value::as_str).filter(|s| !s.trim().is_empty()).map(PathBuf::from).unwrap_or(default_dir);
        let manifest_path = params.get("manifestPath").and_then(Value::as_str).map(PathBuf::from).unwrap_or_else(|| nets::model_manifest_path(&models_dir));

        let text = fs::read_to_string(&manifest_path).map_err(|_| {
            EngineError::new(ErrorCode::ModelMissing, format!("Model manifest not found: {}", manifest_path.display()))
        })?;
        let manifest = Value::parse(&text).map_err(|e| EngineError::new(ErrorCode::InvalidParams, format!("Invalid model manifest JSON: {e}")))?;
        let entries = manifest.get("models").and_then(Value::as_array).ok_or_else(|| EngineError::new(ErrorCode::InvalidParams, "Model manifest requires a 'models' array"))?;

        let mut results = Vec::new();
        let mut missing = Vec::new();
        let mut mismatched = Vec::new();
        for entry in entries {
            let id = entry.get("id").and_then(Value::as_str).unwrap_or("");
            let filename = entry.get("filename").and_then(Value::as_str).unwrap_or("");
            let expected_sha = entry.get("sha256").and_then(Value::as_str).unwrap_or("");
            let expected_size = entry.get("sizeBytes").and_then(Value::as_u64);
            let required = entry.get("required").and_then(Value::as_bool).unwrap_or(true);
            let path = models_dir.join(filename);
            let mut item = Value::object();
            item.insert("id", id.into());
            item.insert("filename", filename.into());
            item.insert("required", required.into());
            item.insert("path", path.to_string_lossy().into_owned().into());
            if filename.is_empty() || !path.is_file() {
                item.insert("status", "missing".into());
                if required { missing.push(id.to_string()); }
                results.push(item);
                continue;
            }
            let actual_size = fs::metadata(&path).map(|m| m.len()).unwrap_or(0);
            let actual_sha = sha256_file_hex(&path).unwrap_or_default();
            item.insert("actualSizeBytes", actual_size.into());
            item.insert("actualSha256", actual_sha.clone().into());
            let size_ok = expected_size.map(|s| s == actual_size).unwrap_or(true);
            let sha_ok = expected_sha.is_empty() || expected_sha.eq_ignore_ascii_case(&actual_sha);
            if !size_ok || !sha_ok {
                item.insert("status", "mismatch".into());
                mismatched.push(id.to_string());
            } else {
                item.insert("status", "ok".into());
            }
            results.push(item);
        }

        let ok = mismatched.is_empty() && missing.is_empty();
        self.state.lock().unwrap().models_ready = ok;
        if !mismatched.is_empty() || !missing.is_empty() {
            let mut detail = Value::object();
            detail.insert("models", Value::Array(results));
            detail.insert("mismatches", Value::Array(mismatched.iter().map(|s| Value::from(s.as_str())).collect()));
            detail.insert("missing", Value::Array(missing.iter().map(|s| Value::from(s.as_str())).collect()));
            if !mismatched.is_empty() {
                return Err(EngineError::with_detail(ErrorCode::ModelHashMismatch, format!("Model SHA-256/size verification failed for: {}", mismatched.join(", ")), detail));
            }
            return Err(EngineError::with_detail(ErrorCode::ModelMissing, format!("Required model file(s) missing: {}", missing.join(", ")), detail));
        }

        let mut res = Value::object();
        res.insert("modelsDir", models_dir.to_string_lossy().into_owned().into());
        res.insert("manifestPath", manifest_path.to_string_lossy().into_owned().into());
        res.insert("verifiedCount", results.len().into());
        res.insert("models", Value::Array(results));
        Ok(res)
    }

    fn handle_import_image(&self, params: &Value) -> Result<Value, EngineError> {
        let path_str = params.get("path").and_then(Value::as_str).ok_or_else(|| EngineError::new(ErrorCode::InvalidParams, "Missing required parameter: path"))?;
        let path = Path::new(path_str);
        if !path.is_file() {
            return Err(EngineError::new(ErrorCode::SourceNotFound, format!("Source image not found: {path_str}")));
        }
        let (_rgb16, src) = imageio::import_image16(path).map_err(|e| EngineError::new(ErrorCode::ReadError, e))?;
        let sha = sha256_file_hex(path).map_err(|e| EngineError::new(ErrorCode::ReadError, format!("Failed to hash source image: {e}")))?;
        let mut res = Value::object();
        res.insert("path", path_str.into());
        res.insert("fileSize", src.file_size.into());
        res.insert("sha256", sha.into());
        res.insert("width", src.width.into());
        res.insert("height", src.height.into());
        res.insert("exifOrientation", src.exif_orientation.into());
        res.insert("colorSpace", src.color_space.into());
        res.insert("bitDepth", src.bit_depth.into());
        res.insert("isRaw", false.into());
        res.insert("dimensionsEstimated", false.into());
        Ok(res)
    }

    fn handle_create_session(&self, params: &Value) -> Result<Value, EngineError> {
        let session_id = params.get("sessionId").and_then(Value::as_str).ok_or_else(|| EngineError::new(ErrorCode::InvalidParams, "Missing required parameter: sessionId"))?;
        let source_path = params.get("sourcePath").and_then(Value::as_str).ok_or_else(|| EngineError::new(ErrorCode::InvalidParams, "Missing required parameter: sourcePath"))?;
        if !Path::new(source_path).is_file() {
            return Err(EngineError::new(ErrorCode::SourceNotFound, format!("Source image not found: {source_path}")));
        }
        let (rgb16, src) = imageio::import_image16(Path::new(source_path)).map_err(|e| EngineError::new(ErrorCode::ReadError, e))?;
        let rgb16 = Arc::new(rgb16);
        let sha = sha256_file_hex(Path::new(source_path)).unwrap_or_default();
        let initial_state = params.get("initialState").cloned().unwrap_or_else(Value::object);
        let initial_rev = initial_state.get("revision").and_then(Value::as_i64).unwrap_or(0);
        let initial_params = initial_state.get("params").cloned().unwrap_or_else(|| initial_state.clone());
        let mut masks = BTreeMap::new();
        if let Some(m) = initial_state.get("masks").and_then(Value::as_object) {
            for (target, val) in m {
                let arr = val.as_array().or_else(|| val.get("strokes").and_then(Value::as_array));
                if let Some(arr) = arr {
                    masks.insert(target.clone(), parse_stroke_values(arr));
                }
            }
        }
        let repair_layers = parse_repair_layers(initial_state.get("repairLayers"))?;
        let preview_base = if rgb16.width().max(rgb16.height()) <= PREVIEW_BASE_EDGE { Some(Arc::new(imageio::rgb16_to_rgb8(&rgb16))) } else { None };

        let active_sessions = {
            let mut st = self.state.lock().unwrap();
            let init_rot = rotation_quarter_of(&initial_params);
            let cache_dir = st.cache_dir.clone();
            fs::create_dir_all(&cache_dir).ok();
            // Cap resident 16-bit sessions to <= 2 so switching photos never balloons RAM.
            while st.sessions.len() >= 2 {
                if let Some(evict_key) = st.sessions.keys().find(|k| k.as_str() != session_id).cloned() {
                    st.sessions.remove(&evict_key);
                } else {
                    break;
                }
            }
            st.sessions.insert(session_id.to_string(), RealSession {
                source_path: source_path.to_string(),
                sha256: sha,
                revision: initial_rev,
                params: initial_params,
                masks,
                rgb16: rgb16.clone(),
                rotation_quarter: init_rot,
                rotated_rgb16: None,
                repair_layers,
                repaired_rgb16: None,
                repair_footprint: None,
                preview_base: None,
                preview_base16: None,
                unrotated_preview16: None,
                det: None,
                det_matting: String::new(),
                prev_det: None,
            });
            st.sessions.len()
        };

        let mut res = Value::object();
        res.insert("sessionId", session_id.into());
        res.insert("sourcePath", source_path.into());
        res.insert("revision", initial_rev.into());
        res.insert("sourceWidth", rgb16.width().into());
        res.insert("sourceHeight", rgb16.height().into());
        res.insert("activeSessions", active_sessions.into());
        let _ = src;
        Ok(res)
    }

    fn handle_apply_adjustment(&self, params: &Value) -> Result<Value, EngineError> {
        let session_id = params.get("sessionId").and_then(Value::as_str).ok_or_else(|| EngineError::new(ErrorCode::InvalidParams, "Missing required parameter: sessionId"))?;
        let revision = params.get("revision").and_then(Value::as_i64).ok_or_else(|| EngineError::new(ErrorCode::InvalidParams, "Missing required parameter: revision"))?;
        let patch = params.get("params").cloned().unwrap_or_else(Value::object);
        let mut st = self.state.lock().unwrap();
        let session = st.sessions.get_mut(session_id).ok_or_else(|| EngineError::new(ErrorCode::InvalidParams, format!("Unknown sessionId: {session_id}")))?;
        if revision < session.revision {
            return Err(EngineError::new(ErrorCode::Superseded, format!("Revision {revision} is older than current {}", session.revision)));
        }
        let prev_matting = retouch::matting_mode(&session.params).to_string();
        let prev_rot = session.rotation_quarter;
        merge_json(&mut session.params, &patch);
        let next_rot = rotation_quarter_of(&session.params);
        if next_rot != prev_rot {
            // Preserve previous detection masks (BiRefNet/Selfie) so rotation can
            // rotate them in <3ms instead of re-running 2.5s BiRefNet ONNX inference!
            if let Some(d) = session.det.take() {
                session.prev_det = Some((prev_rot, d, std::mem::take(&mut session.det_matting)));
            }
            session.rotation_quarter = next_rot;
            session.rotated_rgb16 = None;
            session.repaired_rgb16 = None;
            session.repair_footprint = None;
            session.preview_base = None;
            session.preview_base16 = None;
            session.det_matting.clear();
        } else if retouch::matting_mode(&session.params) != prev_matting {
            session.det = None;
            session.det_matting.clear();
            session.prev_det = None;
        }
        session.revision = revision;
        let mut res = Value::object();
        res.insert("sessionId", session_id.into());
        res.insert("revision", session.revision.into());
        res.insert("dirty", true.into());
        res.insert("accepted", true.into());
        Ok(res)
    }

    fn handle_update_mask(&self, params: &Value) -> Result<Value, EngineError> {
        let session_id = params.get("sessionId").and_then(Value::as_str).ok_or_else(|| EngineError::new(ErrorCode::InvalidParams, "Missing required parameter: sessionId"))?;
        let target = params.get("target").and_then(Value::as_str).ok_or_else(|| EngineError::new(ErrorCode::InvalidParams, "Missing required parameter: target"))?;
        let default_op = if params.get("stroke").is_some() { "addStroke" } else { "replace" };
        let op = params.get("op").and_then(Value::as_str).unwrap_or(default_op);

        let mut st = self.state.lock().unwrap();
        let session = st.sessions.get_mut(session_id).ok_or_else(|| EngineError::new(ErrorCode::InvalidParams, format!("Unknown sessionId: {session_id}")))?;
        let strokes = session.masks.entry(target.to_string()).or_default();
        match op {
            "addStroke" => {
                if let Some(s) = params.get("stroke") {
                    strokes.push(parse_stroke(s)?);
                } else if let Some(arr) = params.get("strokes").and_then(Value::as_array) {
                    for s in arr { strokes.push(parse_stroke(s)?); }
                } else {
                    return Err(EngineError::new(ErrorCode::InvalidParams, "addStroke requires stroke or strokes"));
                }
            }
            "undo" => { strokes.pop(); }
            "clear" => { strokes.clear(); }
            "replace" => {
                let mut next = Vec::new();
                if let Some(arr) = params.get("strokes").and_then(Value::as_array) {
                    for s in arr { next.push(parse_stroke(s)?); }
                } else if let Some(s) = params.get("stroke") {
                    next.push(parse_stroke(s)?);
                }
                *strokes = next;
            }
            _ => return Err(EngineError::new(ErrorCode::InvalidParams, format!("Unsupported mask op: {op}"))),
        }
        session.revision += 1;
        let count = session.masks.get(target).map(|v| v.len()).unwrap_or(0);
        let rev = session.revision;
        let mut res = Value::object();
        res.insert("sessionId", session_id.into());
        res.insert("target", target.into());
        res.insert("strokeCount", count.into());
        res.insert("revision", rev.into());
        Ok(res)
    }

    fn handle_close_session(&self, params: &Value) -> Result<Value, EngineError> {
        let session_id = params.get("sessionId").and_then(Value::as_str).ok_or_else(|| EngineError::new(ErrorCode::InvalidParams, "Missing required parameter: sessionId"))?;
        let removed = self.state.lock().unwrap().sessions.remove(session_id).is_some();
        self.previews.lock().unwrap().remove(session_id);
        let mut res = Value::object();
        res.insert("sessionId", session_id.into());
        res.insert("closed", removed.into());
        Ok(res)
    }

    fn snapshot_session(&self, session_id: &str) -> Result<SessionSnapshot, EngineError> {
        let (source_path, revision, params, masks, orig, cached, layers, device) = {
            let mut st = self.state.lock().unwrap();
            let device = st.active_device.clone();
            let s = st.sessions.get_mut(session_id).ok_or_else(|| EngineError::new(ErrorCode::InvalidParams, format!("Unknown sessionId: {session_id}")))?;
            let orig = s.effective_rgb16();
            (s.source_path.clone(), s.revision, s.params.clone(), s.masks.clone(), orig, s.repaired_rgb16.clone(), s.repair_layers.clone(), device)
        };
        let repaired = if layers.is_empty() {
            orig.clone()
        } else if let Some(c) = cached {
            c
        } else {
            self.lama.set_models_dir(self.state.lock().unwrap().models_dir.clone());
            let (img, _, _) = heal::apply_layers(orig.as_ref(), &layers, &self.lama, &device)
                .map_err(|e| EngineError::new(repair_error_code(&e), format!("Repair replay failed: {e}")))?;
            let arc = Arc::new(img);
            if let Ok(mut st) = self.state.lock() {
                if let Some(s) = st.sessions.get_mut(session_id) { s.repaired_rgb16 = Some(arc.clone()); }
            }
            arc
        };
        Ok(SessionSnapshot { source_path, revision, params, masks, rgb16: repaired, original_rgb16: orig })
    }

    fn handle_apply_repair(&self, params: &Value) -> Result<(Value, Vec<u8>), EngineError> {
        let _repair_guard = self.repair_lock.lock().unwrap_or_else(|e| e.into_inner());
        let session_id = params.get("sessionId").and_then(Value::as_str).ok_or_else(|| EngineError::new(ErrorCode::InvalidParams, "Missing required parameter: sessionId"))?;
        let tool_raw = params.get("tool").or_else(|| params.get("target")).and_then(Value::as_str).unwrap_or("remove");
        let tool = match tool_raw { "heal" | "remove" => "remove", "patch" => "patch", other => return Err(EngineError::new(ErrorCode::InvalidParams, format!("Unsupported repair tool: {other}"))) };
        let op = params.get("op").and_then(Value::as_str).unwrap_or("apply");
        let mask_target = if tool == "patch" { "patch" } else { "heal" };

        let (orig, cur_repaired, cur_footprint, mut layers, mut mask_strokes, models_dir, device, old_revision) = {
            let mut st = self.state.lock().unwrap();
            let models_dir = st.models_dir.clone();
            let device = st.active_device.clone();
            let s = st.sessions.get_mut(session_id).ok_or_else(|| EngineError::new(ErrorCode::InvalidParams, format!("Unknown sessionId: {session_id}")))?;
            let orig = s.effective_rgb16();
            (orig, s.repaired_rgb16.clone(), s.repair_footprint.clone(), s.repair_layers.clone(), s.masks.get(mask_target).cloned().unwrap_or_default(), models_dir, device, s.revision)
        };
        self.lama.set_models_dir(models_dir);
        let mut new_layer_only: Option<heal::RepairLayerSpec> = None;

        match op {
            "apply" => {
                let supplied = params.get("strokes").and_then(Value::as_array).map(|a| parse_stroke_values(a));
                let strokes = supplied.unwrap_or_else(|| std::mem::take(&mut mask_strokes));
                if strokes.iter().all(|s| s.points.is_empty()) {
                    return Err(EngineError::new(ErrorCode::InvalidParams, "applyRepair apply requires non-empty strokes"));
                }
                let dx = params.get("dx").and_then(Value::as_i64).unwrap_or(0) as i32;
                let dy = params.get("dy").and_then(Value::as_i64).unwrap_or(0) as i32;
                let nl = heal::RepairLayerSpec { tool: tool.to_string(), strokes, dx, dy };
                layers.push(nl.clone());
                new_layer_only = Some(nl);
            }
            "undo" => {
                if let Some(pos) = layers.iter().rposition(|l| l.tool == tool) { layers.remove(pos); }
                mask_strokes.pop();
            }
            "clear" => {
                layers.retain(|l| l.tool != tool);
                mask_strokes.clear();
            }
            "replace" => {
                layers = parse_repair_layers(params.get("layers"))?;
            }
            other => return Err(EngineError::new(ErrorCode::InvalidParams, format!("Unsupported repair op: {other}"))),
        }

        let total_px = (orig.width() * orig.height()) as usize;
        let (repaired, mut stats, mut footprint) = if layers.is_empty() {
            (orig.as_ref().clone(), heal::LamaRunStats { model_load_ms: 0, infer_ms: 0, roi_count: 0, outside_mask_max_abs_diff: 0, used_device: device.clone(), fell_back_to_cpu: false, session_cached: self.lama.is_loaded(), footprint: Vec::new() }, vec![0u8; total_px])
        } else if let Some(nl) = new_layer_only {
            // Incremental apply: run ONLY the new layer on top of the current repaired image.
            let base_cur = cur_repaired.unwrap_or_else(|| orig.clone());
            let (img, st, nl_fp) = heal::apply_layers(base_cur.as_ref(), &[nl], &self.lama, &device)
                .map_err(|e| EngineError::new(repair_error_code(&e), format!("Repair failed: {e}")))?;
            let mut union_fp = cur_footprint.unwrap_or_else(|| vec![0u8; total_px]);
            if union_fp.len() != total_px { union_fp = vec![0u8; total_px]; }
            for (d, s) in union_fp.iter_mut().zip(nl_fp.iter()) { if *s != 0 { *d = 1; } }
            (img, st, union_fp)
        } else {
            heal::apply_layers(orig.as_ref(), &layers, &self.lama, &device)
                .map_err(|e| EngineError::new(repair_error_code(&e), format!("Repair failed: {e}")))?
        };
        // Hard verification against pristine source outside the union footprint.
        for i in 0..total_px.min(footprint.len()) {
            if footprint[i] == 0 {
                for c in 0..3 {
                    let d = (orig.as_raw()[i * 3 + c] as i32 - repaired.as_raw()[i * 3 + c] as i32).abs() as u16;
                    stats.outside_mask_max_abs_diff = stats.outside_mask_max_abs_diff.max(d);
                }
            }
        }
        if stats.outside_mask_max_abs_diff != 0 {
            return Err(EngineError::new(ErrorCode::InternalError, format!("Repair mask outside max_abs_diff={} (expected 0)", stats.outside_mask_max_abs_diff)));
        }

        let include_rgba = params.get("includeRgba").and_then(Value::as_bool).unwrap_or(false);
        let rgba_payload = if include_rgba { Some(rgb_to_rgba(&imageio::rgb16_to_rgb8(&repaired))) } else { None };
        let rgba_dims = (repaired.width(), repaired.height());
        let (revision, active_layers) = {
            let mut st = self.state.lock().unwrap();
            let s = st.sessions.get_mut(session_id).ok_or_else(|| EngineError::new(ErrorCode::InvalidParams, format!("Unknown sessionId: {session_id}")))?;
            s.repair_layers = layers;
            s.repaired_rgb16 = if active_layers_empty(&s.repair_layers) { None } else { Some(Arc::new(repaired)) };
            s.repair_footprint = Some(footprint);
            s.preview_base = None;
            s.preview_base16 = None;
            if op == "apply" || op == "clear" { s.masks.insert(mask_target.to_string(), Vec::new()); }
            else if op == "undo" { s.masks.insert(mask_target.to_string(), mask_strokes); }
            s.revision = s.revision.max(old_revision) + 1;
            (s.revision, s.repair_layers.iter().map(heal::layer_to_json).collect::<Vec<_>>())
        };

        let mut res = Value::object();
        res.insert("sessionId", session_id.into());
        res.insert("tool", tool.into());
        res.insert("op", op.into());
        res.insert("revision", revision.into());
        res.insert("layerCount", active_layers.len().into());
        res.insert("repairLayers", Value::Array(active_layers));
        res.insert("outsideMaskMaxAbsDiff", 0u32.into());
        res.insert("roiCount", stats.roi_count.into());
        res.insert("modelLoadMs", stats.model_load_ms.into());
        res.insert("inferMs", stats.infer_ms.into());
        res.insert("usedDevice", stats.used_device.into());
        res.insert("gpuOomFallback", stats.fell_back_to_cpu.into());
        if stats.fell_back_to_cpu { res.insert("fallbackCode", ErrorCode::GpuOomFallback.as_str().into()); }
        res.insert("modelCached", stats.session_cached.into());
        let payload = if let Some(bytes) = rgba_payload {
            res.insert("rgbaWidth", rgba_dims.0.into());
            res.insert("rgbaHeight", rgba_dims.1.into());
            bytes
        } else { Vec::new() };
        Ok((res, payload))
    }

    fn preview_base16(&self, session_id: &str, full16: &Arc<Rgb16Image>) -> Result<Arc<Rgb16Image>, EngineError> {
        {
            let st = self.state.lock().unwrap();
            let s = st.sessions.get(session_id).ok_or_else(|| EngineError::new(ErrorCode::InvalidParams, format!("Unknown sessionId: {session_id}")))?;
            if let Some(b) = &s.preview_base16 { return Ok(b.clone()); }
        }
        let (w, h) = work_dims(full16.width(), full16.height(), PREVIEW_BASE_EDGE);
        let small16 = Arc::new(imageio::resize16(full16, w, h));
        let base8 = Arc::new(imageio::rgb16_to_rgb8(&small16));
        {
            let mut st = self.state.lock().unwrap();
            if let Some(s) = st.sessions.get_mut(session_id) {
                if s.preview_base16.is_none() { s.preview_base16 = Some(small16.clone()); }
                if s.preview_base.is_none() { s.preview_base = Some(base8); }
                return Ok(s.preview_base16.clone().unwrap_or(small16));
            }
        }
        Err(EngineError::new(ErrorCode::InvalidParams, format!("Session closed: {session_id}")))
    }

    /// Fast rotated preview base: downscales original 16-bit image ONCE into
    /// `unrotated_preview16` (<=2048px) and rotates that small buffer in <5ms
    /// instead of rotating the full 144MB 16-bit source image on every turn.
    fn fast_preview_base16(&self, session_id: &str) -> Result<Arc<Rgb16Image>, EngineError> {
        let (cached, has_repairs, orig_unrot, rot_q) = {
            let st = self.state.lock().unwrap();
            let s = st.sessions.get(session_id).ok_or_else(|| EngineError::new(ErrorCode::InvalidParams, format!("Unknown sessionId: {session_id}")))?;
            if let Some(b) = &s.preview_base16 {
                return Ok(b.clone());
            }
            (s.unrotated_preview16.clone(), !s.repair_layers.is_empty(), s.rgb16.clone(), s.rotation_quarter % 4)
        };
        if has_repairs {
            let snap = self.snapshot_session(session_id)?;
            return self.preview_base16(session_id, &snap.rgb16);
        }
        let unrot_small = if let Some(u) = cached {
            u
        } else {
            let (w, h) = work_dims(orig_unrot.width(), orig_unrot.height(), PREVIEW_BASE_EDGE);
            let u = Arc::new(imageio::resize16(&orig_unrot, w, h));
            let mut st = self.state.lock().unwrap();
            if let Some(s) = st.sessions.get_mut(session_id) {
                s.unrotated_preview16 = Some(u.clone());
            }
            u
        };
        let rotated = if rot_q == 0 {
            unrot_small
        } else {
            Arc::new(rotate_quarter_rgb16(unrot_small.as_ref(), rot_q))
        };
        let base8 = Arc::new(imageio::rgb16_to_rgb8(&rotated));
        let mut st = self.state.lock().unwrap();
        if let Some(s) = st.sessions.get_mut(session_id) {
            s.preview_base16 = Some(rotated.clone());
            s.preview_base = Some(base8);
            return Ok(rotated);
        }
        Err(EngineError::new(ErrorCode::InvalidParams, format!("Session closed: {session_id}")))
    }

    fn ensure_detection(&self, session_id: &str, job_id: Option<&str>, flag: &Arc<AtomicBool>) -> Result<Detection, EngineError> {
        let _detect_guard = self.detect_lock.lock().unwrap_or_else(|e| e.into_inner());
        let (full_w, full_h, cur_rot, sha, cache_dir, models_dir, bundle, active_device, params, prev_det) = {
            let st = self.state.lock().unwrap();
            let cache_dir = st.cache_dir.clone();
            let models_dir = st.models_dir.clone();
            let bundle = st.bundle.clone();
            let active_device = st.active_device.clone();
            let s = st.sessions.get(session_id).ok_or_else(|| EngineError::new(ErrorCode::InvalidParams, format!("Unknown sessionId: {session_id}")))?;
            let (fw, fh) = s.effective_dims();
            let sha = s.effective_sha();
            (fw, fh, s.rotation_quarter % 4, sha, cache_dir, models_dir, bundle, active_device, s.params.clone(), s.prev_det.clone())
        };
        let requested_matting = retouch::matting_mode(&params).to_string();
        let requested_biref = requested_matting != "selfie_only";
        let biref_available = models_dir.join("BiRefNet_lite_fp16.onnx").is_file();
        let try_matting = if requested_biref { "birefnet" } else { "selfie_only" };
        {
            let st = self.state.lock().unwrap();
            if let Some(s) = st.sessions.get(session_id) {
                if let Some(det) = &s.det {
                    let satisfies = s.det_matting == try_matting
                        || (try_matting == "selfie_only" && (s.det_matting == "birefnet" || s.det_matting.is_empty()))
                        || (!biref_available && s.det_matting == "selfie_only");
                    if satisfies {
                        return Ok(det.clone());
                    }
                }
            }
        }
        if flag.load(Ordering::SeqCst) {
            return Err(EngineError::new(ErrorCode::Cancelled, "Cancelled before detection"));
        }
        if let Ok(()) = fs::create_dir_all(&cache_dir) {
            for candidate_matting in if requested_biref && !biref_available { vec!["birefnet", "selfie_only"] } else { vec![try_matting] } {
                let need_biref = candidate_matting != "selfie_only";
                let cache_path = nets::detection_cache_path(&cache_dir, &sha, candidate_matting);
                let loaded = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| nets::load_detection(&cache_path))).ok().flatten();
                if let Some(det) = loaded {
                    if det.src_w == full_w && det.src_h == full_h && det.selfie.is_some() && (!need_biref || det.birefnet.is_some()) {
                        let mut st = self.state.lock().unwrap();
                        if let Some(s) = st.sessions.get_mut(session_id) { s.det = Some(det.clone()); s.det_matting = candidate_matting.to_string(); }
                        return Ok(det);
                    }
                }
            }
        }
        let use_biref = requested_biref && biref_available;
        let matting = if use_biref { "birefnet".to_string() } else { "selfie_only".to_string() };
        // Build detection input from fast preview_base16 (avoids touching 144MB full-res rotated image).
        let fast_base = self.fast_preview_base16(session_id)?;
        let (dw, dh) = work_dims(fast_base.width(), fast_base.height(), 1600);
        let det_small16 = if fast_base.width() == dw && fast_base.height() == dh {
            fast_base.as_ref().clone()
        } else {
            imageio::resize16(&fast_base, dw, dh)
        };
        let det_small8 = imageio::rgb16_to_rgb8(&det_small16);
        let mut bundle = bundle.ok_or_else(|| EngineError::new(ErrorCode::ModelMissing, "Model bundle not loaded; initialize with valid models"))?;
        let force_oom = std::env::var("HALOLAB_PORTRAIT_FORCE_OOM").map(|v| v == "1").unwrap_or(false);

        // Fast path on rotation: reuse rotated Selfie + BiRefNet masks from previous angle!
        let reusable_masks = prev_det.and_then(|(prev_q, pdet, pmat)| {
            let satisfies = pmat == matting || (matting == "selfie_only" && pdet.selfie.is_some());
            if !satisfies || (use_biref && pdet.birefnet.is_none()) || pdet.selfie.is_none() {
                return None;
            }
            let dq = (cur_rot + 4 - (prev_q % 4)) % 4;
            let r_selfie = pdet.selfie.as_ref().map(|sm| nets::rotate_selfie_masks(sm, dq));
            let r_biref = if use_biref { pdet.birefnet.as_ref().map(|b| nets::rotate_rgb8(b, dq)) } else { None };
            Some((r_selfie, r_biref))
        });

        let mut det_result = if force_oom && is_gpu_device(&active_device) {
            Err("injected GPU OOM fault (HALOLAB_PORTRAIT_FORCE_OOM=1)".to_string())
        } else if let Some((r_selfie, r_biref)) = reusable_masks {
            nets::run_faces_with_reused_masks(&bundle, &det_small8, 0.5, true, r_selfie, r_biref)
        } else {
            nets::run_detection_opts(&bundle, &det_small8, 0.5, true, use_biref)
        };
        if det_result.is_err() && is_gpu_device(&active_device) && self.gpu_oom_fallback(job_id) {
            if let Some(b) = self.state.lock().unwrap().bundle.clone() {
                bundle = b;
                det_result = nets::run_detection_opts(&bundle, &det_small8, 0.5, true, use_biref);
            }
        }
        let small_det = det_result.map_err(|e| EngineError::new(ErrorCode::ReadError, format!("detection failed: {e}")))?;
        let sx = full_w as f32 / dw.max(1) as f32;
        let sy = full_h as f32 / dh.max(1) as f32;
        let mut det = retouch::map_detection(&small_det, sx, sy, 0.0, 0.0);
        det.src_w = full_w;
        det.src_h = full_h;
        if det.selfie.is_some() && (!use_biref || det.birefnet.is_some()) {
            let cache_path = nets::detection_cache_path(&cache_dir, &sha, &matting);
            let _ = nets::save_detection(&cache_path, &det);
        }
        let mut st = self.state.lock().unwrap();
        if let Some(s) = st.sessions.get_mut(session_id) { s.det = Some(det.clone()); s.det_matting = matting; }
        Ok(det)
    }

    fn register_job(&self, request_id: &str, job_id: Option<&str>) -> JobGuard {
        let flag = Arc::new(AtomicBool::new(false));
        {
            let mut map = self.jobs.lock().unwrap();
            map.insert(request_id.to_string(), flag.clone());
            if let Some(jid) = job_id.filter(|s| !s.is_empty()) { map.insert(jid.to_string(), flag.clone()); }
        }
        JobGuard { jobs: self.jobs.clone(), request_id: request_id.to_string(), job_id: job_id.map(str::to_string), flag }
    }

    fn preview_abort_checker(&self, session_id: &str, revision: i64, flag: Arc<AtomicBool>) -> (Arc<PreviewTracker>, u64, Box<dyn Fn() -> Option<ErrorCode> + Send + Sync>) {
        let tracker = {
            let mut map = self.previews.lock().unwrap();
            map.entry(session_id.to_string()).or_insert_with(|| Arc::new(PreviewTracker { state: Mutex::new((0, i64::MIN)) })).clone()
        };
        let my_gen = {
            let mut guard = tracker.state.lock().unwrap();
            if revision < guard.1 {
                None
            } else {
                guard.1 = revision;
                guard.0 += 1;
                Some(guard.0)
            }
        };
        let t2 = tracker.clone();
        let closure = Box::new(move || {
            if flag.load(Ordering::SeqCst) { return Some(ErrorCode::Cancelled); }
            let guard = t2.state.lock().unwrap();
            if my_gen.map(|g| g != guard.0).unwrap_or(true) || guard.1 > revision {
                return Some(ErrorCode::Superseded);
            }
            None
        });
        (tracker, my_gen.unwrap_or(0), closure)
    }

    fn handle_generate_preview(&self, request_id: &str, job_id: Option<&str>, params: &Value) -> Result<(Value, Vec<u8>), EngineError> {
        let started = Instant::now();
        let session_id = params.get("sessionId").and_then(Value::as_str).ok_or_else(|| EngineError::new(ErrorCode::InvalidParams, "Missing required parameter: sessionId"))?;
        let max_edge = params.get("maxEdge").and_then(Value::as_u64).unwrap_or(2048).clamp(16, 2048) as u32;
        let region = parse_region(params.get("region"))?;
        let include_overlay = params.get("includeMaskOverlay").and_then(Value::as_bool).unwrap_or(false);
        let include_repairs = params.get("includeRepairs").and_then(Value::as_bool).unwrap_or(true);
        let flip_h = params.get("flipHorizontal").and_then(Value::as_bool).unwrap_or(false);

        let guard = self.register_job(request_id, job_id);
        let (sess_rev, full_w, full_h, sess_params, sess_masks) = {
            let st = self.state.lock().unwrap();
            let s = st.sessions.get(session_id).ok_or_else(|| EngineError::new(ErrorCode::InvalidParams, format!("Unknown sessionId: {session_id}")))?;
            let (fw, fh) = s.effective_dims();
            (s.revision, fw, fh, s.params.clone(), s.masks.clone())
        };
        let rev_hint = params.get("revision").and_then(Value::as_i64).unwrap_or(sess_rev);
        let (_tracker, _gen, check_abort) = self.preview_abort_checker(session_id, rev_hint, guard.flag.clone());
        if let Some(code) = check_abort() { return Err(EngineError::new(code, "Preview superseded or cancelled before start")); }

        let revision = params.get("revision").and_then(Value::as_i64).unwrap_or(sess_rev);
        let crop = pixel_crop(full_w, full_h, region);
        self.emit_progress(job_id, "prepare", 0.05, "preparing 16-bit preview base");
        let work16: Rgb16Image = if region.is_some() || !include_repairs {
            let snap = self.snapshot_session(session_id)?;
            let base16 = if include_repairs { &snap.rgb16 } else { &snap.original_rgb16 };
            if region.is_some() {
                if include_repairs { let _ = self.fast_preview_base16(session_id); }
                let cropped16 = image::imageops::crop_imm(base16.as_ref(), crop.cx, crop.cy, crop.cw, crop.ch).to_image();
                let (w, h) = work_dims(cropped16.width(), cropped16.height(), max_edge);
                imageio::resize16(&cropped16, w, h)
            } else {
                let (w, h) = work_dims(full_w, full_h, max_edge);
                imageio::resize16(base16, w, h)
            }
        } else {
            // Fast path: rotates cached <=2048px preview16 in <5ms, never touches 144MB full-res rotated image!
            let base2048 = self.fast_preview_base16(session_id)?;
            let (w, h) = work_dims(full_w, full_h, max_edge);
            if base2048.width() == w && base2048.height() == h {
                base2048.as_ref().clone()
            } else {
                imageio::resize16(&base2048, w, h)
            }
        };
        let (w, h) = work16.dimensions();
        if let Some(code) = check_abort() { return Err(EngineError::new(code, "Preview aborted before detection")); }
        let det_full = self.ensure_detection(session_id, job_id, &guard.flag)?;
        if let Some(code) = check_abort() { return Err(EngineError::new(code, "Preview aborted after detection")); }
        let det_work = detection_for_crop(&det_full, &crop, w, h);
        self.emit_progress(job_id, "render", 0.2, "running f32 Lab retouch pipeline");
        let progress = |frac: f32, msg: &str| self.emit_progress(job_id, "render", 0.2 + frac as f64 * 0.7, msg);
        let wcrop = work_crop(&crop, w, h);
        let lab = retouch::render_u16(&work16, &det_work, &sess_params, &sess_masks, wcrop, &progress, &check_abort)
            .map_err(|c| EngineError::new(c, "Preview render aborted"))?;
        if let Some(code) = check_abort() { return Err(EngineError::new(code, "Preview cancelled after render")); }
        let mut rgb = dsp::lab_to_rgb(&lab);
        if include_overlay { retouch::overlay_masks(&mut rgb, &det_work, &sess_masks, wcrop); }
        if flip_h { rgb = image::imageops::flip_horizontal(&rgb); }
        let payload = rgb_to_rgba(&rgb);

        let (active_device, degraded, fallback_code) = {
            let st = self.state.lock().unwrap();
            (st.active_device.clone(), st.degraded, st.fallback_code.clone())
        };
        let mut timings = Value::object();
        timings.insert("total", (started.elapsed().as_millis() as u64).into());

        let mut res = Value::object();
        res.insert("sessionId", session_id.into());
        res.insert("width", w.into());
        res.insert("height", h.into());
        res.insert("revision", revision.into());
        res.insert("pixelFormat", "rgba8".into());
        res.insert("format", "rgba8".into());
        res.insert("colorSpace", "srgb".into());
        res.insert("activeDevice", active_device.into());
        res.insert("degraded", degraded.into());
        if let Some(fc) = fallback_code { res.insert("fallbackCode", fc.into()); }
        if include_overlay { res.insert("maskOverlay", true.into()); }
        res.insert("stageTimingsMs", timings);
        Ok((res, payload))
    }

    fn handle_render_full_res(&self, request_id: &str, job_id: Option<&str>, params: &Value) -> Result<(Value, Vec<u8>), EngineError> {
        let session_id = params.get("sessionId").and_then(Value::as_str).ok_or_else(|| EngineError::new(ErrorCode::InvalidParams, "Missing required parameter: sessionId"))?;
        let output_format = params.get("outputFormat").and_then(Value::as_str).unwrap_or("rgbaTile");
        let region = parse_region(params.get("region"))?;
        let flip_h = params.get("flipHorizontal").and_then(Value::as_bool).unwrap_or(false);
        let guard = self.register_job(request_id, job_id);
        let rev_hint = params.get("revision").and_then(Value::as_i64).unwrap_or_else(|| self.snapshot_session(session_id).map(|s| s.revision).unwrap_or(0));
        let (_tracker, _gen, check_cancel) = self.preview_abort_checker(session_id, rev_hint, guard.flag.clone());

        let snap = self.snapshot_session(session_id)?;
        let full_w = snap.rgb16.width();
        let full_h = snap.rgb16.height();
        let crop = pixel_crop(full_w, full_h, region);
        if let Some(code) = check_cancel() { return Err(EngineError::new(code, "Full-resolution render cancelled")); }
        self.emit_progress(job_id, "detect", 0.1, "preparing full-resolution 16-bit render");
        let det_full = self.ensure_detection(session_id, job_id, &guard.flag)?;
        let det_work = detection_for_crop(&det_full, &crop, crop.cw, crop.ch);
        let work16: Cow<'_, Rgb16Image> = if crop.cx == 0 && crop.cy == 0 && crop.cw == full_w && crop.ch == full_h {
            Cow::Borrowed(snap.rgb16.as_ref())
        } else {
            Cow::Owned(image::imageops::crop_imm(snap.rgb16.as_ref(), crop.cx, crop.cy, crop.cw, crop.ch).to_image())
        };
        if let Some(code) = check_cancel() { return Err(EngineError::new(code, "Full-resolution render cancelled")); }
        let progress = |frac: f32, msg: &str| self.emit_progress(job_id, "render", frac as f64 * 0.85, msg);
        let wcrop = WorkCrop { cx: crop.cx as f32, cy: crop.cy as f32, cw: crop.cw as f32, ch: crop.ch as f32, full_w: full_w as f32, full_h: full_h as f32 };
        let lab = retouch::render_u16(&work16, &det_work, &snap.params, &snap.masks, wcrop, &progress, &check_cancel)
            .map_err(|c| EngineError::new(c, "Full-resolution render aborted"))?;
        let mut rgb16_out = dsp::lab_to_rgb16(&lab);
        let (w, h) = rgb16_out.dimensions();
        if let Some(code) = check_cancel() { return Err(EngineError::new(code, "Full-resolution render cancelled")); }
        if output_format == "rgbaTile" {
            let mut rgb8 = imageio::rgb16_to_rgb8(&rgb16_out);
            let mut out_w = w;
            let mut out_h = h;
            let byte_len = (out_w as u64).saturating_mul(out_h as u64).saturating_mul(4);
            if byte_len > MAX_RGBA_TILE_BYTES {
                // Gracefully fit within 100 MB budget instead of throwing a jarring OOM dialog.
                let scale = ((100.0 * 1024.0 * 1024.0) / (byte_len as f64)).sqrt();
                out_w = ((out_w as f64 * scale).floor() as u32).max(16);
                out_h = ((out_h as f64 * scale).floor() as u32).max(16);
                rgb8 = image::imageops::resize(&rgb8, out_w, out_h, image::imageops::FilterType::Triangle);
            }
            if flip_h { rgb8 = image::imageops::flip_horizontal(&rgb8); }
            let payload = rgb_to_rgba(&rgb8);
            let mut res = Value::object();
            res.insert("sessionId", session_id.into());
            res.insert("revision", snap.revision.into());
            res.insert("width", out_w.into());
            res.insert("height", out_h.into());
            res.insert("sourceWidth", full_w.into());
            res.insert("sourceHeight", full_h.into());
            res.insert("outputFormat", "rgbaTile".into());
            res.insert("pixelFormat", "rgba8".into());
            res.insert("format", "rgba8".into());
            res.insert("colorSpace", "srgb".into());
            return Ok((res, payload));
        }
        if output_format != "tempTiff" {
            return Err(EngineError::new(ErrorCode::InvalidParams, format!("Unsupported outputFormat: {output_format}")));
        }
        if flip_h { rgb16_out = image::imageops::flip_horizontal(&rgb16_out); }
        let cache_dir = self.state.lock().unwrap().cache_dir.clone();
        fs::create_dir_all(&cache_dir).map_err(|e| EngineError::new(ErrorCode::InternalError, format!("Failed to create cache dir: {e}")))?;
        let tag = job_id.filter(|s| !s.is_empty()).unwrap_or(request_id);
        let tmp_path = cache_dir.join(format!("fullres-{}-{}.tif", sanitize_component(session_id), sanitize_component(tag)));
        let (exif, icc) = imageio::metadata_for_path(Path::new(&snap.source_path));
        let bytes = imageio::build_tiff16_from_u16(rgb16_out.as_raw(), w, h, "deflate", &exif, &icc).map_err(|e| EngineError::new(ErrorCode::InternalError, format!("TIFF encode failed: {e}")))?;
        if let Some(code) = check_cancel() { return Err(EngineError::new(code, "Full-resolution write cancelled")); }
        imageio::atomic_write(&tmp_path, &bytes).map_err(|e| EngineError::new(ErrorCode::InternalError, format!("Failed to write temp TIFF: {e}")))?;
        let mut res = Value::object();
        res.insert("sessionId", session_id.into());
        res.insert("revision", snap.revision.into());
        res.insert("width", w.into());
        res.insert("height", h.into());
        res.insert("sourceWidth", full_w.into());
        res.insert("sourceHeight", full_h.into());
        res.insert("outputFormat", "tempTiff".into());
        res.insert("tempPath", tmp_path.to_string_lossy().into_owned().into());
        Ok((res, Vec::new()))
    }

    fn handle_export_image(&self, request_id: &str, job_id: Option<&str>, params: &Value) -> Result<(Value, Vec<u8>), EngineError> {
        let session_id = params.get("sessionId").and_then(Value::as_str).ok_or_else(|| EngineError::new(ErrorCode::InvalidParams, "Missing required parameter: sessionId"))?;
        let output_path_str = params.get("outputPath").and_then(Value::as_str).ok_or_else(|| EngineError::new(ErrorCode::InvalidParams, "Missing required parameter: outputPath"))?;
        let format = params.get("format").and_then(Value::as_str).unwrap_or("jpeg").to_ascii_lowercase();
        let quality = params.get("quality").and_then(Value::as_u64).unwrap_or(92).clamp(1, 100) as u32;
        let subsampling_raw = params.get("subsampling").and_then(Value::as_str).unwrap_or("444").to_ascii_lowercase();
        let subsampling = if subsampling_raw == "420" || subsampling_raw == "4:2:0" { "420" } else { "444" };
        let color_space_raw = params.get("colorSpace").and_then(Value::as_str).unwrap_or("srgb").to_ascii_lowercase();
        let color_space = if color_space_raw == "keep" { "keep" } else { "srgb" };
        let preserve_exif = params.get("preserveExif").and_then(Value::as_bool).unwrap_or(true);
        let preserve_icc = params.get("preserveIcc").and_then(Value::as_bool).unwrap_or(true);
        let compression_raw = params.get("compression").or_else(|| params.get("tiffCompression")).and_then(Value::as_str).unwrap_or("deflate").to_ascii_lowercase();
        let compression = if compression_raw == "none" { "none" } else { "deflate" };

        let source_path = {
            let st = self.state.lock().unwrap();
            let s = st.sessions.get(session_id).ok_or_else(|| EngineError::new(ErrorCode::InvalidParams, format!("Unknown sessionId: {session_id}")))?;
            if crate::mock_engine::paths_refer_same_file(&s.source_path, output_path_str) {
                return Err(EngineError::new(ErrorCode::OutputOverwritesSource, format!("Refusing to overwrite source image: {output_path_str}")));
            }
            s.source_path.clone()
        };

        let guard = self.register_job(request_id, job_id);
        if guard.flag.load(Ordering::SeqCst) {
            return Err(EngineError::new(ErrorCode::Cancelled, "Export cancelled before render"));
        }
        let snap = self.snapshot_session(session_id)?;
        let full_w = snap.rgb16.width();
        let full_h = snap.rgb16.height();
        self.emit_progress(job_id, "detect", 0.1, "preparing streaming export");
        let det_full = self.ensure_detection(session_id, job_id, &guard.flag)?;
        let check_cancel = || if guard.flag.load(Ordering::SeqCst) { Some(ErrorCode::Cancelled) } else { None };
        let cache_dir = self.state.lock().unwrap().cache_dir.clone();
        let (exif, icc) = if preserve_exif || preserve_icc || color_space == "srgb" {
            imageio::metadata_for_path(Path::new(&source_path))
        } else { (Vec::new(), Vec::new()) };
        let src_cs = imageio::detect_color_space_from_icc(&icc);
        let convert_to_srgb = color_space == "srgb" && (src_cs == "adobe-rgb" || src_cs == "display-p3");
        let exif_ref: &[u8] = if preserve_exif { &exif } else { &[] };
        let icc_ref: &[u8] = if preserve_icc && !convert_to_srgb { &icc } else { &[] };
        self.emit_progress(job_id, "render", 0.15, "streaming 16-bit band render");
        // Larger core bands amortize both resolution-normalized filter radius and shape-warp halo overlap;
        // in-flight count stays capped at <= 4 to bound peak RSS well under 4 GB.
        let band_rows: u32 = params.get("bandRows").and_then(Value::as_u64).unwrap_or(288).clamp(64, 1024) as u32;
        let overlap: u32 = retouch::required_band_overlap(full_w, full_h, &snap.params)
            + crate::shape::max_displacement_bound(&det_full, &snap.params).ceil() as u32;
        let parallel_strips = params.get("parallelStrips").and_then(Value::as_bool).unwrap_or(true)
            && std::env::var("HALOLAB_EXPORT_SERIAL").ok().as_deref() != Some("1");
        let max_in_flight: usize = params.get("maxInFlight").and_then(Value::as_u64).unwrap_or(4).clamp(1, 4) as usize;
        let (n_bytes, bit_depth, out_w, out_h) = match format.as_str() {
            "tiff" | "tiff16" => {
                let n = if parallel_strips {
                    imageio::write_tiff16_strips_parallel(
                        Path::new(output_path_str), full_w, full_h, band_rows, compression, exif_ref, icc_ref, max_in_flight,
                        |y0, y1| {
                            let mut rows = retouch::render_band_u16(&snap.rgb16, &det_full, &snap.params, &snap.masks, y0, y1, overlap, &check_cancel)
                                .map_err(|c| format!("render aborted: {}", c.as_str()))?;
                            if convert_to_srgb { imageio::convert_wide_gamut_to_srgb16(&mut rows, &src_cs); }
                            Ok(rows)
                        },
                    )
                } else {
                    imageio::write_tiff16_strips_atomic(
                        Path::new(output_path_str), full_w, full_h, band_rows, compression, exif_ref, icc_ref,
                        |y0, y1, out| {
                            let mut rows = retouch::render_band_u16(&snap.rgb16, &det_full, &snap.params, &snap.masks, y0, y1, overlap, &check_cancel)
                                .map_err(|c| format!("render aborted: {}", c.as_str()))?;
                            if convert_to_srgb { imageio::convert_wide_gamut_to_srgb16(&mut rows, &src_cs); }
                            out.clear();
                            out.extend_from_slice(&rows);
                            Ok(())
                        },
                    )
                }.map_err(|e| {
                    let code = if e.contains("CANCELLED") || guard.flag.load(Ordering::SeqCst) {
                        ErrorCode::Cancelled
                    } else {
                        ErrorCode::InternalError
                    };
                    EngineError::new(code, format!("Streaming TIFF encode failed: {e}"))
                })?;
                (n, 16u32, full_w, full_h)
            }
            "jpeg" | "jpg" | "png" => {
                use rayon::prelude::*;
                let mut raw_all: Vec<u16> = Vec::with_capacity((full_w as usize) * (full_h as usize) * 3);
                if parallel_strips {
                    let mut ranges = Vec::new();
                    let mut y0 = 0u32;
                    while y0 < full_h { let y1 = (y0 + band_rows).min(full_h); ranges.push((y0, y1)); y0 = y1; }
                    for group in ranges.chunks(max_in_flight) {
                        if let Some(code) = check_cancel() { return Err(EngineError::new(code, "Export cancelled")); }
                        let chunks: Vec<Vec<u16>> = group.par_iter().map(|&(gy0, gy1)| {
                            let mut rows = retouch::render_band_u16(&snap.rgb16, &det_full, &snap.params, &snap.masks, gy0, gy1, overlap, &check_cancel)
                                .map_err(|c| EngineError::new(c, "Export render aborted"))?;
                            if convert_to_srgb { imageio::convert_wide_gamut_to_srgb16(&mut rows, &src_cs); }
                            Ok::<Vec<u16>, EngineError>(rows)
                        }).collect::<Result<Vec<_>, _>>()?;
                        for chunk in chunks { raw_all.extend_from_slice(&chunk); }
                    }
                } else {
                    let mut y0 = 0u32;
                    while y0 < full_h {
                        let y1 = (y0 + band_rows).min(full_h);
                        if let Some(code) = check_cancel() { return Err(EngineError::new(code, "Export cancelled")); }
                        let mut rows = retouch::render_band_u16(&snap.rgb16, &det_full, &snap.params, &snap.masks, y0, y1, overlap, &check_cancel)
                            .map_err(|c| EngineError::new(c, "Export render aborted"))?;
                        if convert_to_srgb { imageio::convert_wide_gamut_to_srgb16(&mut rows, &src_cs); }
                        raw_all.extend_from_slice(&rows);
                        y0 = y1;
                    }
                }
                let full16 = Rgb16Image::from_raw(full_w, full_h, raw_all).ok_or_else(|| EngineError::new(ErrorCode::InternalError, "Invalid 16-bit export buffer"))?;
                let rgb8 = imageio::rgb16_to_rgb8(&full16);
                let encoded = match format.as_str() {
                    "jpeg" | "jpg" => imageio::build_jpeg_with_subsampling(&rgb8, quality, subsampling, exif_ref, icc_ref, &cache_dir).map_err(|e| EngineError::new(ErrorCode::InternalError, format!("JPEG encode failed: {e}")))?,
                    _ => imageio::build_png(&rgb8),
                };
                imageio::atomic_write(Path::new(output_path_str), &encoded).map_err(|e| EngineError::new(ErrorCode::InternalError, format!("Atomic write failed for {output_path_str}: {e}")))?;
                (encoded.len() as u64, 8u32, full_w, full_h)
            }
            _ => return Err(EngineError::new(ErrorCode::InvalidParams, format!("Unsupported export format: {format}"))),
        };
        if let Some(code) = check_cancel() { return Err(EngineError::new(code, "Export cancelled before finish")); }
        self.emit_progress(job_id, "done", 1.0, "export complete");
        let mut res = Value::object();
        res.insert("outputPath", output_path_str.into());
        res.insert("format", format.into());
        res.insert("subsampling", subsampling.into());
        res.insert("colorSpace", (if convert_to_srgb { "srgb" } else if color_space == "keep" { src_cs.as_str() } else { "srgb" }).into());
        res.insert("width", out_w.into());
        res.insert("height", out_h.into());
        res.insert("bytes", n_bytes.into());
        res.insert("bytesWritten", n_bytes.into());
        res.insert("atomic", true.into());
        res.insert("bitDepth", bit_depth.into());
        res.insert("parallelStrips", parallel_strips.into());
        res.insert("maxInFlight", if parallel_strips { max_in_flight as u32 } else { 1u32 }.into());
        Ok((res, Vec::new()))
    }

    fn handle_detect_faces(&self, params: &Value) -> Result<Value, EngineError> {
        let session_id = params.get("sessionId").and_then(Value::as_str).ok_or_else(|| EngineError::new(ErrorCode::InvalidParams, "Missing sessionId"))?;
        let flag = Arc::new(AtomicBool::new(false));
        let det = self.ensure_detection(session_id, None, &flag)?;
        let sw = det.src_w.max(1) as f32;
        let sh = det.src_h.max(1) as f32;
        let mut arr = Vec::new();
        for (idx, f) in det.faces.iter().enumerate() {
            let mut obj = Value::object();
            obj.insert("faceId", format!("face_{idx}").into());
            obj.insert("x", ((f.x / sw).clamp(0.0, 1.0) as f64).into());
            obj.insert("y", ((f.y / sh).clamp(0.0, 1.0) as f64).into());
            obj.insert("w", ((f.w / sw).clamp(0.0, 1.0) as f64).into());
            obj.insert("h", ((f.h / sh).clamp(0.0, 1.0) as f64).into());
            obj.insert("score", (f.score as f64).into());
            obj.insert("kps", Value::Array(f.kps.iter().map(|k| Value::Array(vec![((k.x / sw).clamp(0.0, 1.0) as f64).into(), ((k.y / sh).clamp(0.0, 1.0) as f64).into()])).collect()));
            let eye_state = match det.eye_states.get(idx).copied() {
                Some(v) if v >= 0.5 => "open",
                Some(v) if v >= 0.0 => "closed",
                _ => "unknown",
            };
            obj.insert("eyeState", eye_state.into());
            let has_lm478 = det.landmarks478.get(idx).map(|v| v.len() == 478).unwrap_or(false);
            obj.insert("landmarkSource", (if has_lm478 { "mediapipe_478" } else { "yunet_5_geometry" }).into());
            obj.insert("landmarkCount", (if has_lm478 { 478u32 } else { 5u32 }).into());
            arr.push(obj);
        }
        let mut res = Value::object();
        res.insert("sessionId", session_id.into());
        res.insert("count", arr.len().into());
        res.insert("faces", Value::Array(arr));
        Ok(res)
    }

    fn handle_cancel_job(&self, params: &Value, header_job_id: Option<&str>) -> Value {
        let key = params.get("jobId").and_then(Value::as_str).or_else(|| params.get("requestId").and_then(Value::as_str)).or(header_job_id);
        let (found, target) = match key {
            Some(k) => {
                let found = self.jobs.lock().unwrap().get(k).map(|flag| { flag.store(true, Ordering::SeqCst); true }).unwrap_or(false);
                (found, k.to_string())
            }
            None => (false, String::new()),
        };
        let mut res = Value::object();
        res.insert("target", target.into());
        res.insert("cancelled", found.into());
        res
    }

    fn handle_shutdown(&self) -> Result<Value, EngineError> {
        {
            let map = self.jobs.lock().unwrap();
            for flag in map.values() { flag.store(true, Ordering::SeqCst); }
        }
        {
            self.lama.release();
        let mut st = self.state.lock().unwrap();
            st.sessions.clear();
            st.bundle = None;
            st.initialized = false;
            st.models_ready = false;
        }
        let mut res = Value::object();
        res.insert("shuttingDown", true.into());
        Ok(res)
    }
}

fn request_id_of(header: &Value) -> String {
    header.get("requestId").and_then(Value::as_str).unwrap_or("").to_string()
}

fn platform_gpu_device() -> &'static str {
    if cfg!(target_os = "macos") {
        "coreml"
    } else {
        "directml"
    }
}

fn is_gpu_device(dev: &str) -> bool {
    matches!(dev, "directml" | "coreml" | "gpu")
}

fn is_runtime_load_error(err: &str) -> bool {
    err.contains("onnxruntime.dll")
        || err.contains("libonnxruntime")
        || err.contains("ORT bridge")
}

fn normalize_device(reported: &str, preferred: &str) -> String {
    match reported {
        "cpu" => "cpu".to_string(),
        "directml" => "directml".to_string(),
        "coreml" => "coreml".to_string(),
        "gpu" => platform_gpu_device().to_string(),
        _ if preferred == "cpu" => "cpu".to_string(),
        _ => platform_gpu_device().to_string(),
    }
}

fn string_array(items: &[&str]) -> Value {
    Value::Array(items.iter().map(|s| Value::from(*s)).collect())
}

fn merge_json(dst: &mut Value, patch: &Value) {
    let (Some(dst_map), Some(patch_map)) = (dst.as_object_mut(), patch.as_object()) else {
        *dst = patch.clone();
        return;
    };
    for (k, v) in patch_map {
        if let Some(existing) = dst_map.get_mut(k) {
            if existing.as_object().is_some() && v.as_object().is_some() {
                merge_json(existing, v);
                continue;
            }
        }
        dst_map.insert(k.clone(), v.clone());
    }
}

fn parse_stroke(s: &Value) -> Result<Stroke, EngineError> {
    let points_v = s.get("points").and_then(Value::as_array).ok_or_else(|| EngineError::new(ErrorCode::InvalidParams, "Stroke requires points array"))?;
    let mut points = Vec::with_capacity(points_v.len());
    for p in points_v {
        points.push(dsp::StrokePoint {
            x: p.get("x").and_then(Value::as_f64).unwrap_or(0.0) as f32,
            y: p.get("y").and_then(Value::as_f64).unwrap_or(0.0) as f32,
            pressure: p.get("pressure").and_then(Value::as_f64).unwrap_or(1.0) as f32,
        });
    }
    Ok(Stroke {
        points,
        radius: s.get("radius").and_then(Value::as_f64).unwrap_or(0.03) as f32,
        hardness: s.get("hardness").and_then(Value::as_f64).unwrap_or(0.5) as f32,
        opacity: s.get("opacity").and_then(Value::as_f64).unwrap_or(1.0) as f32,
        mode: s.get("mode").and_then(Value::as_str).unwrap_or("add").to_string(),
    })
}

fn parse_stroke_values(arr: &[Value]) -> Vec<Stroke> {
    arr.iter().filter_map(|v| parse_stroke(v).ok()).collect()
}

fn parse_repair_layers(v: Option<&Value>) -> Result<Vec<heal::RepairLayerSpec>, EngineError> {
    let mut out = Vec::new();
    if let Some(arr) = v.and_then(Value::as_array) {
        for item in arr {
            let tool = match item.get("tool").and_then(Value::as_str).unwrap_or("remove") {
                "patch" => "patch".to_string(), _ => "remove".to_string(),
            };
            let strokes = item.get("strokes").and_then(Value::as_array).map(|a| parse_stroke_values(a)).unwrap_or_default();
            out.push(heal::RepairLayerSpec {
                tool, strokes,
                dx: item.get("dx").and_then(Value::as_i64).unwrap_or(0) as i32,
                dy: item.get("dy").and_then(Value::as_i64).unwrap_or(0) as i32,
            });
        }
    }
    Ok(out)
}

fn repair_error_code(msg: &str) -> ErrorCode {
    if msg.starts_with("MODEL_MISSING") { ErrorCode::ModelMissing }
    else if msg.contains("out of memory") || msg.contains("OOM") { ErrorCode::GpuOomFallback }
    else { ErrorCode::InternalError }
}

fn active_layers_empty(layers: &[heal::RepairLayerSpec]) -> bool { layers.iter().all(|l| l.strokes.is_empty()) }

fn models_dir_for_lama(state: &Mutex<RealState>) -> PathBuf { state.lock().unwrap().models_dir.clone() }

fn sanitize_component(s: &str) -> String {
    s.chars().map(|c| if c.is_ascii_alphanumeric() || c == '-' || c == '_' { c } else { '_' }).collect()
}

fn parse_region(v: Option<&Value>) -> Result<Option<NormRegion>, EngineError> {
    let Some(v) = v else { return Ok(None); };
    if v.is_null() { return Ok(None); }
    let vals = if let Some(a) = v.as_array() {
        if a.len() < 4 { return Err(EngineError::new(ErrorCode::InvalidParams, "region array must be [x,y,w,h]")); }
        (a[0].as_f64(), a[1].as_f64(), a[2].as_f64(), a[3].as_f64())
    } else if v.as_object().is_some() {
        (v.get("x").and_then(Value::as_f64), v.get("y").and_then(Value::as_f64), v.get("w").and_then(Value::as_f64), v.get("h").and_then(Value::as_f64))
    } else {
        return Err(EngineError::new(ErrorCode::InvalidParams, "region must be {x,y,w,h} or [x,y,w,h]"));
    };
    let (Some(x), Some(y), Some(w), Some(h)) = vals else {
        return Err(EngineError::new(ErrorCode::InvalidParams, "region x/y/w/h must be numbers"));
    };
    if w <= 0.0 || h <= 0.0 {
        return Err(EngineError::new(ErrorCode::InvalidParams, "region w/h must be positive"));
    }
    Ok(Some(NormRegion { x: x.clamp(0.0, 1.0), y: y.clamp(0.0, 1.0), w: w.clamp(0.0001, 1.0), h: h.clamp(0.0001, 1.0) }))
}

fn pixel_crop(full_w: u32, full_h: u32, region: Option<NormRegion>) -> CropInfo {
    let Some(r) = region else {
        return CropInfo { cx: 0, cy: 0, cw: full_w.max(1), ch: full_h.max(1), full_w: full_w.max(1), full_h: full_h.max(1) };
    };
    let fw = full_w.max(1);
    let fh = full_h.max(1);
    let cx = ((r.x * fw as f64).floor() as u32).min(fw - 1);
    let cy = ((r.y * fh as f64).floor() as u32).min(fh - 1);
    let x1 = (((r.x + r.w) * fw as f64).round() as u32).clamp(cx + 1, fw);
    let y1 = (((r.y + r.h) * fh as f64).round() as u32).clamp(cy + 1, fh);
    CropInfo { cx, cy, cw: x1 - cx, ch: y1 - cy, full_w: fw, full_h: fh }
}

fn work_dims(w: u32, h: u32, max_edge: u32) -> (u32, u32) {
    let long = w.max(h).max(1);
    if long <= max_edge { return (w.max(1), h.max(1)); }
    let scale = max_edge as f64 / long as f64;
    (((w as f64 * scale).round() as u32).max(1), ((h as f64 * scale).round() as u32).max(1))
}

fn scale_detection(det: &Detection, sx: f32, sy: f32) -> Detection {
    map_detection(det, sx, sy, 0.0, 0.0)
}

fn map_detection(det: &Detection, sx: f32, sy: f32, tx: f32, ty: f32) -> Detection {
    retouch::map_detection(det, sx, sy, tx, ty)
}

fn detection_for_crop(det: &Detection, crop: &CropInfo, work_w: u32, work_h: u32) -> Detection {
    let sx = work_w as f32 / crop.cw.max(1) as f32;
    let sy = work_h as f32 / crop.ch.max(1) as f32;
    map_detection(det, sx, sy, -(crop.cx as f32) * sx, -(crop.cy as f32) * sy)
}

fn work_crop(crop: &CropInfo, out_w: u32, out_h: u32) -> WorkCrop {
    let _ = (out_w, out_h);
    WorkCrop { cx: crop.cx as f32, cy: crop.cy as f32, cw: crop.cw as f32, ch: crop.ch as f32, full_w: crop.full_w as f32, full_h: crop.full_h as f32 }
}

fn rgb_to_rgba(rgb: &RgbImage) -> Vec<u8> {
    let mut out = Vec::with_capacity(rgb.width() as usize * rgb.height() as usize * 4);
    for px in rgb.as_raw().chunks_exact(3) {
        out.extend_from_slice(px);
        out.push(255);
    }
    out
}

fn axis_indices(n_out: usize, n_in: usize, crop_start: f32, crop_len: f32) -> Vec<usize> {
    (0..n_out).map(|i| {
        let pos = crop_start + ((i as f32 + 0.5) / n_out.max(1) as f32) * crop_len;
        ((pos - 0.5).round().max(0.0) as usize).min(n_in.saturating_sub(1))
    }).collect()
}

#[allow(clippy::too_many_arguments)]
fn render_pipeline(
    rgb: &RgbImage,
    det: &Detection,
    params: &Value,
    masks: &BTreeMap<String, Vec<Stroke>>,
    crop: &CropInfo,
    progress: &dyn Fn(f32, &str),
    abort: &dyn Fn() -> Option<ErrorCode>,
) -> Result<LabImage, EngineError> {
    let wcrop = work_crop(crop, crop.cw, crop.ch);
    retouch::render_u8(rgb, det, params, masks, wcrop, progress, abort)
        .map_err(|c| EngineError::new(c, "Render aborted"))
}

#[allow(clippy::too_many_arguments)]
fn apply_skin_effects(lab: &mut LabImage, guide: &[f32], skin_mask: &[f32], smooth: f32, even_tone: f32, blemish: f32, texture_preserve: f32) {
    retouch::legacy_skin_effects(lab, guide, skin_mask, smooth, even_tone, blemish, texture_preserve);
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::nets::KeyPoint;
    use crate::protocol::PROTOCOL_VERSION;
    use std::time::{SystemTime, UNIX_EPOCH};

    fn temp_dir(tag: &str) -> PathBuf {
        let ns = SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_nanos();
        let d = std::env::temp_dir().join(format!("halolab_real_ut_{tag}_{ns}"));
        fs::create_dir_all(&d).unwrap();
        d
    }

    fn req(id: &str, method: &str, params: Value, job_id: Option<&str>) -> Value {
        let mut h = Value::object();
        h.insert("protocol", PROTOCOL_VERSION.into());
        h.insert("type", "request".into());
        h.insert("requestId", id.into());
        if let Some(j) = job_id { h.insert("jobId", j.into()); }
        h.insert("method", method.into());
        h.insert("params", params);
        h
    }

    fn fake_det() -> Detection {
        let kps = [
            KeyPoint { x: 30.0, y: 35.0 }, KeyPoint { x: 60.0, y: 35.0 }, KeyPoint { x: 45.0, y: 50.0 },
            KeyPoint { x: 35.0, y: 65.0 }, KeyPoint { x: 55.0, y: 65.0 },
        ];
        Detection { src_w: 100, src_h: 80, faces: vec![crate::nets::FaceBox { x: 20.0, y: 20.0, w: 50.0, h: 60.0, score: 0.99, kps }], selfie: None, birefnet: None, eye_states: vec![0.8], landmarks478: vec![Vec::new()] }
    }

    fn test_engine_with_session(tag: &str, w: u32, h: u32) -> (RealPortraitEngine, PathBuf, PathBuf) {
        let dir = temp_dir(tag);
        let src = dir.join("source.bmp");
        let mut img = RgbImage::new(w, h);
        for y in 0..h { for x in 0..w { img.put_pixel(x, y, image::Rgb([(x % 255) as u8, (y % 255) as u8, 120])); } }
        img.save(&src).unwrap();
        let src_str = src.to_string_lossy().into_owned();
        let (rgb, _) = imageio::import_image(&src).unwrap();
        let engine = RealPortraitEngine::new(Arc::new(|_, _| {}));
        {
            let mut st = engine.state.lock().unwrap();
            st.cache_dir = dir.join("cache");
            st.models_dir = dir.join("models");
            st.active_device = "cpu".into();
            st.initialized = true;
            st.sessions.insert("s1".into(), RealSession {
                source_path: src_str, sha256: "testsha".into(), revision: 3,
                params: Value::object(), masks: BTreeMap::new(), rgb16: Arc::new(image::DynamicImage::ImageRgb8(rgb).into_rgb16()), rotation_quarter: 0, rotated_rgb16: None, repair_layers: Vec::new(), repaired_rgb16: None, repair_footprint: None, preview_base: None, preview_base16: None, unrotated_preview16: None, det: Some(fake_det()), det_matting: "birefnet".into(), prev_det: None,
            });
        }
        (engine, dir, src)
    }

    fn error_code(out: &DispatchOutcome) -> Option<&str> {
        out.header.get("error").and_then(|e| e.get("code")).and_then(Value::as_str)
    }

    #[test]
    fn patch_repair_is_non_destructive_undoable_and_keeps_lama_lazy() {
        let (engine, dir, _src) = test_engine_with_session("repair_patch", 200, 160);
        assert!(!engine.lama.is_loaded());
        let stroke = serde_like_stroke(0.5, 0.5, 0.06);
        let mut p = Value::object();
        p.insert("sessionId", "s1".into());
        p.insert("tool", "patch".into());
        p.insert("op", "apply".into());
        p.insert("strokes", Value::Array(vec![stroke]));
        p.insert("dx", 35i64.into());
        p.insert("dy", 0i64.into());
        let out = engine.dispatch(&req("rp1", "applyRepair", p, None), &[]);
        assert_eq!(out.header.get("ok").and_then(Value::as_bool), Some(true), "{}", out.header.to_json_string());
        assert_eq!(out.header.get("result").and_then(|r| r.get("outsideMaskMaxAbsDiff")).and_then(Value::as_u64), Some(0));
        assert!(!engine.lama.is_loaded(), "Patch must never load LaMa");
        {
            let st = engine.state.lock().unwrap();
            let s = st.sessions.get("s1").unwrap();
            let repaired = s.repaired_rgb16.as_ref().expect("repaired layer cached");
            assert_eq!(s.repair_layers.len(), 1);
            let _ = s.repaired_rgb16.as_ref().expect("repaired layer cached");
            assert!(s.masks.get("patch").map(|v| v.is_empty()).unwrap_or(true));
        }
        let mut undo = Value::object();
        undo.insert("sessionId", "s1".into());
        undo.insert("tool", "patch".into());
        undo.insert("op", "undo".into());
        let u = engine.dispatch(&req("rp2", "applyRepair", undo, None), &[]);
        assert_eq!(u.header.get("ok").and_then(Value::as_bool), Some(true));
        {
            let st = engine.state.lock().unwrap();
            let s = st.sessions.get("s1").unwrap();
            assert!(s.repaired_rgb16.is_none(), "undo must restore original layer cache");
            assert!(s.repair_layers.is_empty());
        }
        // Remove with missing model returns MODEL_MISSING and never opens a session.
        let mut rm = Value::object();
        rm.insert("sessionId", "s1".into());
        rm.insert("tool", "remove".into());
        rm.insert("op", "apply".into());
        rm.insert("strokes", Value::Array(vec![serde_like_stroke(0.4, 0.4, 0.04)]));
        let miss = engine.dispatch(&req("rp3", "applyRepair", rm, None), &[]);
        assert_eq!(error_code(&miss), Some("MODEL_MISSING"));
        assert!(!engine.lama.is_loaded());
        let _ = fs::remove_dir_all(dir);
    }

    fn serde_like_stroke(cx: f64, cy: f64, r: f64) -> Value {
        Value::parse(&format!("{{\"points\":[{{\"x\":{cx},\"y\":{cy},\"pressure\":1}}],\"radius\":{r},\"hardness\":0.9,\"opacity\":1,\"mode\":\"add\"}}")).unwrap()
    }

    #[test]
    fn incremental_multi_layer_repair_and_cpu_fallback_cache() {
        let (engine, dir, _src) = test_engine_with_session("repair_multi_inc", 240, 180);
        for (idx, x) in [0.3f64, 0.65].iter().enumerate() {
            let mut p = Value::object();
            p.insert("sessionId", "s1".into());
            p.insert("tool", "patch".into());
            p.insert("op", "apply".into());
            p.insert("strokes", Value::Array(vec![serde_like_stroke(*x, 0.5, 0.05)]));
            p.insert("dx", 25i64.into());
            let out = engine.dispatch(&req(&format!("mi-{idx}"), "applyRepair", p, None), &[]);
            assert_eq!(out.header.get("ok").and_then(Value::as_bool), Some(true), "{}", out.header.to_json_string());
            assert_eq!(out.header.get("result").and_then(|r| r.get("outsideMaskMaxAbsDiff")).and_then(Value::as_u64), Some(0));
        }
        {
            let st = engine.state.lock().unwrap();
            let s = st.sessions.get("s1").unwrap();
            assert_eq!(s.repair_layers.len(), 2);
            // Two distinct regions tracked in union footprint; far outside bit-exact.
            let rep = s.repaired_rgb16.as_ref().unwrap();
            let fp = s.repair_footprint.as_ref().unwrap();
            let inside_count = fp.iter().filter(|&&v| v != 0).count();
            assert!(inside_count > 1000, "union footprint must cover both repairs");
            assert!(s.repair_layers.iter().all(|l| !l.strokes.is_empty()), "both incremental layers retained");
            assert_eq!(rep.get_pixel(10, 10).0, s.rgb16.get_pixel(10, 10).0);
            assert_eq!(fp[10 * 240 + 10], 0, "far corner outside footprint");
        }
        let _ = fs::remove_dir_all(dir);
    }

    #[test]
    fn parallel_and_serial_export_produce_identical_pixels() {
        let (engine, dir, _src) = test_engine_with_session("parallel_export", 320, 260);
        for (fmt, ext) in [("tiff16", "tif"), ("jpeg", "jpg")] {
            let mut results = Vec::new();
            for par in [true, false] {
                let path = dir.join(format!("out_{par}.{ext}"));
                let mut p = Value::object();
                p.insert("sessionId", "s1".into());
                p.insert("outputPath", path.to_string_lossy().into_owned().into());
                p.insert("format", fmt.into());
                p.insert("quality", 95u32.into());
                p.insert("preserveExif", false.into());
                p.insert("preserveIcc", false.into());
                p.insert("parallelStrips", par.into());
                p.insert("maxInFlight", 4u32.into());
                let out = engine.dispatch(&req(&format!("exp-{fmt}-{par}"), "exportImage", p, None), &[]);
                assert_eq!(out.header.get("ok").and_then(Value::as_bool), Some(true), "{}", out.header.to_json_string());
                results.push(path);
            }
            let a = image::open(&results[0]).unwrap().to_rgb8();
            let b = image::open(&results[1]).unwrap().to_rgb8();
            assert_eq!(a.as_raw(), b.as_raw(), "{fmt} parallel and serial pixel mismatch");
        }
        let _ = fs::remove_dir_all(dir);
    }

    #[test]
    fn out_of_order_preview_does_not_supersede_newer() {
        let engine = RealPortraitEngine::new(Arc::new(|_, _| {}));
        let (_t1, _g1, c1) = engine.preview_abort_checker("s", 10, Arc::new(AtomicBool::new(false)));
        let (_t2, _g2, c2) = engine.preview_abort_checker("s", 5, Arc::new(AtomicBool::new(false)));
        assert_eq!(c2(), Some(ErrorCode::Superseded));
        assert_eq!(c1(), None);
        let (_t3, _g3, c3) = engine.preview_abort_checker("s", 11, Arc::new(AtomicBool::new(false)));
        assert_eq!(c1(), Some(ErrorCode::Superseded));
        assert_eq!(c3(), None);
    }

    #[test]
    fn detect_faces_normalized_face_id_and_eye_state() {
        let (engine, dir, _src) = test_engine_with_session("detectfaces", 100, 80);
        {
            let mut st = engine.state.lock().unwrap();
            let det = st.sessions.get_mut("s1").unwrap().det.as_mut().unwrap();
            let mut second = det.faces[0].clone();
            second.x = 90.0;
            second.y = 70.0;
            second.w = 30.0;
            second.h = 20.0;
            det.faces.push(second);
            det.eye_states = vec![0.8, 0.2];
        }
        let out = engine.dispatch(&req("df1", "detectFaces", Value::parse("{\"sessionId\":\"s1\"}").unwrap(), None), &[]);
        assert_eq!(out.header.get("ok").and_then(Value::as_bool), Some(true), "{:?}", out.header);
        let faces = out.header.get("result").and_then(|r| r.get("faces")).and_then(Value::as_array).unwrap();
        assert_eq!(faces.len(), 2);
        assert_eq!(faces[0].get("faceId").and_then(Value::as_str), Some("face_0"));
        assert_eq!(faces[1].get("faceId").and_then(Value::as_str), Some("face_1"));
        assert_eq!(faces[0].get("eyeState").and_then(Value::as_str), Some("open"));
        assert_eq!(faces[1].get("eyeState").and_then(Value::as_str), Some("closed"));
        let x = faces[0].get("x").and_then(Value::as_f64).unwrap();
        let w = faces[0].get("w").and_then(Value::as_f64).unwrap();
        assert!((x - 0.2).abs() < 1e-6 && (w - 0.5).abs() < 1e-6);
        let x2 = faces[1].get("x").and_then(Value::as_f64).unwrap();
        assert!((x2 - 0.9).abs() < 1e-6);
        let k0 = faces[0].get("kps").and_then(Value::as_array).unwrap()[0].as_array().unwrap();
        assert!((k0[0].as_f64().unwrap() - 0.3).abs() < 1e-6);

        {
            let mut st = engine.state.lock().unwrap();
            st.sessions.get_mut("s1").unwrap().det.as_mut().unwrap().eye_states = vec![-1.0];
        }
        let out2 = engine.dispatch(&req("df2", "detectFaces", Value::parse("{\"sessionId\":\"s1\"}").unwrap(), None), &[]);
        let faces2 = out2.header.get("result").and_then(|r| r.get("faces")).and_then(Value::as_array).unwrap();
        assert_eq!(faces2[0].get("eyeState").and_then(Value::as_str), Some("unknown"));
        assert_eq!(faces2[1].get("eyeState").and_then(Value::as_str), Some("unknown"));
        let _ = fs::remove_dir_all(dir);
    }

    #[test]
    fn face_params_override_only_affects_target_face() {
        let mut det = fake_det();
        let mut f2 = det.faces[0].clone();
        f2.x = 220.0; f2.y = 20.0;
        for kp in &mut f2.kps { kp.x += 200.0; }
        det.faces.push(f2);
        det.src_w = 300;
        let rgb = RgbImage::from_pixel(300, 100, image::Rgb([120, 110, 105]));
        let crop = pixel_crop(300, 100, None);
        let masks = BTreeMap::new();
        let noop = |_: f32, _: &str| {};
        let no_abort = || None;

        let base_lab = render_pipeline(&rgb, &det, &Value::object(), &masks, &crop, &noop, &no_abort).unwrap();
        let params = Value::parse("{\"eyes\":{\"amount\":0.0},\"mouth\":{\"amount\":0.0},\"faceParams\":{\"face_1\":{\"mouth\":{\"amount\":0.9}},\"0\":{\"eyes\":{\"amount\":0.8}}}}").unwrap();
        let out = render_pipeline(&rgb, &det, &params, &masks, &crop, &noop, &no_abort).unwrap();

        let mouth_a = |lab: &LabImage, cx: usize, cy: usize| -> f32 {
            let mut sum = 0.0; let mut n = 0.0;
            for y in cy.saturating_sub(2)..=cy + 2 { for x in cx.saturating_sub(3)..=cx + 3 { sum += lab.a[y * lab.w + x]; n += 1.0; } }
            sum / n
        };
        let m0 = mouth_a(&out, 45, 65) - mouth_a(&base_lab, 45, 65);
        let m1 = mouth_a(&out, 245, 65) - mouth_a(&base_lab, 245, 65);
        assert!(m0.abs() < 0.05, "face_0 mouth should be untouched: {m0}");
        assert!(m1 > 1.0, "face_1 mouth override should apply even when global is 0: {m1}");

        // Numeric key "0" applies eyes override to face_0 only.
        let eye_l = |lab: &LabImage, cx: usize, cy: usize| -> f32 {
            let mut sum = 0.0; let mut n = 0.0;
            for y in cy.saturating_sub(2)..=cy + 2 { for x in cx.saturating_sub(3)..=cx + 3 { sum += lab.l[y * lab.w + x]; n += 1.0; } }
            sum / n
        };
        let e0 = (eye_l(&out, 30, 35) - eye_l(&base_lab, 30, 35)).abs();
        let e1 = (eye_l(&out, 230, 35) - eye_l(&base_lab, 230, 35)).abs();
        assert!(e0 > e1, "numeric face index override targets face_0: e0={e0}, e1={e1}");
    }

    #[test]
    fn even_tone_preserves_mean_chroma_without_desaturating() {
        let w = 80usize; let h = 80usize;
        let mut lab = LabImage { w, h, l: vec![60.0; w * h], a: Vec::new(), b: Vec::new() };
        for _y in 0..h { for x in 0..w { lab.a.push(if x < w / 2 { 22.0 } else { 6.0 }); lab.b.push(15.0); } }
        let guide = lab.l.clone();
        let mask = vec![1.0f32; w * h];
        let before_mean_a: f32 = lab.a.iter().sum::<f32>() / (w * h) as f32;
        apply_skin_effects(&mut lab, &guide, &mask, 0.0, 0.8, 0.0, 0.3);
        let after_mean_a: f32 = lab.a.iter().sum::<f32>() / (w * h) as f32;
        let mean_b: f32 = lab.b.iter().sum::<f32>() / (w * h) as f32;
        assert!((after_mean_a - before_mean_a).abs() < 1.0, "mean a* should stay warm, got {after_mean_a}");
        assert!(mean_b > 14.0, "b* should not be pulled toward zero: {mean_b}");
        let hi = lab.a[w / 2 - 2]; let lo = lab.a[w / 2 + 2];
        assert!(hi > lo && hi - lo < 16.0, "local chroma variance should soften without collapsing: {lo}..{hi}");
    }

    #[test]
    fn scale_detection_and_region_geometry() {
        let scaled = scale_detection(&fake_det(), 2.0, 0.5);
        assert_eq!((scaled.src_w, scaled.src_h), (200, 40));
        assert_eq!((scaled.faces[0].x, scaled.faces[0].y, scaled.faces[0].w, scaled.faces[0].h), (40.0, 10.0, 100.0, 30.0));
        assert_eq!(scaled.faces[0].kps[0].x, 60.0);
        assert_eq!(scaled.faces[0].kps[0].y, 17.5);

        let r1 = parse_region(Some(&Value::parse("{\"x\":0.25,\"y\":0.1,\"w\":0.5,\"h\":0.5}").unwrap())).unwrap().unwrap();
        let r2 = parse_region(Some(&Value::parse("[0.25,0.1,0.5,0.5]").unwrap())).unwrap().unwrap();
        let c1 = pixel_crop(200, 100, Some(r1));
        let c2 = pixel_crop(200, 100, Some(r2));
        assert_eq!((c1.cx, c1.cy, c1.cw, c1.ch), (c2.cx, c2.cy, c2.cw, c2.ch));
        assert_eq!((c1.cx, c1.cy, c1.cw, c1.ch), (50, 10, 100, 50));
        let mapped = detection_for_crop(&fake_det(), &c1, 200, 100);
        assert_eq!(mapped.faces[0].x, -60.0);
    }

    #[test]
    fn merge_patch_and_adjustment_revision_semantics() {
        let (engine, dir, _src) = test_engine_with_session("merge", 100, 80);
        let mut tone = Value::object(); tone.insert("exposureEv", 1.0f64.into());
        let mut patch1 = Value::object(); patch1.insert("tone", tone);
        let mut p1 = Value::object(); p1.insert("params", patch1); p1.insert("sessionId", "s1".into()); p1.insert("revision", 5i64.into());
        let r1 = engine.dispatch(&req("r1", "applyAdjustment", p1, None), &[]);
        assert_eq!(r1.header.get("ok").and_then(Value::as_bool), Some(true));

        let mut tone2 = Value::object(); tone2.insert("warmth", 0.5f64.into());
        let mut patch2 = Value::object(); patch2.insert("tone", tone2);
        let mut p2 = Value::object(); p2.insert("params", patch2); p2.insert("sessionId", "s1".into()); p2.insert("revision", 6i64.into());
        assert_eq!(engine.dispatch(&req("r2", "applyAdjustment", p2, None), &[]).header.get("ok").and_then(Value::as_bool), Some(true));
        {
            let st = engine.state.lock().unwrap();
            let s = st.sessions.get("s1").unwrap();
            assert_eq!(s.params.get("tone").and_then(|t| t.get("exposureEv")).and_then(Value::as_f64), Some(1.0));
            assert_eq!(s.params.get("tone").and_then(|t| t.get("warmth")).and_then(Value::as_f64), Some(0.5));
            assert_eq!(s.revision, 6);
        }
        let mut stale = Value::object(); stale.insert("sessionId", "s1".into()); stale.insert("revision", 4i64.into());
        let r3 = engine.dispatch(&req("r3", "applyAdjustment", stale, None), &[]);
        assert_eq!(error_code(&r3), Some("SUPERSEDED"));
        let unknown = engine.dispatch(&req("r4", "applyAdjustment", Value::parse("{\"sessionId\":\"nope\",\"revision\":1}").unwrap(), None), &[]);
        assert_eq!(error_code(&unknown), Some("INVALID_PARAMS"));
        let _ = fs::remove_dir_all(dir);
    }

    #[test]
    fn create_session_initial_masks_and_update_mask_ops() {
        let dir = temp_dir("masks");
        let src = dir.join("in.bmp");
        RgbImage::new(64, 48).save(&src).unwrap();
        let engine = RealPortraitEngine::new(Arc::new(|_, _| {}));
        engine.state.lock().unwrap().cache_dir = dir.join("cache");
        let initial = Value::parse("{\"revision\":7,\"params\":{\"tone\":{\"contrast\":0.2}},\"masks\":{\"dodgeBurn\":[{\"points\":[{\"x\":0.2,\"y\":0.2}],\"radius\":0.05}]}}").unwrap();
        let mut cp = Value::object(); cp.insert("sessionId", "s1".into()); cp.insert("sourcePath", src.to_string_lossy().into_owned().into()); cp.insert("initialState", initial);
        let created = engine.dispatch(&req("c1", "createEditSession", cp, None), &[]);
        assert_eq!(created.header.get("ok").and_then(Value::as_bool), Some(true));
        assert_eq!(created.header.get("result").and_then(|r| r.get("sourceWidth")).and_then(Value::as_u64), Some(64));
        assert_eq!(created.header.get("result").and_then(|r| r.get("sourceHeight")).and_then(Value::as_u64), Some(48));

        let stroke = Value::parse("{\"points\":[{\"x\":0.5,\"y\":0.5,\"pressure\":0.8}],\"radius\":0.04}").unwrap();
        let mut p = Value::object(); p.insert("sessionId", "s1".into()); p.insert("target", "dodgeBurn".into()); p.insert("op", "addStroke".into()); p.insert("stroke", stroke);
        let r1 = engine.dispatch(&req("m1", "updateMask", p, None), &[]);
        assert_eq!(r1.header.get("result").and_then(|r| r.get("strokeCount")).and_then(Value::as_u64), Some(2));

        let only_strokes = Value::parse("{\"sessionId\":\"s1\",\"target\":\"dodgeBurn\",\"strokes\":[{\"points\":[{\"x\":0.1,\"y\":0.1}]}]}").unwrap();
        let r2 = engine.dispatch(&req("m2", "updateMask", only_strokes, None), &[]);
        assert_eq!(r2.header.get("result").and_then(|r| r.get("strokeCount")).and_then(Value::as_u64), Some(1));

        for (op, expected) in [("undo", 0u64), ("replace", 1u64), ("clear", 0u64)] {
            let mut extra = Value::object();
            if op == "replace" { extra.insert("stroke", Value::parse("{\"points\":[{\"x\":0.3,\"y\":0.3}]}").unwrap()); }
            extra.insert("sessionId", "s1".into()); extra.insert("target", "dodgeBurn".into()); extra.insert("op", op.into());
            let r = engine.dispatch(&req("m3", "updateMask", extra, None), &[]);
            assert_eq!(r.header.get("result").and_then(|x| x.get("strokeCount")).and_then(Value::as_u64), Some(expected));
        }
        let closed = engine.dispatch(&req("m4", "closeSession", Value::parse("{\"sessionId\":\"s1\"}").unwrap(), None), &[]);
        assert_eq!(closed.header.get("result").and_then(|r| r.get("closed")).and_then(Value::as_bool), Some(true));
        let _ = fs::remove_dir_all(dir);
    }

    #[test]
    fn preview_roi_overlay_flip_and_binary_payload() {
        let (engine, dir, _src) = test_engine_with_session("preview", 200, 120);
        let params = Value::parse("{\"sessionId\":\"s1\",\"revision\":9,\"maxEdge\":80,\"region\":{\"x\":0.25,\"y\":0.25,\"w\":0.5,\"h\":0.5},\"includeMaskOverlay\":true,\"disabled\":[\"skin\"]}").unwrap();
        let out = engine.dispatch(&req("p1", "generatePreview", params, Some("j-prev")), &[]);
        assert_eq!(out.header.get("ok").and_then(Value::as_bool), Some(true), "{:?}", out.header);
        let res = out.header.get("result").unwrap();
        let w = res.get("width").and_then(Value::as_u64).unwrap();
        let h = res.get("height").and_then(Value::as_u64).unwrap();
        assert_eq!(out.payload.len(), (w * h * 4) as usize);
        assert_eq!(res.get("format").and_then(Value::as_str), Some("rgba8"));
        assert_eq!(res.get("pixelFormat").and_then(Value::as_str), Some("rgba8"));
        assert_eq!(res.get("revision").and_then(Value::as_i64), Some(9));
        assert_eq!(res.get("maskOverlay").and_then(Value::as_bool), Some(true));
        assert!(res.get("rgba").is_none());
        assert!(engine.state.lock().unwrap().sessions.get("s1").unwrap().preview_base.is_some());
        let _ = fs::remove_dir_all(dir);
    }

    #[test]
    fn export_blocks_overwrite_and_writes_jpeg_and_tiff16() {
        let (engine, dir, src) = test_engine_with_session("export", 64, 48);
        let before = fs::read(&src).unwrap();
        let bad = Value::parse(&format!("{{\"sessionId\":\"s1\",\"outputPath\":{:?},\"format\":\"jpeg\"}}", src.to_string_lossy())).unwrap();
        let bad_out = engine.dispatch(&req("e0", "exportImage", bad, None), &[]);
        assert_eq!(error_code(&bad_out), Some("OUTPUT_OVERWRITES_SOURCE"));
        assert_eq!(fs::read(&src).unwrap(), before);

        let jpg = dir.join("out.jpg");
        let tif = dir.join("out.tif");
        let pjpg = Value::parse(&format!("{{\"sessionId\":\"s1\",\"outputPath\":{:?},\"format\":\"JPEG\",\"quality\":150}}", jpg.to_string_lossy())).unwrap();
        let rj = engine.dispatch(&req("e1", "exportImage", pjpg, Some("jexp")), &[]);
        assert_eq!(rj.header.get("ok").and_then(Value::as_bool), Some(true), "{:?}", rj.header);
        let res = rj.header.get("result").unwrap();
        assert_eq!(res.get("bitDepth").and_then(Value::as_u64), Some(8));
        assert_eq!(res.get("atomic").and_then(Value::as_bool), Some(true));
        assert!(res.get("bytes").and_then(Value::as_u64).unwrap_or(0) > 0);
        assert_eq!(res.get("bytes"), res.get("bytesWritten"));
        assert!(fs::read(&jpg).unwrap().starts_with(&[0xFF, 0xD8]));

        let ptif = Value::parse(&format!("{{\"sessionId\":\"s1\",\"outputPath\":{:?},\"format\":\"tiff16\",\"compression\":\"deflate\",\"preserveExif\":false,\"preserveIcc\":false}}", tif.to_string_lossy())).unwrap();
        let rt = engine.dispatch(&req("e2", "exportImage", ptif, None), &[]);
        assert_eq!(rt.header.get("ok").and_then(Value::as_bool), Some(true), "{:?}", rt.header);
        assert_eq!(rt.header.get("result").and_then(|r| r.get("bitDepth")).and_then(Value::as_u64), Some(16));
        assert!(fs::metadata(&tif).unwrap().len() > 0);
        let _ = fs::remove_dir_all(dir);
    }

    #[test]
    fn fullres_tile_and_temp_tiff_and_cancel_registry() {
        let (engine, dir, _src) = test_engine_with_session("fullres", 100, 80);
        let p = Value::parse("{\"sessionId\":\"s1\",\"outputFormat\":\"rgbaTile\",\"region\":[0.1,0.1,0.4,0.5]}").unwrap();
        let out = engine.dispatch(&req("f1", "renderFullResolution", p, Some("jf1")), &[]);
        assert_eq!(out.header.get("ok").and_then(Value::as_bool), Some(true), "{:?}", out.header);
        let res = out.header.get("result").unwrap();
        assert_eq!(res.get("sourceWidth").and_then(Value::as_u64), Some(100));
        assert_eq!(res.get("sourceHeight").and_then(Value::as_u64), Some(80));
        assert_eq!(res.get("revision").and_then(Value::as_i64), Some(3));
        assert_eq!(out.payload.len() as u64, res.get("width").and_then(Value::as_u64).unwrap() * res.get("height").and_then(Value::as_u64).unwrap() * 4);

        let pt = Value::parse("{\"sessionId\":\"s1\",\"outputFormat\":\"tempTiff\"}").unwrap();
        let ot = engine.dispatch(&req("f2", "renderFullResolution", pt, Some("job/tiff")), &[]);
        assert_eq!(ot.header.get("ok").and_then(Value::as_bool), Some(true), "{:?}", ot.header);
        let tp = PathBuf::from(ot.header.get("result").and_then(|r| r.get("tempPath")).and_then(Value::as_str).unwrap());
        assert!(tp.is_file());
        assert!(tp.starts_with(dir.join("cache")));

        let mut map = engine.jobs.lock().unwrap();
        let flag = Arc::new(AtomicBool::new(false));
        map.insert("active-req".into(), flag.clone());
        drop(map);
        let c1 = engine.dispatch(&req("c1", "cancelJob", Value::parse("{\"requestId\":\"active-req\"}").unwrap(), None), &[]);
        assert_eq!(c1.header.get("result").and_then(|r| r.get("cancelled")).and_then(Value::as_bool), Some(true));
        assert!(flag.load(Ordering::SeqCst));
        let c2 = engine.dispatch(&req("c2", "cancelJob", Value::parse("{\"jobId\":\"missing\"}").unwrap(), None), &[]);
        assert_eq!(c2.header.get("result").and_then(|r| r.get("cancelled")).and_then(Value::as_bool), Some(false));

        let sd = engine.dispatch(&req("sd", "shutdown", Value::object(), None), &[]);
        assert!(sd.should_exit);
        assert_eq!(sd.exit_code, 0);
        assert_eq!(sd.header.get("ok").and_then(Value::as_bool), Some(true));
        let _ = fs::remove_dir_all(dir);
    }

    #[test]
    fn true_16bit_gradient_tiff_roundtrip_preserves_over_500_levels() {
        use std::collections::HashSet;
        let dir = temp_dir("u16grad");
        let w = 1024u32; let h = 64u32;
        let mut raw16 = Vec::with_capacity((w * h * 3) as usize);
        for _y in 0..h {
            for x in 0..w {
                let v = ((x as f32 / (w - 1) as f32) * 60000.0 + 2000.0).round() as u16;
                raw16.extend_from_slice(&[v, v.saturating_sub(300), v.saturating_sub(600)]);
            }
        }
        let src16 = Rgb16Image::from_raw(w, h, raw16).unwrap();
        let in_unique: HashSet<u16> = src16.as_raw().iter().step_by(3).copied().collect();
        assert!(in_unique.len() > 1000, "input unique u16={}", in_unique.len());
        let tif_in = dir.join("grad16_in.tif");
        let bytes = imageio::build_tiff16_from_u16(src16.as_raw(), w, h, "deflate", &[], &[]).unwrap();
        fs::write(&tif_in, &bytes).unwrap();

        let engine = RealPortraitEngine::new(Arc::new(|_, _| {}));
        engine.state.lock().unwrap().cache_dir = dir.join("cache");
        let mut cp = Value::object();
        cp.insert("sessionId", "g16".into());
        cp.insert("sourcePath", tif_in.to_string_lossy().into_owned().into());
        let created = engine.dispatch(&req("c16", "createEditSession", cp, None), &[]);
        assert_eq!(created.header.get("ok").and_then(Value::as_bool), Some(true), "{:?}", created.header);

        // Inject synthetic face-free detection so no ORT model session is needed.
        {
            let mut st = engine.state.lock().unwrap();
            let sess = st.sessions.get_mut("g16").unwrap();
            sess.det = Some(Detection { src_w: w, src_h: h, faces: vec![], selfie: None, birefnet: None, eye_states: vec![], landmarks478: vec![] });
            sess.det_matting = "birefnet".into();
        }
        let adj = Value::parse(&format!("{{\"sessionId\":\"g16\",\"revision\":2,\"params\":{{\"skin\":{{\"smooth\":0.25,\"evenTone\":0.2}},\"opacity\":0.35}}}}")).unwrap();
        assert_eq!(engine.dispatch(&req("a16", "applyAdjustment", adj, None), &[]).header.get("ok").and_then(Value::as_bool), Some(true));
        let out_tif = dir.join("grad16_out.tif");
        let exp = Value::parse(&format!("{{\"sessionId\":\"g16\",\"outputPath\":{:?},\"format\":\"tiff16\",\"compression\":\"deflate\",\"preserveExif\":false,\"preserveIcc\":false}}", out_tif.to_string_lossy())).unwrap();
        let er = engine.dispatch(&req("e16", "exportImage", exp, None), &[]);
        assert_eq!(er.header.get("ok").and_then(Value::as_bool), Some(true), "{:?}", er.header);
        let decoded = image::load_from_memory_with_format(&fs::read(&out_tif).unwrap(), image::ImageFormat::Tiff).unwrap();
        assert_eq!(decoded.color(), image::ColorType::Rgb16);
        let out_unique: HashSet<u16> = decoded.to_rgb16().as_raw().iter().step_by(3).copied().collect();
        assert!(out_unique.len() > 500, "exported unique u16={} (8-bit shell would be <=256)", out_unique.len());
        let _ = fs::remove_dir_all(dir);
    }

    #[test]
    fn streaming_band_boundaries_have_no_hard_seams() {
        let w = 320u32; let h = 600u32;
        let mut src = Rgb16Image::new(w, h);
        for y in 0..h { for x in 0..w {
            let v = (28000.0 + 12000.0 * ((x as f32 * 0.045).sin() * (y as f32 * 0.03).cos())).round() as u16;
            src.put_pixel(x, y, image::Rgb([v, v - 1800, v - 3500]));
        } }
        let det = Detection { src_w: w, src_h: h, faces: vec![], selfie: None, birefnet: None, eye_states: vec![], landmarks478: vec![] };
        let params = Value::parse("{\"skin\":{\"smooth\":0.6,\"evenTone\":0.5},\"backdrop\":{\"amount\":0.4},\"dodgeBurn\":{\"amount\":0.3}}").unwrap();
        let masks = BTreeMap::new();
        let abort = || None;
        let mut assembled = vec![0u16; (w * h * 3) as usize];
        let mut y0 = 0u32;
        while y0 < h {
            let y1 = (y0 + 192).min(h);
            let rows = retouch::render_band_u16(&src, &det, &params, &masks, y0, y1, 128, &abort).unwrap();
            assembled[(y0 as usize * w as usize * 3)..(y1 as usize * w as usize * 3)].copy_from_slice(&rows);
            y0 = y1;
        }
        // Mean absolute vertical gradient at strip boundaries vs adjacent interior rows.
        let row_diff = |y: u32| -> f64 {
            let mut s = 0f64;
            for x in 0..w as usize {
                for c in 0..3 {
                    let a = assembled[(y as usize * w as usize + x) * 3 + c] as f64;
                    let b = assembled[((y - 1) as usize * w as usize + x) * 3 + c] as f64;
                    s += (a - b).abs();
                }
            }
            s / (w as f64 * 3.0)
        };
        for boundary in [192u32, 384u32] {
            let bdiff = row_diff(boundary);
            let mut interior = 0f64;
            for dy in [10u32, 20, 30, 40, 50] { interior += row_diff(boundary + dy); }
            interior /= 5.0;
            assert!(bdiff <= interior * 3.0 + 8.0, "seam at {boundary}: boundary_diff={bdiff:.2} interior={interior:.2}");
        }
    }
}
