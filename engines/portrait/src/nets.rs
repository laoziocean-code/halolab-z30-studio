//! Inference layer: YuNet face detection, selfie_multiclass face parsing,
//! BiRefNet_lite subject matting, OCEC-S eye-state, plus a per-source-sha
//! detection cache so repeated edits never re-run detection.

use std::fs;
use std::path::{Path, PathBuf};
use std::sync::Arc;

use image::{imageops::FilterType, Rgb, RgbImage};

use crate::imageio;
use crate::ort::{OrtModel, OrtRuntime, OrtOutputs};

pub const DETECT_CACHE_VERSION: u32 = 1;
pub const DETECT_CACHE_MAGIC: &[u8] = b"HLD1";

#[derive(Debug, Clone, Copy)]
pub struct KeyPoint {
    pub x: f32,
    pub y: f32,
}

#[derive(Debug, Clone)]
pub struct FaceBox {
    pub x: f32,
    pub y: f32,
    pub w: f32,
    pub h: f32,
    pub score: f32,
    pub kps: [KeyPoint; 5], // right eye, left eye, nose, right mouth, left mouth
}

#[derive(Debug, Clone)]
pub struct SelfieMasks {
    pub w: u32,
    pub h: u32,
    /// class scores per pixel: [6][h][w] (background, hair, body skin, face skin, clothes, other)
    pub scores: Vec<f32>,
}

#[derive(Debug, Clone)]
pub struct Detection {
    pub src_w: u32,
    pub src_h: u32,
    pub faces: Vec<FaceBox>,
    pub selfie: Option<SelfieMasks>,
    pub birefnet: Option<RgbImage>, // 8-bit alpha mask at 1024-maxEdge
    pub eye_states: Vec<f32>,       // per face: open prob (mean of eyes, -1 if unavailable)
}

fn sigmoid(v: f32) -> f32 {
    1.0 / (1.0 + (-v).exp())
}

fn resize_rgb(img: &RgbImage, w: u32, h: u32) -> RgbImage {
    if img.width() == w && img.height() == h {
        return img.clone();
    }
    image::imageops::resize(img, w, h, FilterType::Lanczos3)
}

fn to_nchw_rgb01(img: &RgbImage) -> Vec<f32> {
    let mut buf = vec![0f32; img.width() as usize * img.height() as usize * 3];
    for (y, row) in buf.chunks_exact_mut(img.width() as usize * 3).enumerate() {
        for (x, px) in row.chunks_exact_mut(3).enumerate() {
            let p = img.get_pixel(x as u32, y as u32);
            px[0] = p[0] as f32 / 255.0;
            px[1] = p[1] as f32 / 255.0;
            px[2] = p[2] as f32 / 255.0;
        }
    }
    // HWC -> CHW
    let w = img.width() as usize;
    let h = img.height() as usize;
    let mut chw = vec![0f32; w * h * 3];
    for c in 0..3 {
        for y in 0..h {
            for x in 0..w {
                chw[c * w * h + y * w + x] = buf[(y * w + x) * 3 + c];
            }
        }
    }
    chw
}

fn to_nhwc_rgb01(img: &RgbImage) -> Vec<f32> {
    let mut buf = Vec::with_capacity(img.width() as usize * img.height() as usize * 3);
    for px in img.as_raw().chunks_exact(3) {
        buf.push(px[0] as f32 / 255.0);
        buf.push(px[1] as f32 / 255.0);
        buf.push(px[2] as f32 / 255.0);
    }
    buf
}

fn to_nchw_bgr255(img: &RgbImage) -> Vec<f32> {
    let w = img.width() as usize;
    let h = img.height() as usize;
    let mut chw = vec![0f32; w * h * 3];
    for y in 0..h {
        for x in 0..w {
            let p = img.get_pixel(x as u32, y as u32);
            // BGR order
            chw[0 * w * h + y * w + x] = p[2] as f32;
            chw[1 * w * h + y * w + x] = p[1] as f32;
            chw[2 * w * h + y * w + x] = p[0] as f32;
        }
    }
    chw
}

fn find_output<'a>(outs: &'a [OrtOutputs], base: &str) -> Option<&'a OrtOutputs> {
    outs.iter()
        .find(|o| o.name == base || o.name.ends_with(&format!("_{base}")))
        .or_else(|| outs.iter().find(|o| o.name.contains(base)))
}

