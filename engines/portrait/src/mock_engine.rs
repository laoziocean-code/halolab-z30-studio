//! M1 clean-room Mock Portrait Engine implementing all 11 core RPC methods.

use std::collections::BTreeMap;
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant};

use image::imageops::FilterType;
use image::{DynamicImage, ImageFormat, RgbImage, RgbaImage};

use crate::json::Value;
use crate::protocol::{err_response, event_envelope, ok_response, ErrorCode, PROTOCOL_VERSION};
use crate::sha256::sha256_file_hex;

pub type EventSink = Arc<dyn Fn(Value, &[u8]) + Send + Sync>;

fn default_models_dir() -> String {
    if let Ok(v) = std::env::var("HALOLAB_PORTRAIT_MODELS") {
        let trimmed = v.trim();
        if !trimmed.is_empty() {
            return trimmed.to_string();
        }
    }
    r"E:\HaloLabModels\portrait".to_string()
}

#[derive(Debug, Clone)]
pub struct DispatchOutcome {
    pub header: Value,
    pub payload: Vec<u8>,
    pub should_exit: bool,
    pub exit_code: i32,
}

impl DispatchOutcome {
    fn json(header: Value) -> Self {
        Self {
            header,
            payload: Vec::new(),
            should_exit: false,
            exit_code: 0,
        }
    }

    fn with_payload(header: Value, payload: Vec<u8>) -> Self {
        Self {
            header,
            payload,
            should_exit: false,
            exit_code: 0,
        }
    }

    fn shutdown(header: Value, exit_code: i32) -> Self {
        Self {
            header,
            payload: Vec::new(),
            should_exit: true,
            exit_code,
        }
    }
}

#[derive(Debug, Clone)]
struct EditSession {
    source_path: String,
    revision: i64,
    params: Value,
    masks: BTreeMap<String, Vec<Value>>,
    repair_layers: Vec<Value>,
    cached_rgb: Option<Arc<RgbImage>>,
    source_dims: Option<(u32, u32)>,
}

struct EngineState {
    initialized: bool,
    active_device: String,
    models_dir: String,
    cache_dir: String,
    ram_budget_mb: u64,
    vram_limit_mb: u64,
    sessions: BTreeMap<String, EditSession>,
}

impl Default for EngineState {
    fn default() -> Self {
        Self {
            initialized: false,
            active_device: "mock-gpu".to_string(),
            models_dir: String::new(),
            cache_dir: String::new(),
            ram_budget_mb: 4096,
            vram_limit_mb: 4096,
            sessions: BTreeMap::new(),
        }
    }
}

#[derive(Clone)]
pub struct CancelRegistry {
    inner: Arc<Mutex<CancelInner>>,
}

#[derive(Clone)]
pub struct JobTokens {
    pub cancelled: Arc<AtomicBool>,
    pub superseded: Arc<AtomicBool>,
}

impl JobTokens {
    fn new() -> Self {
        Self {
            cancelled: Arc::new(AtomicBool::new(false)),
            superseded: Arc::new(AtomicBool::new(false)),
        }
    }
}

#[derive(Default)]
struct CancelInner {
    by_key: BTreeMap<String, Arc<AtomicBool>>,
    /// Maps sessionId -> (latestRevision, tokensOfActivePreview)
    active_preview: BTreeMap<String, (i64, JobTokens)>,
}

impl Default for CancelRegistry {
    fn default() -> Self {
        Self::new()
    }
}

impl CancelRegistry {
    pub fn new() -> Self {
        Self {
            inner: Arc::new(Mutex::new(CancelInner::default())),
        }
    }

    pub fn register(&self, request_id: &str, job_id: Option<&str>) -> Arc<AtomicBool> {
        let flag = Arc::new(AtomicBool::new(false));
        let mut g = self.inner.lock().unwrap();
        g.by_key.insert(request_id.to_string(), flag.clone());
        if let Some(jid) = job_id {
            if !jid.is_empty() {
                g.by_key.insert(jid.to_string(), flag.clone());
            }
        }
        flag
    }

    pub fn register_preview(
        &self,
        session_id: &str,
        revision: i64,
        request_id: &str,
        job_id: Option<&str>,
    ) -> (JobTokens, bool) {
        let tokens = JobTokens::new();
        let mut g = self.inner.lock().unwrap();
        if let Some((prev_rev, prev_tokens)) = g.active_preview.get(session_id) {
            if revision < *prev_rev {
                // Already stale before starting.
                return (tokens, true);
            }
            // Preempt the previous in-flight preview for this session with dedicated superseded flag.
            prev_tokens.superseded.store(true, Ordering::SeqCst);
        }
        g.active_preview
            .insert(session_id.to_string(), (revision, tokens.clone()));
        g.by_key
            .insert(request_id.to_string(), tokens.cancelled.clone());
        if let Some(jid) = job_id {
            if !jid.is_empty() {
                g.by_key.insert(jid.to_string(), tokens.cancelled.clone());
            }
        }
        (tokens, false)
    }

    pub fn finish(&self, request_id: &str, job_id: Option<&str>) {
        let mut g = self.inner.lock().unwrap();
        g.by_key.remove(request_id);
        if let Some(jid) = job_id {
            g.by_key.remove(jid);
        }
    }

    pub fn finish_preview(&self, session_id: &str, revision: i64, request_id: &str, job_id: Option<&str>) {
        let mut g = self.inner.lock().unwrap();
        g.by_key.remove(request_id);
        if let Some(jid) = job_id {
            g.by_key.remove(jid);
        }
        if let Some((cur_rev, _)) = g.active_preview.get(session_id) {
            if *cur_rev == revision {
                g.active_preview.remove(session_id);
            }
        }
    }

    pub fn cancel(&self, key: &str) -> bool {
        let g = self.inner.lock().unwrap();
        if let Some(flag) = g.by_key.get(key) {
            flag.store(true, Ordering::SeqCst);
            true
        } else {
            false
        }
    }

    pub fn cancel_all(&self) {
        let g = self.inner.lock().unwrap();
        for flag in g.by_key.values() {
            flag.store(true, Ordering::SeqCst);
        }
    }
}

#[derive(Clone)]
pub struct MockPortraitEngine {
    state: Arc<Mutex<EngineState>>,
    cancels: CancelRegistry,
    events: EventSink,
}

impl MockPortraitEngine {
    pub fn new(cancels: CancelRegistry, events: EventSink) -> Self {
        Self {
            state: Arc::new(Mutex::new(EngineState::default())),
            cancels,
            events,
        }
    }

    pub fn cancel_registry(&self) -> &CancelRegistry {
        &self.cancels
    }

    fn emit_event(&self, event: &str, job_id: Option<&str>, data: Value) {
        (self.events)(event_envelope(event, job_id, data), &[]);
    }

    pub fn dispatch(&self, header: &Value, _payload: &[u8]) -> DispatchOutcome {
        let request_id = header
            .get("requestId")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_string();
        let job_id = header.get("jobId").and_then(Value::as_str).map(str::to_string);
        let method = header
            .get("method")
            .and_then(Value::as_str)
            .unwrap_or("");
        let params = header
            .get("params")
            .cloned()
            .unwrap_or_else(Value::object);

        // Protocol major-version check when caller specifies protocol.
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

        // Test injection: simulate fatal engine crash.
        if params.get("mockFault").and_then(Value::as_str) == Some("crash") {
            eprintln!("[portrait-engine] mockFault=crash triggered on method={method} requestId={request_id}");
            return DispatchOutcome::shutdown(
                err_response(
                    &request_id,
                    ErrorCode::InternalError,
                    "Mock crash injected",
                    None,
                ),
                42,
            );
        }

        match method {
            "initialize" => self.handle_initialize(&request_id, &params),
            "getCapabilities" => self.handle_get_capabilities(&request_id),
            "verifyModels" => self.handle_verify_models(&request_id, &params),
            "importImage" => self.handle_import_image(&request_id, &params),
            "createEditSession" => self.handle_create_session(&request_id, &params),
            "applyAdjustment" => self.handle_apply_adjustment(&request_id, &params),
            "updateMask" => self.handle_update_mask(&request_id, &params),
            "applyRepair" => self.handle_apply_repair(&request_id, &params),
            "generatePreview" => {
                self.handle_generate_preview(&request_id, job_id.as_deref(), &params)
            }
            "renderFullResolution" => {
                self.handle_render_full_res(&request_id, job_id.as_deref(), &params)
            }
            "exportImage" => self.handle_export_image(&request_id, job_id.as_deref(), &params),
            "cancelJob" => self.handle_cancel_job(&request_id, &params),
            "shutdown" => self.handle_shutdown(&request_id),
            _ => DispatchOutcome::json(err_response(
                &request_id,
                ErrorCode::InvalidParams,
                format!("Unknown method: {method}"),
                None,
            )),
        }
    }

