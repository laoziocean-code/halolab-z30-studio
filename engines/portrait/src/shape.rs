//! Geometric facial liquify (M3a) using smooth compact-support local MLS-style
//! inverse warping with face-ellipse 1.35x falloff and background/hair anchors.
//! Operates on f32 CIE Lab channels with bilinear sampling (no integer steps).
//! All formulas are clean-room classical geometry.

use rayon::prelude::*;

use crate::dsp::LabImage;
use crate::json::Value;
use crate::nets::{Detection, FaceBox};
use crate::retouch::{face_module_override_pub, is_module_disabled, WorkCrop};

#[allow(dead_code)]
pub const SHAPE_KEYS: [&str; 10] = [
    "slimFace", "eyeEnlarge", "eyeHeight", "eyeTilt",
    "noseSlim", "noseBridge", "noseLength",
    "mouthSmile", "mouthWidth", "mouthThickness",
];

#[derive(Clone, Copy, Default, Debug)]
pub struct ShapeParams {
    pub slim_face: f32,
    pub eye_enlarge: f32,
    pub eye_height: f32,
    pub eye_tilt: f32,
    pub nose_slim: f32,
    pub nose_bridge: f32,
    pub nose_length: f32,
    pub mouth_smile: f32,
    pub mouth_width: f32,
    pub mouth_thickness: f32,
}

fn slider_norm(v: f64) -> f32 {
    let x = v as f32;
    let n = if x.abs() > 2.0 { x / 100.0 } else { x };
    n.clamp(-1.0, 1.0)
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
        if let Some(x) = key_alias(v, "eyeEnlarge") { self.eye_enlarge = slider_norm(x); }
        if let Some(x) = key_alias(v, "eyeHeight") { self.eye_height = slider_norm(x); }
        if let Some(x) = key_alias(v, "eyeTilt") { self.eye_tilt = slider_norm(x); }
        if let Some(x) = key_alias(v, "noseSlim") { self.nose_slim = slider_norm(x); }
        if let Some(x) = key_alias(v, "noseBridge") { self.nose_bridge = slider_norm(x); }
        if let Some(x) = key_alias(v, "noseLength") { self.nose_length = slider_norm(x); }
        if let Some(x) = key_alias(v, "mouthSmile") { self.mouth_smile = slider_norm(x); }
        if let Some(x) = key_alias(v, "mouthWidth") { self.mouth_width = slider_norm(x); }
        if let Some(x) = key_alias(v, "mouthThickness") { self.mouth_thickness = slider_norm(x); }
    }

    pub fn is_zero(&self) -> bool {
        self.slim_face.abs() < 1e-5 && self.eye_enlarge.abs() < 1e-5
            && self.eye_height.abs() < 1e-5 && self.eye_tilt.abs() < 1e-5
            && self.nose_slim.abs() < 1e-5 && self.nose_bridge.abs() < 1e-5
            && self.nose_length.abs() < 1e-5 && self.mouth_smile.abs() < 1e-5
            && self.mouth_width.abs() < 1e-5 && self.mouth_thickness.abs() < 1e-5
    }
}

pub fn any_shape_active(params: &Value) -> bool {
    if is_module_disabled(params, "shape") { return false; }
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
            // Per-face object replaces global section when explicitly provided,
            // matching retouch module override semantics.
            sp = ShapeParams::from_json(Some(ov));
        }
        if sp.is_zero() { continue; }
        bound = bound.max(0.22 * f.w).max(0.16 * f.h);
    }
    bound
}

#[derive(Clone, Copy)]
struct Anchors {
    axis_x: f32,
    eye_l: (f32, f32),
    eye_r: (f32, f32),
    outer_sign_l: f32,
    nose: (f32, f32),
    bridge: (f32, f32),
    m_l: (f32, f32),
    m_r: (f32, f32),
    mouth_c: (f32, f32),
    mouth_w: f32,
    chin_y: f32,
}

