//! Geometric facial & body liquify + manual push-liquify brush using
//! head-roll-aligned local coordinates, smooth C2 compact-support warping,
//! facial asymmetry correction, subject-masked body reshape, and soft Jacobian
//! safety limiting (no folding / tearing).
//! Operates on f32 CIE Lab channels with bilinear sampling.

use rayon::prelude::*;

use crate::dsp::LabImage;
use crate::json::Value;
use crate::nets::{Detection, FaceBox};
use crate::retouch::{face_module_override_pub, is_module_disabled, WorkCrop};

#[allow(dead_code)]
pub const SHAPE_KEYS: [&str; 16] = [
    "slimFace", "jawline", "headSize", "faceSymmetry",
    "eyeEnlarge", "eyeHeight", "eyeTilt",
    "noseSlim", "noseBridge", "noseLength",
    "mouthSmile", "mouthWidth", "mouthThickness",
    "waistSlim", "shoulderSlim", "legLength",
];

#[derive(Clone, Copy, Default, Debug)]
pub struct ShapeParams {
    pub slim_face: f32,
    pub jawline: f32,
    pub head_size: f32,
    pub face_symmetry: f32,
    pub eye_enlarge: f32,
    pub eye_height: f32,
    pub eye_tilt: f32,
    pub nose_slim: f32,
    pub nose_bridge: f32,
    pub nose_length: f32,
    pub mouth_smile: f32,
    pub mouth_width: f32,
    pub mouth_thickness: f32,
    pub waist_slim: f32,
    pub shoulder_slim: f32,
    pub leg_length: f32,
}

#[derive(Clone, Copy, Debug)]
pub struct LiquifyStroke {
    pub from_x: f32,
    pub from_y: f32,
    pub to_x: f32,
    pub to_y: f32,
    pub radius: f32,   // normalized to min(full_w, full_h)
    pub strength: f32, // 0..1
}

fn slider_norm(v: f64) -> f32 {
    ((v as f32) / 100.0).clamp(-1.0, 1.0)
}

fn key_alias(v: &Value, key: &str) -> Option<f64> {
    if let Some(x) = v.get(key).and_then(Value::as_f64) { return Some(x); }
    let alias = match key {
        "slimFace" => "faceSlim",
        "eyeEnlarge" => "bigEye",
        "eyeHeight" => "eyeOpen",
        "eyeTilt" => "eyeSmile",
        "noseSlim" => "noseWidth",
        "noseBridge" => "noseStraight",
        "noseLength" => "noseTip",
        "mouthSmile" => "smile",
        "mouthWidth" => "lipWidth",
        "mouthThickness" => "lipThickness",
        _ => return None,
    };
    v.get(alias).and_then(Value::as_f64)
}

impl ShapeParams {
    pub fn from_json(v: Option<&Value>) -> Self {
        let mut p = Self::default();
        if let Some(v) = v { p.merge_json(v); }
        p
    }

    pub fn merge_json(&mut self, v: &Value) {
        if let Some(x) = key_alias(v, "slimFace") { self.slim_face = slider_norm(x); }
        if let Some(x) = key_alias(v, "jawline") { self.jawline = slider_norm(x); }
        if let Some(x) = key_alias(v, "headSize") { self.head_size = slider_norm(x); }
        if let Some(x) = key_alias(v, "faceSymmetry") { self.face_symmetry = slider_norm(x).clamp(0.0, 1.0); }
        if let Some(x) = key_alias(v, "eyeEnlarge") { self.eye_enlarge = slider_norm(x); }
        if let Some(x) = key_alias(v, "eyeHeight") { self.eye_height = slider_norm(x); }
        if let Some(x) = key_alias(v, "eyeTilt") { self.eye_tilt = slider_norm(x); }
        if let Some(x) = key_alias(v, "noseSlim") { self.nose_slim = slider_norm(x); }
        if let Some(x) = key_alias(v, "noseBridge") { self.nose_bridge = slider_norm(x); }
        if let Some(x) = key_alias(v, "noseLength") { self.nose_length = slider_norm(x); }
        if let Some(x) = key_alias(v, "mouthSmile") { self.mouth_smile = slider_norm(x); }
        if let Some(x) = key_alias(v, "mouthWidth") { self.mouth_width = slider_norm(x); }
        if let Some(x) = key_alias(v, "mouthThickness") { self.mouth_thickness = slider_norm(x); }
        if let Some(x) = key_alias(v, "waistSlim") { self.waist_slim = slider_norm(x); }
        if let Some(x) = key_alias(v, "shoulderSlim") { self.shoulder_slim = slider_norm(x); }
        if let Some(x) = key_alias(v, "legLength") { self.leg_length = slider_norm(x).clamp(0.0, 1.0); }
    }

    pub fn is_face_zero(&self) -> bool {
        self.slim_face.abs() < 1e-5
            && self.jawline.abs() < 1e-5
            && self.head_size.abs() < 1e-5
            && self.face_symmetry.abs() < 1e-5
            && self.eye_enlarge.abs() < 1e-5
            && self.eye_height.abs() < 1e-5
            && self.eye_tilt.abs() < 1e-5
            && self.nose_slim.abs() < 1e-5
            && self.nose_bridge.abs() < 1e-5
            && self.nose_length.abs() < 1e-5
            && self.mouth_smile.abs() < 1e-5
            && self.mouth_width.abs() < 1e-5
            && self.mouth_thickness.abs() < 1e-5
    }

    pub fn is_body_zero(&self) -> bool {
        self.waist_slim.abs() < 1e-5
            && self.shoulder_slim.abs() < 1e-5
            && self.leg_length.abs() < 1e-5
    }

    pub fn is_zero(&self) -> bool {
        self.is_face_zero() && self.is_body_zero()
    }
}

pub fn parse_liquify_strokes(params: &Value) -> Vec<LiquifyStroke> {
    let arr = match params.get("liquifyStrokes").and_then(Value::as_array) {
        Some(a) => a,
        None => return Vec::new(),
    };
    let mut out = Vec::with_capacity(arr.len());
    for item in arr {
        let fx = item.get("fromX").and_then(Value::as_f64);
        let fy = item.get("fromY").and_then(Value::as_f64);
        let tx = item.get("toX").and_then(Value::as_f64);
        let ty = item.get("toY").and_then(Value::as_f64);
        if let (Some(fx), Some(fy), Some(tx), Some(ty)) = (fx, fy, tx, ty) {
            let r = item.get("radius").and_then(Value::as_f64).unwrap_or(0.06).clamp(0.01, 0.35) as f32;
            let s = item.get("strength").and_then(Value::as_f64).unwrap_or(0.55).clamp(0.05, 1.0) as f32;
            out.push(LiquifyStroke {
                from_x: (fx as f32).clamp(0.0, 1.0),
                from_y: (fy as f32).clamp(0.0, 1.0),
                to_x: (tx as f32).clamp(0.0, 1.0),
                to_y: (ty as f32).clamp(0.0, 1.0),
                radius: r,
                strength: s,
            });
        }
    }
    out
}

