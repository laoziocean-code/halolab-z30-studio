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
use rayon::prelude::*;

use crate::dsp::{self, apply_tone, box_filter, guided_filter, grey, rasterize_strokes, LabImage, Stroke, ToneParams};
use crate::imageio;
use crate::json::Value;
use crate::nets::{self, Detection, ModelBundle};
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
    rgb: Arc<RgbImage>,
    preview_base: Option<Arc<RgbImage>>,
    det: Option<Detection>,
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
    rgb: Arc<RgbImage>,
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

        let is_long = matches!(method.as_str(), "generatePreview" | "renderFullResolution" | "exportImage");
        let result: Result<(Value, Vec<u8>), EngineError> = match method.as_str() {
            "initialize" => self.handle_initialize(&params).map(|v| (v, Vec::new())),
            "getCapabilities" => Ok((self.handle_get_capabilities(), Vec::new())),
            "verifyModels" => self.handle_verify_models(&params).map(|v| (v, Vec::new())),
            "importImage" => self.handle_import_image(&params).map(|v| (v, Vec::new())),
            "createEditSession" => self.handle_create_session(&params).map(|v| (v, Vec::new())),
            "applyAdjustment" => self.handle_apply_adjustment(&params).map(|v| (v, Vec::new())),
            "updateMask" => self.handle_update_mask(&params).map(|v| (v, Vec::new())),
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
            if st.active_device != "directml" { return false; }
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
            if st.active_device != "directml" { return false; }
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
        warn.insert("message", "DirectML allocation/inference failed; falling back to CPU.".into());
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

        let preferred_raw = params.get("preferredDevice").and_then(Value::as_str).unwrap_or("auto").to_ascii_lowercase();
        let preferred = match preferred_raw.as_str() {
            "cpu" => "cpu",
            "gpu" | "directml" => "directml",
            _ => "auto",
        };

        let (bundle, active_device, degraded, fallback_code) = match ModelBundle::open(&models_dir, preferred) {
            Ok(b) => {
                let dev = normalize_device(b.yunet.device(), preferred);
                (b, dev, false, None)
            }
            Err(first_err) if preferred != "cpu" => {
                let b = ModelBundle::open(&models_dir, "cpu").map_err(|cpu_err| {
                    EngineError::new(ErrorCode::ModelMissing, format!("ModelBundle open failed on {preferred} ({first_err}) and cpu ({cpu_err}); modelsDir={}", models_dir.display()))
                })?;
                (b, "cpu".to_string(), true, Some(ErrorCode::GpuOomFallback.as_str().to_string()))
            }
            Err(err) => {
                return Err(EngineError::new(ErrorCode::ModelMissing, format!("ModelBundle open failed on cpu: {err}; modelsDir={}", models_dir.display())));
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
        let (active_device, models_ready, degraded, fallback_code) = {
            let st = self.state.lock().unwrap();
            (st.active_device.clone(), st.bundle.is_some() && st.models_ready, st.degraded, st.fallback_code.clone())
        };
        let mut models = Vec::new();
        for (id, role, license) in [
            ("yunet", "face_detection", "MIT"),
            ("selfie_multiclass", "face_parsing", "Apache-2.0"),
            ("birefnet_lite", "subject_matting", "MIT"),
            ("ocec_s", "eye_state", "MIT"),
        ] {
            let mut m = Value::object();
            m.insert("id", id.into());
            m.insert("version", "1.0".into());
            m.insert("role", role.into());
            m.insert("status", (if models_ready { "ready" } else { "missing" }).into());
            m.insert("license", license.into());
            models.push(m);
        }
        let mut res = Value::object();
        res.insert("engineVersion", ENGINE_VERSION.into());
        res.insert("protocol", PROTOCOL_VERSION.into());
        res.insert("activeDevice", active_device.into());
        res.insert("degraded", degraded.into());
        if let Some(fc) = fallback_code { res.insert("fallbackCode", fc.into()); }
        res.insert("birefnetMaxEdge", 1024u32.into());
        res.insert("maxPreviewEdge", 2048u32.into());
        res.insert("supportedFormats", string_array(&["jpeg", "png", "tiff", "bmp"]));
        res.insert("supportedModules", string_array(&["tone", "skin", "eyes", "mouth", "backdrop", "dodgeBurn"]));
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
        let (_rgb, src) = imageio::import_image(path).map_err(|e| EngineError::new(ErrorCode::ReadError, e))?;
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
        let (rgb, src) = imageio::import_image(Path::new(source_path)).map_err(|e| EngineError::new(ErrorCode::ReadError, e))?;
        let rgb = Arc::new(rgb);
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
        let preview_base = if rgb.width().max(rgb.height()) <= PREVIEW_BASE_EDGE { Some(rgb.clone()) } else { None };

        let active_sessions = {
            let mut st = self.state.lock().unwrap();
            let cache_dir = st.cache_dir.clone();
            fs::create_dir_all(&cache_dir).ok();
            st.sessions.insert(session_id.to_string(), RealSession {
                source_path: source_path.to_string(),
                sha256: sha,
                revision: initial_rev,
                params: initial_params,
                masks,
                rgb: rgb.clone(),
                preview_base,
                det: None,
            });
            st.sessions.len()
        };

        let mut res = Value::object();
        res.insert("sessionId", session_id.into());
        res.insert("sourcePath", source_path.into());
        res.insert("revision", initial_rev.into());
        res.insert("sourceWidth", rgb.width().into());
        res.insert("sourceHeight", rgb.height().into());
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
        merge_json(&mut session.params, &patch);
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
        let st = self.state.lock().unwrap();
        let s = st.sessions.get(session_id).ok_or_else(|| EngineError::new(ErrorCode::InvalidParams, format!("Unknown sessionId: {session_id}")))?;
        Ok(SessionSnapshot {
            source_path: s.source_path.clone(),
            revision: s.revision,
            params: s.params.clone(),
            masks: s.masks.clone(),
            rgb: s.rgb.clone(),
        })
    }

    fn preview_base(&self, session_id: &str, full: &Arc<RgbImage>) -> Result<Arc<RgbImage>, EngineError> {
        {
            let st = self.state.lock().unwrap();
            let s = st.sessions.get(session_id).ok_or_else(|| EngineError::new(ErrorCode::InvalidParams, format!("Unknown sessionId: {session_id}")))?;
            if let Some(b) = &s.preview_base { return Ok(b.clone()); }
        }
        let (w, h) = work_dims(full.width(), full.height(), PREVIEW_BASE_EDGE);
        let base = Arc::new(image::imageops::resize(full.as_ref(), w, h, image::imageops::FilterType::Lanczos3));
        {
            let mut st = self.state.lock().unwrap();
            if let Some(s) = st.sessions.get_mut(session_id) {
                if s.preview_base.is_none() { s.preview_base = Some(base.clone()); }
                return Ok(s.preview_base.clone().unwrap_or(base));
            }
        }
        Err(EngineError::new(ErrorCode::InvalidParams, format!("Session closed: {session_id}")))
    }

    fn ensure_detection(&self, session_id: &str, job_id: Option<&str>, flag: &Arc<AtomicBool>) -> Result<Detection, EngineError> {
        let (rgb, sha, cache_dir, bundle, active_device) = {
            let st = self.state.lock().unwrap();
            let s = st.sessions.get(session_id).ok_or_else(|| EngineError::new(ErrorCode::InvalidParams, format!("Unknown sessionId: {session_id}")))?;
            if let Some(det) = &s.det { return Ok(det.clone()); }
            (s.rgb.clone(), s.sha256.clone(), st.cache_dir.clone(), st.bundle.clone(), st.active_device.clone())
        };

        if flag.load(Ordering::SeqCst) {
            return Err(EngineError::new(ErrorCode::Cancelled, "Cancelled before detection"));
        }

        if let Ok(()) = fs::create_dir_all(&cache_dir) {
            let cache_path = nets::detection_cache_path(&cache_dir, &sha);
            let loaded = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| nets::load_detection(&cache_path))).ok().flatten();
            if let Some(det) = loaded {
                if det.src_w == rgb.width() && det.src_h == rgb.height() && det.selfie.is_some() && det.birefnet.is_some() {
                    let mut st = self.state.lock().unwrap();
                    if let Some(s) = st.sessions.get_mut(session_id) { s.det = Some(det.clone()); }
                    return Ok(det);
                }
            }
        }

        let mut bundle = bundle.ok_or_else(|| EngineError::new(ErrorCode::ModelMissing, "Model bundle not loaded; initialize with valid models"))?;
        // Opt-in verification hook (env-only, never set by UI): simulate a DirectML
        // OOM on first detection to exercise the real CPU fallback + warning path.
        let force_oom = std::env::var("HALOLAB_PORTRAIT_FORCE_OOM").map(|v| v == "1").unwrap_or(false);
        let mut det_result = if force_oom && active_device == "directml" {
            Err("injected DirectML OOM fault (HALOLAB_PORTRAIT_FORCE_OOM=1)".to_string())
        } else {
            nets::run_detection(&bundle, &rgb, 0.5, true)
        };
        if det_result.is_err() && active_device == "directml" && self.gpu_oom_fallback(job_id) {
            if let Some(b) = self.state.lock().unwrap().bundle.clone() {
                bundle = b;
                det_result = nets::run_detection(&bundle, &rgb, 0.5, true);
            }
        }
        let det = det_result.map_err(|e| EngineError::new(ErrorCode::ReadError, format!("detection failed: {e}")))?;

        if det.selfie.is_some() && det.birefnet.is_some() {
            let cache_path = nets::detection_cache_path(&cache_dir, &sha);
            let _ = nets::save_detection(&cache_path, &det);
        }
        let mut st = self.state.lock().unwrap();
        if let Some(s) = st.sessions.get_mut(session_id) { s.det = Some(det.clone()); }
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
        let flip_h = params.get("flipHorizontal").and_then(Value::as_bool).unwrap_or(false);

        let guard = self.register_job(request_id, job_id);
        let rev_hint = params.get("revision").and_then(Value::as_i64).unwrap_or_else(|| self.snapshot_session(session_id).map(|s| s.revision).unwrap_or(0));
        let (_tracker, _gen, check_abort) = self.preview_abort_checker(session_id, rev_hint, guard.flag.clone());
        if let Some(code) = check_abort() { return Err(EngineError::new(code, "Preview superseded or cancelled before start")); }

        let snap = self.snapshot_session(session_id)?;
        let revision = params.get("revision").and_then(Value::as_i64).unwrap_or(snap.revision);
        let full_w = snap.rgb.width();
        let full_h = snap.rgb.height();
        let crop = pixel_crop(full_w, full_h, region);

        self.emit_progress(job_id, "prepare", 0.05, "preparing preview base");
        let base = self.preview_base(session_id, &snap.rgb)?;
        let work: RgbImage = if region.is_some() {
            let cropped = image::imageops::crop_imm(snap.rgb.as_ref(), crop.cx, crop.cy, crop.cw, crop.ch).to_image();
            let (w, h) = work_dims(cropped.width(), cropped.height(), max_edge);
            image::imageops::resize(&cropped, w, h, image::imageops::FilterType::Lanczos3)
        } else {
            let (w, h) = work_dims(base.width(), base.height(), max_edge);
            if (w, h) == (base.width(), base.height()) { base.as_ref().clone() } else { image::imageops::resize(base.as_ref(), w, h, image::imageops::FilterType::Lanczos3) }
        };
        let (w, h) = work.dimensions();
        if let Some(code) = check_abort() { return Err(EngineError::new(code, "Preview aborted before detection")); }

        let det_full = self.ensure_detection(session_id, job_id, &guard.flag)?;
        if let Some(code) = check_abort() { return Err(EngineError::new(code, "Preview aborted after detection")); }
        let det_work = detection_for_crop(&det_full, &crop, w, h);

        self.emit_progress(job_id, "render", 0.2, "running retouch pipeline");
        let progress = |frac: f32, msg: &str| self.emit_progress(job_id, "render", 0.2 + frac as f64 * 0.7, msg);
        let lab = render_pipeline(&work, &det_work, &snap.params, &snap.masks, &crop, &progress, &check_abort)?;
        if let Some(code) = check_abort() { return Err(EngineError::new(code, "Preview cancelled after render")); }

        let mut rgb = dsp::lab_to_rgb(&lab);
        if include_overlay {
            overlay_masks(&mut rgb, &det_work, &snap.masks, &crop);
        }
        if flip_h {
            rgb = image::imageops::flip_horizontal(&rgb);
        }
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
        let flag = guard.flag.clone();
        let check_cancel = || if flag.load(Ordering::SeqCst) { Some(ErrorCode::Cancelled) } else { None };

        let snap = self.snapshot_session(session_id)?;
        let full_w = snap.rgb.width();
        let full_h = snap.rgb.height();
        let crop = pixel_crop(full_w, full_h, region);
        if let Some(code) = check_cancel() { return Err(EngineError::new(code, "Full-resolution render cancelled")); }

        self.emit_progress(job_id, "detect", 0.1, "preparing full-resolution render");
        let det_full = self.ensure_detection(session_id, job_id, &guard.flag)?;
        let det_work = detection_for_crop(&det_full, &crop, crop.cw, crop.ch);
        let work: Cow<'_, RgbImage> = if crop.cx == 0 && crop.cy == 0 && crop.cw == full_w && crop.ch == full_h {
            Cow::Borrowed(snap.rgb.as_ref())
        } else {
            Cow::Owned(image::imageops::crop_imm(snap.rgb.as_ref(), crop.cx, crop.cy, crop.cw, crop.ch).to_image())
        };
        if let Some(code) = check_cancel() { return Err(EngineError::new(code, "Full-resolution render cancelled")); }

        let progress = |frac: f32, msg: &str| self.emit_progress(job_id, "render", frac as f64 * 0.85, msg);
        let lab = render_pipeline(&work, &det_work, &snap.params, &snap.masks, &crop, &progress, &check_cancel)?;
        let mut rgb = dsp::lab_to_rgb(&lab);
        if flip_h { rgb = image::imageops::flip_horizontal(&rgb); }
        let (w, h) = rgb.dimensions();
        if let Some(code) = check_cancel() { return Err(EngineError::new(code, "Full-resolution render cancelled")); }

        if output_format == "rgbaTile" {
            let byte_len = (w as u64).saturating_mul(h as u64).saturating_mul(4);
            if byte_len > MAX_RGBA_TILE_BYTES {
                return Err(EngineError::new(ErrorCode::InvalidParams, format!("ROI RGBA payload ({byte_len} bytes) exceeds 120 MB limit; narrow region or use tempTiff")));
            }
            let payload = rgb_to_rgba(&rgb);
            let mut res = Value::object();
            res.insert("sessionId", session_id.into());
            res.insert("revision", snap.revision.into());
            res.insert("width", w.into());
            res.insert("height", h.into());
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
        let cache_dir = self.state.lock().unwrap().cache_dir.clone();
        fs::create_dir_all(&cache_dir).map_err(|e| EngineError::new(ErrorCode::InternalError, format!("Failed to create cache dir: {e}")))?;
        let tag = job_id.filter(|s| !s.is_empty()).unwrap_or(request_id);
        let tmp_path = cache_dir.join(format!("fullres-{}-{}.tif", sanitize_component(session_id), sanitize_component(tag)));
        let (exif, icc) = imageio::metadata_for_path(Path::new(&snap.source_path));
        let bytes = imageio::build_tiff16_with_metadata(&rgb, "deflate", &exif, &icc).map_err(|e| EngineError::new(ErrorCode::InternalError, format!("TIFF encode failed: {e}")))?;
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
        let full_w = snap.rgb.width();
        let full_h = snap.rgb.height();
        let crop = pixel_crop(full_w, full_h, None);

        self.emit_progress(job_id, "detect", 0.1, "preparing export");
        let det_full = self.ensure_detection(session_id, job_id, &guard.flag)?;
        let det_work = detection_for_crop(&det_full, &crop, full_w, full_h);
        let check_cancel = || if guard.flag.load(Ordering::SeqCst) { Some(ErrorCode::Cancelled) } else { None };
        let progress = |frac: f32, msg: &str| self.emit_progress(job_id, "render", 0.15 + frac as f64 * 0.65, msg);
        let lab = render_pipeline(&snap.rgb, &det_work, &snap.params, &snap.masks, &crop, &progress, &check_cancel)?;
        if let Some(code) = check_cancel() { return Err(EngineError::new(code, "Export cancelled after render")); }
        let rgb = dsp::lab_to_rgb(&lab);

        let (exif, icc) = if preserve_exif || preserve_icc {
            imageio::metadata_for_path(Path::new(&source_path))
        } else { (Vec::new(), Vec::new()) };
        let exif_ref: &[u8] = if preserve_exif { &exif } else { &[] };
        let icc_ref: &[u8] = if preserve_icc { &icc } else { &[] };
        let cache_dir = self.state.lock().unwrap().cache_dir.clone();

        self.emit_progress(job_id, "encode", 0.88, "encoding export image");
        let (encoded, bit_depth) = match format.as_str() {
            "jpeg" | "jpg" => {
                (imageio::build_jpeg(&rgb, quality, exif_ref, icc_ref, &cache_dir).map_err(|e| EngineError::new(ErrorCode::InternalError, format!("JPEG encode failed: {e}")))?, 8u32)
            }
            "tiff" | "tiff16" => {
                (imageio::build_tiff16_with_metadata(&rgb, compression, exif_ref, icc_ref).map_err(|e| EngineError::new(ErrorCode::InternalError, format!("TIFF encode failed: {e}")))?, 16u32)
            }
            "png" => (imageio::build_png(&rgb), 8u32),
            _ => return Err(EngineError::new(ErrorCode::InvalidParams, format!("Unsupported export format: {format}"))),
        };
        if let Some(code) = check_cancel() { return Err(EngineError::new(code, "Export cancelled before atomic write")); }
        imageio::atomic_write(Path::new(output_path_str), &encoded).map_err(|e| EngineError::new(ErrorCode::InternalError, format!("Atomic write failed for {output_path_str}: {e}")))?;

        let n_bytes = encoded.len();
        self.emit_progress(job_id, "done", 1.0, "export complete");
        let mut res = Value::object();
        res.insert("outputPath", output_path_str.into());
        res.insert("format", format.into());
        res.insert("width", rgb.width().into());
        res.insert("height", rgb.height().into());
        res.insert("bytes", (n_bytes as u64).into());
        res.insert("bytesWritten", (n_bytes as u64).into());
        res.insert("atomic", true.into());
        res.insert("bitDepth", bit_depth.into());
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

fn normalize_device(reported: &str, preferred: &str) -> String {
    match reported {
        "cpu" => "cpu".to_string(),
        "directml" | "gpu" => "directml".to_string(),
        _ if preferred == "cpu" => "cpu".to_string(),
        _ => "directml".to_string(),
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
    let mut out = det.clone();
    out.src_w = (det.src_w as f32 * sx).round().max(1.0) as u32;
    out.src_h = (det.src_h as f32 * sy).round().max(1.0) as u32;
    for f in &mut out.faces {
        f.x = f.x * sx + tx;
        f.y = f.y * sy + ty;
        f.w *= sx;
        f.h *= sy;
        for k in &mut f.kps {
            k.x = k.x * sx + tx;
            k.y = k.y * sy + ty;
        }
    }
    out
}

fn detection_for_crop(det: &Detection, crop: &CropInfo, work_w: u32, work_h: u32) -> Detection {
    let sx = work_w as f32 / crop.cw.max(1) as f32;
    let sy = work_h as f32 / crop.ch.max(1) as f32;
    map_detection(det, sx, sy, -(crop.cx as f32) * sx, -(crop.cy as f32) * sy)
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

fn semantic_masks(det: &Detection, w: usize, h: usize, crop: &CropInfo) -> (Vec<f32>, Vec<f32>, Vec<f32>, Vec<f32>) {
    let mut face_skin = vec![0f32; w * h];
    let mut body_skin = vec![0f32; w * h];
    let mut hair = vec![0f32; w * h];
    let mut clothes = vec![0f32; w * h];
    if let Some(s) = &det.selfie {
        let cw = s.w as usize;
        let ch = s.h as usize;
        if cw > 0 && ch > 0 && s.scores.len() >= 6 * cw * ch {
            let xs = axis_indices(w, cw, crop.cx as f32 / crop.full_w as f32 * cw as f32, crop.cw as f32 / crop.full_w as f32 * cw as f32);
            let ys = axis_indices(h, ch, crop.cy as f32 / crop.full_h as f32 * ch as f32, crop.ch as f32 / crop.full_h as f32 * ch as f32);
            for y in 0..h {
                for x in 0..w {
                    let base = ys[y] * cw + xs[x];
                    hair[w * y + x] = s.scores[cw * ch + base];
                    body_skin[w * y + x] = s.scores[2 * cw * ch + base];
                    face_skin[w * y + x] = s.scores[3 * cw * ch + base];
                    clothes[w * y + x] = s.scores[4 * cw * ch + base];
                }
            }
        }
    }
    if det.selfie.is_none() && w > 0 && h > 0 {
        for f in &det.faces {
            let fx0 = (f.x.floor() as i64).max(0).min(w as i64 - 1) as usize;
            let fy0 = (f.y.floor() as i64).max(0).min(h as i64 - 1) as usize;
            let fx1 = ((f.x + f.w).ceil() as i64).max(fx0 as i64 + 1).min(w as i64) as usize;
            let fy1 = ((f.y + f.h).ceil() as i64).max(fy0 as i64 + 1).min(h as i64) as usize;
            for y in fy0..fy1 { for x in fx0..fx1 { face_skin[y * w + x] = face_skin[y * w + x].max(0.7); } }
            let ny0 = fy1.min(h - 1);
            let nh = (f.h as usize / 3).max(2).min(h - ny0);
            for y in ny0..ny0 + nh { for x in fx0..fx1 { face_skin[y * w + x] = face_skin[y * w + x].max(0.5); } }
        }
    }
    (face_skin, body_skin, hair, clothes)
}

fn overlay_masks(rgb: &mut RgbImage, det: &Detection, masks: &BTreeMap<String, Vec<Stroke>>, crop: &CropInfo) {
    let (w, h) = (rgb.width() as usize, rgb.height() as usize);
    let (face_skin, body_skin, _, _) = semantic_masks(det, w, h, crop);
    for y in 0..h {
        for x in 0..w {
            let i = y * w + x;
            let sem = (face_skin[i] + body_skin[i] * 0.5).clamp(0.0, 1.0);
            if sem > 0.01 {
                let px = rgb.get_pixel_mut(x as u32, y as u32);
                for (c, target) in [0u8, 255, 120].iter().enumerate() {
                    px[c] = (px[c] as f32 * (1.0 - 0.45 * sem) + *target as f32 * (0.45 * sem)) as u8;
                }
            }
        }
    }
    for strokes in masks.values() {
        if strokes.is_empty() { continue; }
        let m = rasterize_strokes(strokes, w, h, None);
        for i in 0..w * h {
            let a = m[i].clamp(0.0, 1.0) * 0.55;
            if a <= 0.001 { continue; }
            let px = rgb.get_pixel_mut((i % w) as u32, (i / w) as u32);
            px[0] = (px[0] as f32 * (1.0 - a) + 255.0 * a) as u8;
            px[1] = (px[1] as f32 * (1.0 - a)) as u8;
            px[2] = (px[2] as f32 * (1.0 - a) + 255.0 * a) as u8;
        }
    }
}

fn is_module_disabled(params: &Value, module: &str) -> bool {
    params.get("disabled").and_then(Value::as_array).map(|a| a.iter().any(|v| v.as_str() == Some(module))).unwrap_or(false)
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
    let check = |ab: &dyn Fn() -> Option<ErrorCode>| -> Result<(), EngineError> {
        match ab() { Some(code) => Err(EngineError::new(code, "Render aborted")), None => Ok(()) }
    };

    check(abort)?;
    progress(0.05, "tone module");
    let mut lab = dsp::rgb_to_lab(rgb);
    if !is_module_disabled(params, "tone") {
        let tone = params.get("tone").cloned().unwrap_or_else(Value::object);
        let tp = ToneParams {
            exposure_ev: tone.get("exposureEv").and_then(Value::as_f64).unwrap_or(0.0) as f32,
            contrast: tone.get("contrast").and_then(Value::as_f64).unwrap_or(0.0) as f32,
            highlights: tone.get("highlights").and_then(Value::as_f64).unwrap_or(0.0) as f32,
            shadows: tone.get("shadows").and_then(Value::as_f64).unwrap_or(0.0) as f32,
            warmth: tone.get("warmth").and_then(Value::as_f64).unwrap_or(0.0) as f32,
            saturation: tone.get("saturation").and_then(Value::as_f64).unwrap_or(1.0) as f32,
        };
        if tp.exposure_ev != 0.0 || tp.contrast != 0.0 || tp.highlights != 0.0 || tp.shadows != 0.0 || tp.warmth != 0.0 || tp.saturation != 1.0 {
            apply_tone(&mut lab, &tp);
        }
    }

    check(abort)?;
    progress(0.2, "building semantic masks");
    let (w, h) = (rgb.width() as usize, rgb.height() as usize);
    let guide = grey(rgb.as_raw());
    let subject = det.birefnet.as_ref().map(|m| {
        let mw = m.width() as usize;
        let mh = m.height() as usize;
        let mut out = vec![1f32; w * h];
        if mw > 0 && mh > 0 {
            let xs = axis_indices(w, mw, crop.cx as f32 / crop.full_w as f32 * mw as f32, crop.cw as f32 / crop.full_w as f32 * mw as f32);
            let ys = axis_indices(h, mh, crop.cy as f32 / crop.full_h as f32 * mh as f32, crop.ch as f32 / crop.full_h as f32 * mh as f32);
            for y in 0..h { for x in 0..w { out[y * w + x] = m.get_pixel(xs[x] as u32, ys[y] as u32)[0] as f32 / 255.0; } }
        }
        out
    }).unwrap_or_else(|| vec![1.0; w * h]);
    let subject: Vec<f32> = {
        let soft = box_filter(&subject, w, h, 2);
        subject.iter().zip(&soft).map(|(a, b)| (a * 0.5 + b * 0.5).clamp(0.0, 1.0)).collect()
    };
    let (face_skin, body_skin, _hair, _clothes) = semantic_masks(det, w, h, crop);

    check(abort)?;
    progress(0.35, "skin module");
    if !is_module_disabled(params, "skin") {
        let skin = params.get("skin").cloned().unwrap_or_else(Value::object);
        let smooth = skin.get("smooth").and_then(Value::as_f64).unwrap_or(0.0) as f32;
        let even_tone = skin.get("evenTone").and_then(Value::as_f64).unwrap_or(0.0) as f32;
        let blemish = skin.get("blemish").and_then(Value::as_f64).unwrap_or(0.0) as f32;
        let texture_preserve = skin.get("texturePreserve").and_then(Value::as_f64).unwrap_or(0.3) as f32;
        let mut skin_mask = combine_max(&[&face_skin, &body_skin]);
        for key in ["skin", "face"] {
            if let Some(strokes) = masks.get(key).filter(|s| !s.is_empty()) {
                let manual = rasterize_strokes(strokes, w, h, None);
                for (m, v) in skin_mask.iter_mut().zip(manual) { *m = m.max(v).clamp(0.0, 1.0); }
            }
        }
        apply_skin_effects(&mut lab, &guide, &skin_mask, smooth, even_tone, blemish, texture_preserve);

        for (idx, f) in det.faces.iter().enumerate() {
            let Some(ov) = face_module_override(params, idx, "skin") else { continue; };
            let sm = ov.get("smooth").and_then(Value::as_f64).unwrap_or(0.0) as f32;
            let et = ov.get("evenTone").and_then(Value::as_f64).unwrap_or(0.0) as f32;
            let bl = ov.get("blemish").and_then(Value::as_f64).unwrap_or(0.0) as f32;
            if sm <= 0.0 && et <= 0.0 && bl <= 0.0 { continue; }
            let mut ellipse = vec![0f32; w * h];
            stamp_ellipse(&mut ellipse, w, h, f.x + f.w * 0.5, f.y + f.h * 0.5, f.w * 0.5, f.h * 0.5, 0.65);
            let tp = ov.get("texturePreserve").and_then(Value::as_f64).unwrap_or(texture_preserve as f64) as f32;
            apply_skin_effects(&mut lab, &guide, &ellipse, sm, et, bl, tp);
        }
    }

    check(abort)?;
    progress(0.55, "eyes & mouth modules");
    let eyes_enabled = !is_module_disabled(params, "eyes");
    let mouth_enabled = !is_module_disabled(params, "mouth");
    if eyes_enabled || mouth_enabled {
        let global_eyes = if eyes_enabled { params.get("eyes").and_then(|v| v.get("amount")).and_then(Value::as_f64).unwrap_or(0.0) as f32 } else { 0.0 };
        let global_mouth = if mouth_enabled { params.get("mouth").and_then(|v| v.get("amount")).and_then(Value::as_f64).unwrap_or(0.0) as f32 } else { 0.0 };
        for (idx, f) in det.faces.iter().enumerate() {
            let eyes_amount = face_module_override(params, idx, "eyes")
                .and_then(|ov| ov.get("amount")).and_then(Value::as_f64).map(|v| v as f32).unwrap_or(global_eyes);
            let mouth_amount = face_module_override(params, idx, "mouth")
                .and_then(|ov| ov.get("amount")).and_then(Value::as_f64).map(|v| v as f32).unwrap_or(global_mouth);
            if eyes_amount == 0.0 && mouth_amount == 0.0 { continue; }
            if f.kps.len() < 5 { continue; }
            if eyes_amount != 0.0 {
                let mut eye_mask = vec![0f32; w * h];
                for eye in [f.kps[0], f.kps[1]] { stamp_ellipse(&mut eye_mask, w, h, eye.x, eye.y, f.w * 0.16, f.h * 0.10, 0.8); }
                let cl = contrast_boost(&lab.l, &eye_mask, 1.0 + eyes_amount * 0.4, w);
                lab.l.par_chunks_mut(w).zip(cl.par_chunks(w)).zip(eye_mask.par_chunks(w)).for_each(|((row, crow), mrow)| {
                    for i in 0..row.len() { row[i] += (crow[i] - row[i]) * mrow[i]; }
                });
            }
            if mouth_amount != 0.0 {
                let mx = (f.kps[3].x + f.kps[4].x) * 0.5;
                let my = (f.kps[3].y + f.kps[4].y) * 0.5;
                let mut mouth_mask = vec![0f32; w * h];
                stamp_ellipse(&mut mouth_mask, w, h, mx, my, f.w * 0.22, f.h * 0.10, 0.7);
                lab.a.par_chunks_mut(w).zip(mouth_mask.par_chunks(w)).for_each(|(row, mrow)| { for i in 0..row.len() { row[i] += mouth_amount * 8.0 * mrow[i]; } });
                lab.b.par_chunks_mut(w).zip(mouth_mask.par_chunks(w)).for_each(|(row, mrow)| { for i in 0..row.len() { row[i] -= mouth_amount * 4.0 * mrow[i]; } });
            }
        }
    }

    check(abort)?;
    progress(0.72, "backdrop module");
    if !is_module_disabled(params, "backdrop") {
        let backdrop_amount = params.get("backdrop").and_then(|v| v.get("amount")).and_then(Value::as_f64).unwrap_or(0.0) as f32;
        let mut bg_mask: Vec<f32> = subject.iter().map(|s| 1.0 - s).collect();
        if let Some(strokes) = masks.get("backdrop").filter(|s| !s.is_empty()) {
            let manual = rasterize_strokes(strokes, w, h, None);
            for (m, v) in bg_mask.iter_mut().zip(manual) { *m = m.max(v).clamp(0.0, 1.0); }
        }
        if backdrop_amount > 0.0 {
            let subject_soft = box_filter(&subject, w, h, 2);
            for (bg, s) in bg_mask.iter_mut().zip(subject_soft) { *bg = (1.0 - s).max(*bg).clamp(0.0, 1.0); }
            let radius = (6.0 * backdrop_amount.max(0.05)).max(4.0) as usize;
            let weight = box_filter(&bg_mask, w, h, radius.max(2));
            let blur_weighted = |src: &[f32]| -> Vec<f32> {
                let weighted: Vec<f32> = src.iter().zip(&bg_mask).map(|(v, m)| v * m).collect();
                let num = box_filter(&weighted, w, h, radius);
                let fallback = box_filter(src, w, h, radius);
                (0..w * h).map(|i| if weight[i] > 1e-4 { num[i] / weight[i] } else { fallback[i] }).collect()
            };
            let bl = blur_weighted(&lab.l);
            let ba = blur_weighted(&lab.a);
            let bb = blur_weighted(&lab.b);
            let k = backdrop_amount.clamp(0.0, 1.0);
            for (chan, blurred) in [(&mut lab.l, &bl), (&mut lab.a, &ba), (&mut lab.b, &bb)] {
                chan.par_chunks_mut(w).zip(blurred.par_chunks(w)).zip(bg_mask.par_chunks(w)).for_each(|((row, brow), mrow)| {
                    for i in 0..row.len() { row[i] += (brow[i] - row[i]) * k * mrow[i]; }
                });
            }
        }
    }

    check(abort)?;
    progress(0.86, "dodge/burn module");
    if !is_module_disabled(params, "dodgeBurn") {
        let dodge_amount = params.get("dodgeBurn").and_then(|v| v.get("amount")).and_then(Value::as_f64).unwrap_or(0.0) as f32;
        if dodge_amount != 0.0 {
            let mask = match masks.get("dodgeBurn") { Some(strokes) if !strokes.is_empty() => rasterize_strokes(strokes, w, h, None), _ => luminance_dodge_mask(&lab.l, w) };
            lab.l.par_chunks_mut(w).zip(mask.par_chunks(w)).for_each(|(row, mrow)| { for i in 0..row.len() { row[i] += dodge_amount * 12.0 * mrow[i]; } });
        }
    }

    check(abort)?;
    progress(0.95, "compositing opacity");
    let opacity = params.get("opacity").and_then(Value::as_f64).unwrap_or(1.0) as f32;
    if opacity < 1.0 {
        let orig = dsp::rgb_to_lab(rgb);
        for (chan, ochan) in [(&mut lab.l, &orig.l), (&mut lab.a, &orig.a), (&mut lab.b, &orig.b)] {
            chan.par_iter_mut().zip(ochan.par_iter()).for_each(|(v, o)| *v = o + (*v - o) * opacity);
        }
    }
    Ok(lab)
}

fn face_module_override<'a>(params: &'a Value, idx: usize, module: &str) -> Option<&'a Value> {
    let fp = params.get("faceParams")?.as_object()?;
    let canonical = format!("face_{idx}");
    let entry = fp.get(&canonical).or_else(|| fp.get(&idx.to_string())).or_else(|| {
        let sel = params.get("selectedFaceId").and_then(Value::as_str)?;
        let sel_idx = sel.strip_prefix("face_").and_then(|s| s.parse::<usize>().ok()).or_else(|| sel.parse::<usize>().ok())?;
        if sel_idx == idx { fp.get(sel) } else { None }
    })?;
    let m = entry.get(module)?;
    if m.as_object().is_some() { Some(m) } else { None }
}

#[allow(clippy::too_many_arguments)]
fn apply_skin_effects(lab: &mut LabImage, guide: &[f32], skin_mask: &[f32], smooth: f32, even_tone: f32, blemish: f32, texture_preserve: f32) {
    let (w, h) = (lab.w, lab.h);
    if smooth > 0.0 {
        let tp = texture_preserve.clamp(0.0, 1.0);
        let eps = 0.015 + tp * 0.035;
        let smoothed = guided_filter(guide, &lab.l, None, w, h, 6, eps);
        let amount = smooth.clamp(0.0, 1.0) * (1.0 - tp * 0.35);
        lab.l.par_chunks_mut(w).zip(smoothed.par_chunks(w)).zip(skin_mask.par_chunks(w)).for_each(|((row, srow), mrow)| {
            for i in 0..row.len() { row[i] += (srow[i] - row[i]) * amount * mrow[i].clamp(0.0, 1.0); }
        });
    }
    if even_tone > 0.0 {
        let mean_a = box_filter(&lab.a, w, h, 12);
        let mean_b = box_filter(&lab.b, w, h, 12);
        let k = even_tone.clamp(0.0, 1.0) * 0.5;
        lab.a.par_chunks_mut(w).zip(mean_a.par_chunks(w)).zip(skin_mask.par_chunks(w)).for_each(|((row, mrow), mask)| {
            for i in 0..row.len() { row[i] += (mrow[i] - row[i]) * k * mask[i].clamp(0.0, 1.0); }
        });
        lab.b.par_chunks_mut(w).zip(mean_b.par_chunks(w)).zip(skin_mask.par_chunks(w)).for_each(|((row, mrow), mask)| {
            for i in 0..row.len() { row[i] += (mrow[i] - row[i]) * k * mask[i].clamp(0.0, 1.0); }
        });
    }
    if blemish > 0.0 {
        let detail = guided_filter(guide, &lab.l, None, w, h, 2, 0.05);
        let amount = blemish.clamp(0.0, 1.0) * 0.5;
        lab.l.par_chunks_mut(w).zip(detail.par_chunks(w)).zip(skin_mask.par_chunks(w)).for_each(|((row, drow), mrow)| {
            for i in 0..row.len() { row[i] += (drow[i] - row[i]) * amount * mrow[i].clamp(0.0, 1.0); }
        });
    }
}

fn combine_max(layers: &[&Vec<f32>]) -> Vec<f32> {
    let mut out = vec![0f32; layers.first().map(|l| l.len()).unwrap_or(0)];
    for l in layers { for (o, v) in out.iter_mut().zip(l.iter()) { *o = o.max(*v).clamp(0.0, 1.0); } }
    out
}

fn stamp_ellipse(mask: &mut [f32], w: usize, h: usize, cx: f32, cy: f32, rx: f32, ry: f32, softness: f32) {
    if w == 0 || h == 0 { return; }
    let x0 = ((cx - rx) as i64).clamp(0, w as i64 - 1) as usize;
    let x1 = ((cx + rx) as i64).clamp(0, w as i64 - 1) as usize;
    let y0 = ((cy - ry) as i64).clamp(0, h as i64 - 1) as usize;
    let y1 = ((cy + ry) as i64).clamp(0, h as i64 - 1) as usize;
    if x1 < x0 || y1 < y0 { return; }
    for y in y0..=y1 {
        for x in x0..=x1 {
            let dx = (x as f32 - cx) / rx.max(1.0);
            let dy = (y as f32 - cy) / ry.max(1.0);
            let d = (dx * dx + dy * dy).sqrt();
            let val = if d <= softness { 1.0 - d / softness.max(1e-6) } else if d <= 1.0 { 1.0 - d } else { 0.0 };
            if val > 0.0 { mask[y * w + x] = mask[y * w + x].max(val); }
        }
    }
}

fn luminance_dodge_mask(l: &[f32], _w: usize) -> Vec<f32> {
    l.par_iter().map(|&v| { let t = ((v - 50.0) / 50.0).abs().min(1.0); (1.0 - t) * 0.5 }).collect()
}

fn contrast_boost(l: &[f32], mask: &[f32], factor: f32, w: usize) -> Vec<f32> {
    let mean = l.iter().sum::<f32>() / l.len().max(1) as f32;
    let mut out = vec![0f32; l.len()];
    out.par_chunks_mut(w.max(1)).zip(l.par_chunks(w.max(1))).zip(mask.par_chunks(w.max(1))).for_each(|((orow, lrow), mrow)| {
        for i in 0..orow.len() { let c = (lrow[i] - mean) * factor + mean; orow[i] = lrow[i] + (c - lrow[i]) * mrow[i]; }
    });
    out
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
        Detection { src_w: 100, src_h: 80, faces: vec![crate::nets::FaceBox { x: 20.0, y: 20.0, w: 50.0, h: 60.0, score: 0.99, kps }], selfie: None, birefnet: None, eye_states: vec![0.8] }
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
                params: Value::object(), masks: BTreeMap::new(), rgb: Arc::new(rgb), preview_base: None, det: Some(fake_det()),
            });
        }
        (engine, dir, src)
    }

    fn error_code(out: &DispatchOutcome) -> Option<&str> {
        out.header.get("error").and_then(|e| e.get("code")).and_then(Value::as_str)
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
}
