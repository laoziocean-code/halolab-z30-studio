//! Local ROI inpainting (LaMa, lazy-loaded) and classic source-offset Patch cloning.
//! Clean-room implementation: all model inference is restricted to local square
//! ROIs resized to 512x512, and pixels outside the soft feather footprint are
//! copied bit-exact from the source (max_abs_diff == 0).
//! LaMa defaults to CPU (`usedDevice: "cpu"`) because ORT DirectML 1.24.4 fails on
//! LaMa `MatMul_5` (HRESULT 0x80070057) and otherwise pays a failed-GPU-session cost
//! before CPU fallback. Set `HALOLAB_PORTRAIT_FORCE_LAMA_DML=1` to probe a newer ORT.
//! Other portrait models (YuNet/OCEC/Selfie/BiRefNet/478) keep DirectML defaults.

use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::Instant;

use crate::dsp::{self, Stroke, StrokePoint};
use crate::imageio::{self, Rgb16Image};
use crate::ort::{OrtModel, OrtRuntime};

pub const LAMA_MODEL_ID: &str = "lama_inpaint";
pub const LAMA_FILENAME: &str = "lama_fp32.onnx";
pub const ROI_EDGE: usize = 512;
const MAX_STROKES_PER_RUN: usize = 64;

#[derive(Debug, Clone)]
pub struct LamaRunStats {
    pub model_load_ms: u64,
    pub infer_ms: u64,
    pub roi_count: usize,
    pub outside_mask_max_abs_diff: u16,
    pub used_device: String,
    pub fell_back_to_cpu: bool,
    pub session_cached: bool,
    pub footprint: Vec<u8>,
}

struct CachedLama {
    model: Arc<OrtModel>,
    device: String,
    load_ms: u64,
}

/// Lazy LaMa holder: zero ORT session is opened until Remove actually runs.
pub struct LamaEngine {
    inner: Mutex<Option<CachedLama>>,
    models_dir: Mutex<PathBuf>,
    force_cpu: std::sync::atomic::AtomicBool,
}

impl LamaEngine {
    pub fn new(models_dir: PathBuf) -> Self {
        Self { inner: Mutex::new(None), models_dir: Mutex::new(models_dir), force_cpu: std::sync::atomic::AtomicBool::new(false) }
    }

    pub fn set_models_dir(&self, dir: PathBuf) {
        let mut cur = self.models_dir.lock().unwrap();
        if *cur != dir {
            *cur = dir;
            self.force_cpu.store(false, std::sync::atomic::Ordering::SeqCst);
            self.release();
        }
    }

    pub fn release(&self) {
        *self.inner.lock().unwrap() = None;
    }

    pub fn models_dir(&self) -> PathBuf { self.models_dir.lock().unwrap().clone() }

    pub fn model_path(&self) -> PathBuf { self.models_dir().join(LAMA_FILENAME) }

    pub fn is_loaded(&self) -> bool { self.inner.lock().unwrap().is_some() }

    fn open_model(&self, device: &str) -> Result<CachedLama, String> {
        let path = self.model_path();
        if !path.is_file() {
            return Err(format!("MODEL_MISSING: LaMa ONNX not found at {}", path.display()));
        }
        let t0 = Instant::now();
        let _rt = OrtRuntime::init(Path::new(""))?;
        let m = OrtModel::open(&path, device)?;
        let actual_device = m.used_device.clone();
        Ok(CachedLama { model: Arc::new(m), device: actual_device, load_ms: t0.elapsed().as_millis() as u64 })
    }