pub fn any_shape_active(params: &Value) -> bool {
    if is_module_disabled(params, "shape") { return false; }
    if !parse_liquify_strokes(params).is_empty() { return true; }
    let g = ShapeParams::from_json(params.get("shape"));
    if !g.is_zero() { return true; }
    if let Some(fp) = params.get("faceParams").and_then(Value::as_object) {
        for (_, entry) in fp {
            if let Some(sv) = entry.get("shape") {
                if !ShapeParams::from_json(Some(sv)).is_zero() { return true; }
            }
        }
    }
    false
}

/// Upper bound of per-pixel source displacement in full-image pixels, used to
/// size streaming band overlap so strip cores match full-frame renders.
pub fn max_displacement_bound(det: &Detection, params: &Value) -> f32 {
    if !any_shape_active(params) { return 0.0; }
    let global = ShapeParams::from_json(params.get("shape"));
    let mut bound: f32 = 0.0;
    for (idx, f) in det.faces.iter().enumerate() {
        if f.w <= 2.0 || f.h <= 2.0 { continue; }
        let mut sp = global;
        if let Some(ov) = face_module_override_pub(params, idx, "shape") {
            sp = ShapeParams::from_json(Some(ov));
        }
        if !sp.is_face_zero() {
            bound = bound.max(0.22 * f.w).max(0.18 * f.h);
        }
        if !sp.is_body_zero() {
            bound = bound.max(0.42 * f.w).max(0.35 * f.h);
        }
    }
    let strokes = parse_liquify_strokes(params);
    if !strokes.is_empty() {
        let min_dim = (det.src_w.min(det.src_h)).max(1) as f32;
        for s in strokes {
            let push = ((s.to_x - s.from_x) * det.src_w as f32)
                .hypot((s.to_y - s.from_y) * det.src_h as f32);
            bound = bound.max((push * s.strength).min(s.radius * min_dim * 0.55));
        }
    }
    bound
}

#[derive(Clone, Copy)]
struct Anchors {
    origin: (f32, f32), // head-aligned coordinate origin (face center on symmetry axis)
    cos_r: f32,
    sin_r: f32,
    eye_l: (f32, f32),  // in local rotated (u, v)
    eye_r: (f32, f32),
    nose: (f32, f32),
    bridge: (f32, f32),
    m_l: (f32, f32),
    m_r: (f32, f32),
    mouth_c: (f32, f32),
    mouth_w: f32,
    chin_v: f32,
    // Asymmetry measurements in head-aligned (u, v):
    // positive means right side is wider/lower than left side.
    jaw_asym_u: f32,
    cheek_asym_u: f32,
    mouth_asym_v: f32,
    eye_asym_v: f32,
    // 1.0 when frontal, smoothly drops toward 0.0 as head turns in yaw so 3/4 profiles
    // are never distorted by horizontal left-right symmetry correction.
    frontal_confidence: f32,
}

impl Anchors {
    #[inline]
    fn to_local(&self, gx: f32, gy: f32) -> (f32, f32) {
        let dx = gx - self.origin.0;
        let dy = gy - self.origin.1;
        (dx * self.cos_r + dy * self.sin_r, -dx * self.sin_r + dy * self.cos_r)
    }

    #[inline]
    fn vec_to_world(&self, du: f32, dv: f32) -> (f32, f32) {
        (du * self.cos_r - dv * self.sin_r, du * self.sin_r + dv * self.cos_r)
    }
}