fn out_f32<'a>(outs: &'a [OrtOutputs], base: &str) -> Option<&'a Vec<f32>> {
    find_output(outs, base).map(|o| &o.data)
}

// ── YuNet face detection ────────────────────────────────────────────────────

pub struct YunetInput {
    pub scale: f32,
    pub new_w: u32,
    pub new_h: u32,
    pub pad_x: f32,
    pub pad_y: f32,
}

pub fn yunet_letterbox(img: &RgbImage, edge: u32) -> (Vec<f32>, YunetInput) {
    let long = img.width().max(img.height()) as f32;
    let scale = edge as f32 / long;
    let new_w = (img.width() as f32 * scale).round() as u32;
    let new_h = (img.height() as f32 * scale).round() as u32;
    let pad_x = (edge - new_w) as f32 / 2.0;
    let pad_y = (edge - new_h) as f32 / 2.0;
    let resized = resize_rgb(img, new_w.max(1), new_h.max(1));
    let mut canvas = RgbImage::new(edge, edge);
    for y in 0..resized.height() {
        for x in 0..resized.width() {
            let px = *resized.get_pixel(x, y);
            canvas.put_pixel(
                (pad_x as u32 + x).min(edge - 1),
                (pad_y as u32 + y).min(edge - 1),
                px,
            );
        }
    }
    let chw = to_nchw_bgr255(&canvas);
    (chw, YunetInput { scale, new_w, new_h, pad_x, pad_y })
}

pub fn yunet_decode(img: &RgbImage, model: &OrtModel, score_thresh: f32) -> Result<Vec<FaceBox>, String> {
    const EDGE: u32 = 640;
    let (chw, lb) = yunet_letterbox(img, EDGE);
    let dims = [1i64, 3, EDGE as i64, EDGE as i64];
    let outs = model.run(&chw, &dims)?;

    let mut boxes: Vec<(f32, [f32; 4], [[f32; 2]; 5])> = Vec::new();
    let empty: Vec<f32> = Vec::new();
    for stride in [8u32, 16, 32] {
        let g = (EDGE / stride) as usize;
        let cls_name = format!("cls_{stride}");
        let obj_name = format!("obj_{stride}");
        let bbox_name = format!("bbox_{stride}");
        let kps_name = format!("kps_{stride}");
        let cls = out_f32(&outs, &cls_name).unwrap_or(&empty);
        let obj = out_f32(&outs, &obj_name).unwrap_or(&empty);
        let bbox = out_f32(&outs, &bbox_name).unwrap_or(&empty);
        let kps = out_f32(&outs, &kps_name).unwrap_or(&empty);
        if cls.len() < g * g || obj.len() < g * g || bbox.len() < g * g * 4 || kps.len() < g * g * 10 {
            continue;
        }
        for gy in 0..g {
            for gx in 0..g {
                let idx = gy * g + gx;
                // OpenCV Zoo YuNet export already applies sigmoid to cls/obj.
                let score = (cls[idx].clamp(0.0, 1.0) * obj[idx].clamp(0.0, 1.0)).sqrt();
                if score < score_thresh {
                    continue;
                }
                let b = &bbox[idx * 4..idx * 4 + 4];
                let k = &kps[idx * 10..idx * 10 + 10];
                let cx = (gx as f32 + b[0]) * stride as f32;
                let cy = (gy as f32 + b[1]) * stride as f32;
                let bw = b[2].clamp(-5.0, 5.0).exp() * stride as f32;
                let bh = b[3].clamp(-5.0, 5.0).exp() * stride as f32;
                let mut pts = [[0f32; 2]; 5];
                for p in 0..5 {
                    pts[p][0] = (gx as f32 + k[p * 2]) * stride as f32;
                    pts[p][1] = (gy as f32 + k[p * 2 + 1]) * stride as f32;
                }
                boxes.push((score, [cx, cy, bw, bh], pts));
            }
        }
    }

    // NMS (IoU 0.3), then map letterbox coords back to source coords.
    boxes.sort_by(|a, b| b.0.partial_cmp(&a.0).unwrap_or(std::cmp::Ordering::Equal));
    let mut kept: Vec<(f32, [f32; 4], [[f32; 2]; 5])> = Vec::new();
    for cand in boxes.iter() {
        let mut dominated = false;
        for k in kept.iter() {
            if iou(cand.1, k.1) > 0.3 {
                dominated = true;
                break;
            }
        }
        if !dominated {
            kept.push(cand.clone());
            if kept.len() >= 20 {
                break;
            }
        }
    }

    let mut faces = Vec::new();
    for (score, [cx, cy, bw, bh], pts) in kept {
        let map_x = |v: f32| -> f32 { (v - lb.pad_x) / lb.scale };
        let map_y = |v: f32| -> f32 { (v - lb.pad_y) / lb.scale };
        faces.push(FaceBox {
            x: map_x(cx - bw / 2.0),
            y: map_y(cy - bh / 2.0),
            w: bw / lb.scale,
            h: bh / lb.scale,
            score,
            kps: [
                KeyPoint { x: map_x(pts[0][0]), y: map_y(pts[0][1]) },
                KeyPoint { x: map_x(pts[1][0]), y: map_y(pts[1][1]) },
                KeyPoint { x: map_x(pts[2][0]), y: map_y(pts[2][1]) },
                KeyPoint { x: map_x(pts[3][0]), y: map_y(pts[3][1]) },
                KeyPoint { x: map_x(pts[4][0]), y: map_y(pts[4][1]) },
            ],
        });
    }
    Ok(faces)
}

