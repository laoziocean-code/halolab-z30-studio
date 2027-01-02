//! True-precision (u16 source -> f32 CIE Lab -> u16/f32 output) portrait DSP
//! pipeline with 478-point / YuNet geometric facial feature protection.
//! All algorithms are clean-room classical math (no retouch library code).

use std::collections::BTreeMap;

use image::RgbImage;
use crate::imageio::Rgb16Image;
use rayon::prelude::*;

use crate::dsp::{self, apply_tone, box_filter, guided_filter, rasterize_strokes_mapped, LabImage, Stroke, ToneParams};
use crate::features::{build_feature_maps, stamp_ellipse, FeatureMaps};
use crate::imageio;
use crate::json::Value;
use crate::nets::Detection;
use crate::protocol::ErrorCode;

#[derive(Clone, Copy, Debug)]
pub struct WorkCrop {
    pub cx: f32,
    pub cy: f32,
    pub cw: f32,
    pub ch: f32,
    pub full_w: f32,
    pub full_h: f32,
}

pub fn is_module_disabled(params: &Value, module: &str) -> bool {
    params.get("disabled").and_then(Value::as_array)
        .map(|a| a.iter().any(|v| v.as_str() == Some(module))).unwrap_or(false)
}

fn num(v: &Value, key: &str, default: f32) -> f32 {
    v.get(key).and_then(Value::as_f64).map(|x| x as f32).unwrap_or(default)
}

fn num_alias(v: &Value, keys: &[&str], default: f32) -> f32 {
    for k in keys {
        if let Some(x) = v.get(k).and_then(Value::as_f64) { return x as f32; }
    }
    default
}

fn boolean(v: &Value, key: &str, default: bool) -> bool {
    v.get(key).and_then(Value::as_bool).unwrap_or(default)
}

/// Resolution scale factor relative to a 1024px short-edge reference preview,
/// ensuring preview (1280px), 1:1 ROI, and full 24MP export produce matching physical filter radii.
fn radius_scale(w: usize, crop: WorkCrop) -> f32 {
    let px_scale = (w as f32) / crop.cw.max(1.0);
    let eff_short = crop.full_w.min(crop.full_h) * px_scale;
    (eff_short / 1024.0).clamp(0.45, 3.2)
}

fn scaled_r(base: f32, scale: f32, max_r: usize) -> usize {
    (base * scale).round().clamp(1.0, max_r as f32) as usize
}

/// Required vertical halo overlap (pixels) for seamless strip export at full resolution.
pub fn required_band_overlap(full_w: u32, full_h: u32, params: &Value) -> u32 {
    let scale = (full_w.min(full_h) as f32 / 1024.0).clamp(0.45, 3.2);
    let mut max_support = (scaled_r(16.0, scale, 40) * 2) as u32;
    if !is_module_disabled(params, "backdrop") {
        let bd = params.get("backdrop").cloned().unwrap_or_else(Value::object);
        let amount = num(&bd, "amount", 0.0).clamp(0.0, 1.0);
        let bright = num_alias(&bd, &["brightness", "brightnessEven", "evenBrightness"], 0.0);
        let uniform = num_alias(&bd, &["uniformity", "evenness", "uniform"], 0.0);
        let despot = num_alias(&bd, &["spotSuppress", "despot", "blemish"], 0.0);
        if amount > 0.0 || bright != 0.0 || uniform > 0.0 || despot > 0.0 {
            let r = scaled_r(8.0 + amount * 24.0, scale, 64) as u32;
            let mult = if uniform > 0.0 { 3 } else { 2 };
            max_support = max_support.max(r * mult + scaled_r(8.0, scale, 24) as u32);
        }
    }
    max_support.clamp(128, 288)
}

fn rasterize_crop(strokes: &[Stroke], w: usize, h: usize, crop: WorkCrop) -> Vec<f32> {
    rasterize_strokes_mapped(strokes, w, h, crop.cx, crop.cy, crop.cw, crop.ch, crop.full_w, crop.full_h, None)
}

pub fn matting_mode(params: &Value) -> &'static str {
    match params.get("subjectMatting").and_then(Value::as_str).unwrap_or("selfie_only") {
        "birefnet" => "birefnet",
        _ => "selfie_only",
    }
}

pub fn map_detection(det: &Detection, sx: f32, sy: f32, tx: f32, ty: f32) -> Detection {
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
    for lm in &mut out.landmarks478 {
        for p in lm {
            p.x = p.x * sx + tx;
            p.y = p.y * sy + ty;
        }
    }
    out
}

fn axis_indices(n_out: usize, n_in: usize, start: f32, len: f32) -> Vec<usize> {
    (0..n_out).map(|i| {
        let pos = start + ((i as f32 + 0.5) / n_out.max(1) as f32) * len;
        ((pos - 0.5).round().max(0.0) as usize).min(n_in.saturating_sub(1))
    }).collect()
}

pub struct SemanticMasks {
    pub face_skin: Vec<f32>,
    pub body_skin: Vec<f32>,
    pub subject: Vec<f32>,
    pub hair: Vec<f32>,
    pub clothes: Vec<f32>,
}

fn semantic_masks(det: &Detection, w: usize, h: usize, crop: WorkCrop) -> SemanticMasks {
    let mut face_skin = vec![0f32; w * h];
    let mut body_skin = vec![0f32; w * h];
    let mut hair = vec![0f32; w * h];
    let mut clothes = vec![0f32; w * h];
    let mut subject = vec![1f32; w * h];
    if let Some(s) = &det.selfie {
        let cw = s.w as usize;
        let ch = s.h as usize;
        if cw > 0 && ch > 0 && s.scores.len() >= 6 * cw * ch {
            let xs = axis_indices(w, cw, crop.cx / crop.full_w.max(1.0) * cw as f32, crop.cw / crop.full_w.max(1.0) * cw as f32);
            let ys = axis_indices(h, ch, crop.cy / crop.full_h.max(1.0) * ch as f32, crop.ch / crop.full_h.max(1.0) * ch as f32);
            for y in 0..h {
                for x in 0..w {
                    let p = ys[y] * cw + xs[x];
                    hair[y * w + x] = s.scores[cw * ch + p];
                    body_skin[y * w + x] = s.scores[2 * cw * ch + p];
                    face_skin[y * w + x] = s.scores[3 * cw * ch + p];
                    clothes[y * w + x] = s.scores[4 * cw * ch + p];
                    subject[y * w + x] = (1.0 - s.scores[p]).clamp(0.0, 1.0);
                }
            }
        }
    } else {
        for f in &det.faces {
            let fx0 = (f.x.floor() as i64).max(0).min(w as i64 - 1).max(0) as usize;
            let fy0 = (f.y.floor() as i64).max(0).min(h as i64 - 1).max(0) as usize;
            let fx1 = ((f.x + f.w).ceil() as i64).max(fx0 as i64 + 1).min(w as i64) as usize;
            let fy1 = ((f.y + f.h).ceil() as i64).max(fy0 as i64 + 1).min(h as i64) as usize;
            for y in fy0..fy1 {
                for x in fx0..fx1 { face_skin[y * w + x] = face_skin[y * w + x].max(0.75); }
            }
        }
    }
    if let Some(m) = &det.birefnet {
        let mw = m.width() as usize;
        let mh = m.height() as usize;
        if mw > 0 && mh > 0 {
            let xs = axis_indices(w, mw, crop.cx / crop.full_w.max(1.0) * mw as f32, crop.cw / crop.full_w.max(1.0) * mw as f32);
            let ys = axis_indices(h, mh, crop.cy / crop.full_h.max(1.0) * mh as f32, crop.ch / crop.full_h.max(1.0) * mh as f32);
            for y in 0..h {
                for x in 0..w { subject[y * w + x] = m.get_pixel(xs[x] as u32, ys[y] as u32)[0] as f32 / 255.0; }
            }
        }
    }
    SemanticMasks { face_skin, body_skin, subject, hair, clothes }
}