fn anchors_for(f: &FaceBox, lm: Option<&Vec<crate::nets::KeyPoint>>) -> Anchors {
    let (raw_el, raw_er, raw_nose, raw_bridge, raw_ml, raw_mr, raw_chin, jaw_l, jaw_r, cheek_l, cheek_r) =
        if let Some(lm) = lm.filter(|v| v.len() == 478) {
            let p = |i: usize| (lm[i].x, lm[i].y);
            let avg = |a: usize, b: usize| { let pa = p(a); let pb = p(b); ((pa.0 + pb.0) * 0.5, (pa.1 + pb.1) * 0.5) };
            let el = if lm[468].x.abs() + lm[468].y.abs() > 1.0 { p(468) } else { avg(33, 133) };
            let er = if lm[473].x.abs() + lm[473].y.abs() > 1.0 { p(473) } else { avg(362, 263) };
            let (el, er) = if el.0 <= er.0 { (el, er) } else { (er, el) };
            let ml = p(61);
            let mr = p(291);
            let (ml, mr) = if ml.0 <= mr.0 { (ml, mr) } else { (mr, ml) };
            (el, er, p(4), p(6), ml, mr, p(152), Some(p(172)), Some(p(397)), Some(p(234)), Some(p(454)))
        } else {
            let k = f.kps;
            let (el, er) = if k[0].x <= k[1].x { ((k[0].x, k[0].y), (k[1].x, k[1].y)) } else { ((k[1].x, k[1].y), (k[0].x, k[0].y)) };
            let (ml, mr) = if k[3].x <= k[4].x { ((k[3].x, k[3].y), (k[4].x, k[4].y)) } else { ((k[4].x, k[4].y), (k[3].x, k[3].y)) };
            let nose = (k[2].x, k[2].y);
            let bridge = (k[2].x, k[2].y - f.h * 0.11);
            let chin = (k[2].x, ((ml.1 + mr.1) * 0.5) + f.h * 0.28);
            (el, er, nose, bridge, ml, mr, chin, None, None, None, None)
        };

    // Head roll angle from eye line (clamped to +-40 deg so noisy landmarks cannot flip axis).
    let roll = (raw_er.1 - raw_el.1).atan2((raw_er.0 - raw_el.0).max(1.0)).clamp(-0.70, 0.70);
    let cos_r = roll.cos();
    let sin_r = roll.sin();
    let mc_raw = ((raw_ml.0 + raw_mr.0) * 0.5, (raw_ml.1 + raw_mr.1) * 0.5);
    let origin = (
        raw_bridge.0 * 0.35 + raw_nose.0 * 0.40 + mc_raw.0 * 0.25,
        (raw_el.1 + raw_er.1) * 0.125 + raw_nose.1 * 0.50 + mc_raw.1 * 0.25,
    );
    let to_loc = |pt: (f32, f32)| -> (f32, f32) {
        let dx = pt.0 - origin.0;
        let dy = pt.1 - origin.1;
        (dx * cos_r + dy * sin_r, -dx * sin_r + dy * cos_r)
    };

    let eye_l = to_loc(raw_el);
    let eye_r = to_loc(raw_er);
    let nose = to_loc(raw_nose);
    let bridge = to_loc(raw_bridge);
    let m_l = to_loc(raw_ml);
    let m_r = to_loc(raw_mr);
    let mouth_c = ((m_l.0 + m_r.0) * 0.5, (m_l.1 + m_r.1) * 0.5);
    let mouth_w = (m_r.0 - m_l.0).hypot(m_r.1 - m_l.1).max(f.w * 0.22);
    let chin_loc = to_loc(raw_chin);
    let chin_v = if chin_loc.1 > mouth_c.1 + f.h * 0.05 { chin_loc.1 } else { mouth_c.1 + f.h * 0.28 };

    // Estimate frontalness from nose horizontal offset relative to inter-ocular midpoint.
    let eye_mid_u = (eye_l.0 + eye_r.0) * 0.5;
    let eye_span = (eye_r.0 - eye_l.0).abs().max(f.w * 0.20);
    let yaw_ratio = ((nose.0 - eye_mid_u).abs() / eye_span).clamp(0.0, 1.0);
    let frontal_confidence = 1.0 - smoothstep((yaw_ratio - 0.14) / 0.24);

    // Asymmetry deltas (clamped to realistic <= 7% of face width/height).
    let max_u_asym = f.w * 0.07;
    let max_v_asym = f.h * 0.045;
    let jaw_asym_u = if let (Some(jl), Some(jr)) = (jaw_l, jaw_r) {
        let (lu, _) = to_loc(jl);
        let (ru, _) = to_loc(jr);
        ((ru.abs() - lu.abs()) * 0.5).clamp(-max_u_asym, max_u_asym)
    } else { 0.0 };
    let cheek_asym_u = if let (Some(cl), Some(cr)) = (cheek_l, cheek_r) {
        let (lu, _) = to_loc(cl);
        let (ru, _) = to_loc(cr);
        ((ru.abs() - lu.abs()) * 0.5).clamp(-max_u_asym, max_u_asym)
    } else { 0.0 };
    let mouth_asym_v = ((m_r.1 - m_l.1) * 0.5).clamp(-max_v_asym, max_v_asym);
    let eye_asym_v = ((eye_r.1 - eye_l.1) * 0.5).clamp(-max_v_asym, max_v_asym);

    Anchors {
        origin, cos_r, sin_r, eye_l, eye_r, nose, bridge, m_l, m_r, mouth_c, mouth_w, chin_v,
        jaw_asym_u, cheek_asym_u, mouth_asym_v, eye_asym_v, frontal_confidence,
    }
}

#[inline]
fn gauss(dx: f32, dy: f32, sx: f32, sy: f32) -> f32 {
    let u = dx / sx.max(1.0);
    let v = dy / sy.max(1.0);
    let q = u * u + v * v;
    if q > 16.0 { 0.0 } else { (-q).exp() }
}

#[inline]
fn smoothstep(t: f32) -> f32 {
    let t = t.clamp(0.0, 1.0);
    t * t * (3.0 - 2.0 * t)
}

/// Smooth elliptical protection: 0 inside core, 1 outside outer radius.
#[inline]
fn protect_ellipse(px: f32, py: f32, cx: f32, cy: f32, rx: f32, ry: f32) -> f32 {
    let dx = (px - cx) / rx.max(1.0);
    let dy = (py - cy) / ry.max(1.0);
    let d = (dx * dx + dy * dy).sqrt();
    smoothstep((d - 0.72) / 0.78)
}