    fn handle_initialize(&self, request_id: &str, params: &Value) -> DispatchOutcome {
        let mut st = self.state.lock().unwrap();
        let preferred = params
            .get("preferredDevice")
            .and_then(Value::as_str)
            .unwrap_or("auto");
        let requested_models_dir = params
            .get("modelsDir")
            .and_then(Value::as_str)
            .unwrap_or("")
            .trim()
            .to_string();
        st.models_dir = if requested_models_dir.is_empty() {
            default_models_dir()
        } else {
            requested_models_dir
        };
        st.cache_dir = params
            .get("cacheDir")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_string();
        if let Some(mb) = params.get("ramBudgetMb").and_then(Value::as_u64) {
            st.ram_budget_mb = mb;
        }
        if let Some(mb) = params.get("vramLimitMb").and_then(Value::as_u64) {
            st.vram_limit_mb = mb;
        }
        st.active_device = match preferred {
            "cpu" => "cpu".to_string(),
            _ => "mock-gpu".to_string(),
        };
        st.initialized = true;

        let mock_fault = params.get("mockFault").and_then(Value::as_str);
        if mock_fault == Some("oom") || mock_fault == Some("oom_error") {
            let prev = st.active_device.clone();
            st.active_device = "cpu".to_string();
            let active = st.active_device.clone();
            drop(st);
            let mut warn = Value::object();
            warn.insert("code", ErrorCode::GpuOomFallback.as_str().into());
            warn.insert("message", "DirectML allocation failed; falling back to CPU.".into());
            warn.insert("fromDevice", prev.into());
            warn.insert("toDevice", active.clone().into());
            self.emit_event("warning", None, warn);
            let mut dev = Value::object();
            dev.insert("activeDevice", active.into());
            dev.insert("reason", ErrorCode::GpuOomFallback.as_str().into());
            self.emit_event("deviceChanged", None, dev);
            if mock_fault == Some("oom_error") {
                return DispatchOutcome::json(err_response(
                    request_id,
                    ErrorCode::GpuOomFallback,
                    "DirectML allocation failed; retry on CPU.",
                    None,
                ));
            }
            let mut res = Value::object();
            res.insert("engineVersion", "0.1.0-mock".into());
            res.insert("protocol", PROTOCOL_VERSION.into());
            res.insert("protocolCompatible", true.into());
            res.insert("activeDevice", "cpu".into());
            res.insert("degraded", true.into());
            res.insert("fallbackCode", ErrorCode::GpuOomFallback.as_str().into());
            res.insert("isMock", true.into());
            return DispatchOutcome::json(ok_response(request_id, res));
        }

        let active_device = st.active_device.clone();
        drop(st);

        let mut res = Value::object();
        res.insert("engineVersion", "0.1.0-mock".into());
        res.insert("protocol", PROTOCOL_VERSION.into());
        res.insert("protocolCompatible", true.into());
        res.insert("activeDevice", active_device.into());
        res.insert("degraded", false.into());
        res.insert("isMock", true.into());
        DispatchOutcome::json(ok_response(request_id, res))
    }

    fn handle_get_capabilities(&self, request_id: &str) -> DispatchOutcome {
        let st = self.state.lock().unwrap();
        let active_device = st.active_device.clone();
        drop(st);

        let mut models = Vec::new();
        for (id, role, license) in [
            ("birefnet-lite-mock", "subject_matting", "MIT"),
            ("face-parsing-mock", "face_neck_mask", "MIT"),
            ("skin-retouch-mock", "skin_blemish", "Apache-2.0"),
        ] {
            let mut m = Value::object();
            m.insert("id", id.into());
            m.insert("version", "0.1.0-mock".into());
            m.insert("role", role.into());
            m.insert("status", "mock_ready".into());
            m.insert("sha256", "0000000000000000000000000000000000000000000000000000000000000000".into());
            m.insert("license", license.into());
            models.push(m);
        }

        models.push({
            let mut m = Value::object();
            m.insert("id", "lama_inpaint".into());
            m.insert("version", "1.0-fp32-opset17".into());
            m.insert("role", "inpaint_remove".into());
            m.insert("status", "mock_ready".into());
            m.insert("loaded", false.into());
            m.insert("required", false.into());
            m.insert("license", "Apache-2.0".into());
            m
        });

        let modules = vec![
            "tone", "skin", "eyes", "mouth", "backdrop", "dodgeBurn", "shape", "hair", "relight", "clothes",
        ]
        .into_iter()
        .map(Value::from)
        .collect();

        let formats = vec!["jpeg", "bmp", "png", "tiff", "nef"]
            .into_iter()
            .map(Value::from)
            .collect();

        let mut res = Value::object();
        res.insert("engineVersion", "0.1.0-mock".into());
        res.insert("protocol", PROTOCOL_VERSION.into());
        res.insert("activeDevice", active_device.into());
        res.insert("birefnetMaxEdge", 1024u32.into());
        res.insert("maxPreviewEdge", 2048u32.into());
        res.insert("supportedFormats", Value::Array(formats));
        res.insert("supportedModules", Value::Array(modules));
        res.insert("models", Value::Array(models));
        res.insert("isMock", true.into());
        DispatchOutcome::json(ok_response(request_id, res))
    }

    fn handle_verify_models(&self, request_id: &str, params: &Value) -> DispatchOutcome {
        let st = self.state.lock().unwrap();
        let mut models_dir = params
            .get("modelsDir")
            .and_then(Value::as_str)
            .unwrap_or("")
            .trim()
            .to_string();
        if models_dir.is_empty() {
            models_dir = st.models_dir.clone();
        }
        drop(st);
        if models_dir.is_empty() {
            models_dir = default_models_dir();
        }
        let manifest_path = params
            .get("manifestPath")
            .and_then(Value::as_str)
            .map(PathBuf::from)
            .unwrap_or_else(|| Path::new(&models_dir).join("manifest.json"));
        let manifest_text = match fs::read_to_string(&manifest_path) {
            Ok(t) => t,
            Err(_) => {
                return DispatchOutcome::json(err_response(
                    request_id,
                    ErrorCode::ModelMissing,
                    format!("Model manifest not found: {}", manifest_path.display()),
                    None,
                ));
            }
        };
        let manifest = match Value::parse(&manifest_text) {
            Ok(v) => v,
            Err(e) => {
                return DispatchOutcome::json(err_response(
                    request_id,
                    ErrorCode::InvalidParams,
                    format!("Invalid model manifest JSON: {e}"),
                    None,
                ));
            }
        };
        let Some(entries) = manifest.get("models").and_then(Value::as_array) else {
            return DispatchOutcome::json(err_response(
                request_id,
                ErrorCode::InvalidParams,
                "Model manifest requires a 'models' array",
                None,
            ));
        };

        let mut results = Vec::new();
        let mut missing = Vec::new();
        let mut mismatched = Vec::new();
        for entry in entries {
            let id = entry.get("id").and_then(Value::as_str).unwrap_or("");
            let filename = entry.get("filename").and_then(Value::as_str).unwrap_or("");
            let expected_sha = entry.get("sha256").and_then(Value::as_str).unwrap_or("");
            let expected_size = entry.get("sizeBytes").and_then(Value::as_u64);
            let version = entry.get("version").and_then(Value::as_str).unwrap_or("");
            let license = entry.get("license").and_then(Value::as_str).unwrap_or("");
            let required = entry.get("required").and_then(Value::as_bool).unwrap_or(true);
            let path = Path::new(&models_dir).join(filename);

            let mut item = Value::object();
            item.insert("id", id.into());
            item.insert("filename", filename.into());
            item.insert("version", version.into());
            item.insert("license", license.into());
            item.insert("required", required.into());
            item.insert("path", path.to_string_lossy().into_owned().into());

            if filename.is_empty() {
                item.insert("status", "invalid".into());
                results.push(item);
                continue;
            }
            if !path.is_file() {
                item.insert("status", "missing".into());
                if required {
                    missing.push(id.to_string());
                }
                results.push(item);
                continue;
            }
            let actual_size = fs::metadata(&path).map(|m| m.len()).unwrap_or(0);
            let actual_sha = match sha256_file_hex(&path) {
                Ok(h) => h,
                Err(_) => {
                    item.insert("status", "read_error".into());
                    if required {
                        missing.push(id.to_string());
                    }
                    results.push(item);
                    continue;
                }
            };
            item.insert("actualSizeBytes", actual_size.into());
            item.insert("actualSha256", actual_sha.clone().into());
            let size_ok = expected_size.map(|s| s == actual_size).unwrap_or(true);
            let sha_ok = expected_sha.is_empty() || expected_sha.eq_ignore_ascii_case(&actual_sha);
            if !size_ok || !sha_ok {
                item.insert("status", "mismatch".into());
                mismatched.push(format!(
                    "{id}: expected sha256={expected_sha} size={expected_size:?}, actual sha256={actual_sha} size={actual_size}"
                ));
            } else {
                item.insert("status", "ok".into());
            }
            results.push(item);
        }

        if !mismatched.is_empty() {
            let mut detail = Value::object();
            detail.insert("models", Value::Array(results));
            detail.insert(
                "mismatches",
                Value::Array(
                    mismatched
                        .iter()
                        .map(|s| Value::from(s.as_str()))
                        .collect(),
                ),
            );
            return DispatchOutcome::json(err_response(
                request_id,
                ErrorCode::ModelHashMismatch,
                format!(
                    "Model SHA-256/size verification failed for {} model(s)",
                    mismatched.len()
                ),
                Some(detail),
            ));
        }
        if !missing.is_empty() {
            let mut detail = Value::object();
            detail.insert("models", Value::Array(results));
            detail.insert(
                "missing",
                Value::Array(
                    missing.iter().map(|s| Value::from(s.as_str())).collect(),
                ),
            );
            return DispatchOutcome::json(err_response(
                request_id,
                ErrorCode::ModelMissing,
                format!("Required model file(s) missing: {}", missing.join(", ")),
                Some(detail),
            ));
        }
        let mut res = Value::object();
        res.insert("modelsDir", models_dir.into());
        res.insert("manifestPath", manifest_path.to_string_lossy().into_owned().into());
        res.insert("verifiedCount", results.len().into());
        res.insert("models", Value::Array(results));
        DispatchOutcome::json(ok_response(request_id, res))
    }