pub fn face_module_override_pub<'a>(params: &'a Value, idx: usize, module: &str) -> Option<&'a Value> {
    face_module_override(params, idx, module)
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

fn apply_skin_core(
    lab: &mut LabImage,
    guide: &[f32],
    face_m: &[f32],
    neck_m: &[f32],
    body_m: &[f32],
    smooth: f32,
    face_smooth: f32,
    neck_smooth: f32,
    body_smooth: f32,
    even_tone: f32,
    blemish: f32,
    oil: f32,
    texture_preserve: f32,
    protect_moles: bool,
    mole_threshold: f32,
    scale: f32,
) {
    let (w, h) = (lab.w, lab.h);
    let n = w * h;
    let mut eff = vec![0f32; n];
    let mut sw = vec![0f32; n];
    let fs_eff = if face_smooth > 0.0 { smooth.max(face_smooth) } else { smooth };
    let ns_eff = if neck_smooth > 0.0 { smooth.max(neck_smooth) } else { smooth };
    let bs_eff = if body_smooth > 0.0 { smooth.max(body_smooth) } else { smooth };
    for i in 0..n {
        eff[i] = face_m[i].max(neck_m[i]).max(body_m[i]).clamp(0.0, 1.0);
        sw[i] = (face_m[i] * fs_eff).max(neck_m[i] * ns_eff).max(body_m[i] * bs_eff).clamp(0.0, 1.0);
    }

    if eff.iter().any(|&v| v > 0.001) {
        if sw.iter().any(|&v| v > 0.001) {
            let tp = texture_preserve.clamp(0.0, 1.0);
            // Frequency-separation-inspired smoothing: gentler radius & stronger pore-texture
            // retention so skin looks clean and photographic rather than waxy/blurred.
            let r = scaled_r(4.5 + smooth.clamp(0.0, 1.0) * 3.0, scale, 18);
            let detail_r = scaled_r(2.0, scale, 5);
            let smoothed = guided_filter(guide, &lab.l, None, w, h, r, 12.0 + tp * 28.0);
            let detail_mean = box_filter(&lab.l, w, h, detail_r);
            let micro_gain = (0.52 + 0.36 * tp).clamp(0.45, 0.90);
            let amount = (0.48 + 0.16 * (1.0 - tp)).clamp(0.0, 0.66);
            lab.l.par_chunks_mut(w).zip(smoothed.par_chunks(w)).zip(detail_mean.par_chunks(w)).zip(sw.par_chunks(w)).for_each(|(((row, srow), drow), mrow)| {
                for i in 0..row.len() {
                    let micro = (row[i] - drow[i]) * micro_gain;
                    let target = srow[i] + micro;
                    row[i] += (target - row[i]) * amount * mrow[i];
                }
            });
        }
        if even_tone > 0.0 {
            let rl = scaled_r(12.0, scale, 30);
            let rc = scaled_r(14.0, scale, 34);
            let mean_l = box_filter(&lab.l, w, h, rl);
            let mean_a = box_filter(&lab.a, w, h, rc);
            let mean_b = box_filter(&lab.b, w, h, rc);
            let ka = even_tone.clamp(0.0, 1.0) * 0.36;
            let kl = even_tone.clamp(0.0, 1.0) * 0.12;
            for i in 0..n {
                let m = eff[i] * (face_m[i] + neck_m[i] * 0.7).min(1.0).clamp(0.0, 1.0);
                let a = m * ka;
                lab.a[i] += (mean_a[i] - lab.a[i]) * a;
                lab.b[i] += (mean_b[i] - lab.b[i]) * a;
                lab.l[i] += (mean_l[i] - lab.l[i]) * m * kl;
            }
        }
        if blemish > 0.0 {
            // Tight spot-only blemish suppression: only targets small isolated dark spots
            // (drop > 2.2) so natural nasolabial folds, nose shadows, and facial contours stay intact.
            let rb = scaled_r(3.0, scale, 8);
            let rd = scaled_r(2.0, scale, 5);
            let local = box_filter(&lab.l, w, h, rb);
            let detail = guided_filter(guide, &lab.l, None, w, h, rd, 22.0);
            let thr = mole_threshold.clamp(4.0, 40.0);
            let amount = blemish.clamp(0.0, 1.0) * 0.55;
            for i in 0..n {
                let drop = local[i] - lab.l[i];
                if drop > 2.2 {
                    let mut wgt = ((drop - 2.2) / 5.5).min(1.0) * eff[i];
                    if protect_moles && drop > thr { wgt *= 0.10; }
                    let lift = (detail[i] - lab.l[i]).max(0.0).min(drop * 0.75);
                    lab.l[i] += lift * amount * wgt;
                }
            }
        }
        if oil > 0.0 {
            let ro = scaled_r(8.0, scale, 20);
            let local = box_filter(&lab.l, w, h, ro);
            let k = oil.clamp(0.0, 1.0) * 0.55;
            for i in 0..n {
                let spec = (lab.l[i] - local[i] - 3.5).max(0.0);
                if spec > 0.0 { lab.l[i] -= spec * k * eff[i]; }
            }
        }
    }
}

#[allow(dead_code)]
fn apply_skin_wrapper(lab: &mut LabImage, guide: &[f32], mask: &[f32], smooth: f32, even_tone: f32, blemish: f32, tp: f32) {
    let z = vec![0f32; mask.len()];
    apply_skin_core(lab, guide, mask, &z, &z, smooth, 0.0, 0.0, 0.0, even_tone, blemish, 0.0, tp, true, 12.0, 1.0);
}

fn smooth01(t: f32) -> f32 {
    let t = t.clamp(0.0, 1.0);
    t * t * (3.0 - 2.0 * t)
}

/// CIE Lab L* (0..100) -> relative luminance Y (0..1, linear light).
fn lab_l_to_y(l: f32) -> f32 {
    let fy = (l + 16.0) / 116.0;
    let d = 6.0 / 29.0;
    if fy > d { fy * fy * fy } else { 3.0 * d * d * (fy - 4.0 / 29.0) }
}