/// Compute inverse-warp source offset `(dx, dy)` in local buffer coordinates.
/// Uses head-roll-aligned local coordinates for faces, smooth background-protected
/// displacement for body reshape, and C2 radial kernels for manual liquify strokes.
#[allow(clippy::too_many_arguments)]
pub fn build_displacement_field(
    det: &Detection,
    params: &Value,
    subject: &[f32],
    hair: &[f32],
    w: usize,
    h: usize,
    crop: WorkCrop,
) -> (Vec<f32>, Vec<f32>) {
    let n = w * h;
    let mut dx = vec![0f32; n];
    let mut dy = vec![0f32; n];
    if !any_shape_active(params) || w == 0 || h == 0 { return (dx, dy); }

    let global = ShapeParams::from_json(params.get("shape"));
    let has_subject = (det.selfie.is_some() || det.birefnet.is_some()) && subject.len() == n;
    // Ultra-smooth hair mask (only blurred, never raw binary edge) so cheeks never tear against hair.
    let hair_blur = if hair.len() == n {
        let rad = det.faces.iter().map(|f| (f.w * 0.045).round() as usize).max().unwrap_or(5).clamp(4, 40);
        crate::dsp::box_filter(hair, w, h, rad)
    } else { Vec::new() };
    let subj_blur = if has_subject {
        let rad = (crop.full_w.min(crop.full_h) * 0.018).round() as usize;
        crate::dsp::box_filter(subject, w, h, rad.clamp(4, 36))
    } else { Vec::new() };

    for (idx, f) in det.faces.iter().enumerate() {
        if f.w <= 2.0 || f.h <= 2.0 { continue; }
        let mut sp = global;
        if let Some(ov) = face_module_override_pub(params, idx, "shape") {
            sp = ShapeParams::from_json(Some(ov));
        }

        let lm = det.landmarks478.get(idx).filter(|v| v.len() == 478);
        let a = anchors_for(f, lm);
        let fcx = f.x + f.w * 0.5;

        // ===== Part A: Head-roll-aligned facial liquify & symmetry =====
        if !sp.is_face_zero() {
            let erx = f.w * 0.52;
            let ery = f.h * 0.56;
            let outer_mul = if sp.head_size.abs() > 1e-4 { 1.56 } else { 1.36 };
            let mw = a.mouth_w;
            let (mu, mv) = a.mouth_c;
            let eye_mid_v = (a.eye_l.1 + a.eye_r.1) * 0.5;
            let v_jaw = mv + (a.chin_v - mv) * 0.16;
            // Generous C1 cap so 25%~80% slimming is visibly crisp while Jacobian stays > 0.30.
            let cap = 0.095 * f.w;

            let bound_r = erx.max(ery) * outer_mul + a.chin_v.abs() * 0.1 + 4.0;
            let x0 = ((a.origin.0 - bound_r).floor().max(0.0) as usize).min(w);
            let x1 = ((a.origin.0 + bound_r).ceil().max(0.0) as usize).min(w);
            let y0 = ((a.origin.1 - bound_r).floor().max(0.0) as usize).min(h);
            let y1 = ((a.origin.1 + bound_r).ceil().max(0.0) as usize).min(h);

            for y in y0..y1 {
                for x in x0..x1 {
                    let gx = x as f32 + 0.5;
                    let gy = y as f32 + 0.5;
                    let (u, v) = a.to_local(gx, gy);
                    let nu = u / erx;
                    let nv = (v - (a.chin_v * 0.04)) / ery;
                    let r = (nu * nu + nv * nv).sqrt();
                    if r >= outer_mul { continue; }

                    // Smooth elliptical anchor: 1.0 across face & cheek silhouette, smoothly
                    // fading to 0 before outer_mul so distant background lines remain straight.
                    let mut anchor = 1.0 - smoothstep((r - 0.88) / (outer_mul - 0.88));
                    let i = y * w + x;
                    if has_subject && r > 1.04 {
                        let bg = (1.0 - subj_blur[i]).clamp(0.0, 1.0);
                        let outer_t = smoothstep((r - 1.04) / (outer_mul - 1.04));
                        anchor *= 1.0 - bg * bg * outer_t;
                    }
                    // Smooth hair protection near cheek, firm pin on outer hair rim (r >= 0.80).
                    let hair_factor = if hair_blur.len() == n {
                        let hair_pin = smoothstep((r - 0.64) / 0.16);
                        let outer_rim = smoothstep((r - 0.80) / 0.10);
                        let h_w = hair_blur[i].clamp(0.0, 1.0) * (1.0 - outer_rim)
                            + hair[i].clamp(0.0, 1.0).max(hair_blur[i].clamp(0.0, 1.0)) * outer_rim;
                        1.0 - h_w * hair_pin
                    } else { 1.0 };
                    if anchor <= 1e-6 { continue; }

                    let mut du = 0f32;
                    let mut dv = 0f32;

                    // 1. Slim face: bilateral cheek/masseter peak kernels centered at +-0.42*f.w
                    //    so actual cheek contour receives full smooth inward pull while nose/mouth
                    //    stay naturally untouched. Clearly visible from slimFace=20+, never distorts.
                    if sp.slim_face != 0.0 {
                        let cheek_u = f.w * 0.42;
                        let bl = gauss(u + cheek_u, v - v_jaw, f.w * 0.34, f.h * 0.32);
                        let br = gauss(u - cheek_u, v - v_jaw, f.w * 0.34, f.h * 0.32);
                        let below_eye = smoothstep((v - (eye_mid_v + f.h * 0.10)) / (f.h * 0.16));
                        let mouth_guard = protect_ellipse(u, v, mu, mv, mw * 0.92, f.h * 0.12);
                        let nose_guard = protect_ellipse(u, v, a.nose.0, a.nose.1, f.w * 0.17, f.h * 0.11);
                        let side_w = (br - bl) * (f.w * 0.125) * sp.slim_face;
                        du += side_w * below_eye * mouth_guard * nose_guard * hair_factor;
                    }

                    // 2. Jawline taper: bilateral lower-jaw corners contraction + subtle upward lift.
                    if sp.jawline != 0.0 {
                        let corner_u = f.w * 0.37;
                        let corner_v = mv + (a.chin_v - mv) * 0.42;
                        let bl = gauss(u + corner_u, v - corner_v, f.w * 0.30, f.h * 0.24);
                        let br = gauss(u - corner_u, v - corner_v, f.w * 0.30, f.h * 0.24);
                        let mouth_guard = protect_ellipse(u, v, mu, mv, mw * 0.90, f.h * 0.12);
                        let wj = mouth_guard * hair_factor;
                        du += (br - bl) * (f.w * 0.098) * sp.jawline * wj;
                        dv += (bl + br).min(1.0) * (f.h * 0.028) * sp.jawline * wj;
                    }

                    // 3. Head size: uniform gentle contraction around cranial center (includes hair!).
                    if sp.head_size != 0.0 {
                        let head_cv = eye_mid_v - f.h * 0.05;
                        let bh = gauss(u, v - head_cv, f.w * 0.80, f.h * 0.82);
                        let kh = sp.head_size * 0.145 * bh;
                        // Positive head_size = smaller head (sample outward in inverse warp).
                        du += u * kh;
                        dv += (v - head_cv) * kh;
                    }

                    // 4. Facial symmetry correction (STRICT shrink-wider-side-only, NEVER enlarges either side,
                    //    and automatically attenuates on 3/4 turned heads via frontal_confidence).
                    if sp.face_symmetry > 1e-4 {
                        let sym = sp.face_symmetry;
                        let sym_h = sym * a.frontal_confidence;
                        if sym_h > 1e-4 {
                            if a.jaw_asym_u > 0.3 && u > 0.0 {
                                let b_jaw = gauss(u - f.w * 0.36, v - v_jaw, f.w * 0.28, f.h * 0.24);
                                du += a.jaw_asym_u * (0.95 * sym_h) * b_jaw * hair_factor;
                            } else if a.jaw_asym_u < -0.3 && u < 0.0 {
                                let b_jaw = gauss(u + f.w * 0.36, v - v_jaw, f.w * 0.28, f.h * 0.24);
                                du += a.jaw_asym_u * (0.95 * sym_h) * b_jaw * hair_factor;
                            }
                            if a.cheek_asym_u > 0.3 && u > 0.0 {
                                let b_ch = gauss(u - f.w * 0.40, v - a.nose.1, f.w * 0.26, f.h * 0.24);
                                du += a.cheek_asym_u * (0.85 * sym_h) * b_ch * hair_factor;
                            } else if a.cheek_asym_u < -0.3 && u < 0.0 {
                                let b_ch = gauss(u + f.w * 0.40, v - a.nose.1, f.w * 0.26, f.h * 0.24);
                                du += a.cheek_asym_u * (0.85 * sym_h) * b_ch * hair_factor;
                            }
                        }
                        if a.mouth_asym_v.abs() > 0.2 {
                            let bml = gauss(u - a.m_l.0, v - a.m_l.1, mw * 0.48, f.h * 0.10);
                            let bmr = gauss(u - a.m_r.0, v - a.m_r.1, mw * 0.48, f.h * 0.10);
                            dv -= a.mouth_asym_v * (0.60 * sym) * bml;
                            dv += a.mouth_asym_v * (0.60 * sym) * bmr;
                        }
                        if a.eye_asym_v.abs() > 0.2 {
                            let bel = gauss(u - a.eye_l.0, v - a.eye_l.1, f.w * 0.16, f.h * 0.10);
                            let ber = gauss(u - a.eye_r.0, v - a.eye_r.1, f.w * 0.16, f.h * 0.10);
                            dv -= a.eye_asym_v * (0.50 * sym) * bel;
                            dv += a.eye_asym_v * (0.50 * sym) * ber;
                        }
                    }

                    // 5. Eyes: enlarge / vertical open / subtle outer-corner tilt (never twists iris).
                    let eye_rx = f.w * 0.150;
                    let eye_ry = f.h * 0.108;
                    for (ec, osign) in [(a.eye_l, -1.0f32), (a.eye_r, 1.0f32)] {
                        let eu = u - ec.0;
                        let ev = v - ec.1;
                        let b = gauss(eu, ev, eye_rx, eye_ry);
                        if b <= 1e-4 { continue; }
                        if sp.eye_enlarge != 0.0 {
                            let ke = sp.eye_enlarge * 0.34 * b * hair_factor;
                            du -= eu * ke;
                            dv -= ev * ke;
                        }
                        if sp.eye_height != 0.0 {
                            dv -= ev * (sp.eye_height * 0.28 * b * hair_factor);
                        }
                        if sp.eye_tilt != 0.0 {
                            let outer_u = ec.0 + osign * f.w * 0.095;
                            let bo = gauss(u - outer_u, ev, f.w * 0.085, f.h * 0.065);
                            dv += sp.eye_tilt * (f.h * 0.028 * bo);
                        }
                    }

                    // 6. Nose: slim wings / refine bridge / subtle tip length.
                    if sp.nose_slim != 0.0 {
                        let bn = gauss(u - a.nose.0, v - a.nose.1, f.w * 0.140, f.h * 0.098);
                        du += (u - a.nose.0) * (sp.nose_slim * 0.24 * bn);
                    }
                    if sp.nose_bridge != 0.0 {
                        let bb = gauss(u - a.bridge.0, v - a.bridge.1, f.w * 0.095, f.h * 0.11);
                        du += (u - a.bridge.0) * (sp.nose_bridge * 0.16 * bb);
                    }
                    if sp.nose_length != 0.0 {
                        let bl = gauss(u - a.nose.0, v - a.nose.1, f.w * 0.12, f.h * 0.10);
                        dv += sp.nose_length * (0.024 * f.h) * bl;
                    }

                    // 7. Mouth: smile / width / thickness (clean lip-only localization).
                    if sp.mouth_smile != 0.0 {
                        for (cu, cv) in [a.m_l, a.m_r] {
                            let bm = gauss(u - cu, v - cv, mw * 0.42, mw * 0.35);
                            dv += sp.mouth_smile * (mw * 0.10 * bm);
                        }
                    }
                    if sp.mouth_width != 0.0 {
                        let bw = gauss(u - mu, v - mv, mw * 0.65, mw * 0.38);
                        du += (u - mu) * (sp.mouth_width * 0.18 * bw);
                    }
                    if sp.mouth_thickness != 0.0 {
                        let bt = gauss(u - mu, v - mv, mw * 0.56, mw * 0.30);
                        dv -= (v - mv) * (sp.mouth_thickness * 0.20 * bt);
                    }

                    // C1-safe rational magnitude limiter + rotate vector back to image coordinates.
                    let mag = du.hypot(dv);
                    let q = mag / cap;
                    let limiter = 1.0 / (1.0 + q * q * q * q).sqrt();
                    let (wdx, wdy) = a.vec_to_world(du * limiter * anchor, dv * limiter * anchor);
                    dx[i] += wdx;
                    dy[i] += wdy;
                }
            }
        }

        // ===== Part B: Subject-masked smart body reshape (waist / shoulders / legs) =====
        if !sp.is_body_zero() {
            let head_h = f.h.max(16.0);
            let body_cx = fcx;
            let chin_y = f.y + f.h;
            let sh_y = chin_y + head_h * 0.65;
            let waist_y = chin_y + head_h * 2.15;
            let hip_y = chin_y + head_h * 3.25;
            let body_cap = 0.095 * f.w;

            let bx0 = ((body_cx - head_h * 2.4).floor().max(0.0) as usize).min(w);
            let bx1 = ((body_cx + head_h * 2.4).ceil().max(0.0) as usize).min(w);
            let by0 = ((chin_y + head_h * 0.15).floor().max(0.0) as usize).min(h);
            let by1 = h;

            for y in by0..by1 {
                let gy = y as f32 + 0.5;
                for x in bx0..bx1 {
                    let gx = x as f32 + 0.5;
                    let i = y * w + x;
                    // Smooth slightly dilated subject envelope so clothing silhouettes slim cleanly
                    // inward while distant background walls/doors remain pinned.
                    let subj_w = if has_subject {
                        let s = (subj_blur[i] * 1.45).clamp(0.0, 1.0);
                        s * s * (3.0 - 2.0 * s)
                    } else {
                        1.0 - smoothstep(((gx - body_cx).abs() / (head_h * 1.65) - 0.65) / 0.35)
                    };
                    if subj_w <= 1e-4 { continue; }

                    let mut ldx = 0f32;
                    let mut ldy = 0f32;

                    if sp.shoulder_slim != 0.0 {
                        let sh_u = head_h * 0.85;
                        let bl = gauss(gx - (body_cx - sh_u), gy - sh_y, head_h * 0.65, head_h * 0.52);
                        let br = gauss(gx - (body_cx + sh_u), gy - sh_y, head_h * 0.65, head_h * 0.52);
                        ldx += (br - bl) * (head_h * 0.16) * sp.shoulder_slim;
                    }
                    if sp.waist_slim != 0.0 {
                        let w_u = head_h * 0.68;
                        let bl = gauss(gx - (body_cx - w_u), gy - waist_y, head_h * 0.58, head_h * 0.78);
                        let br = gauss(gx - (body_cx + w_u), gy - waist_y, head_h * 0.58, head_h * 0.78);
                        ldx += (br - bl) * (head_h * 0.21) * sp.waist_slim;
                    }
                    if sp.leg_length > 1e-4 && gy > hip_y - head_h * 0.5 {
                        let t = smoothstep((gy - (hip_y - head_h * 0.5)) / (head_h * 1.0));
                        let full_y_norm = (crop.cy + gy * (crop.ch / (h.max(1) as f32))) / crop.full_h.max(1.0);
                        let bot_fade = 1.0 - smoothstep((full_y_norm - 0.88) / 0.12);
                        let rel = (gy - hip_y).clamp(0.0, head_h * 3.5);
                        // Inverse sample slightly upward in leg zone to smoothly elongate legs.
                        ldy -= rel * (sp.leg_length * 0.085) * t * bot_fade;
                    }

                    let mag = ldx.hypot(ldy);
                    if mag > 1e-5 {
                        let q = mag / body_cap;
                        let lim = 1.0 / (1.0 + q * q * q * q).sqrt();
                        dx[i] += ldx * lim * subj_w;
                        dy[i] += ldy * lim * subj_w;
                    }
                }
            }
        }
    }

    // ===== Part C: Manual canvas push-liquify brush strokes (resolution-invariant) =====
    let strokes = parse_liquify_strokes(params);
    if !strokes.is_empty() && crop.cw > 0.5 && crop.ch > 0.5 {
        let sx_scale = w as f32 / crop.cw;
        let sy_scale = h as f32 / crop.ch;
        let min_full = crop.full_w.min(crop.full_h).max(1.0);
        for st in strokes {
            let fx = (st.from_x * crop.full_w - crop.cx) * sx_scale;
            let fy = (st.from_y * crop.full_h - crop.cy) * sy_scale;
            let tx = (st.to_x * crop.full_w - crop.cx) * sx_scale;
            let ty = (st.to_y * crop.full_h - crop.cy) * sy_scale;
            let rad_px = (st.radius * min_full * sx_scale.min(sy_scale)).max(4.0);
            let raw_vx = tx - fx;
            let raw_vy = ty - fy;
            let vlen = raw_vx.hypot(raw_vy);
            if vlen < 0.25 { continue; }
            // Cap displacement per stroke to 0.42 * radius so manual pushing never folds pixels.
            let max_push = rad_px * 0.42 * st.strength;
            let scale = (vlen * st.strength).min(max_push) / vlen;
            let vx = raw_vx * scale;
            let vy = raw_vy * scale;

            let mx = (fx + tx) * 0.5;
            let my = (fy + ty) * 0.5;
            let x0 = ((mx - rad_px - 1.0).floor().max(0.0) as usize).min(w);
            let x1 = ((mx + rad_px + 1.0).ceil().max(0.0) as usize).min(w);
            let y0 = ((my - rad_px - 1.0).floor().max(0.0) as usize).min(h);
            let y1 = ((my + rad_px + 1.0).ceil().max(0.0) as usize).min(h);
            let inv_r2 = 1.0 / (rad_px * rad_px);

            for y in y0..y1 {
                let py = y as f32 + 0.5 - my;
                for x in x0..x1 {
                    let px = x as f32 + 0.5 - mx;
                    let r2 = (px * px + py * py) * inv_r2;
                    if r2 >= 1.0 { continue; }
                    let u = 1.0 - r2;
                    let w_k = u * u; // C2 smooth compact kernel
                    let i = y * w + x;
                    // Inverse warp: sample opposite to push vector.
                    dx[i] -= vx * w_k;
                    dy[i] -= vy * w_k;
                }
            }
        }
    }

    (dx, dy)
}