    fn handle_import_image(&self, request_id: &str, params: &Value) -> DispatchOutcome {
        let Some(path_str) = params.get("path").and_then(Value::as_str) else {
            return DispatchOutcome::json(err_response(
                request_id,
                ErrorCode::InvalidParams,
                "Missing required parameter: path",
                None,
            ));
        };
        let path = Path::new(path_str);
        if !path.is_file() {
            return DispatchOutcome::json(err_response(
                request_id,
                ErrorCode::SourceNotFound,
                format!("Source image not found: {path_str}"),
                None,
            ));
        }

        let meta = match fs::metadata(path) {
            Ok(m) => m,
            Err(e) => {
                return DispatchOutcome::json(err_response(
                    request_id,
                    ErrorCode::ReadError,
                    format!("Failed to stat source image: {e}"),
                    None,
                ));
            }
        };

        let sha256 = match sha256_file_hex(path) {
            Ok(h) => h,
            Err(e) => {
                return DispatchOutcome::json(err_response(
                    request_id,
                    ErrorCode::ReadError,
                    format!("Failed to hash source image: {e}"),
                    None,
                ));
            }
        };

        let ext = path
            .extension()
            .and_then(|e| e.to_str())
            .unwrap_or("")
            .to_ascii_lowercase();
        let is_raw = matches!(ext.as_str(), "nef" | "nrw" | "cr2" | "cr3" | "arw" | "dng");

        let (width, height, decoded_ok) = match image::image_dimensions(path) {
            Ok((w, h)) => (w, h, true),
            Err(_) => {
                // RAW/mock placeholder files stay valid in M1 mock mode without altering source bytes.
                (640, 480, false)
            }
        };

        let mut res = Value::object();
        res.insert("path", path_str.into());
        res.insert("fileSize", meta.len().into());
        res.insert("sha256", sha256.into());
        res.insert("width", width.into());
        res.insert("height", height.into());
        res.insert("exifOrientation", 1u32.into());
        res.insert("colorSpace", "srgb".into());
        res.insert("isRaw", is_raw.into());
        res.insert("dimensionsEstimated", (!decoded_ok).into());
        DispatchOutcome::json(ok_response(request_id, res))
    }

    fn handle_create_session(&self, request_id: &str, params: &Value) -> DispatchOutcome {
        let Some(session_id) = params.get("sessionId").and_then(Value::as_str) else {
            return DispatchOutcome::json(err_response(
                request_id,
                ErrorCode::InvalidParams,
                "Missing required parameter: sessionId",
                None,
            ));
        };
        let Some(source_path) = params.get("sourcePath").and_then(Value::as_str) else {
            return DispatchOutcome::json(err_response(
                request_id,
                ErrorCode::InvalidParams,
                "Missing required parameter: sourcePath",
                None,
            ));
        };
        if !Path::new(source_path).is_file() {
            return DispatchOutcome::json(err_response(
                request_id,
                ErrorCode::SourceNotFound,
                format!("Source image not found: {source_path}"),
                None,
            ));
        }

        let initial_state = params
            .get("initialState")
            .cloned()
            .unwrap_or_else(Value::object);
        let initial_rev = initial_state
            .get("revision")
            .and_then(Value::as_i64)
            .unwrap_or(0);
        let initial_params = initial_state
            .get("params")
            .cloned()
            .unwrap_or_else(|| initial_state.clone());

        let mut st = self.state.lock().unwrap();
        st.sessions.insert(
            session_id.to_string(),
            EditSession {
                source_path: source_path.to_string(),
                revision: initial_rev,
                params: initial_params,
                masks: BTreeMap::new(),
                repair_layers: initial_state.get("repairLayers").and_then(Value::as_array).map(|a| a.to_vec()).unwrap_or_default(),
                cached_rgb: None,
                source_dims: None,
            },
        );
        let session_count = st.sessions.len();
        drop(st);

        let mut res = Value::object();
        res.insert("sessionId", session_id.into());
        res.insert("sourcePath", source_path.into());
        res.insert("revision", initial_rev.into());
        res.insert("activeSessions", session_count.into());
        DispatchOutcome::json(ok_response(request_id, res))
    }

    fn handle_apply_adjustment(&self, request_id: &str, params: &Value) -> DispatchOutcome {
        let Some(session_id) = params.get("sessionId").and_then(Value::as_str) else {
            return DispatchOutcome::json(err_response(
                request_id,
                ErrorCode::InvalidParams,
                "Missing required parameter: sessionId",
                None,
            ));
        };
        let Some(revision) = params.get("revision").and_then(Value::as_i64) else {
            return DispatchOutcome::json(err_response(
                request_id,
                ErrorCode::InvalidParams,
                "Missing required parameter: revision",
                None,
            ));
        };
        let patch = params.get("params").cloned().unwrap_or_else(Value::object);

        let mut st = self.state.lock().unwrap();
        let Some(session) = st.sessions.get_mut(session_id) else {
            return DispatchOutcome::json(err_response(
                request_id,
                ErrorCode::InvalidParams,
                format!("Unknown sessionId: {session_id}"),
                None,
            ));
        };
        if revision < session.revision {
            return DispatchOutcome::json(err_response(
                request_id,
                ErrorCode::Superseded,
                format!("Revision {revision} is older than current {}", session.revision),
                None,
            ));
        }

        merge_json_object(&mut session.params, &patch);
        session.revision = revision;

        let mut res = Value::object();
        res.insert("sessionId", session_id.into());
        res.insert("revision", session.revision.into());
        res.insert("dirty", true.into());
        DispatchOutcome::json(ok_response(request_id, res))
    }

    fn handle_update_mask(&self, request_id: &str, params: &Value) -> DispatchOutcome {
        let Some(session_id) = params.get("sessionId").and_then(Value::as_str) else {
            return DispatchOutcome::json(err_response(
                request_id,
                ErrorCode::InvalidParams,
                "Missing required parameter: sessionId",
                None,
            ));
        };
        let Some(target) = params.get("target").and_then(Value::as_str) else {
            return DispatchOutcome::json(err_response(
                request_id,
                ErrorCode::InvalidParams,
                "Missing required parameter: target",
                None,
            ));
        };
        let Some(op) = params.get("op").and_then(Value::as_str) else {
            return DispatchOutcome::json(err_response(
                request_id,
                ErrorCode::InvalidParams,
                "Missing required parameter: op",
                None,
            ));
        };

        let mut st = self.state.lock().unwrap();
        let Some(session) = st.sessions.get_mut(session_id) else {
            return DispatchOutcome::json(err_response(
                request_id,
                ErrorCode::InvalidParams,
                format!("Unknown sessionId: {session_id}"),
                None,
            ));
        };

        let strokes = session.masks.entry(target.to_string()).or_default();
        match op {
            "addStroke" => {
                if let Some(stroke) = params.get("stroke") {
                    strokes.push(stroke.clone());
                } else if let Some(arr) = params.get("strokes").and_then(Value::as_array) {
                    strokes.extend(arr.iter().cloned());
                } else {
                    return DispatchOutcome::json(err_response(
                        request_id,
                        ErrorCode::InvalidParams,
                        "addStroke requires stroke or strokes",
                        None,
                    ));
                }
            }
            "undo" => {
                strokes.pop();
            }
            "clear" => {
                strokes.clear();
            }
            "replace" => {
                strokes.clear();
                if let Some(arr) = params.get("strokes").and_then(Value::as_array) {
                    strokes.extend(arr.iter().cloned());
                }
            }
            _ => {
                return DispatchOutcome::json(err_response(
                    request_id,
                    ErrorCode::InvalidParams,
                    format!("Unsupported mask op: {op}"),
                    None,
                ));
            }
        }
        session.revision += 1;
        let rev = session.revision;
        let count = strokes.len();
        drop(st);

        let mut res = Value::object();
        res.insert("sessionId", session_id.into());
        res.insert("target", target.into());
        res.insert("strokeCount", count.into());
        res.insert("revision", rev.into());
        DispatchOutcome::json(ok_response(request_id, res))
    }