    fn run_roi(
        &self,
        prefer_device: &str,
        image_chw: &[f32],
        mask_chw: &[f32],
        dims: &[i64],
    ) -> Result<(Vec<f32>, String, u64, u64, bool), String> {
        let force_cpu = std::env::var("HALOLAB_PORTRAIT_REMOVE_CPU").map(|v| v == "1").unwrap_or(false)
            || self.force_cpu.load(std::sync::atomic::Ordering::SeqCst);
        let force_lama_gpu = std::env::var("HALOLAB_PORTRAIT_FORCE_LAMA_DML").map(|v| v == "1").unwrap_or(false)
            || std::env::var("HALOLAB_PORTRAIT_FORCE_LAMA_GPU").map(|v| v == "1").unwrap_or(false);
        let gpu_dev = if cfg!(target_os = "macos") { "coreml" } else { "directml" };
        let want = if force_cpu || prefer_device == "cpu" || !force_lama_gpu { "cpu" } else { gpu_dev };
        let mut fell_back = false;
        {
            let mut slot = self.inner.lock().unwrap();
            if let Some(c) = slot.as_ref() {
                let cached_dev = if c.device == "directml" || c.device == "coreml" { gpu_dev } else { "cpu" };
                // A cached CPU session can always serve (especially after GPU fallback);
                // a cached GPU session serves unless CPU is explicitly requested.
                let compatible = cached_dev == "cpu" || cached_dev == want;
                if compatible {
                    let t0 = Instant::now();
                    match c.model.run_multi(&[("image", image_chw, dims), ("mask", mask_chw, &[1, 1, ROI_EDGE as i64, ROI_EDGE as i64])]) {
                        Ok(outs) if !outs.is_empty() => {
                            return Ok((outs.into_iter().next().unwrap().data, c.device.clone(), c.load_ms, t0.elapsed().as_millis() as u64, false));
                        }
                        Ok(_) => {
                            if cached_dev == "cpu" { return Err("LaMa returned no output tensor".to_string()); }
                        }
                        Err(e) => {
                            if cached_dev == "cpu" { return Err(format!("LaMa CPU inference failed: {e}")); }
                        }
                    }
                }
            }
            // Drop stale session (or open first session) and run.
            *slot = None;
            let mut cached = match self.open_model(want) {
                Ok(c) => c,
                Err(e) if want != "cpu" => {
                    fell_back = true;
                    self.force_cpu.store(true, std::sync::atomic::Ordering::SeqCst);
                    self.open_model("cpu").map_err(|ce| format!("LaMa open failed on {want} ({e}) and cpu ({ce})"))?
                }
                Err(e) => return Err(e),
            };
            let mut load_ms = cached.load_ms;
            let t0 = Instant::now();
            let first = cached.model.run_multi(&[("image", image_chw, dims), ("mask", mask_chw, &[1, 1, ROI_EDGE as i64, ROI_EDGE as i64])]);
            match first {
                Ok(outs) if !outs.is_empty() => {
                    let dev = cached.device.clone();
                    let infer_ms = t0.elapsed().as_millis() as u64;
                    let data = outs.into_iter().next().unwrap().data;
                    *slot = Some(cached);
                    return Ok((data, dev, load_ms, infer_ms, fell_back));
                }
                _ if want != "cpu" => {
                    // GPU OOM or kernel failure -> reopen on CPU and retry once.
                    fell_back = true;
                    self.force_cpu.store(true, std::sync::atomic::Ordering::SeqCst);
                    drop(slot);
                    *self.inner.lock().unwrap() = None;
                    cached = self.open_model("cpu").map_err(|ce| format!("LaMa CPU fallback open failed: {ce}"))?;
                    load_ms += cached.load_ms;
                    let t1 = Instant::now();
                    let outs = cached.model.run_multi(&[("image", image_chw, dims), ("mask", mask_chw, &[1, 1, ROI_EDGE as i64, ROI_EDGE as i64])])
                        .map_err(|e| format!("LaMa CPU fallback inference failed: {e}"))?;
                    if outs.is_empty() { return Err("LaMa CPU returned no outputs".to_string()); }
                    let infer_ms = t1.elapsed().as_millis() as u64;
                    let data = outs.into_iter().next().unwrap().data;
                    *self.inner.lock().unwrap() = Some(cached);
                    return Ok((data, "cpu".to_string(), load_ms, infer_ms, fell_back));
                }
                Err(e) => return Err(format!("LaMa inference failed: {e}")),
                Ok(_) => return Err("LaMa returned no output tensor".to_string()),
            }
        }
    }