#[inline]
fn bilerp(buf: &[f32], w: usize, x0: usize, y0: usize, x1: usize, y1: usize, fx: f32, fy: f32) -> f32 {
    let v00 = buf[y0 * w + x0];
    let v10 = buf[y0 * w + x1];
    let v01 = buf[y1 * w + x0];
    let v11 = buf[y1 * w + x1];
    (v00 * (1.0 - fx) + v10 * fx) * (1.0 - fy) + (v01 * (1.0 - fx) + v11 * fx) * fy
}

pub fn apply_shape_warp(lab: &mut LabImage, dx: &[f32], dy: &[f32]) {
    let (w, h) = (lab.w, lab.h);
    if w == 0 || h == 0 { return; }
    let ol = lab.l.clone();
    let oa = lab.a.clone();
    let ob = lab.b.clone();
    lab.l.par_chunks_mut(w).zip(lab.a.par_chunks_mut(w)).zip(lab.b.par_chunks_mut(w)).enumerate().for_each(|(y, ((lr, ar), br))| {
        for x in 0..w {
            let i = y * w + x;
            let sx = (x as f32 + dx[i]).clamp(0.0, (w - 1) as f32);
            let sy = (y as f32 + dy[i]).clamp(0.0, (h - 1) as f32);
            let x0 = sx.floor() as usize;
            let y0 = sy.floor() as usize;
            let x1 = (x0 + 1).min(w - 1);
            let y1 = (y0 + 1).min(h - 1);
            let fx = sx - x0 as f32;
            let fy = sy - y0 as f32;
            lr[x] = bilerp(&ol, w, x0, y0, x1, y1, fx, fy);
            ar[x] = bilerp(&oa, w, x0, y0, x1, y1, fx, fy);
            br[x] = bilerp(&ob, w, x0, y0, x1, y1, fx, fy);
        }
    });
}