fn iou(a: [f32; 4], b: [f32; 4]) -> f32 {
    // a/b are [cx, cy, w, h]
    let ax1 = a[0] - a[2] / 2.0;
    let ay1 = a[1] - a[3] / 2.0;
    let bx1 = b[0] - b[2] / 2.0;
    let by1 = b[1] - b[3] / 2.0;
    let ax2 = ax1 + a[2];
    let ay2 = ay1 + a[3];
    let bx2 = bx1 + b[2];
    let by2 = by1 + b[3];
    let ix1 = ax1.max(bx1);
    let iy1 = ay1.max(by1);
    let ix2 = ax2.min(bx2);
    let iy2 = ay2.min(by2);
    let iw = (ix2 - ix1).max(0.0);
    let ih = (iy2 - iy1).max(0.0);
    let inter = iw * ih;
    let area_a = a[2] * a[3];
    let area_b = b[2] * b[3];
    inter / (area_a + area_b - inter).max(1e-6)
}

// ── selfie_multiclass face parsing ────────────────────────────────────────────

pub fn selfie_parse(img: &RgbImage, model: &OrtModel) -> Result<SelfieMasks, String> {
    const EDGE: u32 = 256;
    const CLASSES: usize = 6;
    let resized = resize_rgb(img, EDGE, EDGE);
    // selfie_multiclass_256x256.onnx expects NHWC [1,256,256,3] RGB [0,1].
    let nhwc = to_nhwc_rgb01(&resized);
    let dims = [1i64, EDGE as i64, EDGE as i64, 3i64];
    let outs = model.run(&nhwc, &dims)?;
    let out = outs.iter()
        .find(|o| o.name.contains("Identity"))
        .or_else(|| outs.iter().find(|o| o.name.contains("output") || o.name.contains("logits")))
        .or_else(|| outs.first())
        .ok_or_else(|| "selfie model output not found".to_string())?;
    let logits = &out.data;
    let pixels = (EDGE as usize) * (EDGE as usize);
    if logits.len() < pixels * CLASSES {
        return Err(format!("selfie logits too small: {} < {}", logits.len(), pixels * CLASSES));
    }
    let nhwc_out = !(out.dims.len() == 4 && out.dims[1] == CLASSES as i64);
    let mut scores = vec![0f32; CLASSES * pixels];
    for p in 0..pixels {
        let mut mx = f32::MIN;
        for c in 0..CLASSES {
            let idx = if nhwc_out { p * CLASSES + c } else { c * pixels + p };
            if logits[idx] > mx { mx = logits[idx]; }
        }
        let mut sum = 0f32;
        let mut probs = [0f32; CLASSES];
        for c in 0..CLASSES {
            let idx = if nhwc_out { p * CLASSES + c } else { c * pixels + p };
            probs[c] = (logits[idx] - mx).exp();
            sum += probs[c];
        }
        for c in 0..CLASSES {
            scores[c * pixels + p] = probs[c] / sum.max(1e-12);
        }
    }
    Ok(SelfieMasks { w: EDGE, h: EDGE, scores })
}