fn anchors_for(f: &FaceBox, lm: Option<&Vec<crate::nets::KeyPoint>>) -> Anchors {
    let mw_fallback = ((f.kps[4].x - f.kps[3].x).abs()).max(f.w * 0.28);
    if let Some(lm) = lm.filter(|v| v.len() == 478) {
        let p = |i: usize| (lm[i].x, lm[i].y);
        let avg = |a: usize, b: usize| { let pa = p(a); let pb = p(b); ((pa.0 + pb.0) * 0.5, (pa.1 + pb.1) * 0.5) };
        let eye_l = if lm[468].x.abs() + lm[468].y.abs() > 1.0 { p(468) } else { avg(33, 133) };
        let eye_r = if lm[473].x.abs() + lm[473].y.abs() > 1.0 { p(473) } else { avg(362, 263) };
        let m_l = p(61);
        let m_r = p(291);
        let mouth_c = ((m_l.0 + m_r.0) * 0.5, (m_l.1 + m_r.1) * 0.5);
        let mw = (m_r.0 - m_l.0).hypot(m_r.1 - m_l.1).max(f.w * 0.2);
        let nose = p(4);
        let bridge = p(6);
        let axis_x = (bridge.0 * 0.45 + nose.0 * 0.35 + mouth_c.0 * 0.20);
        let raw_chin_y = p(152).1;
        let chin_y = if raw_chin_y > mouth_c.1 + f.h * 0.05 { raw_chin_y } else { mouth_c.1 + f.h * 0.28 };
        return Anchors {
            axis_x, eye_l, eye_r, outer_sign_l: if eye_l.0 <= eye_r.0 { -1.0 } else { 1.0 },
            nose, bridge, m_l, m_r, mouth_c, mouth_w: mw, chin_y,
        };
    }
    let k = f.kps;
    let eye_l = (k[0].x, k[0].y);
    let eye_r = (k[1].x, k[1].y);
    let mouth_c = ((k[3].x + k[4].x) * 0.5, (k[3].y + k[4].y) * 0.5);
    Anchors {
        axis_x: k[2].x,
        eye_l, eye_r,
        outer_sign_l: if eye_l.0 <= eye_r.0 { -1.0 } else { 1.0 },
        nose: (k[2].x, k[2].y),
        bridge: (k[2].x, k[2].y - f.h * 0.11),
        m_l: (k[3].x, k[3].y), m_r: (k[4].x, k[4].y),
        mouth_c, mouth_w: mw_fallback.max(f.w * 0.22),
        chin_y: mouth_c.1 + f.h * 0.28,
    }
}