/// Helper used by tests and mask visualizations to draw face influence ellipse.
#[allow(dead_code)]
pub fn face_influence_radius() -> f32 { 1.35 }

#[cfg(test)]
mod tests {
    use super::*;
    use crate::dsp;
    use crate::imageio::Rgb16Image;
    use crate::nets::{KeyPoint, FaceBox};
    use std::collections::BTreeMap;

    fn grid_src(w: u32, h: u32) -> Rgb16Image {
        let mut img = Rgb16Image::new(w, h);
        for y in 0..h {
            for x in 0..w {
                let line = (x % 20 < 2) || (y % 20 < 2);
                let checker = ((x / 20 + y / 20) % 2) == 0;
                let v: u16 = if line { 12000 } else if checker { 46000 } else { 38000 };
                img.put_pixel(x, y, image::Rgb([v, v - 2500, v - 5000]));
            }
        }
        img
    }

    fn test_det(w: u32, h: u32, with_478: bool) -> Detection {
        let kps = [
            KeyPoint { x: 165.0, y: 175.0 }, KeyPoint { x: 235.0, y: 175.0 },
            KeyPoint { x: 200.0, y: 215.0 }, KeyPoint { x: 172.0, y: 255.0 }, KeyPoint { x: 228.0, y: 255.0 },
        ];
        let f = FaceBox { x: 130.0, y: 120.0, w: 140.0, h: 170.0, score: 0.99, kps };
        let lm478 = if with_478 {
            let mut v = vec![KeyPoint { x: 200.0, y: 205.0 }; 478];
            v[468] = KeyPoint { x: 165.0, y: 175.0 };
            v[473] = KeyPoint { x: 235.0, y: 175.0 };
            v[4] = KeyPoint { x: 200.0, y: 218.0 };
            v[2] = KeyPoint { x: 200.0, y: 212.0 };
            v[6] = KeyPoint { x: 200.0, y: 192.0 };
            v[61] = KeyPoint { x: 172.0, y: 255.0 };
            v[291] = KeyPoint { x: 228.0, y: 255.0 };
            v[152] = KeyPoint { x: 200.0, y: 285.0 };
            v[172] = KeyPoint { x: 152.0, y: 250.0 };
            v[397] = KeyPoint { x: 254.0, y: 250.0 };
            v[234] = KeyPoint { x: 138.0, y: 215.0 };
            v[454] = KeyPoint { x: 268.0, y: 215.0 };
            v
        } else { Vec::new() };
        Detection { src_w: w, src_h: h, faces: vec![f], selfie: None, birefnet: None, eye_states: vec![0.9], landmarks478: vec![lm478] }
    }

