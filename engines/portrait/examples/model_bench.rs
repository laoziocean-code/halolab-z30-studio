//! Standalone per-model ORT DirectML vs CPU benchmark (first vs warm + VRAM peak).
#[path = "../src/imageio.rs"]
mod imageio;
#[path = "../src/jpeg_enc.rs"]
mod jpeg_enc;
#[path = "../src/sha256.rs"]
mod sha256;
#[path = "../src/ort.rs"]
mod ort;

use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

fn vram_used_mb() -> u64 {
    Command::new("nvidia-smi")
        .args(["--query-gpu=memory.used", "--format=csv,noheader,nounits"])
        .output()
        .ok()
        .and_then(|o| String::from_utf8_lossy(&o.stdout).trim().parse::<u64>().ok())
        .unwrap_or(0)
}

struct VramSampler {
    stop: Arc<AtomicBool>,
    peak: Arc<AtomicU64>,
    handle: Option<std::thread::JoinHandle<()>>,
}

impl VramSampler {
    fn start() -> Self {
        let stop = Arc::new(AtomicBool::new(false));
        let peak = Arc::new(AtomicU64::new(vram_used_mb()));
        let s2 = stop.clone();
        let p2 = peak.clone();
        let handle = std::thread::spawn(move || {
            while !s2.load(Ordering::Relaxed) {
                p2.fetch_max(vram_used_mb(), Ordering::Relaxed);
                std::thread::sleep(Duration::from_millis(40));
            }
        });
        Self { stop, peak, handle: Some(handle) }
    }
    fn finish(mut self) -> u64 {
        self.stop.store(true, Ordering::Relaxed);
        if let Some(h) = self.handle.take() { let _ = h.join(); }
        self.peak.load(Ordering::Relaxed)
    }
}

fn nchw_rgb01(img: &image::RgbImage, w: u32, h: u32) -> Vec<f32> {
    let r = image::imageops::resize(img, w, h, image::imageops::FilterType::Lanczos3);
    let n = (w * h) as usize;
    let mut out = vec![0f32; n * 3];
    for (i, px) in r.as_raw().chunks_exact(3).enumerate() {
        out[i] = px[0] as f32 / 255.0;
        out[n + i] = px[1] as f32 / 255.0;
        out[2 * n + i] = px[2] as f32 / 255.0;
    }
    out
}

fn nhwc_rgb01(img: &image::RgbImage, w: u32, h: u32) -> Vec<f32> {
    let r = image::imageops::resize(img, w, h, image::imageops::FilterType::Lanczos3);
    let mut out = Vec::with_capacity((w * h * 3) as usize);
    for px in r.as_raw().chunks_exact(3) {
        out.push(px[0] as f32 / 255.0);
        out.push(px[1] as f32 / 255.0);
        out.push(px[2] as f32 / 255.0);
    }
    out
}

fn letterbox_bgr(img: &image::RgbImage, edge: u32) -> Vec<f32> {
    let sc = edge as f32 / img.width().max(img.height()) as f32;
    let nw = ((img.width() as f32 * sc).round() as u32).max(1);
    let nh = ((img.height() as f32 * sc).round() as u32).max(1);
    let r = image::imageops::resize(img, nw, nh, image::imageops::FilterType::Lanczos3);
    let mut c = image::RgbImage::from_pixel(edge, edge, image::Rgb([0, 0, 0]));
    image::imageops::overlay(&mut c, &r, ((edge - nw) / 2) as i64, ((edge - nh) / 2) as i64);
    let n = (edge * edge) as usize;
    let mut out = vec![0f32; n * 3];
    for (i, px) in c.as_raw().chunks_exact(3).enumerate() {
        out[i] = px[2] as f32;
        out[n + i] = px[1] as f32;
        out[2 * n + i] = px[0] as f32;
    }
    out
}

fn bench_one(path: &Path, device: &str, data: &[f32], dims: &[i64]) -> String {
    let t_open = Instant::now();
    let m = match ort::OrtModel::open(path, device) {
        Ok(m) => m,
        Err(e) => return format!("{{\"error\":{:?}}}", e),
    };
    let open_ms = t_open.elapsed().as_secs_f64() * 1000.0;
    let t_first = Instant::now();
    let r1 = m.run(data, dims);
    let first_ms = t_first.elapsed().as_secs_f64() * 1000.0;
    if let Err(e) = r1 {
        return format!("{{\"device\":\"{}\",\"openMs\":{:.1},\"error\":{:?}}}", m.device(), open_ms, e);
    }
    let mut warm = Vec::new();
    for _ in 0..5 {
        let t = Instant::now();
        let _ = m.run(data, dims);
        warm.push(t.elapsed().as_secs_f64() * 1000.0);
    }
    warm.sort_by(|a, b| a.partial_cmp(b).unwrap());
    format!("{{\"device\":\"{}\",\"openMs\":{:.1},\"firstRunMs\":{:.1},\"warmMedianMs\":{:.1},\"warmMinMs\":{:.1}}}", m.device(), open_ms, first_ms, warm[2], warm[0])
}

fn main() {
    let models = PathBuf::from(r"E:\HaloLabModels\portrait");
    let mut args = std::env::args().skip(1);
    let mut src = r"C:\Users\laoziocean\orca\workspaces\orca\halolab-z30-studio\app\assets\presets\samples\sample_02_portrait.jpg".to_string();
    let mut dev = "directml".to_string();
    if let Some(a) = args.next() { if !a.is_empty() { src = a; } }
    if let Some(a) = args.next() { dev = a; }

    let (img, _) = imageio::import_image(Path::new(&src)).expect("decode input");
    let _rt = ort::OrtRuntime::init(Path::new("")).expect("ort init");
    let sampler = VramSampler::start();
    std::thread::sleep(Duration::from_millis(200));
    let y = bench_one(&models.join("face_detection_yunet_2023mar.onnx"), &dev, &letterbox_bgr(&img, 640), &[1, 3, 640, 640]);
    let s = bench_one(&models.join("selfie_multiclass_256x256.onnx"), &dev, &nhwc_rgb01(&img, 256, 256), &[1, 256, 256, 3]);
    let b = bench_one(&models.join("BiRefNet_lite_fp16.onnx"), &dev, &nchw_rgb01(&img, 1024, 1024), &[1, 3, 1024, 1024]);
    let peak = sampler.finish();
    println!("{{\"deviceArg\":\"{}\",\"vramPeakMb\":{},\"yunet\":{},\"selfie\":{},\"birefnet\":{}}}", dev, peak, y, s, b);
}