    pub fn remove_strokes(&self, base: &Rgb16Image, strokes: &[Stroke], prefer_device: &str) -> Result<(Rgb16Image, LamaRunStats), String> {
        let add_strokes: Vec<Stroke> = strokes.iter().filter(|s| s.mode != "erase" && !s.points.is_empty()).cloned().collect();
        let erase_strokes: Vec<Stroke> = strokes.iter().filter(|s| s.mode == "erase" && !s.points.is_empty()).cloned().collect();
        if add_strokes.is_empty() {
            return Ok((base.clone(), LamaRunStats {
                model_load_ms: 0, infer_ms: 0, roi_count: 0, outside_mask_max_abs_diff: 0,
                used_device: "cpu".to_string(), fell_back_to_cpu: false, session_cached: self.is_loaded(),
                footprint: vec![0u8; (base.width() as usize) * (base.height() as usize)],
            }));
        }
        let total_load0 = self.is_loaded();
        let mut out = base.clone();
        let mut roi_count = 0usize;
        let mut total_infer_ms = 0u64;
        let mut first_load_ms = 0u64;
        let mut used_device = prefer_device.to_string();
        let mut fell_back = false;
        let mut global_outside_diff: u16 = 0;
        let mut support = vec![0u8; (base.width() as usize) * (base.height() as usize)];

        for stroke in add_strokes.iter().take(MAX_STROKES_PER_RUN) {
            let (mut rx, mut ry, mut rw, mut rh) = stroke_bbox(base.width(), base.height(), stroke);
            let core = local_stroke_mask(stroke, base.width(), base.height(), rx, ry, rw, rh);
            if !core.iter().any(|&v| v >= 0.5) { continue; }
            // Expand context square around the brush footprint (>= 2.2x brush size per side).
            let ctx_side = (((rw.max(rh) as f32) * 2.8) as u32).clamp(96, base.width().min(base.height()).max(1));
            let cx = rx + rw / 2;
            let cy = ry + rh / 2;
            let side = ctx_side.min(base.width()).min(base.height()).max(1);
            rx = cx.saturating_sub(side / 2).min(base.width().saturating_sub(side));
            ry = cy.saturating_sub(side / 2).min(base.height().saturating_sub(side));
            rw = side;
            rh = side;
            let mut roi_alpha = local_stroke_mask(stroke, base.width(), base.height(), rx, ry, rw, rh);
            for es in &erase_strokes {
                let em = local_stroke_mask(es, base.width(), base.height(), rx, ry, rw, rh);
                for (a, &e) in roi_alpha.iter_mut().zip(em.iter()) {
                    if e > 0.0 {
                        *a = (*a * (1.0 - e)).max(0.0);
                    }
                }
            }
            if !roi_alpha.iter().any(|&v| v >= 0.5) { continue; }

            let roi16 = image::imageops::crop_imm(&out, rx, ry, rw, rh).to_image();
            let roi512 = imageio::resize16(&roi16, ROI_EDGE as u32, ROI_EDGE as u32);
            let mask512 = dsp::resize_mask(&roi_alpha, rw as usize, rh as usize, ROI_EDGE, ROI_EDGE);
            let mut image_chw = vec![0f32; 3 * ROI_EDGE * ROI_EDGE];
            for y in 0..ROI_EDGE {
                for x in 0..ROI_EDGE {
                    let p = roi512.get_pixel(x as u32, y as u32).0;
                    let i = y * ROI_EDGE + x;
                    image_chw[i] = p[0] as f32 / 65535.0;
                    image_chw[ROI_EDGE * ROI_EDGE + i] = p[1] as f32 / 65535.0;
                    image_chw[2 * ROI_EDGE * ROI_EDGE + i] = p[2] as f32 / 65535.0;
                }
            }
            // Dilate binary LaMa hole mask slightly to cover stroke halo.
            let mut hole = vec![0f32; ROI_EDGE * ROI_EDGE];
            for i in 0..hole.len() { hole[i] = if mask512[i] >= 0.20 { 1.0 } else { 0.0 }; }
            let mut hole_dil = hole.clone();
            for y in 0..ROI_EDGE as i32 {
                for x in 0..ROI_EDGE as i32 {
                    if hole[(y as usize) * ROI_EDGE + x as usize] < 0.5 { continue; }
                    for dy in -2..=2i32 {
                        for dx in -2..=2i32 {
                            let nx = (x + dx).clamp(0, ROI_EDGE as i32 - 1) as usize;
                            let ny = (y + dy).clamp(0, ROI_EDGE as i32 - 1) as usize;
                            hole_dil[ny * ROI_EDGE + nx] = 1.0;
                        }
                    }
                }
            }
            let (gen, dev, load_ms, infer_ms, fb) = self.run_roi(
                prefer_device, &image_chw, &hole_dil, &[1, 3, ROI_EDGE as i64, ROI_EDGE as i64],
            )?;
            if roi_count == 0 { first_load_ms = if total_load0 { 0 } else { load_ms }; }
            total_infer_ms += infer_ms;
            used_device = dev;
            fell_back = fell_back || fb;

            let mut gen16_raw = vec![0u16; ROI_EDGE * ROI_EDGE * 3];
            let plane = ROI_EDGE * ROI_EDGE;
            for i in 0..plane {
                for c in 0..3 {
                    let v = gen.get(c * plane + i).copied().unwrap_or(0.0);
                    gen16_raw[i * 3 + c] = (v.clamp(0.0, 255.0) * 257.0).round() as u16;
                }
            }
            let gen512 = Rgb16Image::from_raw(ROI_EDGE as u32, ROI_EDGE as u32, gen16_raw).unwrap();
            let gen_native = imageio::resize16(&gen512, rw, rh);

            // Soft feather alpha; exactly 0 outside feather footprint.
            let feather_r = ((rw.min(rh) as f32) * 0.025).max(2.0).round() as usize;
            let mut alpha = smooth_mask(&roi_alpha, rw as usize, rh as usize, feather_r);
            for (a, &raw) in alpha.iter_mut().zip(roi_alpha.iter()) {
                if raw >= 0.80 { *a = 1.0; }
            }
            let out_roi = blend_roi(&roi16, &gen_native, &alpha);
            // Verify pixels with zero blend weight are bit-exact unchanged.
            let mut local_diff: u16 = 0;
            for i in 0..alpha.len() {
                if alpha[i] <= 0.0 {
                    for c in 0..3 {
                        let a = roi16.as_raw()[i * 3 + c];
                        let b = out_roi.as_raw()[i * 3 + c];
                        local_diff = local_diff.max((a as i32 - b as i32).abs() as u16);
                    }
                }
            }
            global_outside_diff = global_outside_diff.max(local_diff);
            image::imageops::replace(&mut out, &out_roi, rx as i64, ry as i64);
            for ly in 0..rh {
                for lx in 0..rw {
                    if alpha[(ly * rw + lx) as usize] > 0.0 {
                        support[((ry + ly) * base.width() + (rx + lx)) as usize] = 1;
                    }
                }
            }
            roi_count += 1;
        }

        let full_w = base.width();
        for i in 0..support.len() {
            if support[i] == 0 {
                for c in 0..3 {
                    let a = base.as_raw()[i * 3 + c];
                    let b = out.as_raw()[i * 3 + c];
                    global_outside_diff = global_outside_diff.max((a as i32 - b as i32).abs() as u16);
                }
            }
        }
        let _ = full_w;
        Ok((out, LamaRunStats {
            model_load_ms: first_load_ms, infer_ms: total_infer_ms, roi_count,
            outside_mask_max_abs_diff: global_outside_diff, used_device,
            fell_back_to_cpu: fell_back, session_cached: self.is_loaded(), footprint: support,
        }))
    }
}

pub struct PatchOutcome {
    pub image: Rgb16Image,
    pub outside_mask_max_abs_diff: u16,
    pub pixels_blended: u64,
    pub footprint: Vec<u8>,
}