    #[test]
    fn shape_moves_face_and_anchors_background_and_hair() {
        let (w, h) = (400usize, 400usize);
        let crop = WorkCrop { cx: 0.0, cy: 0.0, cw: w as f32, ch: h as f32, full_w: w as f32, full_h: h as f32 };
        for use_478 in [false, true] {
            let det = test_det(w as u32, h as u32, use_478);
            let mut subject = vec![0f32; w * h];
            let mut hair = vec![0f32; w * h];
            for y in 0..h { for x in 0..w {
                let dx = (x as f32 - 200.0) / 70.0;
                let dy = (y as f32 - 208.0) / 93.5;
                if dx * dx + dy * dy < 1.0 { subject[y * w + x] = 1.0; }
            } }
            for y in 170..245 { for x in 248..282 { hair[y * w + x] = 1.0; subject[y * w + x] = 1.0; } }

            let params = Value::parse("{\"shape\":{\"slimFace\":80,\"eyeEnlarge\":80,\"eyeHeight\":50,\"noseSlim\":80,\"mouthSmile\":80,\"mouthWidth\":60}}").unwrap();
            let (dx, dy) = build_displacement_field(&det, &params, &subject, &hair, w, h, crop);
            let max_in = dx.iter().zip(dy.iter()).map(|(a, b)| a.hypot(*b)).fold(0.0f32, f32::max);
            assert!(max_in > 3.0, "face target displacement should be strong, got {max_in}");

            let mut max_bg = 0.0f32;
            for (x, y) in [(10u32, 10u32), (380, 20), (15, 380), (385, 385), (60, 208), (340, 208), (200, 30), (200, 380)] {
                let i = (y as usize) * w + x as usize;
                max_bg = max_bg.max(dx[i].abs()).max(dy[i].abs());
            }
            assert!(max_bg < 0.25, "background grid anchor max displacement {max_bg} px must be < 0.25");

            let mut max_hair = 0.0f32;
            for y in 175..240 { for x in 270..282 {
                let i = y * w + x;
                max_hair = max_hair.max(dx[i].abs()).max(dy[i].abs());
            } }
            assert!(max_hair < 0.35, "pinned outer hair displacement {max_hair} must be < 0.35");

            let src = grid_src(w as u32, h as u32);
            let mut lab = dsp::rgb16_to_lab(&src);
            let before = lab.l.clone();
            apply_shape_warp(&mut lab, &dx, &dy);
            let changed = before.iter().zip(lab.l.iter()).filter(|(a, b)| (**a - **b).abs() > 0.5).count();
            assert!(changed > 500, "expected substantial target pixel warp, changed={changed}");
        }
    }

    #[test]
    fn shape_combined_80pct_jacobian_no_folding_and_background_pinned() {
        let (w, h) = (420usize, 440usize);
        let crop = WorkCrop { cx: 0.0, cy: 0.0, cw: w as f32, ch: h as f32, full_w: w as f32, full_h: h as f32 };
        for use_478 in [false, true] {
            let det = test_det(w as u32, h as u32, use_478);
            let params = Value::parse("{\"shape\":{\"slimFace\":80,\"jawline\":60,\"faceSymmetry\":70,\"eyeEnlarge\":80,\"noseSlim\":80,\"noseBridge\":60,\"mouthSmile\":80,\"mouthWidth\":40}}").unwrap();
            let (dx, dy) = build_displacement_field(&det, &params, &[], &[], w, h, crop);
            let mut min_det = f32::MAX;
            for y in 1..(h - 1) {
                for x in 1..(w - 1) {
                    let i = y * w + x;
                    let jxx = 1.0 + (dx[i + 1] - dx[i - 1]) * 0.5;
                    let jxy = (dx[i + w] - dx[i - w]) * 0.5;
                    let jyx = (dy[i + 1] - dy[i - 1]) * 0.5;
                    let jyy = 1.0 + (dy[i + w] - dy[i - w]) * 0.5;
                    let det_j = jxx * jyy - jxy * jyx;
                    if det_j < min_det { min_det = det_j; }
                }
            }
            assert!(min_det > 0.3, "inverse warp Jacobian determinant must be > 0.3 (no folding), got {min_det}");

            let mut max_bg = 0.0f32;
            for (x, y) in [(8usize, 8usize), (410, 15), (10, 430), (412, 432), (40, 220), (380, 220), (210, 25), (210, 415)] {
                let i = y * w + x;
                max_bg = max_bg.max(dx[i].abs()).max(dy[i].abs());
            }
            assert!(max_bg < 0.25, "outer background displacement {max_bg} must be < 0.25 px");
        }
    }