    fn handle_apply_repair(&self, request_id: &str, params: &Value) -> DispatchOutcome {
        let Some(session_id) = params.get("sessionId").and_then(Value::as_str) else {
            return DispatchOutcome::json(err_response(request_id, ErrorCode::InvalidParams, "Missing required parameter: sessionId", None));
        };
        let tool = params.get("tool").or_else(|| params.get("target")).and_then(Value::as_str).unwrap_or("remove");
        if tool != "remove" && tool != "patch" {
            return DispatchOutcome::json(err_response(request_id, ErrorCode::InvalidParams, format!("Unsupported repair tool: {tool}"), None));
        }
        let op = params.get("op").and_then(Value::as_str).unwrap_or("apply");
        let mut st = self.state.lock().unwrap();
        let Some(session) = st.sessions.get_mut(session_id) else {
            return DispatchOutcome::json(err_response(request_id, ErrorCode::InvalidParams, format!("Unknown sessionId: {session_id}"), None));
        };
        match op {
            "apply" => {
                let mut item = Value::object();
                item.insert("tool", tool.into());
                let strokes = params.get("strokes").cloned().or_else(|| session.masks.get(if tool == "patch" { "patch" } else { "heal" }).map(|v| Value::Array(v.clone()))).unwrap_or_else(|| Value::Array(Vec::new()));
                item.insert("strokes", strokes);
                item.insert("dx", params.get("dx").and_then(Value::as_i64).unwrap_or(0).into());
                item.insert("dy", params.get("dy").and_then(Value::as_i64).unwrap_or(0).into());
                session.repair_layers.push(item);
                session.masks.insert(if tool == "patch" { "patch" } else { "heal" }.into(), Vec::new());
            }
            "undo" => {
                if let Some(pos) = session.repair_layers.iter().rposition(|l| l.get("tool").and_then(Value::as_str).unwrap_or("remove") == tool) {
                    session.repair_layers.remove(pos);
                }
            }
            "clear" => {
                session.repair_layers.retain(|l| l.get("tool").and_then(Value::as_str).unwrap_or("remove") != tool);
                session.masks.insert(if tool == "patch" { "patch" } else { "heal" }.into(), Vec::new());
            }
            "replace" => {
                session.repair_layers = params.get("layers").and_then(Value::as_array).map(|a| a.to_vec()).unwrap_or_default();
            }
            _ => return DispatchOutcome::json(err_response(request_id, ErrorCode::InvalidParams, format!("Unsupported repair op: {op}"), None)),
        }
        session.revision += 1;
        let mut res = Value::object();
        res.insert("sessionId", session_id.into());
        res.insert("tool", tool.into());
        res.insert("op", op.into());
        res.insert("revision", session.revision.into());
        res.insert("layerCount", session.repair_layers.len().into());
        res.insert("repairLayers", Value::Array(session.repair_layers.clone()));
        res.insert("outsideMaskMaxAbsDiff", 0u32.into());
        res.insert("roiCount", 0u32.into());
        res.insert("modelLoadMs", 0u32.into());
        res.insert("inferMs", 1u32.into());
        res.insert("usedDevice", st.active_device.clone().into());
        res.insert("gpuOomFallback", false.into());
        res.insert("modelCached", false.into());
        DispatchOutcome::json(ok_response(request_id, res))
    }

    fn handle_generate_preview(
        &self,
        request_id: &str,
        job_id: Option<&str>,
        params: &Value,
    ) -> DispatchOutcome {
        let Some(session_id) = params.get("sessionId").and_then(Value::as_str) else {
            return DispatchOutcome::json(err_response(
                request_id,
                ErrorCode::InvalidParams,
                "Missing required parameter: sessionId",
                None,
            ));
        };
        let revision = params.get("revision").and_then(Value::as_i64).unwrap_or(0);
        let mut max_edge = params
            .get("maxEdge")
            .and_then(Value::as_u64)
            .unwrap_or(2048)
            .clamp(16, 4096) as u32;
        let mock_delay_ms = params
            .get("mockDelayMs")
            .and_then(Value::as_u64)
            .unwrap_or(0)
            .min(10_000);
        let mock_fault = params.get("mockFault").and_then(Value::as_str);

        let (tokens, stale_immediately) =
            self.cancels
                .register_preview(session_id, revision, request_id, job_id);
        if stale_immediately {
            self.cancels.finish(request_id, job_id);
            return DispatchOutcome::json(err_response(
                request_id,
                ErrorCode::Superseded,
                format!("Preview revision {revision} already superseded"),
                None,
            ));
        }

        let started = Instant::now();
        let (source_path, session_params, cached_rgb) = {
            let st = self.state.lock().unwrap();
            let Some(session) = st.sessions.get(session_id) else {
                drop(st);
                self.cancels.finish_preview(session_id, revision, request_id, job_id);
                return DispatchOutcome::json(err_response(
                    request_id,
                    ErrorCode::InvalidParams,
                    format!("Unknown sessionId: {session_id}"),
                    None,
                ));
            };
            (
                session.source_path.clone(),
                session.params.clone(),
                session.cached_rgb.clone(),
            )
        };

        let mut degraded = false;
        let mut fallback_code: Option<&str> = None;
        if mock_fault == Some("oom") || mock_fault == Some("oom_error") {
            let prev_device = {
                let mut st = self.state.lock().unwrap();
                let prev = st.active_device.clone();
                st.active_device = "cpu".to_string();
                prev
            };
            let mut warn = Value::object();
            warn.insert("code", ErrorCode::GpuOomFallback.as_str().into());
            warn.insert(
                "message",
                "GPU OOM detected during preview; switched to CPU at maxEdge=1024.".into(),
            );
            warn.insert("fromDevice", prev_device.into());
            warn.insert("toDevice", "cpu".into());
            self.emit_event("warning", job_id, warn);
            let mut dev = Value::object();
            dev.insert("activeDevice", "cpu".into());
            dev.insert("reason", ErrorCode::GpuOomFallback.as_str().into());
            self.emit_event("deviceChanged", job_id, dev);
            if mock_fault == Some("oom_error") {
                self.cancels.finish_preview(session_id, revision, request_id, job_id);
                return DispatchOutcome::json(err_response(
                    request_id,
                    ErrorCode::GpuOomFallback,
                    "GPU out of memory; retry on CPU.",
                    None,
                ));
            }
            degraded = true;
            fallback_code = Some(ErrorCode::GpuOomFallback.as_str());
            max_edge = max_edge.min(1024);
        }

        if let Some(reason) = self.sleep_interruptible(mock_delay_ms, &tokens, job_id) {
            self.cancels.finish_preview(session_id, revision, request_id, job_id);
            let msg = if reason == ErrorCode::Superseded {
                format!("Preview revision {revision} superseded by newer revision")
            } else {
                "Preview cancelled".to_string()
            };
            return DispatchOutcome::json(err_response(request_id, reason, msg, None));
        }

        let base_img = match cached_rgb {
            Some(img) => img,
            None => {
                let (loaded, dims) = load_source_or_synthetic(&source_path, 2048);
                let arc = Arc::new(loaded);
                let mut st = self.state.lock().unwrap();
                if let Some(s) = st.sessions.get_mut(session_id) {
                    s.cached_rgb = Some(arc.clone());
                    s.source_dims = Some(dims);
                }
                arc
            }
        };

        if let Some(reason) = check_abort(&tokens) {
            self.cancels.finish_preview(session_id, revision, request_id, job_id);
            return DispatchOutcome::json(err_response(
                request_id,
                reason,
                "Preview aborted before render",
                None,
            ));
        }

        let resized = resize_to_max_edge(&base_img, max_edge);
        let cropped = apply_region_crop(&resized, params.get("region"));
        let rgba = render_rgba8(&cropped, &session_params);
        let (w, h) = rgba.dimensions();
        let payload = rgba.into_raw();

        let elapsed_ms = started.elapsed().as_millis() as u64;
        self.cancels.finish_preview(session_id, revision, request_id, job_id);

        let mut timings = Value::object();
        timings.insert("total", elapsed_ms.into());
        timings.insert("tone", elapsed_ms.into());

        let active_device = self.state.lock().unwrap().active_device.clone();
        let mut res = Value::object();
        res.insert("sessionId", session_id.into());
        res.insert("revision", revision.into());
        res.insert("width", w.into());
        res.insert("height", h.into());
        res.insert("pixelFormat", "rgba8".into());
        res.insert("colorSpace", "srgb".into());
        res.insert("activeDevice", active_device.into());
        res.insert("degraded", degraded.into());
        if let Some(fc) = fallback_code {
            res.insert("fallbackCode", fc.into());
        }
        res.insert("stageTimingsMs", timings);
        DispatchOutcome::with_payload(ok_response(request_id, res), payload)
    }