/// Classic seamless clone/patch tool: copies high-frequency source texture from
/// `(x+dx, y+dy)` and solves a discrete harmonic (Poisson-offset) relaxation of the
/// destination-minus-source color offset from the outer boundary ring inward.
/// Wide smoothstep feather + coarse-grid relaxation eliminate arc seams and dark tint.
/// Zero model, zero GPU memory. Pixels with alpha == 0 are bit-identical to base.
pub fn patch_strokes(base: &Rgb16Image, strokes: &[Stroke], dx: i32, dy: i32) -> PatchOutcome {
    let total_px = (base.width() as usize) * (base.height() as usize);
    let active_strokes: Vec<&Stroke> = strokes
        .iter()
        .filter(|s| !s.points.is_empty())
        .take(MAX_STROKES_PER_RUN * 4)
        .collect();
    let add_strokes: Vec<&Stroke> = active_strokes
        .iter()
        .copied()
        .filter(|s| s.mode != "erase")
        .collect();
    if add_strokes.is_empty() {
        return PatchOutcome {
            image: base.clone(),
            outside_mask_max_abs_diff: 0,
            pixels_blended: 0,
            footprint: vec![0u8; total_px],
        };
    }

    let fw = base.width();
    let fh = base.height();
    let mut r_max_px = 2.0f32;
    let mut ux0 = fw as f32;
    let mut uy0 = fh as f32;
    let mut ux1 = 0f32;
    let mut uy1 = 0f32;
    for s in &add_strokes {
        let r = (s.radius.clamp(0.001, 0.5) * fw as f32).max(2.0);
        r_max_px = r_max_px.max(r);
        for p in &s.points {
            let px = p.x.clamp(0.0, 1.0) * (fw.saturating_sub(1)) as f32;
            let py = p.y.clamp(0.0, 1.0) * (fh.saturating_sub(1)) as f32;
            ux0 = ux0.min(px - r);
            uy0 = uy0.min(py - r);
            ux1 = ux1.max(px + r);
            uy1 = uy1.max(py + r);
        }
    }

    let feather_px = (r_max_px * 0.65).max(12.0).min(180.0);
    let pad = (feather_px * 2.0).ceil() as u32 + 18;
    let rx = (ux0.floor().max(0.0) as u32).saturating_sub(pad);
    let ry = (uy0.floor().max(0.0) as u32).saturating_sub(pad);
    let x1 = ((ux1.ceil() as u32).saturating_add(pad)).min(fw);
    let y1 = ((uy1.ceil() as u32).saturating_add(pad)).min(fh);
    let rw = x1.saturating_sub(rx).max(1);
    let rh = y1.saturating_sub(ry).max(1);
    let w = rw as usize;
    let h = rh as usize;

    // Single union mask across all strokes in this layer (respecting erase strokes in order).
    let mut raw_mask = vec![0f32; w * h];
    for s in &active_strokes {
        let m = local_stroke_mask(s, fw, fh, rx, ry, rw, rh);
        if s.mode == "erase" {
            for (dst, &v) in raw_mask.iter_mut().zip(m.iter()) {
                if v > 0.0 {
                    *dst = (*dst * (1.0 - v)).max(0.0);
                }
            }
        } else {
            for (dst, &v) in raw_mask.iter_mut().zip(m.iter()) {
                if v > *dst {
                    *dst = v;
                }
            }
        }
    }
    let mut core = vec![false; w * h];
    for i in 0..core.len() {
        core[i] = raw_mask[i] >= 0.35;
    }
    if !core.iter().any(|&c| c) {
        return PatchOutcome {
            image: base.clone(),
            outside_mask_max_abs_diff: 0,
            pixels_blended: 0,
            footprint: vec![0u8; total_px],
        };
    }

    let dist = chamfer_distance_outside(&core, w, h);
    let mut alpha = vec![0f32; w * h];
    for i in 0..alpha.len() {
        if core[i] {
            alpha[i] = 1.0;
        } else if dist[i] < feather_px {
            let t = 1.0 - dist[i] / feather_px;
            alpha[i] = t * t * (3.0 - 2.0 * t); // smoothstep, zero slope at outer edge
        }
    }

    let mut dst_rgb = vec![[0f32; 3]; w * h];
    let mut src_rgb = vec![[0f32; 3]; w * h];
    for ly in 0..h {
        for lx in 0..w {
            let gx = rx as usize + lx;
            let gy = ry as usize + ly;
            let sx = (gx as i64 + dx as i64).clamp(0, fw as i64 - 1) as u32;
            let sy = (gy as i64 + dy as i64).clamp(0, fh as i64 - 1) as u32;
            let dp = base.get_pixel(gx as u32, gy as u32).0;
            let sp = base.get_pixel(sx, sy).0;
            let i = ly * w + lx;
            for c in 0..3 {
                dst_rgb[i][c] = dp[c] as f32;
                src_rgb[i][c] = sp[c] as f32;
            }
        }
    }

    // Two-scale decomposition: destination low-frequency field is interpolated harmonically
    // from clean boundary destination values (Laplace L = 0, L = dst_low on ring), so source
    // exposure/color cast never leaks into the interior lighting. Source high-frequency texture
    // is added on top, then smoothstep-blended with wide feather.
    let blur_r = (r_max_px * 0.12).round().clamp(4.0, 24.0) as usize;
    let dst_low = box_blur_3ch(&dst_rgb, w, h, blur_r);
    let src_low = box_blur_3ch(&src_rgb, w, h, blur_r);

    // Coarse grid (~36 nodes max per side) so 2500 Jacobi sweeps converge to the exact
    // harmonic interpolation of clean surrounding destination low-frequency color.
    let k = (rw.max(rh) as usize / 36).max(1);
    let cw = w.div_ceil(k) + 1;
    let ch = h.div_ceil(k) + 1;
    let mut fixed = vec![false; cw * ch];
    let mut lf = vec![[0f32; 3]; cw * ch];
    let mut ring_sum = [0f64; 3];
    let mut ring_n = 0u32;
    for cy in 0..ch {
        for cx in 0..cw {
            let fx = (cx * k).min(w - 1);
            let fy = (cy * k).min(h - 1);
            let fi = fy * w + fx;
            let ci = cy * cw + cx;
            let is_border = cx == 0 || cy == 0 || cx + 1 == cw || cy + 1 == ch;
            fixed[ci] = is_border || alpha[fi] <= 0.0;
            lf[ci] = dst_low[fi];
            if fixed[ci] {
                for c in 0..3 { ring_sum[c] += dst_low[fi][c] as f64; }
                ring_n += 1;
            }
        }
    }
    if ring_n > 0 {
        let init = [
            (ring_sum[0] / ring_n as f64) as f32,
            (ring_sum[1] / ring_n as f64) as f32,
            (ring_sum[2] / ring_n as f64) as f32,
        ];
        for ci in 0..lf.len() {
            if !fixed[ci] { lf[ci] = init; }
        }
    }
    let mut next_lf = lf.clone();
    for _it in 0..2500 {
        next_lf.copy_from_slice(&lf);
        for cy in 1..ch - 1 {
            for cx in 1..cw - 1 {
                let ci = cy * cw + cx;
                if fixed[ci] { continue; }
                for c in 0..3 {
                    next_lf[ci][c] = 0.25 * (lf[ci - 1][c] + lf[ci + 1][c] + lf[ci - cw][c] + lf[ci + cw][c]);
                }
            }
        }
        std::mem::swap(&mut lf, &mut next_lf);
    }

    let mut out = base.clone();
    let mut support = vec![0u8; total_px];
    let mut blended_count = 0u64;
    for ly in 0..h {
        for lx in 0..w {
            let i = ly * w + lx;
            let a = alpha[i].clamp(0.0, 1.0);
            if a <= 0.0 { continue; }
            let low = sample_bilinear_3ch(&lf, cw, ch, lx as f32 / k as f32, ly as f32 / k as f32);
            let gx = (rx as usize + lx) as u32;
            let gy = (ry as usize + ly) as u32;
            let mut blended = [0u16; 3];
            for c in 0..3 {
                let hf = (src_rgb[i][c] - src_low[i][c]).clamp(-3600.0, 3600.0) * 0.85;
                let sv = (low[c] + hf).clamp(0.0, 65535.0);
                blended[c] = (dst_rgb[i][c] * (1.0 - a) + sv * a).round() as u16;
            }
            out.put_pixel(gx, gy, image::Rgb(blended));
            support[(gy * fw + gx) as usize] = 1;
            blended_count += 1;
        }
    }

    let mut outside_diff: u16 = 0;
    for i in 0..support.len() {
        if support[i] == 0 {
            for c in 0..3 {
                let a = base.as_raw()[i * 3 + c];
                let b = out.as_raw()[i * 3 + c];
                outside_diff = outside_diff.max((a as i32 - b as i32).abs() as u16);
            }
        }
    }
    PatchOutcome { image: out, outside_mask_max_abs_diff: outside_diff, pixels_blended: blended_count, footprint: support }
}