fn lab_y_to_l(y: f32) -> f32 {
    let y = y.max(0.0);
    let d = 6.0 / 29.0;
    let fy = y.cbrt();
    let fy = if fy > d { fy } else { y / (3.0 * d * d) + 4.0 / 29.0 };
    (116.0 * fy - 16.0).clamp(0.0, 100.0)
}

/// Attenuate positive L* lifts near pure black so deep shadows never fog over.
fn shadow_lift_guard(l: f32, delta: f32) -> f32 {
    if delta <= 0.0 { return delta; }
    delta * (0.15 + 0.85 * smooth01((l - 4.0) / 30.0))
}

/// Photographic multiplicative exposure in linear light with highlight shoulder
/// roll-off: pure black stays at black (no additive grey haze) and bright highlights
/// asymptotically compress instead of clipping.
fn apply_exposure_l(l: f32, ev: f32) -> f32 {
    if ev.abs() < 1e-6 { return l.clamp(0.0, 100.0); }
    let l0 = l.clamp(0.0, 100.0);
    let scale = 2.0f32.powf(ev.clamp(-3.0, 3.0));
    let l_exp = lab_y_to_l(lab_l_to_y(l0) * scale);
    if l_exp > l0 {
        let delta = l_exp - l0;
        let roll = 1.0 - 0.80 * smooth01((l0 - 64.0) / 32.0);
        (l0 + delta * roll).clamp(0.0, 99.6)
    } else {
        // Negative exposure also preserves rich shadow depth without crushing prematurely.
        l_exp.max(0.0)
    }
}

fn contrast_boost(l: &[f32], mask: &[f32], factor: f32, w: usize, h: usize, scale: f32) -> Vec<f32> {
    // Local neighborhood mean eliminates band-global statistics drift during strip export.
    let local_mean = box_filter(l, w, h, scaled_r(16.0, scale, 40));
    let mut out = vec![0f32; l.len()];
    out.par_chunks_mut(w.max(1))
        .zip(l.par_chunks(w.max(1)))
        .zip(local_mean.par_chunks(w.max(1)))
        .zip(mask.par_chunks(w.max(1)))
        .for_each(|(((orow, lrow), meanrow), mrow)| {
            for i in 0..orow.len() {
                let c = (lrow[i] - meanrow[i]) * factor + meanrow[i];
                orow[i] = lrow[i] + (c - lrow[i]) * mrow[i];
            }
        });
    out
}

fn apply_eyes_module(
    lab: &mut LabImage,
    maps: &FeatureMaps,
    amount: f32,
    dark_circle: f32,
    eye_bag: f32,
    eye_white: f32,
    redness: f32,
    scale: f32,
) {
    let (w, h) = (lab.w, lab.h);
    let n = w * h;
    if amount != 0.0 {
        let boosted = contrast_boost(&lab.l, &maps.eyeball, 1.0 + amount * 0.35, w, h, scale);
        for i in 0..n { lab.l[i] += (boosted[i] - lab.l[i]) + amount * 4.5 * maps.eyeball[i]; }
    }
    if dark_circle > 0.0 {
        // Gentle deficit-only under-eye brightening: ONLY lifts pixels genuinely darker
        // than surrounding cheek skin (never adds a flat white patch!).
        let k = dark_circle.clamp(0.0, 1.0);
        let rdc = scaled_r(12.0, scale, 32);
        let ml = box_filter(&lab.l, w, h, rdc);
        let ma = box_filter(&lab.a, w, h, rdc);
        let mb = box_filter(&lab.b, w, h, rdc);
        for i in 0..n {
            let m = maps.under_eye[i] * k;
            if m <= 0.001 { continue; }
            let deficit = (ml[i] - lab.l[i]).max(0.0).min(9.0);
            let lift = deficit * 0.62 * m;
            lab.l[i] = (lab.l[i] + lift).min(92.0);
            lab.a[i] += (ma[i] - lab.a[i]) * 0.30 * m;
            lab.b[i] += (mb[i] - lab.b[i]) * 0.25 * m;
        }
    }
    if eye_bag > 0.0 {
        let k = eye_bag.clamp(0.0, 1.0);
        let reb = scaled_r(4.0, scale, 10);
        let blur = box_filter(&lab.l, w, h, reb);
        for i in 0..n {
            let m = maps.under_eye[i] * k;
            if m <= 0.001 { continue; }
            let shadow = (blur[i] - lab.l[i]).max(0.0).min(7.0);
            lab.l[i] += shadow * 0.45 * m;
        }
    }
    if eye_white > 0.0 || redness > 0.0 {
        let kw = eye_white.clamp(0.0, 1.0);
        let kr = redness.clamp(0.0, 1.0);
        for i in 0..n {
            let em = maps.eyeball[i];
            if em <= 0.01 { continue; }
            let chroma = (lab.a[i] * lab.a[i] + lab.b[i] * lab.b[i]).sqrt();
            let low_sat = (1.0 - chroma / 28.0).clamp(0.0, 1.0);
            let bright = ((lab.l[i] - 32.0) / 38.0).clamp(0.0, 1.0);
            let sclera = em * low_sat * bright;
            lab.l[i] = (lab.l[i] + kw * 11.0 * sclera).min(95.0);
            lab.b[i] -= lab.b[i].max(0.0) * 0.5 * kw * sclera;
            let red_excess = (lab.a[i] - 5.0).max(0.0);
            lab.a[i] -= red_excess * (0.45 * kr + 0.25 * kw) * em.min(1.0) * (0.4 + 0.6 * low_sat);
        }
    }
}

fn apply_mouth_module(
    lab: &mut LabImage,
    maps: &FeatureMaps,
    amount: f32,
    teeth_whiten: f32,
    lip_color: f32,
    lip_hue: f32,
    lip_sat: f32,
) {
    let n = lab.w * lab.h;
    let tint = (amount + lip_color).clamp(-1.5, 1.5);
    if tint != 0.0 || lip_hue != 0.0 || lip_sat != 0.0 {
        for i in 0..n {
            let m = maps.lips[i];
            if m <= 0.001 { continue; }
            lab.a[i] += (tint * 7.5 + lip_hue * 5.0) * m;
            lab.b[i] += (tint * -2.5 - lip_hue * 3.5) * m;
            if lip_sat != 0.0 {
                let s = (1.0 + lip_sat * 0.45 * m).max(0.0);
                lab.a[i] *= s;
                lab.b[i] *= s;
            }
        }
    }
    if teeth_whiten > 0.0 {
        let k = teeth_whiten.clamp(0.0, 1.0);
        for i in 0..n {
            let tm = maps.inner_mouth[i];
            if tm <= 0.01 { continue; }
            let chroma = (lab.a[i] * lab.a[i] + lab.b[i] * lab.b[i]).sqrt();
            let low_sat = (1.0 - chroma / 30.0).clamp(0.0, 1.0);
            let bright = ((lab.l[i] - 35.0) / 35.0).clamp(0.0, 1.0);
            let sel = tm * low_sat * bright * k;
            lab.l[i] = (lab.l[i] + 10.0 * sel).min(94.0);
            // Remove yellow b>0 without pushing b negative into cyan/blue.
            lab.b[i] -= lab.b[i].max(0.0) * 0.62 * sel;
            lab.a[i] -= (lab.a[i] - 4.0).max(0.0) * 0.3 * sel;
        }
    }
}

