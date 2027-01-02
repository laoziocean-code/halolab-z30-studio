mod dsp;
mod engine;
mod features;
mod heal;
mod imageio;
mod jpeg_enc;
mod json;
mod mock_engine;
mod nets;
mod ort;
mod protocol;
mod retouch;
mod shape;
mod sha256;

use crate::json::Value;
use mock_engine::{CancelRegistry, MockPortraitEngine};
use protocol::{err_response, read_frame, write_frame, ErrorCode};
use std::io::Write;
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::sync::{Arc, Mutex};

use engine::RealPortraitEngine;

#[derive(Clone)]
enum Backend {
    Mock(MockPortraitEngine),
    Real(Arc<RealPortraitEngine>),
}

fn main() {
    let forced_mock = std::env::args().any(|a| a == "--mock")
        || std::env::var("HALOLAB_PORTRAIT_MOCK").ok().as_deref() == Some("1");

    let stdout_writer = Arc::new(Mutex::new(std::io::stdout()));
    let events_writer = stdout_writer.clone();
    let events: engine::EventSink = Arc::new(move |env: Value, payload: &[u8]| {
        let mut g = events_writer.lock().unwrap_or_else(|e| e.into_inner());
        if let Err(e) = write_frame(&mut *g, &env, payload) {
            eprintln!("[portrait-engine] failed to write event frame: {e}");
        }
    });

    let mock = MockPortraitEngine::new(CancelRegistry::new(), events.clone());
    let real = Arc::new(RealPortraitEngine::new(events));
    let locked: Arc<Mutex<Option<Backend>>> = Arc::new(Mutex::new(None));

    let stdin = std::io::stdin();
    let mut reader = stdin.lock();
    loop {
        let frame = match read_frame(&mut reader) {
            Ok(Some(f)) => f,
            Ok(None) => break,
            Err(e) => {
                eprintln!("[portrait-engine] read frame error: {e}");
                std::process::exit(1);
            }
        };

        let header = frame.header;
        let method = header.get("method").and_then(Value::as_str).unwrap_or("").to_string();
        let request_id = header.get("requestId").and_then(Value::as_str).unwrap_or("").to_string();
        let params = header.get("params").cloned().unwrap_or_else(Value::object);

        // Lock the process backend on the first initialize and run that initialize
        // before publishing the locked instance. Never switch on per-request mockFault.
        if method == "initialize" && locked.lock().unwrap_or_else(|e| e.into_inner()).is_none() {
            let use_mock = forced_mock
                || params.get("engineMode").and_then(Value::as_str) == Some("mock")
                || params.get("mockFault").is_some();
            let chosen = if use_mock { Backend::Mock(mock.clone()) } else { Backend::Real(real.clone()) };
            let outcome = run_dispatch(catch_dispatch(&chosen, &header, &frame.payload), &request_id);
            if outcome.header.get("ok").and_then(Value::as_bool) == Some(true) {
                *locked.lock().unwrap_or_else(|e| e.into_inner()) = Some(chosen.clone());
                if !use_mock {
                    real.emit_ready();
                }
            }
            let (should_exit, exit_code) = (outcome.should_exit, outcome.exit_code);
            write_response(&stdout_writer, &outcome.header, &outcome.payload);
            if should_exit { std::process::exit(exit_code.max(0)); }
            continue;
        }

        let selected = {
            let guard = locked.lock().unwrap_or_else(|e| e.into_inner());
            guard.clone()
        };
        let is_long = matches!(method.as_str(), "generatePreview" | "renderFullResolution" | "exportImage" | "applyRepair" | "detectFaces");
        if is_long {
            let backend = selected.unwrap_or_else(|| default_backend(forced_mock, &mock, &real));
            let writer = stdout_writer.clone();
            let rid = request_id.clone();
            std::thread::spawn(move || {
                let outcome = catch_dispatch(&backend, &header, &frame.payload);
                let outcome = run_dispatch(outcome, &rid);
                let (should_exit, exit_code) = (outcome.should_exit, outcome.exit_code);
                write_response(&writer, &outcome.header, &outcome.payload);
                if should_exit { std::process::exit(exit_code.max(0)); }
            });
            continue;
        }

        let backend = selected.unwrap_or_else(|| default_backend(forced_mock, &mock, &real));
        let outcome = run_dispatch(catch_dispatch(&backend, &header, &frame.payload), &request_id);
        let (should_exit, exit_code) = (outcome.should_exit, outcome.exit_code);
        write_response(&stdout_writer, &outcome.header, &outcome.payload);
        if should_exit {
            std::process::exit(exit_code.max(0));
        }
    }
    std::process::exit(0);
}

fn default_backend(forced_mock: bool, mock: &MockPortraitEngine, real: &Arc<RealPortraitEngine>) -> Backend {
    if forced_mock { Backend::Mock(mock.clone()) } else { Backend::Real(real.clone()) }
}

type AnyOutcome = Option<BackendOutcome>;

enum BackendOutcome {
    Mock(mock_engine::DispatchOutcome),
    Real(engine::DispatchOutcome),
}

struct FlatOutcome {
    header: Value,
    payload: Vec<u8>,
    should_exit: bool,
    exit_code: i32,
}

fn catch_dispatch(backend: &Backend, header: &Value, payload: &[u8]) -> AnyOutcome {
    catch_unwind(AssertUnwindSafe(|| match backend {
        Backend::Mock(m) => BackendOutcome::Mock(m.dispatch(header, payload)),
        Backend::Real(r) => BackendOutcome::Real(r.dispatch(header, payload)),
    })).ok()
}

fn run_dispatch(outcome: AnyOutcome, request_id: &str) -> FlatOutcome {
    match outcome {
        Some(BackendOutcome::Mock(o)) => FlatOutcome { header: o.header, payload: o.payload, should_exit: o.should_exit, exit_code: o.exit_code },
        Some(BackendOutcome::Real(o)) => FlatOutcome { header: o.header, payload: o.payload, should_exit: o.should_exit, exit_code: o.exit_code },
        _ => FlatOutcome {
            header: err_response(request_id, ErrorCode::InternalError, "Engine dispatch panicked", None),
            payload: Vec::new(), should_exit: false, exit_code: 0,
        },
    }
}

fn write_response(writer: &Arc<Mutex<std::io::Stdout>>, header: &Value, payload: &[u8]) {
    let mut g = writer.lock().unwrap_or_else(|e| e.into_inner());
    if let Err(e) = write_frame(&mut *g, header, payload).and_then(|_| g.flush()) {
        eprintln!("[portrait-engine] failed to write response frame: {e}");
        std::process::exit(1);
    }
}