// ── BiRefNet_lite subject matting ───────────────────────────────────────────

pub fn birefnet_alpha(img: &RgbImage, model: &OrtModel, max_edge: u32) -> Result<RgbImage, String> {
    // BiRefNet_lite ONNX has static input [1,3,1024,1024] (float32 NCHW).
    let mut w = max_edge.min(1024).max(32);
    let mut h = w;
    if model.input_dims.len() == 4 {
        if model.input_dims[2] > 0 { h = model.input_dims[2] as u32; }
        if model.input_dims[3] > 0 { w = model.input_dims[3] as u32; }
    }
    let resized = resize_rgb(img, w, h);
    let chw = to_nchw_rgb01(&resized);
    let dims = [1i64, 3, h as i64, w as i64];
    let outs = model.run(&chw, &dims)?;
    let logits = out_f32(&outs, "output_image")
        .or_else(|| out_f32(&outs, "output"))
        .or_else(|| outs.first().map(|o| &o.data))
        .ok_or_else(|| "birefnet output not found".to_string())?;
    let total = (w as usize) * (h as usize);
    if logits.len() < total {
        return Err("birefnet output size mismatch".to_string());
    }
    let mut mask = RgbImage::new(w, h);
    for i in 0..total {
        let v = logits[i];
        let a = if (0.0..=1.0).contains(&v) { v } else { sigmoid(v) };
        let a8 = (a.clamp(0.0, 1.0) * 255.0).round() as u8;
        mask.put_pixel(i as u32 % w, i as u32 / w, image::Rgb([a8, a8, a8]));
    }
    Ok(mask)
}

// ── OCEC-S eye state ────────────────────────────────────────────────────────

pub fn ocec_eye_state(eye_img: &RgbImage, model: &OrtModel) -> Result<f32, String> {
    const W: u32 = 40;
    const H: u32 = 24;
    let resized = resize_rgb(eye_img, W, H);
    let chw = to_nchw_rgb01(&resized);
    let dims = [1i64, 3, H as i64, W as i64];
    let outs = model.run(&chw, &dims)?;
    let p = out_f32(&outs, "prob_open")
        .or_else(|| out_f32(&outs, "output"))
        .ok_or_else(|| "ocec output not found".to_string())?;
    Ok(p.first().copied().unwrap_or(0.5))
}

// ── detection cache ─────────────────────────────────────────────────────────

pub struct ModelBundleInner {
    pub runtime: OrtRuntime,
    pub yunet: OrtModel,
    pub selfie: OrtModel,
    pub birefnet: OrtModel,
    pub ocec: Option<OrtModel>,
}

/// Arc-shared bundle so GPU->CPU fallback can swap models while a session
/// borrow is alive without double-releasing ORT sessions.
pub struct ModelBundle(Arc<ModelBundleInner>);

impl Clone for ModelBundle {
    fn clone(&self) -> Self {
        ModelBundle(self.0.clone())
    }
}

impl std::ops::Deref for ModelBundle {
    type Target = ModelBundleInner;
    fn deref(&self) -> &Self::Target {
        &self.0
    }
}

impl ModelBundle {
    pub fn open(models_dir: &Path, device: &str) -> Result<Self, String> {
        let runtime = OrtRuntime::init(&PathBuf::new())?;
        let open = |id: &str| -> Result<OrtModel, String> {
            let path = models_dir.join(id);
            OrtModel::open(&path, device)
                .map_err(|e| format!("open model {}: {e}", path.display()))
        };
        let yunet = open("face_detection_yunet_2023mar.onnx")?;
        let selfie = open("selfie_multiclass_256x256.onnx")?;
        let birefnet = open("BiRefNet_lite_fp16.onnx")?;
        let ocec = open("ocec_s.onnx").ok();
        Ok(ModelBundle(Arc::new(ModelBundleInner { runtime, yunet, selfie, birefnet, ocec })))
    }
}