fn sample_bilinear_3ch(buf: &[[f32; 3]], cw: usize, ch: usize, fx: f32, fy: f32) -> [f32; 3] {
    let x0 = fx.floor().max(0.0) as usize;
    let y0 = fy.floor().max(0.0) as usize;
    let x1 = (x0 + 1).min(cw - 1);
    let y1 = (y0 + 1).min(ch - 1);
    let x0c = x0.min(cw - 1);
    let y0c = y0.min(ch - 1);
    let tx = (fx - x0 as f32).clamp(0.0, 1.0);
    let ty = (fy - y0 as f32).clamp(0.0, 1.0);
    let mut out = [0f32; 3];
    for c in 0..3 {
        let a = buf[y0c * cw + x0c][c] * (1.0 - tx) + buf[y0c * cw + x1][c] * tx;
        let b = buf[y1 * cw + x0c][c] * (1.0 - tx) + buf[y1 * cw + x1][c] * tx;
        out[c] = a * (1.0 - ty) + b * ty;
    }
    out
}

fn box_blur_3ch(src: &[[f32; 3]], w: usize, h: usize, r: usize) -> Vec<[f32; 3]> {
    let mut cur = src.to_vec();
    if r == 0 || w == 0 || h == 0 { return cur; }
    let mut tmp = vec![[0f32; 3]; w * h];
    let mut pref_x = vec![[0f64; 3]; w + 1];
    let mut pref_y = vec![[0f64; 3]; h + 1];
    for _ in 0..2 {
        for y in 0..h {
            let row = &cur[y * w..(y + 1) * w];
            pref_x[0] = [0.0; 3];
            for x in 0..w {
                for c in 0..3 {
                    pref_x[x + 1][c] = pref_x[x][c] + row[x][c] as f64;
                }
            }
            for x in 0..w {
                let x0 = x.saturating_sub(r);
                let x1 = (x + r + 1).min(w);
                let inv = 1.0 / (x1 - x0) as f64;
                tmp[y * w + x] = [
                    ((pref_x[x1][0] - pref_x[x0][0]) * inv) as f32,
                    ((pref_x[x1][1] - pref_x[x0][1]) * inv) as f32,
                    ((pref_x[x1][2] - pref_x[x0][2]) * inv) as f32,
                ];
            }
        }
        for x in 0..w {
            pref_y[0] = [0.0; 3];
            for y in 0..h {
                let p = tmp[y * w + x];
                for c in 0..3 {
                    pref_y[y + 1][c] = pref_y[y][c] + p[c] as f64;
                }
            }
            for y in 0..h {
                let y0 = y.saturating_sub(r);
                let y1 = (y + r + 1).min(h);
                let inv = 1.0 / (y1 - y0) as f64;
                cur[y * w + x] = [
                    ((pref_y[y1][0] - pref_y[y0][0]) * inv) as f32,
                    ((pref_y[y1][1] - pref_y[y0][1]) * inv) as f32,
                    ((pref_y[y1][2] - pref_y[y0][2]) * inv) as f32,
                ];
            }
        }
    }
    cur
}