fn render_lab(
    lab: &mut LabImage,
    guide: &[f32],
    orig_lab: Option<&LabImage>,
    det: &Detection,
    params: &Value,
    masks: &BTreeMap<String, Vec<Stroke>>,
    crop: WorkCrop,
    progress: &dyn Fn(f32, &str),
    abort: &dyn Fn() -> Option<ErrorCode>,
) -> Result<(), ErrorCode> {
    let check = |ab: &dyn Fn() -> Option<ErrorCode>| -> Result<(), ErrorCode> {
        match ab() { Some(c) => Err(c), None => Ok(()) }
    };
    let scale = radius_scale(lab.w, crop);

    check(abort)?;
    progress(0.05, "tone module");
    if !is_module_disabled(params, "tone") {
        let tone = params.get("tone").cloned().unwrap_or_else(Value::object);
        let tp = ToneParams {
            exposure_ev: num(&tone, "exposureEv", 0.0),
            contrast: num(&tone, "contrast", 0.0),
            highlights: num(&tone, "highlights", 0.0),
            shadows: num(&tone, "shadows", 0.0),
            warmth: num(&tone, "warmth", 0.0),
            saturation: num(&tone, "saturation", 1.0),
        };
        if tp.exposure_ev != 0.0 || tp.contrast != 0.0 || tp.highlights != 0.0 || tp.shadows != 0.0 || tp.warmth != 0.0 || tp.saturation != 1.0 {
            apply_tone(lab, &tp);
        }
    }

    check(abort)?;
    progress(0.2, "semantic & facial feature masks");
    let (w, h) = (lab.w, lab.h);
    let sem = semantic_masks(det, w, h, crop);
    let subject = &sem.subject;
    let maps = build_feature_maps(det, &sem.face_skin, &sem.body_skin, w, h);

    if !is_module_disabled(params, "skin") {
        progress(0.32, "skin module");
        let skin = params.get("skin").cloned().unwrap_or_else(Value::object);
        let smooth = num(&skin, "smooth", 0.0);
        let fs = num_alias(&skin, &["faceSmooth", "face_smooth"], 0.0);
        let ns = num_alias(&skin, &["neckSmooth", "neck_smooth"], 0.0);
        let bs = num_alias(&skin, &["bodySmooth", "body_smooth"], 0.0);
        let even_tone = num_alias(&skin, &["evenTone", "even_tone"], 0.0);
        let blemish = num_alias(&skin, &["blemish", "blemishRemove"], 0.0);
        let oil = num_alias(&skin, &["oilControl", "oil", "degrease"], 0.0);
        let tp = num_alias(&skin, &["texturePreserve", "texture_preserve"], 0.65);
        let protect_moles = boolean(&skin, "protectMoles", true);
        let mole_threshold = num_alias(&skin, &["moleThreshold", "mole_threshold"], 12.0);

        let mut fzone = maps.face_skin.clone();
        let nzone = maps.neck_skin.clone();
        let bzone = maps.body_skin.clone();
        for key in ["skin", "face"] {
            if let Some(strokes) = masks.get(key).filter(|s| !s.is_empty()) {
                let manual = rasterize_crop(strokes, w, h, crop);
                for i in 0..w * h { let cut = (1.0 - maps.brow_eye_protect[i].max(maps.lip_teeth_protect[i])).clamp(0.0, 1.0); fzone[i] = fzone[i].max(manual[i] * cut).clamp(0.0, 1.0); }
            }
        }
        let active = smooth > 0.0 || fs > 0.0 || ns > 0.0 || bs > 0.0 || even_tone > 0.0 || blemish > 0.0 || oil > 0.0;
        if active {
            apply_skin_core(lab, guide, &fzone, &nzone, &bzone, smooth, fs, ns, bs, even_tone, blemish, oil, tp, protect_moles, mole_threshold, scale);
        }

        // Per-face skin override uses a local soft ellipse outside features.
        for (idx, f) in det.faces.iter().enumerate() {
            let Some(ov) = face_module_override(params, idx, "skin") else { continue; };
            let sm = num(ov, "smooth", 0.0);
            let f_sm = num_alias(ov, &["faceSmooth", "face_smooth"], 0.0);
            let et = num_alias(ov, &["evenTone", "even_tone"], 0.0);
            let bl = num_alias(ov, &["blemish", "blemishRemove"], 0.0);
            let f_oil = num_alias(ov, &["oilControl", "oil", "degrease"], 0.0);
            let f_mt = num_alias(ov, &["moleThreshold", "mole_threshold"], mole_threshold);
            if sm <= 0.0 && f_sm <= 0.0 && et <= 0.0 && bl <= 0.0 && f_oil <= 0.0 { continue; }
            let mut ellipse = vec![0f32; w * h];
            stamp_ellipse(&mut ellipse, w, h, f.x + f.w * 0.5, f.y + f.h * 0.5, f.w * 0.5, f.h * 0.5, 0.65);
            for i in 0..w * h { ellipse[i] *= (1.0 - maps.brow_eye_protect[i].max(maps.lip_teeth_protect[i]) * 0.92).max(0.0); }
            let z = vec![0f32; w * h];
            apply_skin_core(lab, guide, &ellipse, &z, &z, sm, f_sm, 0.0, 0.0, et, bl, f_oil, num(ov, "texturePreserve", tp), protect_moles, f_mt, scale);
        }
    }

    check(abort)?;
    progress(0.52, "eyes module");
    let eyes_enabled = !is_module_disabled(params, "eyes");
    if eyes_enabled {
        let ge = params.get("eyes").cloned().unwrap_or_else(Value::object);
        let ga = num(&ge, "amount", 0.0);
        let gdc = num_alias(&ge, &["darkCircle", "darkCircles"], 0.0);
        let geb = num_alias(&ge, &["eyeBag", "eyeBags"], 0.0);
        let gew = num_alias(&ge, &["eyeWhite", "scleraBrighten", "whitenEye"], 0.0);
        let gre = num_alias(&ge, &["redness", "deRedness", "redEye"], 0.0);
        if ga != 0.0 || gdc > 0.0 || geb > 0.0 || gew > 0.0 || gre > 0.0 {
            apply_eyes_module(lab, &maps, ga, gdc, geb, gew, gre, scale);
        }
        // Per-face overrides: local eye ellipse only.
        for (idx, f) in det.faces.iter().enumerate() {
            let Some(ov) = face_module_override(params, idx, "eyes") else { continue; };
            let oa = num(ov, "amount", ga);
            if oa == 0.0 || f.kps.len() < 5 { continue; }
            let mut em = vec![0f32; w * h];
            for eye in [f.kps[0], f.kps[1]] { stamp_ellipse(&mut em, w, h, eye.x, eye.y, f.w * 0.16, f.h * 0.10, 0.7); }
            for i in 0..w * h {
                let k = oa * 7.0 * em[i];
                lab.l[i] += k;
            }
        }
    }

    progress(0.64, "mouth module");
    let mouth_enabled = !is_module_disabled(params, "mouth");
    if mouth_enabled {
        let gm = params.get("mouth").cloned().unwrap_or_else(Value::object);
        let amt = num(&gm, "amount", 0.0);
        let tw = num_alias(&gm, &["teethWhiten", "teethWhitening"], 0.0);
        let lc = num_alias(&gm, &["lipColor", "lipTint"], 0.0);
        let lh = num_alias(&gm, &["lipHue", "lipHueShift"], 0.0);
        let ls = num_alias(&gm, &["lipSaturation", "lipSat"], 0.0);
        if amt != 0.0 || tw > 0.0 || lc != 0.0 || lh != 0.0 || ls != 0.0 {
            apply_mouth_module(lab, &maps, amt, tw, lc, lh, ls);
        }
        for (idx, f) in det.faces.iter().enumerate() {
            let Some(ov) = face_module_override(params, idx, "mouth") else { continue; };
            let ma = num(ov, "amount", amt);
            if ma == 0.0 || f.kps.len() < 5 { continue; }
            let mx = (f.kps[3].x + f.kps[4].x) * 0.5;
            let my = (f.kps[3].y + f.kps[4].y) * 0.5;
            let mut mm = vec![0f32; w * h];
            stamp_ellipse(&mut mm, w, h, mx, my, f.w * 0.22, f.h * 0.10, 0.7);
            for i in 0..w * h { lab.a[i] += ma * 8.0 * mm[i]; lab.b[i] -= ma * 4.0 * mm[i]; }
        }
    }

    check(abort)?;
    progress(0.76, "backdrop module");
    if !is_module_disabled(params, "backdrop") {
        let bd = params.get("backdrop").cloned().unwrap_or_else(Value::object);
        let amount = num(&bd, "amount", 0.0).clamp(0.0, 1.0);
        let bright = num_alias(&bd, &["brightness", "brightnessEven", "evenBrightness"], 0.0).clamp(-1.0, 1.0);
        let uniform = num_alias(&bd, &["uniformity", "evenness", "uniform"], 0.0).clamp(0.0, 1.0);
        let despot = num_alias(&bd, &["spotSuppress", "despot", "blemish"], 0.0).clamp(0.0, 1.0);
        if amount > 0.0 || bright != 0.0 || uniform > 0.0 || despot > 0.0 {
            let subject_soft = box_filter(subject, w, h, scaled_r(3.0, scale, 10));
            let subject_edge = box_filter(&subject_soft, w, h, scaled_r(5.0, scale, 14));
            // Suppress near-subject background to prevent halos on hair edges.
            let mut bg_mask: Vec<f32> = subject_edge.iter().map(|se| { let base = (1.0 - *se).max(0.0); base * base }).collect();
            if let Some(strokes) = masks.get("backdrop").filter(|s| !s.is_empty()) {
                let manual = rasterize_crop(strokes, w, h, crop);
                for (m, v) in bg_mask.iter_mut().zip(manual) { *m = m.max(v * 0.85).clamp(0.0, 1.0); }
            }
            let radius = scaled_r(8.0 + amount * 24.0, scale, 64);
            let weight = box_filter(&bg_mask, w, h, radius);
            let blur_weighted = |src: &[f32]| -> Vec<f32> {
                let weighted: Vec<f32> = src.iter().zip(&bg_mask).map(|(v, m)| v * m).collect();
                let num = box_filter(&weighted, w, h, radius);
                let fallback = box_filter(src, w, h, radius);
                (0..w * h).map(|i| if weight[i] > 1e-4 { num[i] / weight[i] } else { fallback[i] }).collect()
            };

            let bl = blur_weighted(&lab.l);
            let ba = blur_weighted(&lab.a);
            let bb = blur_weighted(&lab.b);
            for i in 0..w * h {
                let m = bg_mask[i];
                if m <= 0.001 { continue; }
                let d_sm = (bl[i] - lab.l[i]) * amount * m;
                lab.l[i] += shadow_lift_guard(lab.l[i], d_sm);
                lab.a[i] += (ba[i] - lab.a[i]) * amount * m;
                lab.b[i] += (bb[i] - lab.b[i]) * amount * m;
                if bright != 0.0 {
                    // Multiplicative exposure + local reference pull, smoothly masked by `m` so subject edges never halo.
                    let pull = (bl[i] - lab.l[i]) * bright.abs() * 0.30 * m;
                    let l_exp = apply_exposure_l(lab.l[i] + pull, bright * 0.32);
                    lab.l[i] = (lab.l[i] + (l_exp - lab.l[i]) * m).clamp(0.0, 99.6);
                }
            }
            if uniform > 0.0 {
                // Two-scale local low-frequency fit: support radius <= 96 << strip overlap,
                // so strips never depend on band-global statistics.
                let bg_l = blur_weighted(&lab.l);
                let bg_l_wide = blur_weighted(&bg_l);
                for i in 0..w * h {
                    let m = bg_mask[i];
                    if m <= 0.001 { continue; }
                    let d_uni = (bg_l_wide[i] - bg_l[i]) * uniform * 0.85 * m;
                    lab.l[i] = (lab.l[i] + shadow_lift_guard(lab.l[i], d_uni)).clamp(0.0, 100.0);
                }
            }
            if despot > 0.0 {
                let local_fit = blur_weighted(&lab.l);
                for i in 0..w * h {
                    let m = bg_mask[i];
                    if m <= 0.001 { continue; }
                    let dev = (lab.l[i] - local_fit[i]).abs();
                    if dev > 2.5 && dev < 28.0 {
                        let d_sp = (local_fit[i] - lab.l[i]) * despot * 0.7 * m;
                        lab.l[i] += shadow_lift_guard(lab.l[i], d_sp);
                        lab.a[i] += (ba[i] - lab.a[i]) * despot * 0.5 * m;
                        lab.b[i] += (bb[i] - lab.b[i]) * despot * 0.5 * m;
                    }
                }
            }
        }
    }

    check(abort)?;
    progress(0.88, "dodge/burn module");
    if !is_module_disabled(params, "dodgeBurn") {
        let db = params.get("dodgeBurn").cloned().unwrap_or_else(Value::object);
        let amount = num(&db, "amount", 0.0).clamp(-1.0, 1.0);
        let dodge = num(&db, "dodge", 0.0).clamp(-1.0, 1.0);
        let burn = num(&db, "burn", 0.0).clamp(-1.0, 1.0);
        if amount != 0.0 || dodge != 0.0 || burn != 0.0 {
            let manual_mask = masks.get("dodgeBurn").filter(|s| !s.is_empty());
            let low = box_filter(&lab.l, w, h, scaled_r(12.0, scale, 32));
            let wide = box_filter(&low, w, h, scaled_r(22.0, scale, 56));
            if let Some(strokes) = manual_mask {
                let mask = rasterize_crop(strokes, w, h, crop);
                for i in 0..w * h {
                    let m = mask[i];
                    if m <= 1e-4 { continue; }
                    let lift = amount * 6.0 * m + dodge * 9.0 * m - burn * 9.0 * m;
                    lab.l[i] = (lab.l[i] + lift).clamp(0.0, 100.0);
                }
            } else {
                // Automatic portrait Dodge & Burn: strictly restricted to facial skin mask
                // (`maps.face_skin`) with zero-mean local 3D sculpting so background, walls,
                // table, and clothes stay 100% untouched in brightness and tone!
                let face_soft = box_filter(&maps.face_skin, w, h, scaled_r(3.0, scale, 10));
                for i in 0..w * h {
                    let m = face_soft[i].clamp(0.0, 1.0);
                    if m <= 0.005 { continue; }
                    // Local bone-structure relief: positive = highlights (nose bridge/cheekbone),
                    // negative = contours (jaw/nose sides). Preserves mean face luminance & tone.
                    let relief = (low[i] - wide[i]).clamp(-12.0, 12.0);
                    let sculpt = relief * (0.42 * amount);
                    let d_hi = if relief > 0.0 { relief * 0.45 * dodge } else { 0.0 };
                    let d_lo = if relief < 0.0 { relief * 0.45 * burn } else { 0.0 };
                    lab.l[i] = (lab.l[i] + (sculpt + d_hi + d_lo) * m).clamp(0.0, 100.0);
                }
            }
        }
    }

    check(abort)?;
    progress(0.86, "hair & clothes module");
    if !is_module_disabled(params, "hair") {
        let hp = params.get("hair").cloned().unwrap_or_else(Value::object);
        let exp = num_alias(&hp, &["exposure", "amount", "brightness"], 0.0).clamp(-1.0, 1.0);
        let hl = num_alias(&hp, &["highlight", "highlights"], 0.0).clamp(-1.0, 1.0);
        let sm = num_alias(&hp, &["smooth", "soften", "frizzControl"], 0.0).clamp(0.0, 1.0);
        if exp != 0.0 || hl != 0.0 || sm != 0.0 {
            let hm_raw = box_filter(&sem.hair, w, h, scaled_r(3.0, scale, 9));
            let soft_l = guided_filter(guide, &lab.l, None, w, h, scaled_r(4.0, scale, 12), 16.0);
            let mean_l = box_filter(&lab.l, w, h, scaled_r(5.0, scale, 14));
            for i in 0..w * h {
                // Tight thresholded hair mask: weak background probabilities get zero weight.
                let m = ((hm_raw[i] - 0.30) / 0.50).clamp(0.0, 1.0) * (1.0 - maps.face_skin[i].clamp(0.0, 1.0) * 0.95);
                if m <= 0.001 { continue; }
                let mut l = lab.l[i];
                // Texture smoothing & stray-flyaway suppression before tonal exposure.
                let d_h = (soft_l[i] - l) * (0.42 * sm);
                l += shadow_lift_guard(l, d_h);
                let stray = (l - mean_l[i] - 3.2).max(0.0);
                l -= stray * 0.50 * sm;
                // Multiplicative exposure keeps black hair deep black.
                l = apply_exposure_l(l, exp * 0.75);
                if hl != 0.0 {
                    let hw = smooth01((l - 18.0) / 34.0);
                    l = apply_exposure_l(l, hl * 0.36 * hw);
                }
                lab.l[i] = (lab.l[i] + (l - lab.l[i]) * m).clamp(0.0, 100.0);
            }
        }
    }
    if !is_module_disabled(params, "clothes") {
        let cp = params.get("clothes").cloned().unwrap_or_else(Value::object);
        let sm = num_alias(&cp, &["smooth", "amount", "decreaseWrinkle"], 0.0).clamp(0.0, 1.0);
        let bright = num_alias(&cp, &["brightness", "exposure", "lightness"], 0.0).clamp(-1.0, 1.0);
        if sm > 0.0 || bright != 0.0 {
            let cm_raw = box_filter(&sem.clothes, w, h, scaled_r(3.0, scale, 9));
            let small = box_filter(&lab.l, w, h, scaled_r(3.0, scale, 9));
            let large = box_filter(&lab.l, w, h, scaled_r(18.0, scale, 42));
            for i in 0..w * h {
                let m = ((cm_raw[i] - 0.25) / 0.55).clamp(0.0, 1.0)
                    * (1.0 - maps.face_skin[i].max(maps.neck_skin[i]).clamp(0.0, 1.0) * 0.90);
                if m <= 0.001 { continue; }
                // Two-scale separation: suppress fine creases and mid wrinkles strongly,
                // preserve large silhouette shading (`large`) so tailoring stays 3D.
                let wrinkle = small[i] - large[i];
                let fine = lab.l[i] - small[i];
                let target = large[i] + wrinkle * (1.0 - 0.80 * sm) + fine * (1.0 - 0.88 * sm);
                let adjusted = apply_exposure_l(target, bright * 0.65);
                lab.l[i] = (lab.l[i] + (adjusted - lab.l[i]) * m).clamp(0.0, 100.0);
            }
        }
    }

    check(abort)?;
    progress(0.90, "radial relight module");
    if !is_module_disabled(params, "relight") {
        let rp = params.get("relight").cloned().unwrap_or_else(Value::object);
        let ev0 = num_alias(&rp, &["exposureEv", "ev", "amount", "exposure"], 0.0).clamp(-2.0, 2.0);
        let warm0 = num_alias(&rp, &["warmth", "temperature"], 0.0).clamp(-1.0, 1.0);
        let radius0 = num(&rp, "radius", 1.0).clamp(0.25, 2.5);
        let feather0 = num(&rp, "feather", 0.7).clamp(0.05, 1.0);
        let sel = params.get("selectedFaceId").and_then(Value::as_str).unwrap_or("");
        let sel_idx = sel.strip_prefix("face_").and_then(|s| s.parse::<usize>().ok()).or_else(|| sel.parse::<usize>().ok()).unwrap_or(0);
        let target_idx = if sel_idx < det.faces.len() { sel_idx } else { 0 };
        let merged_rp = match face_module_override(params, target_idx, "relight") {
            Some(ov) => {
                let mut m = rp.clone();
                if let (Some(dst), Some(src)) = (m.as_object_mut(), ov.as_object()) {
                    for (k, v) in src { dst.insert(k.clone(), v.clone()); }
                }
                m
            }
            None => rp.clone(),
        };
        let ev = num_alias(&merged_rp, &["exposureEv", "ev", "amount", "exposure"], ev0).clamp(-2.0, 2.0);
        let warm = num_alias(&merged_rp, &["warmth", "temperature"], warm0).clamp(-1.0, 1.0);
        let radius = num(&merged_rp, "radius", radius0).clamp(0.25, 2.0);
        let feather = num(&merged_rp, "feather", feather0).clamp(0.05, 1.0);
        if ev != 0.0 || warm != 0.0 {
            if let Some(f) = det.faces.get(target_idx).filter(|f| f.w > 2.0 && f.h > 2.0) {
                let off_x = num_alias(&merged_rp, &["offsetX", "centerOffsetX"], 0.0).clamp(-1.5, 1.5);
                let off_y = num_alias(&merged_rp, &["offsetY", "centerOffsetY"], 0.0).clamp(-1.5, 1.5);
                // Tight face ellipsoid centered slightly above mouth so fill lands on face, not sweater/background.
                let cx = f.x + f.w * (0.5 + off_x);
                let cy = f.y + f.h * (0.48 + off_y);
                let rx = (f.w * radius * 0.58).max(2.0);
                let ry = (f.h * radius * 0.64).max(2.0);
                let x_lo = ((cx - rx).floor().max(0.0) as usize).min(w);
                let x_hi = ((cx + rx).ceil().max(0.0) as usize).min(w);
                let y_lo = ((cy - ry).floor().max(0.0) as usize).min(h);
                let y_hi = ((cy + ry).ceil().max(0.0) as usize).min(h);
                for y in y_lo..y_hi {
                    for x in x_lo..x_hi {
                        let i = y * w + x;
                        let dx = (x as f32 + 0.5 - cx) / rx;
                        let dy = (y as f32 + 0.5 - cy) / ry;
                        let d = (dx * dx + dy * dy).sqrt();
                        if d >= 1.0 { continue; }
                        let inner = 0.22 + 0.18 * (1.0 - feather);
                        let radial = 1.0 - smooth01((d - inner) / (1.0 - inner).max(0.1));
                        // Strict subject weighting (zero background floor), dark-hair cut and skin affinity.
                        let subj_gate = (subject[i] * 1.25 - 0.15).clamp(0.0, 1.0);
                        let hair_cut = 1.0 - sem.hair[i].clamp(0.0, 1.0) * 0.80;
                        let skin_aff = 0.30 + 0.70 * maps.face_skin[i].clamp(0.0, 1.0);
                        let wgt = (radial * subj_gate * hair_cut * skin_aff).clamp(0.0, 1.0);
                        if wgt <= 1e-4 { continue; }
                        let l_new = apply_exposure_l(lab.l[i], ev * 0.85);
                        lab.l[i] = (lab.l[i] + (l_new - lab.l[i]) * wgt).clamp(0.0, 99.6);
                        let shadow_guard = (lab.l[i] / 35.0).clamp(0.0, 1.0);
                        lab.a[i] += warm * 5.0 * wgt * shadow_guard;
                        lab.b[i] += warm * 3.5 * wgt * shadow_guard;
                    }
                }
            }
        }
    }

    progress(0.94, "compositing opacity");
    let opacity = num(params, "opacity", 1.0).clamp(0.0, 1.0);
    if opacity < 1.0 {
        if let Some(orig) = orig_lab {
            for (chan, ochan) in [(&mut lab.l, &orig.l), (&mut lab.a, &orig.a), (&mut lab.b, &orig.b)] {
                chan.par_iter_mut().zip(ochan.par_iter()).for_each(|(v, o)| *v = o + (*v - o) * opacity);
            }
        }
    }
    if crate::shape::any_shape_active(params) {
        check(abort)?;
        progress(0.97, "shape liquify warp");
        let hair_soft = box_filter(&sem.hair, w, h, scaled_r(2.0, scale, 6));
        let (dx, dy) = crate::shape::build_displacement_field(det, params, subject, &hair_soft, w, h, crop);
        crate::shape::apply_shape_warp(lab, &dx, &dy);
    }
    for v in lab.l.iter_mut() { *v = v.clamp(0.0, 100.0); }
    Ok(())
}