pub fn run_detection(
    bundle: &ModelBundle,
    rgb: &RgbImage,
    score_thresh: f32,
    use_eye_state: bool,
) -> Result<Detection, String> {
    let src_w = rgb.width();
    let src_h = rgb.height();
    let mut faces = yunet_decode(rgb, &bundle.yunet, score_thresh)?;

    // Keep largest face first before computing per-face eye states so indices align.
    faces.sort_by(|a, b| (b.w * b.h).partial_cmp(&(a.w * a.h)).unwrap_or(std::cmp::Ordering::Equal));

    // Propagate errors so DirectML OOM can trigger the engine's CPU fallback.
    let selfie = Some(selfie_parse(rgb, &bundle.selfie)?);
    let birefnet = Some(birefnet_alpha(rgb, &bundle.birefnet, 1024)?);

    // Eye-state per face (optional model; failure is non-fatal).
    let mut eye_states = Vec::with_capacity(faces.len());
    if use_eye_state {
        if let Some(ocec) = &bundle.ocec {
            for f in faces.iter() {
                let mut probs = Vec::new();
                for eye in [f.kps[0], f.kps[1]] {
                    let ew = f.w * 0.25;
                    let eh = f.h * 0.14;
                    let cx = (eye.x - ew / 2.0).max(0.0) as u32;
                    let cy = (eye.y - eh / 2.0).max(0.0) as u32;
                    let ex2 = ((eye.x + ew / 2.0) as u32).min(src_w - 1);
                    let ey2 = ((eye.y + eh / 2.0) as u32).min(src_h - 1);
                    if ex2 <= cx || ey2 <= cy {
                        probs.push(0.5);
                        continue;
                    }
                    let crop = RgbImage::from_fn(ex2 - cx, ey2 - cy, |x, y| {
                        *rgb.get_pixel(cx + x, cy + y)
                    });
                    match ocec_eye_state(&crop, ocec) {
                        Ok(p) => probs.push(p),
                        Err(_) => probs.push(0.5),
                    }
                }
                eye_states.push(probs.iter().sum::<f32>() / probs.len().max(1) as f32);
            }
        } else {
            eye_states = vec![0.5; faces.len()];
        }
    } else {
        eye_states = vec![-1.0; faces.len()];
    }

    Ok(Detection { src_w, src_h, faces, selfie, birefnet, eye_states })
}

pub fn detection_cache_path(cache_dir: &Path, sha256: &str) -> PathBuf {
    cache_dir.join(format!("{sha256}.detect"))
}

pub fn save_detection(path: &Path, det: &Detection) -> Result<(), String> {
    let mut buf: Vec<u8> = Vec::new();
    buf.extend_from_slice(DETECT_CACHE_MAGIC);
    buf.extend_from_slice(&DETECT_CACHE_VERSION.to_le_bytes());
    buf.extend_from_slice(&det.src_w.to_le_bytes());
    buf.extend_from_slice(&det.src_h.to_le_bytes());
    buf.extend_from_slice(&(det.faces.len() as u32).to_le_bytes());
    for f in &det.faces {
        buf.extend_from_slice(&f.score.to_le_bytes());
        buf.extend_from_slice(&f.x.to_le_bytes());
        buf.extend_from_slice(&f.y.to_le_bytes());
        buf.extend_from_slice(&f.w.to_le_bytes());
        buf.extend_from_slice(&f.h.to_le_bytes());
        for k in &f.kps {
            buf.extend_from_slice(&k.x.to_le_bytes());
            buf.extend_from_slice(&k.y.to_le_bytes());
        }
    }
    if let Some(s) = &det.selfie {
        buf.push(1);
        buf.extend_from_slice(&s.w.to_le_bytes());
        buf.extend_from_slice(&s.h.to_le_bytes());
        for v in &s.scores {
            buf.extend_from_slice(&v.to_le_bytes());
        }
    } else {
        buf.push(0);
    }
    if let Some(b) = &det.birefnet {
        buf.push(1);
        buf.extend_from_slice(&b.width().to_le_bytes());
        buf.extend_from_slice(&b.height().to_le_bytes());
        buf.extend_from_slice(b.as_raw());
    } else {
        buf.push(0);
    }
    buf.extend_from_slice(&(det.eye_states.len() as u32).to_le_bytes());
    for es in &det.eye_states {
        buf.extend_from_slice(&es.to_le_bytes());
    }
    fs::write(path, &buf).map_err(|e| format!("write detection cache: {e}"))
}

fn bytemuck_cast(bytes: &[f32]) -> Vec<u8> {
    // Safe f32 -> byte copy without bytemuck dependency.
    let mut out = Vec::with_capacity(bytes.len() * 4);
    for v in bytes {
        out.extend_from_slice(&v.to_le_bytes());
    }
    out
}