fn chamfer_distance_outside(core: &[bool], w: usize, h: usize) -> Vec<f32> {
    let mut d = vec![1e9f32; w * h];
    for i in 0..d.len() {
        if core[i] {
            d[i] = 0.0;
        }
    }
    let diag = std::f32::consts::SQRT_2;
    for y in 0..h {
        for x in 0..w {
            let i = y * w + x;
            let mut best = d[i];
            if x > 0 { best = best.min(d[i - 1] + 1.0); }
            if y > 0 {
                best = best.min(d[i - w] + 1.0);
                if x > 0 { best = best.min(d[i - w - 1] + diag); }
                if x + 1 < w { best = best.min(d[i - w + 1] + diag); }
            }
            d[i] = best;
        }
    }
    for y in (0..h).rev() {
        for x in (0..w).rev() {
            let i = y * w + x;
            let mut best = d[i];
            if x + 1 < w { best = best.min(d[i + 1] + 1.0); }
            if y + 1 < h {
                best = best.min(d[i + w] + 1.0);
                if x + 1 < w { best = best.min(d[i + w + 1] + diag); }
                if x > 0 { best = best.min(d[i + w - 1] + diag); }
            }
            d[i] = best;
        }
    }
    d
}

#[derive(Debug, Clone)]
pub struct RepairLayerSpec {
    pub tool: String, // "remove" | "patch"
    pub strokes: Vec<Stroke>,
    pub dx: i32,
    pub dy: i32,
}

pub fn layer_to_json(l: &RepairLayerSpec) -> crate::json::Value {
    let mut v = crate::json::Value::object();
    v.insert("tool", l.tool.clone().into());
    let arr: Vec<crate::json::Value> = l.strokes.iter().map(|s| {
        let mut sv = crate::json::Value::object();
        let pts: Vec<crate::json::Value> = s.points.iter().map(|p| {
            let mut pv = crate::json::Value::object();
            pv.insert("x", (p.x as f64).into());
            pv.insert("y", (p.y as f64).into());
            pv.insert("pressure", (p.pressure as f64).into());
            pv
        }).collect();
        sv.insert("points", crate::json::Value::Array(pts));
        sv.insert("radius", (s.radius as f64).into());
        sv.insert("hardness", (s.hardness as f64).into());
        sv.insert("opacity", (s.opacity as f64).into());
        sv.insert("mode", s.mode.clone().into());
        sv
    }).collect();
    v.insert("strokes", crate::json::Value::Array(arr));
    v.insert("dx", (l.dx as i64).into());
    v.insert("dy", (l.dy as i64).into());
    v
}

pub fn apply_layers(base: &Rgb16Image, layers: &[RepairLayerSpec], lama: &LamaEngine, prefer_device: &str) -> Result<(Rgb16Image, LamaRunStats, Vec<u8>), String> {
    let mut cur = base.clone();
    let mut merged = LamaRunStats { model_load_ms: 0, infer_ms: 0, roi_count: 0, outside_mask_max_abs_diff: 0, used_device: prefer_device.to_string(), fell_back_to_cpu: false, session_cached: lama.is_loaded(), footprint: Vec::new() };
    let mut footprint = vec![0u8; (base.width() as usize) * (base.height() as usize)];
    for l in layers {
        if l.strokes.is_empty() { continue; }
        if l.tool == "patch" {
            let r = patch_strokes(&cur, &l.strokes, l.dx, l.dy);
            merged.outside_mask_max_abs_diff = merged.outside_mask_max_abs_diff.max(r.outside_mask_max_abs_diff);
            cur = r.image;
            for (dst, &s) in footprint.iter_mut().zip(r.footprint.iter()) { if s != 0 { *dst = 1; } }
        } else {
            let (next, st) = lama.remove_strokes(&cur, &l.strokes, prefer_device)?;
            merged.model_load_ms += st.model_load_ms;
            merged.infer_ms += st.infer_ms;
            merged.roi_count += st.roi_count;
            merged.outside_mask_max_abs_diff = merged.outside_mask_max_abs_diff.max(st.outside_mask_max_abs_diff);
            merged.used_device = st.used_device;
            merged.fell_back_to_cpu = merged.fell_back_to_cpu || st.fell_back_to_cpu;
            merged.session_cached = st.session_cached;
            cur = next;
            for (dst, &s) in footprint.iter_mut().zip(st.footprint.iter()) { if s != 0 { *dst = 1; } }
        }
    }
    // Cross-layer union check: pixels outside the union of all footprints are bit-exact.
    for i in 0..footprint.len() {
        if footprint[i] == 0 {
            for c in 0..3 {
                let a = base.as_raw()[i * 3 + c];
                let b = cur.as_raw()[i * 3 + c];
                merged.outside_mask_max_abs_diff = merged.outside_mask_max_abs_diff.max((a as i32 - b as i32).abs() as u16);
            }
        }
    }
    Ok((cur, merged, footprint))
}