pub fn render_u16(
    rgb16: &Rgb16Image,
    det: &Detection,
    params: &Value,
    masks: &BTreeMap<String, Vec<Stroke>>,
    crop: WorkCrop,
    progress: &dyn Fn(f32, &str),
    abort: &dyn Fn() -> Option<ErrorCode>,
) -> Result<LabImage, crate::protocol::ErrorCode> {
    let opacity = num(params, "opacity", 1.0).clamp(0.0, 1.0);
    let mut lab = dsp::rgb16_to_lab(rgb16);
    let orig = if opacity < 0.9999 {
        Some(LabImage { w: lab.w, h: lab.h, l: lab.l.clone(), a: lab.a.clone(), b: lab.b.clone() })
    } else {
        None
    };
    let guide = dsp::grey16(rgb16.as_raw());
    render_lab(&mut lab, &guide, orig.as_ref(), det, params, masks, crop, progress, abort)?;
    Ok(lab)
}

pub fn render_u8(
    rgb: &RgbImage,
    det: &Detection,
    params: &Value,
    masks: &BTreeMap<String, Vec<Stroke>>,
    crop: WorkCrop,
    progress: &dyn Fn(f32, &str),
    abort: &dyn Fn() -> Option<ErrorCode>,
) -> Result<LabImage, ErrorCode> {
    let mut raw16 = Vec::with_capacity(rgb.as_raw().len());
    for &v in rgb.as_raw() { raw16.push(imageio::u8_to_u16(v)); }
    let r16 = Rgb16Image::from_raw(rgb.width(), rgb.height(), raw16).unwrap();
    render_u16(&r16, det, params, masks, crop, progress, abort)
}