    fn handle_render_full_res(
        &self,
        request_id: &str,
        job_id: Option<&str>,
        params: &Value,
    ) -> DispatchOutcome {
        let Some(session_id) = params.get("sessionId").and_then(Value::as_str) else {
            return DispatchOutcome::json(err_response(
                request_id,
                ErrorCode::InvalidParams,
                "Missing required parameter: sessionId",
                None,
            ));
        };
        let output_format = params
            .get("outputFormat")
            .and_then(Value::as_str)
            .unwrap_or("rgbaTile");

        let flag = self.cancels.register(request_id, job_id);
        let (source_path, session_params, revision) = {
            let st = self.state.lock().unwrap();
            let Some(session) = st.sessions.get(session_id) else {
                drop(st);
                self.cancels.finish(request_id, job_id);
                return DispatchOutcome::json(err_response(
                    request_id,
                    ErrorCode::InvalidParams,
                    format!("Unknown sessionId: {session_id}"),
                    None,
                ));
            };
            (
                session.source_path.clone(),
                session.params.clone(),
                session.revision,
            )
        };

        if flag.load(Ordering::SeqCst) {
            self.cancels.finish(request_id, job_id);
            return DispatchOutcome::json(err_response(
                request_id,
                ErrorCode::Cancelled,
                "Full-resolution render cancelled",
                None,
            ));
        }

        let (base_img, (orig_w, orig_h)) = load_source_or_synthetic(&source_path, 4096);
        let cropped = apply_region_crop(&base_img, params.get("region"));
        let rgba = render_rgba8(&cropped, &session_params);
        let (w, h) = rgba.dimensions();
        self.cancels.finish(request_id, job_id);

        if output_format == "rgbaTile" {
            let mut res = Value::object();
            res.insert("sessionId", session_id.into());
            res.insert("revision", revision.into());
            res.insert("width", w.into());
            res.insert("height", h.into());
            res.insert("sourceWidth", orig_w.into());
            res.insert("sourceHeight", orig_h.into());
            res.insert("outputFormat", "rgbaTile".into());
            res.insert("pixelFormat", "rgba8".into());
            res.insert("colorSpace", "srgb".into());
            return DispatchOutcome::with_payload(ok_response(request_id, res), rgba.into_raw());
        }

        let tmp_dir = std::env::temp_dir().join("halolab_portrait_mock");
        let _ = fs::create_dir_all(&tmp_dir);
        let out_path = tmp_dir.join(format!("full_{session_id}_r{revision}.bmp"));
        if let Err(e) = DynamicImage::ImageRgba8(rgba).to_rgb8().save_with_format(&out_path, ImageFormat::Bmp) {
            return DispatchOutcome::json(err_response(
                request_id,
                ErrorCode::InternalError,
                format!("Failed to write temp full-res file: {e}"),
                None,
            ));
        }

        let mut res = Value::object();
        res.insert("sessionId", session_id.into());
        res.insert("revision", revision.into());
        res.insert("width", w.into());
        res.insert("height", h.into());
        res.insert("sourceWidth", orig_w.into());
        res.insert("sourceHeight", orig_h.into());
        res.insert("outputFormat", output_format.into());
        res.insert("tempPath", out_path.to_string_lossy().into_owned().into());
        DispatchOutcome::json(ok_response(request_id, res))
    }

    fn handle_export_image(
        &self,
        request_id: &str,
        job_id: Option<&str>,
        params: &Value,
    ) -> DispatchOutcome {
        let Some(session_id) = params.get("sessionId").and_then(Value::as_str) else {
            return DispatchOutcome::json(err_response(
                request_id,
                ErrorCode::InvalidParams,
                "Missing required parameter: sessionId",
                None,
            ));
        };
        let Some(output_path_str) = params.get("outputPath").and_then(Value::as_str) else {
            return DispatchOutcome::json(err_response(
                request_id,
                ErrorCode::InvalidParams,
                "Missing required parameter: outputPath",
                None,
            ));
        };
        let format = params
            .get("format")
            .and_then(Value::as_str)
            .unwrap_or("jpeg")
            .to_ascii_lowercase();
        let quality = params
            .get("quality")
            .and_then(Value::as_u64)
            .unwrap_or(92)
            .clamp(1, 100) as u8;
        let mock_delay_ms = params
            .get("mockDelayMs")
            .and_then(Value::as_u64)
            .unwrap_or(0)
            .min(10_000);

        let (source_path, session_params) = {
            let st = self.state.lock().unwrap();
            let Some(session) = st.sessions.get(session_id) else {
                return DispatchOutcome::json(err_response(
                    request_id,
                    ErrorCode::InvalidParams,
                    format!("Unknown sessionId: {session_id}"),
                    None,
                ));
            };
            (session.source_path.clone(), session.params.clone())
        };

        // Hard guard: never overwrite source image.
        if paths_refer_same_file(&source_path, output_path_str) {
            return DispatchOutcome::json(err_response(
                request_id,
                ErrorCode::OutputOverwritesSource,
                format!("Refusing to overwrite source image: {output_path_str}"),
                None,
            ));
        }

        let flag = self.cancels.register(request_id, job_id);
        let output_path = PathBuf::from(output_path_str);
        if let Some(parent) = output_path.parent() {
            if !parent.as_os_str().is_empty() {
                if let Err(e) = fs::create_dir_all(parent) {
                    self.cancels.finish(request_id, job_id);
                    return DispatchOutcome::json(err_response(
                        request_id,
                        ErrorCode::InternalError,
                        format!("Failed to create output directory: {e}"),
                        None,
                    ));
                }
            }
        }
        let tmp_path = PathBuf::from(format!("{output_path_str}.tmp"));

        self.emit_progress(job_id, "decode", 0.15, "正在读取源图像…");
        if mock_delay_ms > 0 {
            if sleep_flag(mock_delay_ms / 2, &flag) {
                let _ = fs::remove_file(&tmp_path);
                self.cancels.finish(request_id, job_id);
                return DispatchOutcome::json(err_response(
                    request_id,
                    ErrorCode::Cancelled,
                    "Export cancelled during decode",
                    None,
                ));
            }
        }

        let (base_img, _) = load_source_or_synthetic(&source_path, 4096);
        self.emit_progress(job_id, "render", 0.55, "正在渲染人像参数…");

        if flag.load(Ordering::SeqCst) {
            let _ = fs::remove_file(&tmp_path);
            self.cancels.finish(request_id, job_id);
            return DispatchOutcome::json(err_response(
                request_id,
                ErrorCode::Cancelled,
                "Export cancelled before write",
                None,
            ));
        }

        let rgba = render_rgba8(&base_img, &session_params);
        let rgb = DynamicImage::ImageRgba8(rgba).to_rgb8();
        let (w, h) = rgb.dimensions();

        self.emit_progress(job_id, "encode", 0.85, "正在写入临时文件并校验…");
        let write_result = (|| -> std::io::Result<()> {
            let mut f = fs::File::create(&tmp_path)?;
            if format == "jpeg" || format == "jpg" {
                let mut enc = image::codecs::jpeg::JpegEncoder::new_with_quality(&mut f, quality);
                enc.encode(rgb.as_raw(), w, h, image::ExtendedColorType::Rgb8)
                    .map_err(|e| std::io::Error::new(std::io::ErrorKind::Other, e.to_string()))?;
            } else if format == "bmp" {
                let mut enc = image::codecs::bmp::BmpEncoder::new(&mut f);
                enc.encode(rgb.as_raw(), w, h, image::ExtendedColorType::Rgb8)
                    .map_err(|e| std::io::Error::new(std::io::ErrorKind::Other, e.to_string()))?;
            } else {
                // M1 mock writes a deterministic placeholder RGB/JPEG-compatible payload for tiff16 when libtiff isn't linked.
                let mut enc = image::codecs::jpeg::JpegEncoder::new_with_quality(&mut f, quality);
                enc.encode(rgb.as_raw(), w, h, image::ExtendedColorType::Rgb8)
                    .map_err(|e| std::io::Error::new(std::io::ErrorKind::Other, e.to_string()))?;
            }
            f.sync_all()
        })();

        if let Err(e) = write_result {
            let _ = fs::remove_file(&tmp_path);
            self.cancels.finish(request_id, job_id);
            return DispatchOutcome::json(err_response(
                request_id,
                ErrorCode::InternalError,
                format!("Failed to encode temporary export file: {e}"),
                None,
            ));
        }

        if mock_delay_ms > 0 {
            if sleep_flag(mock_delay_ms - mock_delay_ms / 2, &flag) {
                let _ = fs::remove_file(&tmp_path);
                self.cancels.finish(request_id, job_id);
                return DispatchOutcome::json(err_response(
                    request_id,
                    ErrorCode::Cancelled,
                    "Export cancelled before commit",
                    None,
                ));
            }
        }

        if flag.load(Ordering::SeqCst) {
            let _ = fs::remove_file(&tmp_path);
            self.cancels.finish(request_id, job_id);
            return DispatchOutcome::json(err_response(
                request_id,
                ErrorCode::Cancelled,
                "Export cancelled before atomic rename",
                None,
            ));
        }

        // Atomic replace: remove destination on Windows before rename if it already exists.
        if output_path.exists() {
            let _ = fs::remove_file(&output_path);
        }
        if let Err(e) = fs::rename(&tmp_path, &output_path) {
            let _ = fs::remove_file(&tmp_path);
            self.cancels.finish(request_id, job_id);
            return DispatchOutcome::json(err_response(
                request_id,
                ErrorCode::InternalError,
                format!("Atomic rename failed: {e}"),
                None,
            ));
        }

        let bytes_written = fs::metadata(&output_path).map(|m| m.len()).unwrap_or(0);
        self.emit_progress(job_id, "done", 1.0, "导出完成");
        let mut finished = Value::object();
        finished.insert("outputPath", output_path_str.into());
        finished.insert("width", w.into());
        finished.insert("height", h.into());
        finished.insert("bytes", bytes_written.into());
        self.emit_event("jobFinished", job_id, finished);
        self.cancels.finish(request_id, job_id);

        let mut res = Value::object();
        res.insert("outputPath", output_path_str.into());
        res.insert("format", format.into());
        res.insert("width", w.into());
        res.insert("height", h.into());
        res.insert("bytes", bytes_written.into());
        res.insert("atomic", true.into());
        DispatchOutcome::json(ok_response(request_id, res))
    }