fn stroke_bbox(w: u32, h: u32, s: &Stroke) -> (u32, u32, u32, u32) {
    let r = (s.radius.clamp(0.001, 0.5) * w as f32).max(2.0);
    let mut x0 = f32::MAX;
    let mut y0 = f32::MAX;
    let mut x1 = f32::MIN;
    let mut y1 = f32::MIN;
    for p in &s.points {
        let px = p.x.clamp(0.0, 1.0) * (w.saturating_sub(1)) as f32;
        let py = p.y.clamp(0.0, 1.0) * (h.saturating_sub(1)) as f32;
        x0 = x0.min(px); y0 = y0.min(py); x1 = x1.max(px); y1 = y1.max(py);
    }
    let rx0 = ((x0 - r).floor().max(0.0)) as u32;
    let ry0 = ((y0 - r).floor().max(0.0)) as u32;
    let rx1 = ((x1 + r).ceil().min(w.saturating_sub(1) as f32)) as u32;
    let ry1 = ((y1 + r).ceil().min(h.saturating_sub(1) as f32)) as u32;
    (rx0, ry0, (rx1.saturating_sub(rx0) + 1).min(w - rx0).max(1), (ry1.saturating_sub(ry0) + 1).min(h - ry0).max(1))
}

fn local_stroke_mask(s: &Stroke, full_w: u32, full_h: u32, rx: u32, ry: u32, rw: u32, rh: u32) -> Vec<f32> {
    let mut mask = vec![0f32; (rw * rh) as usize];
    let r = (s.radius.clamp(0.001, 0.5) * full_w as f32).max(2.0);
    let hard = s.hardness.clamp(0.0, 1.0);
    let op = s.opacity.clamp(0.0, 1.0);
    let mut pts: Vec<(f32, f32)> = Vec::new();
    for p in &s.points {
        pts.push((p.x.clamp(0.0, 1.0) * (full_w.saturating_sub(1)) as f32 - rx as f32,
                  p.y.clamp(0.0, 1.0) * (full_h.saturating_sub(1)) as f32 - ry as f32));
    }
    let mut centers = Vec::new();
    if let Some(&first) = pts.first() { centers.push(first); }
    for pair in pts.windows(2) {
        let (ax, ay) = centers.last().copied().unwrap_or(pair[0]);
        let (bx, by) = pair[1];
        let dist = ((bx - ax).powi(2) + (by - ay).powi(2)).sqrt();
        let n = (dist / (r * 0.35).max(1.0)).ceil().max(1.0) as usize;
        for k in 1..=n { let t = k as f32 / n as f32; centers.push((ax + (bx - ax) * t, ay + (by - ay) * t)); }
    }
    for (cx, cy) in centers {
        let ir = r.ceil() as i64;
        let y0 = (cy.round() as i64 - ir).max(0) as usize;
        let y1 = ((cy.round() as i64 + ir + 1).min(rh as i64)).max(0) as usize;
        let x0 = (cx.round() as i64 - ir).max(0) as usize;
        let x1 = ((cx.round() as i64 + ir + 1).min(rw as i64)).max(0) as usize;
        for y in y0..y1 { for x in x0..x1 {
            let d = (((x as f32 - cx).powi(2) + (y as f32 - cy).powi(2)).sqrt()) / r;
            if d > 1.0 { continue; }
            let falloff = if d <= hard { 1.0 } else { (1.0 - (d - hard) / (1.0 - hard).max(1e-6)).clamp(0.0, 1.0) };
            let idx = y * rw as usize + x;
            mask[idx] = (mask[idx] + falloff * op * (1.0 - mask[idx])).min(1.0);
        } }
    }
    mask
}

/// Separable box blur repeated 3x (Gaussian-like soft feather, zero tail outside radius*3+core).
/// Values below 1e-4 are snapped to exact 0.0 so outer pixels are bit-identical.
fn smooth_mask(src: &[f32], w: usize, h: usize, radius: usize) -> Vec<f32> {
    if radius == 0 { return src.to_vec(); }
    let mut cur = src.to_vec();
    let r = radius;
    for _ in 0..2 {
        let mut tmp = vec![0f32; w * h];
        for y in 0..h {
            for x in 0..w {
                let x0 = x.saturating_sub(r); let x1 = (x + r + 1).min(w);
                let mut s = 0f32; for xx in x0..x1 { s += cur[y * w + xx]; }
                tmp[y * w + x] = s / (x1 - x0) as f32;
            }
        }
        let mut next = vec![0f32; w * h];
        for y in 0..h {
            let y0 = y.saturating_sub(r); let y1 = (y + r + 1).min(h);
            for x in 0..w {
                let mut s = 0f32; for yy in y0..y1 { s += tmp[yy * w + x]; }
                next[y * w + x] = s / (y1 - y0) as f32;
            }
        }
        cur = next;
    }
    for v in &mut cur { if *v < 1e-4 { *v = 0.0; } else if *v > 0.995 { *v = 1.0; } }
    cur
}