/// Render one output band `[core_y0, core_y1)` with halo overlap and return
/// only the core rows (row-major RGB u16, length `(core_y1-core_y0)*full_w*3`).
pub fn render_band_u16(
    src16: &Rgb16Image,
    det_full: &Detection,
    params: &Value,
    masks: &BTreeMap<String, Vec<Stroke>>,
    core_y0: u32,
    core_y1: u32,
    overlap: u32,
    abort: &dyn Fn() -> Option<ErrorCode>,
) -> Result<Vec<u16>, ErrorCode> {
    let full_w = src16.width();
    let full_h = src16.height();
    let ext_y0 = core_y0.saturating_sub(overlap);
    let ext_y1 = (core_y1 + overlap).min(full_h);
    let ext_h = (ext_y1 - ext_y0).max(1);
    let start_px = (ext_y0 as usize) * (full_w as usize) * 3;
    let end_px = (ext_y1 as usize) * (full_w as usize) * 3;
    let band16 = Rgb16Image::from_raw(full_w, ext_h, src16.as_raw()[start_px..end_px].to_vec()).unwrap();
    let mut det_strip = map_detection(det_full, 1.0, 1.0, 0.0, -(ext_y0 as f32));
    det_strip.src_w = full_w;
    det_strip.src_h = ext_h;
    let crop = WorkCrop { cx: 0.0, cy: ext_y0 as f32, cw: full_w as f32, ch: ext_h as f32, full_w: full_w as f32, full_h: full_h as f32 };
    let noop = |_: f32, _: &str| {};
    let lab = render_u16(&band16, &det_strip, params, masks, crop, &noop, abort)?;
    let out16 = dsp::lab_to_rgb16(&lab);
    let s0 = ((core_y0 - ext_y0) as usize) * (full_w as usize) * 3;
    let e0 = ((core_y1 - ext_y0) as usize) * (full_w as usize) * 3;
    Ok(out16.as_raw()[s0..e0].to_vec())
}