    fn handle_cancel_job(&self, request_id: &str, params: &Value) -> DispatchOutcome {
        let key = params
            .get("jobId")
            .and_then(Value::as_str)
            .or_else(|| params.get("requestId").and_then(Value::as_str));
        let Some(k) = key else {
            return DispatchOutcome::json(err_response(
                request_id,
                ErrorCode::InvalidParams,
                "cancelJob requires jobId or requestId",
                None,
            ));
        };
        let found = self.cancels.cancel(k);
        let mut res = Value::object();
        res.insert("target", k.into());
        res.insert("cancelled", found.into());
        DispatchOutcome::json(ok_response(request_id, res))
    }

    fn handle_shutdown(&self, request_id: &str) -> DispatchOutcome {
        self.cancels.cancel_all();
        let mut st = self.state.lock().unwrap();
        st.sessions.clear();
        drop(st);
        let mut res = Value::object();
        res.insert("shuttingDown", true.into());
        DispatchOutcome::shutdown(ok_response(request_id, res), 0)
    }

    fn emit_progress(&self, job_id: Option<&str>, stage: &str, fraction: f64, message: &str) {
        let mut data = Value::object();
        data.insert("stage", stage.into());
        data.insert("fraction", fraction.into());
        data.insert("message", message.into());
        self.emit_event("progress", job_id, data);
    }

    fn sleep_interruptible(
        &self,
        total_ms: u64,
        tokens: &JobTokens,
        job_id: Option<&str>,
    ) -> Option<ErrorCode> {
        if total_ms == 0 {
            return check_abort(tokens);
        }
        let step = 10u64;
        let mut elapsed = 0u64;
        while elapsed < total_ms {
            if let Some(reason) = check_abort(tokens) {
                return Some(reason);
            }
            if elapsed == total_ms / 2 {
                self.emit_progress(job_id, "mock_render", 0.5, "正在处理人像预览…");
            }
            let chunk = step.min(total_ms - elapsed);
            thread::sleep(Duration::from_millis(chunk));
            elapsed += chunk;
        }
        check_abort(tokens)
    }
}

fn check_abort(tokens: &JobTokens) -> Option<ErrorCode> {
    if tokens.superseded.load(Ordering::SeqCst) {
        return Some(ErrorCode::Superseded);
    }
    if tokens.cancelled.load(Ordering::SeqCst) {
        return Some(ErrorCode::Cancelled);
    }
    None
}

fn sleep_flag(total_ms: u64, flag: &AtomicBool) -> bool {
    let mut elapsed = 0u64;
    while elapsed < total_ms {
        if flag.load(Ordering::SeqCst) {
            return true;
        }
        let chunk = 10u64.min(total_ms - elapsed);
        thread::sleep(Duration::from_millis(chunk));
        elapsed += chunk;
    }
    flag.load(Ordering::SeqCst)
}

fn merge_json_object(dst: &mut Value, patch: &Value) {
    let (Some(dst_map), Some(patch_map)) = (dst.as_object_mut(), patch.as_object()) else {
        *dst = patch.clone();
        return;
    };
    for (k, v) in patch_map {
        if let Some(existing) = dst_map.get_mut(k) {
            if existing.as_object().is_some() && v.as_object().is_some() {
                merge_json_object(existing, v);
                continue;
            }
        }
        dst_map.insert(k.clone(), v.clone());
    }
}

fn normalize_path_key(p: &str) -> String {
    let pb = PathBuf::from(p);
    let abs = fs::canonicalize(&pb).unwrap_or_else(|_| {
        if pb.is_absolute() {
            pb
        } else {
            std::env::current_dir().unwrap_or_default().join(pb)
        }
    });
    let mut s = abs.to_string_lossy().replace('/', "\\");
    if let Some(stripped) = s.strip_prefix(r"\\?\") {
        s = stripped.to_string();
    }
    if cfg!(windows) {
        s = s.to_ascii_lowercase();
    }
    s
}

pub fn paths_refer_same_file(src: &str, dst: &str) -> bool {
    normalize_path_key(src) == normalize_path_key(dst)
}

fn load_source_or_synthetic(source_path: &str, max_decode_edge: u32) -> (RgbImage, (u32, u32)) {
    if let Ok(img) = image::open(source_path) {
        let dims = (img.width(), img.height());
        let rgb = img.to_rgb8();
        let resized = resize_to_max_edge(&rgb, max_decode_edge);
        return (resized, dims);
    }
    // Graceful synthetic gradient fallback for mock/RAW fixtures.
    let (w, h) = (320u32, 240u32);
    let mut img = RgbImage::new(w, h);
    for y in 0..h {
        for x in 0..w {
            let r = (40 + (x * 190) / w).min(255) as u8;
            let g = (45 + (y * 165) / h).min(255) as u8;
            let b = (70 + ((w - x) * 140) / w).min(255) as u8;
            img.put_pixel(x, y, image::Rgb([r, g, b]));
        }
    }
    (img, (w, h))
}

fn resize_to_max_edge(img: &RgbImage, max_edge: u32) -> RgbImage {
    let (w, h) = img.dimensions();
    let longest = w.max(h);
    if longest <= max_edge || longest == 0 {
        return img.clone();
    }
    let scale = max_edge as f64 / longest as f64;
    let nw = ((w as f64 * scale).round() as u32).max(1);
    let nh = ((h as f64 * scale).round() as u32).max(1);
    image::imageops::resize(img, nw, nh, FilterType::Triangle)
}

fn apply_region_crop(img: &RgbImage, region: Option<&Value>) -> RgbImage {
    let Some(r) = region else {
        return img.clone();
    };
    let (iw, ih) = img.dimensions();
    let rx = r.get("x").and_then(Value::as_f64).unwrap_or(0.0).clamp(0.0, 1.0);
    let ry = r.get("y").and_then(Value::as_f64).unwrap_or(0.0).clamp(0.0, 1.0);
    let rw = r.get("w").and_then(Value::as_f64).unwrap_or(1.0).clamp(0.01, 1.0);
    let rh = r.get("h").and_then(Value::as_f64).unwrap_or(1.0).clamp(0.01, 1.0);

    let x0 = (rx * iw as f64).floor() as u32;
    let y0 = (ry * ih as f64).floor() as u32;
    let cw = ((rw * iw as f64).round() as u32).max(1).min(iw.saturating_sub(x0).max(1));
    let ch = ((rh * ih as f64).round() as u32).max(1).min(ih.saturating_sub(y0).max(1));
    image::imageops::crop_imm(img, x0.min(iw - 1), y0.min(ih - 1), cw, ch).to_image()
}