fn blend_roi(base: &Rgb16Image, gen: &Rgb16Image, alpha: &[f32]) -> Rgb16Image {
    let (w, h) = base.dimensions();
    let mut out = base.clone();
    for y in 0..h {
        for x in 0..w {
            let a = alpha[y as usize * w as usize + x as usize];
            if a <= 0.0 { continue; }
            if a >= 1.0 {
                out.put_pixel(x, y, *gen.get_pixel(x, y));
                continue;
            }
            let b = base.get_pixel(x, y).0;
            let g = gen.get_pixel(x, y).0;
            out.put_pixel(x, y, image::Rgb([
                (b[0] as f32 * (1.0 - a) + g[0] as f32 * a).round() as u16,
                (b[1] as f32 * (1.0 - a) + g[1] as f32 * a).round() as u16,
                (b[2] as f32 * (1.0 - a) + g[2] as f32 * a).round() as u16,
            ]));
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    fn test_img() -> Rgb16Image {
        let mut im = Rgb16Image::new(800, 600);
        for y in 0..600u32 { for x in 0..800u32 {
            im.put_pixel(x, y, image::Rgb([(x % 256) as u16 * 257, (y % 256) as u16 * 257, 32768]));
        } }
        im
    }

    fn dot(cx: f32, cy: f32, r: f32) -> Stroke {
        Stroke { points: vec![StrokePoint { x: cx, y: cy, pressure: 1.0 }], radius: r, hardness: 0.9, opacity: 1.0, mode: "add".into() }
    }

    #[test]
    fn patch_is_non_destructive_outside_feather_and_modifies_target() {
        let base = test_img();
        let strokes = vec![dot(0.5, 0.5, 0.04)];
        let res = patch_strokes(&base, &strokes, 120, 0);
        assert_eq!(res.outside_mask_max_abs_diff, 0);
        assert!(res.pixels_blended > 500);
        let (mut diff_inside, mut outside_diff) = (0u32, 0u32);
        for y in 0..600u32 { for x in 0..800u32 {
            let d = (base.get_pixel(x, y).0[0] as i32 - res.image.get_pixel(x, y).0[0] as i32).abs();
            if d > 0 {
                if (x as f32 - 400.0).abs() < 80.0 && (y as f32 - 300.0).abs() < 60.0 { diff_inside += 1; }
                else { outside_diff += 1; }
            }
        } }
        assert!(diff_inside > 500, "patch must alter target interior");
        assert_eq!(outside_diff, 0, "patch must leave mask outside bit-identical");
        // Original buffer never mutated.
        assert_eq!(base.get_pixel(400, 300).0[0], 37008u16);
    }

    #[test]
    fn patch_darker_source_converges_without_arc_seam() {
        // Flat-ish ground with gentle luminance gradient; source offset region is 35% darker.
        let mut im = Rgb16Image::new(900, 700);
        for y in 0..700u32 {
            for x in 0..900u32 {
                let v = (42000.0 + (x as f32) * 3.0 + (y as f32) * 2.0) as u16;
                im.put_pixel(x, y, image::Rgb([v, v - 1500, v - 3500]));
            }
        }
        // Darken the source region that lands on target around (450,350) with dx=+220, dy=0.
        for y in 250..450u32 {
            for x in 560..780u32 {
                let p = im.get_pixel(x, y).0;
                im.put_pixel(x, y, image::Rgb([(p[0] as f32 * 0.62) as u16, (p[1] as f32 * 0.62) as u16, (p[2] as f32 * 0.62) as u16]));
            }
        }
        let strokes = vec![dot(450.0 / 900.0, 350.0 / 700.0, 0.045)];
        let res = patch_strokes(&im, &strokes, 220, 0);
        assert_eq!(res.outside_mask_max_abs_diff, 0);
        // Destination mean outside footprint near the patch vs repaired interior mean:
        // must not remain a dark gray block.
        let mut in_sum = [0f64; 3];
        let mut in_n = 0u32;
        for y in 330..370u32 {
            for x in 430..470u32 {
                let p = res.image.get_pixel(x, y).0;
                for c in 0..3 { in_sum[c] += p[c] as f64; }
                in_n += 1;
            }
        }
        let dst_ref = im.get_pixel(380, 350).0; // outside darkened source and target footprint
        for c in 0..3 {
            let mean = in_sum[c] / in_n as f64;
            let rel = (mean - dst_ref[c] as f64).abs() / dst_ref[c] as f64;
            assert!(rel < 0.06, "channel {c} interior mean {mean} too far from destination {dst_ref:?} (rel {rel})");
        }
        // Boundary ring gradient check: adjacent steps INSIDE the patched footprint band only
        // (x in 355..535 avoids the synthetic dark donor rectangle's own hard edge at x=560).
        let mut max_ring_step = 0i32;
        for y in 270..430u32 {
            for x in 355..535u32 {
                if x > 395 && x < 505 && y > 305 && y < 395 { continue; }
                let a = res.image.get_pixel(x, y).0[0] as i32;
                let b = res.image.get_pixel(x + 1, y).0[0] as i32;
                max_ring_step = max_ring_step.max((a - b).abs());
            }
        }
        assert!(max_ring_step < 600, "ring pixel step too high: {max_ring_step}");
    }

    #[test]
    fn undo_and_clear_restore_original_exactly() {
        let base = test_img();
        let s1 = patch_strokes(&base, &[dot(0.3, 0.4, 0.03)], -60, 20).image;
        let empty: Vec<Stroke> = Vec::new();
        let undone = patch_strokes(&base, &empty, 0, 0).image;
        assert_eq!(undone.as_raw(), base.as_raw());
        assert_ne!(s1.as_raw(), base.as_raw());
    }
}