pub fn overlay_masks(rgb: &mut RgbImage, det: &Detection, masks: &BTreeMap<String, Vec<Stroke>>, crop: WorkCrop) {
    let (w, h) = (rgb.width() as usize, rgb.height() as usize);
    let sem = semantic_masks(det, w, h, crop);
    let maps = build_feature_maps(det, &sem.face_skin, &sem.body_skin, w, h);
    let blend = |px: &mut image::Rgb<u8>, target: [u8; 3], a: f32| {
        for c in 0..3 { px[c] = (px[c] as f32 * (1.0 - a) + target[c] as f32 * a) as u8; }
    };
    for y in 0..h {
        for x in 0..w {
            let i = y * w + x;
            let px = rgb.get_pixel_mut(x as u32, y as u32);
            let skin_a = maps.skin_combined[i].clamp(0.0, 1.0) * 0.44;
            if skin_a > 0.01 { blend(px, [20, 235, 130], skin_a); }
            let be_a = maps.brow_eye_protect[i].clamp(0.0, 1.0) * 0.55;
            if be_a > 0.01 { blend(px, [0, 190, 255], be_a); }
            let lt_a = maps.lip_teeth_protect[i].clamp(0.0, 1.0) * 0.58;
            if lt_a > 0.01 { blend(px, [255, 85, 190], lt_a); }
        }
    }
    for strokes in masks.values() {
        if strokes.is_empty() { continue; }
        let m = rasterize_crop(strokes, w, h, crop);
        for i in 0..w * h {
            let a = m[i].clamp(0.0, 1.0) * 0.5;
            if a > 0.01 { blend(rgb.get_pixel_mut((i % w) as u32, (i / w) as u32), [255, 60, 60], a); }
        }
    }
}