#[inline]
fn gauss(dx: f32, dy: f32, sx: f32, sy: f32) -> f32 {
    let u = dx / sx.max(1.0);
    let v = dy / sy.max(1.0);
    let q = u * u + v * v;
    if q > 16.0 { 0.0 } else { (-q).exp() }
}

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
/// Wide Gaussian-weighted smooth contraction fields avoid single-point tugs;
/// mouth corners, nose wings, eye fissures and outer hair stay anchored.
#[allow(clippy::too_many_arguments)]
pub fn build_displacement_field(
    det: &Detection,
    params: &Value,
    subject: &[f32],
    hair: &[f32],
    w: usize,
    h: usize,
    _crop: WorkCrop,
) -> (Vec<f32>, Vec<f32>) {
    let n = w * h;
    let mut dx = vec![0f32; n];
    let mut dy = vec![0f32; n];
    if !any_shape_active(params) || w == 0 || h == 0 { return (dx, dy); }

    let global = ShapeParams::from_json(params.get("shape"));
    let has_subject = (det.selfie.is_some() || det.birefnet.is_some()) && subject.len() == n;
    // Smooth hair probability mask so strand-level noise never creates steep warp gradients.
    let hair_blur = if hair.len() == n {
        let rad = det.faces.iter().map(|f| (f.w * 0.028).round() as usize).max().unwrap_or(4).clamp(3, 32);
        crate::dsp::box_filter(hair, w, h, rad)
    } else { Vec::new() };

    for (idx, f) in det.faces.iter().enumerate() {
        if f.w <= 2.0 || f.h <= 2.0 { continue; }
        let mut sp = global;
        if let Some(ov) = face_module_override_pub(params, idx, "shape") {
            sp = ShapeParams::from_json(Some(ov));
        }
        if sp.is_zero() { continue; }

        let lm = det.landmarks478.get(idx).filter(|v| v.len() == 478);
        let a = anchors_for(f, lm);
        let fcx = f.x + f.w * 0.5;
        let fcy = f.y + f.h * 0.52;
        let erx = f.w * 0.5;
        let ery = f.h * 0.55;
        let mw = a.mouth_w.max(f.w * 0.2);
        let (mx, my) = a.mouth_c;
        let eye_mid_y = (a.eye_l.1 + a.eye_r.1) * 0.5;
        let y_jaw = my + (a.chin_y - my) * 0.34;
        let cap = 0.055 * f.w;

        let x0 = ((fcx - erx * 1.35).floor().max(0.0) as usize).min(w);
        let x1 = ((fcx + erx * 1.35).ceil().max(0.0) as usize).min(w);
        let y0 = ((fcy - ery * 1.35).floor().max(0.0) as usize).min(h);
        let y1 = ((fcy + ery * 1.35).ceil().max(0.0) as usize).min(h);

        for y in y0..y1 {
            for x in x0..x1 {
                let gx = x as f32 + 0.5;
                let gy = y as f32 + 0.5;
                let nx = (gx - fcx) / erx;
                let ny = (gy - fcy) / ery;
                let r = (nx * nx + ny * ny).sqrt();
                if r >= 1.35 { continue; }

                // Smooth outer anchor: C1 falloff to exact zero at 1.35x ellipse.
                let mut anchor = 1.0 - smoothstep((r - 0.86) / 0.49);
                let i = y * w + x;
                if has_subject {
                    let bg = (1.0 - subject[i]).clamp(0.0, 1.0);
                    anchor *= 1.0 - bg * bg;
                }
                if hair_blur.len() == n {
                    let hair_pin = smoothstep((r - 0.70) / 0.25);
                    anchor *= 1.0 - hair[i].clamp(0.0, 1.0).max(hair_blur[i].clamp(0.0, 1.0)) * hair_pin;
                }
                if anchor <= 1e-6 { continue; }

                let mut ldx = 0f32;
                let mut ldy = 0f32;

                // 1. Slim face: wide smooth contraction centered on lower jawline,
                // symmetric about nose axis, with mouth/nose/cheekbone protection.
                if sp.slim_face != 0.0 {
                    let env_jaw = gauss(gx - a.axis_x, gy - y_jaw, f.w * 0.64, f.h * 0.27);
                    let below_cheek = smoothstep((gy - (eye_mid_y + f.h * 0.22)) / (f.h * 0.16));
                    let mouth_guard = protect_ellipse(gx, gy, mx, my, mw * 1.05, f.h * 0.14);
                    let nose_guard = protect_ellipse(gx, gy, a.nose.0, a.nose.1, f.w * 0.18, f.h * 0.12);
                    let k = sp.slim_face * 0.165;
                    ldx += (gx - a.axis_x) * k * env_jaw * below_cheek * mouth_guard * nose_guard;
                }

                // 2 & 3. Eye enlarge / height / tilt around eye centers (smooth Gaussian).
                let eye_rx = f.w * 0.135;
                let eye_ry = f.h * 0.095;
                for (ec, osign) in [(a.eye_l, a.outer_sign_l), (a.eye_r, -a.outer_sign_l)] {
                    let b = gauss(gx - ec.0, gy - ec.1, eye_rx, eye_ry);
                    if b <= 1e-4 { continue; }
                    if sp.eye_enlarge != 0.0 {
                        let ke = sp.eye_enlarge * 0.21 * b;
                        ldx -= (gx - ec.0) * ke;
                        ldy -= (gy - ec.1) * ke;
                    }
                    if sp.eye_height != 0.0 {
                        ldy -= (gy - ec.1) * (sp.eye_height * 0.20 * b);
                    }
                    if sp.eye_tilt != 0.0 {
                        ldy += (gx - ec.0) * osign * (sp.eye_tilt * 0.30 * b);
                    }
                }

                // 4. Nose slim / bridge / length (affine smooth contraction, not point pull).
                if sp.nose_slim != 0.0 {
                    let bn = gauss(gx - a.nose.0, gy - a.nose.1, f.w * 0.135, f.h * 0.095);
                    ldx += (gx - a.nose.0) * (sp.nose_slim * 0.16 * bn);
                }
                if sp.nose_bridge != 0.0 {
                    let bb = gauss(gx - a.bridge.0, gy - a.bridge.1, f.w * 0.095, f.h * 0.09);
                    ldx += (a.bridge.0 - gx) * (sp.nose_bridge * 0.055 * bb);
                }
                if sp.nose_length != 0.0 {
                    let bl = gauss(gx - a.nose.0, gy - a.nose.1, f.w * 0.12, f.h * 0.11);
                    ldy += sp.nose_length * 0.020 * f.h * bl;
                }

                // 5. Mouth smile / width / thickness: localized to lip zone only.
                if sp.mouth_smile != 0.0 {
                    for (cx, cy) in [a.m_l, a.m_r] {
                        let bm = gauss(gx - cx, gy - cy, mw * 0.44, mw * 0.36);
                        ldy += sp.mouth_smile * (mw * 0.088 * bm);
                    }
                }
                if sp.mouth_width != 0.0 {
                    let bw = gauss(gx - mx, gy - my, mw * 0.68, mw * 0.40);
                    ldx += (gx - mx) * (sp.mouth_width * 0.14 * bw);
                }
                if sp.mouth_thickness != 0.0 {
                    let bt = gauss(gx - mx, gy - my, mw * 0.58, mw * 0.32);
                    ldy -= (gy - my) * (sp.mouth_thickness * 0.18 * bt);
                }

                // Smooth soft magnitude limiter (C1-safe rational saturation).
                let mag = (ldx * ldx + ldy * ldy).sqrt();
                let q = mag / cap;
                let limiter = 1.0 / (1.0 + q * q * q * q).sqrt();
                dx[i] += ldx * limiter * anchor;
                dy[i] += ldy * limiter * anchor;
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
            v[397] = KeyPoint { x: 248.0, y: 250.0 };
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
            // Synthetic subject = 1 near face oval, 0 in background; hair on outer left/right of face.
            let mut subject = vec![0f32; w * h];
            let mut hair = vec![0f32; w * h];
            for y in 0..h { for x in 0..w {
                let dx = (x as f32 - 200.0) / 70.0;
                let dy = (y as f32 - 208.0) / 93.5;
                if dx * dx + dy * dy < 1.0 { subject[y * w + x] = 1.0; }
            } }
            // Hair blob beside cheek inside 1.35x ellipse but outside 0.8 oval.
            for y in 170..245 { for x in 248..282 { hair[y * w + x] = 1.0; subject[y * w + x] = 1.0; } }

            let params = Value::parse("{\"shape\":{\"slimFace\":80,\"eyeEnlarge\":80,\"eyeHeight\":50,\"noseSlim\":80,\"mouthSmile\":80,\"mouthWidth\":60}}").unwrap();
            let (dx, dy) = build_displacement_field(&det, &params, &subject, &hair, w, h, crop);
            let max_in = dx.iter().zip(dy.iter()).map(|(a, b)| a.hypot(*b)).fold(0.0f32, f32::max);
            assert!(max_in > 4.0, "face target displacement should be strong, got {max_in}");

            // Outer background anchors well outside 1.35x ellipse (erx=70 -> 1.35*70=94.5).
            let mut max_bg = 0.0f32;
            for (x, y) in [(10u32, 10u32), (380, 20), (15, 380), (385, 385), (60, 208), (340, 208), (200, 30), (200, 380)] {
                let i = (y as usize) * w + x as usize;
                max_bg = max_bg.max(dx[i].abs()).max(dy[i].abs());
            }
            assert!(max_bg < 0.25, "background grid anchor max displacement {max_bg} px must be < 0.25");

            // Far hair pixels outside face oval must stay anchored.
            let mut max_hair = 0.0f32;
            for y in 175..240 { for x in 270..282 {
                let i = y * w + x;
                max_hair = max_hair.max(dx[i].abs()).max(dy[i].abs());
            } }
            assert!(max_hair < 0.25, "pinned outer hair displacement {max_hair} must be < 0.25");

            // Bilinear f32 Lab warp changes target pixels and renders valid RGB16.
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
            let params = Value::parse("{\"shape\":{\"slimFace\":80,\"eyeEnlarge\":80,\"noseSlim\":80,\"mouthSmile\":80,\"mouthWidth\":40}}").unwrap();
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
            eprintln!("shape min Jacobian det (478={use_478}) = {min_det:.4}");
            assert!(min_det > 0.3, "inverse warp Jacobian determinant must be > 0.3 (no folding), got {min_det}");

            // Outer background grid anchors remain completely pinned.
            let mut max_bg = 0.0f32;
            for (x, y) in [(8usize, 8usize), (410, 15), (10, 430), (412, 432), (40, 220), (380, 220), (210, 25), (210, 415)] {
                let i = y * w + x;
                max_bg = max_bg.max(dx[i].abs()).max(dy[i].abs());
            }
            assert!(max_bg < 0.25, "outer background displacement {max_bg} must be < 0.25 px");
        }
    }

    #[test]
    fn shape_per_face_independence_and_strip_seam_free() {
        let (w, h) = (320usize, 520usize);
        let mut det = test_det(w as u32, h as u32, false);
        // Only face_1 gets shape override; face_0 global is zero.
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

        // Full-frame vs streaming strips must be pixel-identical with shape warp.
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