pub fn load_detection(path: &Path) -> Option<Detection> {
    let buf = fs::read(path).ok()?;
    if buf.len() < 4 + 4 + 4 + 4 || &buf[0..4] != DETECT_CACHE_MAGIC {
        return None;
    }
    let mut off = 4 + 4;
    let src_w = u32::from_le_bytes(buf[off..off + 4].try_into().ok()?);
    off += 4;
    let src_h = u32::from_le_bytes(buf[off..off + 4].try_into().ok()?);
    off += 4;
    let n_faces = u32::from_le_bytes(buf[off..off + 4].try_into().ok()?) as usize;
    off += 4;
    let mut faces = Vec::with_capacity(n_faces);
    for _ in 0..n_faces {
        if off + 60 > buf.len() {
            return None;
        }
        let score = f32::from_le_bytes(buf[off..off + 4].try_into().ok()?);
        off += 4;
        let x = f32::from_le_bytes(buf[off..off + 4].try_into().ok()?);
        off += 4;
        let y = f32::from_le_bytes(buf[off..off + 4].try_into().ok()?);
        off += 4;
        let w = f32::from_le_bytes(buf[off..off + 4].try_into().ok()?);
        off += 4;
        let h = f32::from_le_bytes(buf[off..off + 4].try_into().ok()?);
        off += 4;
        let mut kps = [KeyPoint { x: 0.0, y: 0.0 }; 5];
        for k in kps.iter_mut() {
            k.x = f32::from_le_bytes(buf[off..off + 4].try_into().ok()?);
            off += 4;
            k.y = f32::from_le_bytes(buf[off..off + 4].try_into().ok()?);
            off += 4;
        }
        faces.push(FaceBox { x, y, w, h, score, kps });
    }
    let mut det = Detection { src_w, src_h, faces, selfie: None, birefnet: None, eye_states: Vec::new() };
    if off < buf.len() {
        let has_selfie = buf[off];
        off += 1;
        if has_selfie == 1 {
            if off + 8 > buf.len() { return None; }
            let w = u32::from_le_bytes(buf[off..off + 4].try_into().ok()?);
            off += 4;
            let h = u32::from_le_bytes(buf[off..off + 4].try_into().ok()?);
            off += 4;
            if w == 0 || h == 0 || w > 4096 || h > 4096 { return None; }
            let count = (w as usize) * (h as usize) * 6;
            if off + count * 4 <= buf.len() {
                let mut scores = Vec::with_capacity(count);
                for _ in 0..count {
                    scores.push(f32::from_le_bytes(buf[off..off + 4].try_into().ok()?));
                    off += 4;
                }
                det.selfie = Some(SelfieMasks { w, h, scores });
            } else { return None; }
        }
        if off < buf.len() && buf[off] == 1 {
            off += 1;
            if off + 8 > buf.len() { return None; }
            let w = u32::from_le_bytes(buf[off..off + 4].try_into().ok()?);
            off += 4;
            let h = u32::from_le_bytes(buf[off..off + 4].try_into().ok()?);
            off += 4;
            if w == 0 || h == 0 || w > 4096 || h > 4096 { return None; }
            off += 4;
            let count = (w as usize) * (h as usize) * 3;
            if off + count <= buf.len() {
                let mut raw = vec![0u8; count];
                raw.copy_from_slice(&buf[off..off + count]);
                det.birefnet = Some(RgbImage::from_raw(w, h, raw).unwrap_or_else(|| RgbImage::new(w, h)));
            }
        }
        if off + 4 <= buf.len() {
            let n_eye = u32::from_le_bytes(buf[off..off + 4].try_into().ok()?) as usize;
            off += 4;
            let mut eye_states = Vec::with_capacity(n_eye);
            for _ in 0..n_eye {
                if off + 4 > buf.len() {
                    break;
                }
                eye_states.push(f32::from_le_bytes(buf[off..off + 4].try_into().ok()?));
                off += 4;
            }
            det.eye_states = eye_states;
        }
    }
    Some(det)
}

pub fn model_manifest_path(models_dir: &Path) -> PathBuf {
    models_dir.join("manifest.json")
}

pub fn sha256_of_file(path: &Path) -> String {
    crate::sha256::sha256_file_hex(path).unwrap_or_default()
}