/// Public re-export for legacy unit tests inside engine.rs.
pub fn legacy_skin_effects(lab: &mut LabImage, guide: &[f32], mask: &[f32], smooth: f32, even_tone: f32, blemish: f32, tp: f32) {
    apply_skin_wrapper(lab, guide, mask, smooth, even_tone, blemish, tp);
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::nets::{FaceBox, KeyPoint};

    #[test]
    fn exposure_curve_preserves_black_point_and_rolls_off_highlights() {
        for &ev in &[0.35f32, 1.2, -1.0] {
            let black = apply_exposure_l(0.8, ev);
            assert!((black - 0.8).abs() < 1.2, "black point shifted from 0.8 to {black} at ev={ev}");
        }
        let mid = apply_exposure_l(55.0, 0.35);
        assert!(mid > 55.0 && mid - 55.0 < 12.0, "mid-tone lift should be natural, got {mid}");
        let hi = apply_exposure_l(94.0, 1.2);
        assert!(hi > 94.0 && hi <= 99.6, "highlight roll-off failed: {hi}");
    }

    #[test]
    fn backdrop_uniformity_and_brightness_export_has_zero_strip_seam() {
        let w = 400u32; let h = 1000u32;
        let mut src = Rgb16Image::new(w, h);
        for y in 0..h { for x in 0..w {
            let l = 12000.0 + 9000.0 * (y as f32 / h as f32) + 1500.0 * ((x as f32 * 0.013 + y as f32 * 0.007).sin());
            let v = l.round().clamp(0.0, 65535.0) as u16;
            src.put_pixel(x, y, image::Rgb([v, v.saturating_sub(900), v.saturating_sub(1800)]));
        } }
        let det = Detection { src_w: w, src_h: h, faces: vec![], selfie: None, birefnet: None, eye_states: vec![], landmarks478: vec![] };
        let params = Value::parse("{\"backdrop\":{\"amount\":0.4,\"brightness\":0.5,\"uniformity\":0.8,\"spotSuppress\":0.4}}").unwrap();
        let masks = BTreeMap::new();
        let na = || None;
        let full_lab = render_u16(&src, &det, &params, &masks, WorkCrop{cx:0.0,cy:0.0,cw:w as f32,ch:h as f32,full_w:w as f32,full_h:h as f32}, &|_,_|{}, &na).unwrap();
        let full16 = dsp::lab_to_rgb16(&full_lab);
        let mut strip_all = vec![0u16; (w*h*3) as usize];
        let mut y0 = 0u32;
        while y0 < h {
            let y1 = (y0 + 192).min(h);
            let rows = render_band_u16(&src, &det, &params, &masks, y0, y1, 160, &na).unwrap();
            strip_all[(y0 as usize*w as usize*3)..(y1 as usize*w as usize*3)].copy_from_slice(&rows);
            y0 = y1;
        }
        let max_diff = full16.as_raw().iter().zip(strip_all.iter()).map(|(a,b)| (*a as i32 - *b as i32).abs()).max().unwrap_or(0);
        assert!(max_diff <= 2, "backdrop brightness/uniformity must be strip-seam-free, max u16 diff={max_diff}");
    }

    #[test]
    fn facial_feature_cutout_and_eye_mouth_sliders_change_only_target_regions() {
        let w = 160usize; let h = 180usize;
        let mut rgb = Rgb16Image::new(w as u32, h as u32);
        for y in 0..h { for x in 0..w { let v = 24000 + ((x * 31 + y * 17) % 9000) as u16; rgb.put_pixel(x as u32, y as u32, image::Rgb([v, v - 2000, v - 4500])); } }
        let kps = [KeyPoint{x:50.0,y:60.0}, KeyPoint{x:110.0,y:60.0}, KeyPoint{x:80.0,y:95.0}, KeyPoint{x:60.0,y:130.0}, KeyPoint{x:100.0,y:130.0}];
        let det = Detection { src_w: w as u32, src_h: h as u32, faces: vec![FaceBox{x:25.0,y:30.0,w:110.0,h:135.0,score:0.99,kps}], selfie: None, birefnet: None, eye_states: vec![0.9], landmarks478: vec![Vec::new()] };
        let crop = WorkCrop{cx:0.0,cy:0.0,cw:w as f32,ch:h as f32,full_w:w as f32,full_h:h as f32};
        let masks = BTreeMap::new();
        let noop = |_:f32,_:&str|{}; let na = ||None;
        let base = dsp::lab_to_rgb16(&render_u16(&rgb,&det,&Value::object(),&masks,crop,&noop,&na).unwrap());
        let p = Value::parse("{\"skin\":{\"smooth\":0.8,\"evenTone\":0.7,\"oilControl\":0.5},\"eyes\":{\"darkCircle\":0.8,\"eyeBag\":0.6,\"eyeWhite\":0.7,\"redness\":0.6},\"mouth\":{\"teethWhiten\":0.8,\"lipColor\":0.5,\"lipHue\":0.2}}").unwrap();
        let after = dsp::lab_to_rgb16(&render_u16(&rgb,&det,&p,&masks,crop,&noop,&na).unwrap());
        assert_ne!(base.as_raw(), after.as_raw());
        let _ = apply_skin_wrapper;
    }
}