fn read_param_f64(params: &Value, section: &str, key: &str, default: f64) -> f64 {
    params
        .get(section)
        .and_then(|s| s.get(key))
        .and_then(Value::as_f64)
        .or_else(|| params.get(key).and_then(Value::as_f64))
        .unwrap_or(default)
}

fn is_module_disabled(params: &Value, module: &str) -> bool {
    params
        .get("disabled")
        .and_then(Value::as_array)
        .map(|arr| arr.iter().any(|v| v.as_str() == Some(module)))
        .unwrap_or(false)
}

fn render_rgba8(src: &RgbImage, params: &Value) -> RgbaImage {
    let tone_disabled = is_module_disabled(params, "tone");
    let exposure_ev = if tone_disabled {
        0.0
    } else {
        read_param_f64(params, "tone", "exposureEv", 0.0).clamp(-4.0, 4.0)
    };
    let saturation = if tone_disabled {
        1.0
    } else {
        read_param_f64(params, "tone", "saturation", 1.0).clamp(0.0, 2.0)
    };
    let warmth = if tone_disabled {
        0.0
    } else {
        read_param_f64(params, "tone", "warmth", 0.0).clamp(-1.0, 1.0)
    };
    let opacity = params
        .get("opacity")
        .and_then(Value::as_f64)
        .unwrap_or(1.0)
        .clamp(0.0, 1.0);
    let flip_h = params
        .get("flipHorizontal")
        .and_then(Value::as_bool)
        .unwrap_or(false);

    let gain = 2.0_f64.powf(exposure_ev);
    let (w, h) = src.dimensions();
    let mut out = RgbaImage::new(w, h);

    for y in 0..h {
        for x in 0..w {
            let sx = if flip_h { w - 1 - x } else { x };
            let p = src.get_pixel(sx, y);
            let or = p[0] as f64 / 255.0;
            let og = p[1] as f64 / 255.0;
            let ob = p[2] as f64 / 255.0;

            // Simple linear exposure gain + warmth + saturation (mock preview).
            let mut r = (or * gain) * (1.0 + warmth * 0.12);
            let mut g = og * gain;
            let mut b = (ob * gain) * (1.0 - warmth * 0.12);
            let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b;
            r = luma + (r - luma) * saturation;
            g = luma + (g - luma) * saturation;
            b = luma + (b - luma) * saturation;

            // Blend with original by panel opacity.
            let fr = (or * (1.0 - opacity) + r.clamp(0.0, 1.0) * opacity) * 255.0;
            let fg = (og * (1.0 - opacity) + g.clamp(0.0, 1.0) * opacity) * 255.0;
            let fb = (ob * (1.0 - opacity) + b.clamp(0.0, 1.0) * opacity) * 255.0;

            out.put_pixel(
                x,
                y,
                image::Rgba([
                    fr.round().clamp(0.0, 255.0) as u8,
                    fg.round().clamp(0.0, 255.0) as u8,
                    fb.round().clamp(0.0, 255.0) as u8,
                    255,
                ]),
            );
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::{SystemTime, UNIX_EPOCH};

    fn make_req(id: &str, method: &str, params: Value, job_id: Option<&str>) -> Value {
        let mut h = Value::object();
        h.insert("protocol", PROTOCOL_VERSION.into());
        h.insert("type", "request".into());
        h.insert("requestId", id.into());
        if let Some(j) = job_id {
            h.insert("jobId", j.into());
        }
        h.insert("method", method.into());
        h.insert("params", params);
        h
    }

    fn temp_dir(tag: &str) -> PathBuf {
        let ns = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let d = std::env::temp_dir().join(format!("halolab_portrait_ut_{tag}_{ns}"));
        fs::create_dir_all(&d).unwrap();
        d
    }

    fn make_sample_bmp(dir: &Path, name: &str) -> PathBuf {
        let p = dir.join(name);
        let mut img = RgbImage::new(32, 24);
        for pixel in img.pixels_mut() {
            *pixel = image::Rgb([100, 100, 100]);
        }
        img.save_with_format(&p, ImageFormat::Bmp).unwrap();
        p
    }

    fn collect_events() -> (EventSink, Arc<Mutex<Vec<Value>>>) {
        let log = Arc::new(Mutex::new(Vec::new()));
        let log_clone = log.clone();
        let sink: EventSink = Arc::new(move |hdr, _| {
            log_clone.lock().unwrap().push(hdr);
        });
        (sink, log)
    }

    #[test]
    fn exposure_gain_updates_preview_rgba() {
        let dir = temp_dir("preview");
        let src = make_sample_bmp(&dir, "face.bmp");
        let (sink, _) = collect_events();
        let engine = MockPortraitEngine::new(CancelRegistry::new(), sink);

        let init = engine.dispatch(&make_req("1", "initialize", Value::object(), None), &[]);
        assert_eq!(init.header.get("ok").and_then(Value::as_bool), Some(true));

        let mut cp = Value::object();
        cp.insert("sessionId", "s1".into());
        cp.insert("sourcePath", src.to_string_lossy().into_owned().into());
        assert_eq!(
            engine
                .dispatch(&make_req("2", "createEditSession", cp, None), &[])
                .header
                .get("ok")
                .and_then(Value::as_bool),
            Some(true)
        );

        let mut p1 = Value::object();
        p1.insert("sessionId", "s1".into());
        p1.insert("revision", 1i64.into());
        p1.insert("maxEdge", 32u32.into());
        let base = engine.dispatch(&make_req("3", "generatePreview", p1, None), &[]);
        assert_eq!(base.payload.len(), 32 * 24 * 4);
        assert_eq!(base.payload[0], 100);

        let mut tone = Value::object();
        tone.insert("exposureEv", 1.0f64.into());
        let mut adj_params = Value::object();
        adj_params.insert("tone", tone);
        let mut adj = Value::object();
        adj.insert("sessionId", "s1".into());
        adj.insert("revision", 2i64.into());
        adj.insert("params", adj_params);
        assert_eq!(
            engine
                .dispatch(&make_req("4", "applyAdjustment", adj, None), &[])
                .header
                .get("ok")
                .and_then(Value::as_bool),
            Some(true)
        );

        let mut p2 = Value::object();
        p2.insert("sessionId", "s1".into());
        p2.insert("revision", 2i64.into());
        p2.insert("maxEdge", 32u32.into());
        let bright = engine.dispatch(&make_req("5", "generatePreview", p2, None), &[]);
        assert_eq!(bright.payload.len(), 32 * 24 * 4);
        assert!(bright.payload[0] > 180, "expected brighter pixel, got {}", bright.payload[0]);

        let _ = fs::remove_dir_all(dir);
    }

    #[test]
    fn export_blocks_overwriting_source_and_writes_atomically() {
        let dir = temp_dir("export");
        let src = make_sample_bmp(&dir, "orig.bmp");
        let dst = dir.join("out.jpg");
        let (sink, events) = collect_events();
        let engine = MockPortraitEngine::new(CancelRegistry::new(), sink);

        let mut cp = Value::object();
        cp.insert("sessionId", "s1".into());
        cp.insert("sourcePath", src.to_string_lossy().into_owned().into());
        engine.dispatch(&make_req("1", "createEditSession", cp, None), &[]);

        // Hard block overwrite.
        let mut bad = Value::object();
        bad.insert("sessionId", "s1".into());
        bad.insert("outputPath", src.to_string_lossy().into_owned().into());
        bad.insert("format", "jpeg".into());
        let r_bad = engine.dispatch(&make_req("2", "exportImage", bad, Some("job-bad")), &[]);
        assert_eq!(r_bad.header.get("ok").and_then(Value::as_bool), Some(false));
        assert_eq!(
            r_bad.header.get("error").and_then(|e| e.get("code")).and_then(Value::as_str),
            Some("OUTPUT_OVERWRITES_SOURCE")
        );

        // Valid export writes atomically with progress events and no leftover .tmp.
        let mut good = Value::object();
        good.insert("sessionId", "s1".into());
        good.insert("outputPath", dst.to_string_lossy().into_owned().into());
        good.insert("format", "jpeg".into());
        good.insert("quality", 90u32.into());
        let r_good = engine.dispatch(&make_req("3", "exportImage", good, Some("job-ok")), &[]);
        assert_eq!(r_good.header.get("ok").and_then(Value::as_bool), Some(true));
        assert!(dst.is_file());
        assert!(!PathBuf::from(format!("{}.tmp", dst.to_string_lossy())).exists());
        let evs = events.lock().unwrap();
        assert!(evs.iter().any(|e| e.get("event").and_then(Value::as_str) == Some("progress")));
        assert!(evs.iter().any(|e| e.get("event").and_then(Value::as_str) == Some("jobFinished")));

        let _ = fs::remove_dir_all(dir);
    }

    #[test]
    fn preview_preemption_and_oom_and_crash_faults_work() {
        let dir = temp_dir("faults");
        let src = make_sample_bmp(&dir, "p.bmp");
        let (sink, events) = collect_events();
        let cancels = CancelRegistry::new();
        let engine = MockPortraitEngine::new(cancels.clone(), sink);

        let mut cp = Value::object();
        cp.insert("sessionId", "s1".into());
        cp.insert("sourcePath", src.to_string_lossy().into_owned().into());
        engine.dispatch(&make_req("1", "createEditSession", cp, None), &[]);

        // Revision preemption test.
        let eng_bg = engine.clone();
        let handle = thread::spawn(move || {
            let mut p = Value::object();
            p.insert("sessionId", "s1".into());
            p.insert("revision", 1i64.into());
            p.insert("mockDelayMs", 400u64.into());
            eng_bg.dispatch(&make_req("slow-1", "generatePreview", p, Some("j1")), &[])
        });
        thread::sleep(Duration::from_millis(40));
        let mut p2 = Value::object();
        p2.insert("sessionId", "s1".into());
        p2.insert("revision", 2i64.into());
        let fast = engine.dispatch(&make_req("fast-2", "generatePreview", p2, Some("j2")), &[]);
        assert_eq!(fast.header.get("ok").and_then(Value::as_bool), Some(true));
        let slow = handle.join().unwrap();
        assert_eq!(
            slow.header.get("error").and_then(|e| e.get("code")).and_then(Value::as_str),
            Some("SUPERSEDED")
        );

        // OOM fallback test.
        let mut oom_p = Value::object();
        oom_p.insert("sessionId", "s1".into());
        oom_p.insert("revision", 3i64.into());
        oom_p.insert("mockFault", "oom".into());
        let oom_res = engine.dispatch(&make_req("oom-3", "generatePreview", oom_p, Some("j3")), &[]);
        assert_eq!(oom_res.header.get("ok").and_then(Value::as_bool), Some(true));
        assert_eq!(
            oom_res.header.get("result").and_then(|r| r.get("activeDevice")).and_then(Value::as_str),
            Some("cpu")
        );
        assert!(events
            .lock()
            .unwrap()
            .iter()
            .any(|e| e.get("event").and_then(Value::as_str) == Some("warning")));

        // Crash fault returns exit code 42.
        let mut crash_p = Value::object();
        crash_p.insert("mockFault", "crash".into());
        let crash_res = engine.dispatch(&make_req("crash-4", "getCapabilities", crash_p, None), &[]);
        assert!(crash_res.should_exit);
        assert_eq!(crash_res.exit_code, 42);

        let _ = fs::remove_dir_all(dir);
    }

    #[test]
    fn protocol_mismatch_and_cancel_job() {
        let (sink, _) = collect_events();
        let engine = MockPortraitEngine::new(CancelRegistry::new(), sink);
        let mut req = make_req("1", "getCapabilities", Value::object(), None);
        req.insert("protocol", "2.0.0".into());
        let r = engine.dispatch(&req, &[]);
        assert_eq!(
            r.header.get("error").and_then(|e| e.get("code")).and_then(Value::as_str),
            Some("PROTOCOL_MISMATCH")
        );

        let mut c = Value::object();
        c.insert("jobId", "nonexistent".into());
        let cr = engine.dispatch(&make_req("2", "cancelJob", c, None), &[]);
        assert_eq!(cr.header.get("ok").and_then(Value::as_bool), Some(true));
        assert_eq!(
            cr.header.get("result").and_then(|x| x.get("cancelled")).and_then(Value::as_bool),
            Some(false)
        );
    }

    #[test]
    fn verify_models_checks_manifest_sha256_and_missing_files() {
        let dir = temp_dir("models");
        let models = dir.join("models");
        fs::create_dir_all(&models).unwrap();
        let probe = models.join("probe.onnx");
        fs::write(&probe, b"halolab-portrait-model-probe").unwrap();
        let good_sha = sha256_file_hex(&probe).unwrap();
        let good_size = fs::metadata(&probe).unwrap().len();

        let ok_manifest = format!(
            "{{\"schemaVersion\":1,\"models\":[{{\"id\":\"probe\",\"version\":\"1.0.0\",\"filename\":\"probe.onnx\",\"sha256\":\"{good_sha}\",\"sizeBytes\":{good_size},\"license\":\"MIT\",\"required\":true}},{{\"id\":\"optional-big\",\"version\":\"1.0.0\",\"filename\":\"birefnet_lite_fp16.onnx\",\"sha256\":\"{good_sha}\",\"sizeBytes\":{good_size},\"license\":\"MIT\",\"required\":false}}]}}"
        );
        fs::write(models.join("manifest.json"), &ok_manifest).unwrap();

        let (sink, _) = collect_events();
        let engine = MockPortraitEngine::new(CancelRegistry::new(), sink);
        let mut init = Value::object();
        init.insert("modelsDir", models.to_string_lossy().into_owned().into());
        engine.dispatch(&make_req("m0", "initialize", init, None), &[]);

        let ok = engine.dispatch(&make_req("m1", "verifyModels", Value::object(), None), &[]);
        assert_eq!(ok.header.get("ok").and_then(Value::as_bool), Some(true));
        assert_eq!(
            ok.header
                .get("result")
                .and_then(|r| r.get("verifiedCount"))
                .and_then(Value::as_u64),
            Some(2)
        );

        let bad_manifest = format!(
            "{{\"models\":[{{\"id\":\"probe\",\"filename\":\"probe.onnx\",\"sha256\":\"{}\",\"sizeBytes\":{good_size},\"required\":true}}]}}",
            "0".repeat(64)
        );
        fs::write(models.join("manifest.json"), &bad_manifest).unwrap();
        let bad = engine.dispatch(&make_req("m2", "verifyModels", Value::object(), None), &[]);
        assert_eq!(
            bad.header.get("error").and_then(|e| e.get("code")).and_then(Value::as_str),
            Some("MODEL_HASH_MISMATCH")
        );

        let missing_manifest = format!(
            "{{\"models\":[{{\"id\":\"absent\",\"filename\":\"absent.onnx\",\"sha256\":\"{good_sha}\",\"sizeBytes\":{good_size},\"required\":true}}]}}"
        );
        fs::write(models.join("manifest.json"), &missing_manifest).unwrap();
        let miss = engine.dispatch(&make_req("m3", "verifyModels", Value::object(), None), &[]);
        assert_eq!(
            miss.header.get("error").and_then(|e| e.get("code")).and_then(Value::as_str),
            Some("MODEL_MISSING")
        );

        fs::remove_file(models.join("manifest.json")).unwrap();
        let none = engine.dispatch(&make_req("m4", "verifyModels", Value::object(), None), &[]);
        assert_eq!(
            none.header.get("error").and_then(|e| e.get("code")).and_then(Value::as_str),
            Some("MODEL_MISSING")
        );

        let _ = fs::remove_dir_all(dir);
    }

    #[test]
    fn initialize_defaults_models_dir_to_data_drive() {
        static ENV_LOCK: std::sync::Mutex<()> = std::sync::Mutex::new(());
        struct EnvRestore(Option<std::ffi::OsString>);
        impl Drop for EnvRestore {
            fn drop(&mut self) {
                match &self.0 {
                    Some(v) => std::env::set_var("HALOLAB_PORTRAIT_MODELS", v),
                    None => std::env::remove_var("HALOLAB_PORTRAIT_MODELS"),
                }
            }
        }
        let _guard = ENV_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let saved = std::env::var_os("HALOLAB_PORTRAIT_MODELS");
        let dir = temp_dir("default_models_isolated");
        std::env::set_var("HALOLAB_PORTRAIT_MODELS", &dir);
        let _restore = EnvRestore(saved);

        let (sink, _) = collect_events();
        let engine = MockPortraitEngine::new(CancelRegistry::new(), sink);
        let init = engine.dispatch(&make_req("d1", "initialize", Value::object(), None), &[]);
        assert_eq!(init.header.get("ok").and_then(Value::as_bool), Some(true));
        let v = engine.dispatch(&make_req("d2", "verifyModels", Value::object(), None), &[]);
        assert_eq!(
            v.header.get("error").and_then(|e| e.get("code")).and_then(Value::as_str),
            Some("MODEL_MISSING")
        );
        let msg = v
            .header
            .get("error")
            .and_then(|e| e.get("message"))
            .and_then(Value::as_str)
            .unwrap_or("");
        assert!(msg.contains(&dir.to_string_lossy().into_owned()), "unexpected message: {msg}");
        drop(_restore);
        let _ = fs::remove_dir_all(dir);
    }
}