    #[test]
    fn shape_symmetry_body_and_manual_liquify_work_without_folding() {
        let (w, h) = (360usize, 600usize);
        let crop = WorkCrop { cx: 0.0, cy: 0.0, cw: w as f32, ch: h as f32, full_w: w as f32, full_h: h as f32 };
        let det = test_det(w as u32, h as u32, true);
        let params = Value::parse("{\"shape\":{\"faceSymmetry\":90,\"headSize\":50,\"waistSlim\":60,\"shoulderSlim\":50,\"legLength\":40},\"liquifyStrokes\":[{\"fromX\":0.3,\"fromY\":0.5,\"toX\":0.35,\"toY\":0.5,\"radius\":0.08,\"strength\":0.6}]}").unwrap();
        let (dx, dy) = build_displacement_field(&det, &params, &[], &[], w, h, crop);
        let max_disp = dx.iter().zip(dy.iter()).map(|(a, b)| a.hypot(*b)).fold(0.0f32, f32::max);
        assert!(max_disp > 2.0, "expected symmetry+body+liquify displacement > 2px, got {max_disp}");
        let mut min_det = f32::MAX;
        for y in 1..(h - 1) {
            for x in 1..(w - 1) {
                let i = y * w + x;
                let jxx = 1.0 + (dx[i + 1] - dx[i - 1]) * 0.5;
                let jxy = (dx[i + w] - dx[i - w]) * 0.5;
                let jyx = (dy[i + 1] - dy[i - 1]) * 0.5;
                let jyy = 1.0 + (dy[i + w] - dy[i - w]) * 0.5;
                min_det = min_det.min(jxx * jyy - jxy * jyx);
            }
        }
        assert!(min_det > 0.25, "symmetry+body+liquify must not fold pixels, min_det={min_det}");
    }

    #[test]
    fn shape_never_enlarges_face_on_positive_slim_or_symmetry() {
        let (w, h) = (400usize, 400usize);
        let crop = WorkCrop { cx: 0.0, cy: 0.0, cw: w as f32, ch: h as f32, full_w: w as f32, full_h: h as f32 };
        // Test both left-wider (jaw_asym_u < 0) and right-wider (jaw_asym_u > 0) faces.
        for left_wider in [true, false] {
            let mut det = test_det(w as u32, h as u32, true);
            if left_wider {
                // Make left jaw/cheek wider than right (mirrors a subtly turned portrait).
                det.landmarks478[0][172] = KeyPoint { x: 136.0, y: 250.0 };
                det.landmarks478[0][397] = KeyPoint { x: 244.0, y: 250.0 };
                det.landmarks478[0][234] = KeyPoint { x: 126.0, y: 215.0 };
                det.landmarks478[0][454] = KeyPoint { x: 252.0, y: 215.0 };
            }
            let params = Value::parse("{\"shape\":{\"slimFace\":35,\"jawline\":30,\"headSize\":20,\"faceSymmetry\":80}}").unwrap();
            let (dx, _) = build_displacement_field(&det, &params, &[], &[], w, h, crop);
            // Right cheek (x > 220): inverse-warp dx MUST be >= 0 (sampling outward = slimmer, NEVER enlarging).
            for y in 210..275 {
                for x in 230..268 {
                    let v = dx[y * w + x];
                    assert!(v >= -1e-4, "right cheek must never enlarge (left_wider={left_wider}), got dx={v} at ({x},{y})");
                }
            }
            // Left cheek (x < 175): inverse-warp dx MUST be <= 0 (sampling outward = slimmer, NEVER enlarging).
            for y in 210..275 {
                for x in 132..170 {
                    let v = dx[y * w + x];
                    assert!(v <= 1e-4, "left cheek must never enlarge (left_wider={left_wider}), got dx={v} at ({x},{y})");
                }
            }
        }
    }

    #[test]
    fn shape_per_face_independence_and_strip_seam_free() {
        let (w, h) = (320usize, 520usize);
        let mut det = test_det(w as u32, h as u32, false);
        det.faces[0].x = 20.0;
        for k in &mut det.faces[0].kps { k.x -= 110.0; }
        let mut f2 = det.faces[0].clone();
        f2.x = 180.0;
        for k in &mut f2.kps { k.x += 160.0; }
        det.faces.push(f2);

        let params = Value::parse("{\"shape\":{\"slimFace\":0},\"faceParams\":{\"face_1\":{\"shape\":{\"slimFace\":80,\"eyeEnlarge\":80,\"mouthSmile\":80}}}}").unwrap();
        let crop = WorkCrop { cx: 0.0, cy: 0.0, cw: w as f32, ch: h as f32, full_w: w as f32, full_h: h as f32 };
        let (dx, _) = build_displacement_field(&det, &params, &[], &[], w, h, crop);
        let max_f0 = (80..250).flat_map(|y| (30..100).map(move |x| (x, y))).map(|(x, y)| dx[y * w + x].abs()).fold(0.0f32, f32::max);
        assert!(max_f0 < 0.05, "face_0 must be unaffected by face_1 override, got {max_f0}");

        let src = grid_src(w as u32, h as u32);
        let mut det_one = test_det(w as u32, h as u32, false);
        det_one.src_h = h as u32;
        let p = Value::parse("{\"shape\":{\"slimFace\":80,\"eyeEnlarge\":80,\"noseSlim\":80,\"mouthSmile\":80,\"mouthWidth\":60}}").unwrap();
        let masks = BTreeMap::new();
        let noop = |_: f32, _: &str| {};
        let na = || None;
        let full_lab = crate::retouch::render_u16(&src, &det_one, &p, &masks, crop, &noop, &na).unwrap();
        let full_u16 = dsp::lab_to_rgb16(&full_lab);

        let mut strip_all = vec![0u16; w * h * 3];
        let mut y0 = 0u32;
        while y0 < h as u32 {
            let y1 = (y0 + 96).min(h as u32);
            let rows = crate::retouch::render_band_u16(&src, &det_one, &p, &masks, y0, y1, 128, &na).unwrap();
            strip_all[(y0 as usize * w * 3)..(y1 as usize * w * 3)].copy_from_slice(&rows);
            y0 = y1;
        }
        let diffs: Vec<usize> = full_u16.as_raw().iter().zip(strip_all.iter()).enumerate().filter(|(_, (a, b))| a != b).map(|(i, _)| i).collect();
        let max_d = diffs.iter().map(|&i| (full_u16.as_raw()[i] as i32 - strip_all[i] as i32).abs()).max().unwrap_or(0);
        assert!(max_d <= 2 && diffs.len() * 500 < (w * h * 3), "shape strip mismatch count={} max_d={}", diffs.len(), max_d);
    }
}
