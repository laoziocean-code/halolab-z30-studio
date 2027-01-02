//! Clean-room facial feature soft masks for skin cutout, eye and mouth modules.
//! Uses MediaPipe Face Landmarker 478-point contours when available and falls
//! back to YuNet 5-point geometric ellipses/polygons otherwise.

use crate::dsp::box_filter;
use crate::nets::{Detection, FaceBox, KeyPoint};

pub struct FeatureMaps {
    pub face_skin: Vec<f32>,
    pub neck_skin: Vec<f32>,
    pub body_skin: Vec<f32>,
    pub skin_combined: Vec<f32>,
    pub brow_eye_protect: Vec<f32>,
    pub lip_teeth_protect: Vec<f32>,
    pub eyeball: Vec<f32>,
    pub under_eye: Vec<f32>,
    pub lips: Vec<f32>,
    pub inner_mouth: Vec<f32>,
}

const EYE_A: [usize; 16] = [33, 7, 163, 144, 145, 153, 154, 155, 133, 173, 157, 158, 159, 160, 161, 246];
const EYE_B: [usize; 16] = [362, 382, 381, 380, 374, 373, 390, 249, 263, 466, 388, 387, 386, 385, 384, 398];
const BROW_A: [usize; 10] = [70, 63, 105, 66, 107, 55, 65, 52, 53, 46];
const BROW_B: [usize; 10] = [300, 293, 334, 296, 336, 285, 295, 282, 283, 276];
const LIPS_OUTER: [usize; 20] = [61, 185, 40, 39, 37, 0, 267, 269, 270, 409, 291, 375, 321, 405, 314, 17, 84, 181, 91, 146];
const LIPS_INNER: [usize; 20] = [78, 95, 88, 178, 87, 14, 317, 402, 318, 324, 308, 415, 310, 311, 312, 13, 82, 81, 80, 191];

pub fn stamp_ellipse(mask: &mut [f32], w: usize, h: usize, cx: f32, cy: f32, rx: f32, ry: f32, core_frac: f32) {
    if w == 0 || h == 0 || rx <= 0.5 || ry <= 0.5 { return; }
    let x0 = ((cx - rx) as i64).max(0) as usize;
    let x1 = ((cx + rx) as i64).min(w as i64 - 1).max(0) as usize;
    let y0 = ((cy - ry) as i64).max(0) as usize;
    let y1 = ((cy + ry) as i64).min(h as i64 - 1).max(0) as usize;
    if x1 < x0 || y1 < y0 { return; }
    let inner = core_frac.clamp(0.0, 0.98);
    for y in y0..=y1 {
        for x in x0..=x1 {
            let dx = (x as f32 - cx) / rx;
            let dy = (y as f32 - cy) / ry;
            let d = (dx * dx + dy * dy).sqrt();
            let v = if d <= inner { 1.0 } else { (1.0 - (d - inner) / (1.0 - inner)).clamp(0.0, 1.0) };
            let idx = y * w + x;
            if v > mask[idx] { mask[idx] = v; }
        }
    }
}

fn fill_poly_local(pts: &[(f32, f32)], bw: usize, bh: usize, ox: f32, oy: f32) -> Vec<f32> {
    let mut buf = vec![0f32; bw * bh];
    if pts.len() < 3 || bw == 0 || bh == 0 { return buf; }
    let min_y = pts.iter().map(|p| p.1 - oy).fold(f32::MAX, f32::min).floor().max(0.0) as usize;
    let max_y = pts.iter().map(|p| p.1 - oy).fold(f32::MIN, f32::max).ceil().min(bh as f32 - 1.0).max(0.0) as usize;
    for y in min_y..=max_y {
        let py = y as f32 + oy + 0.5;
        let mut xs: Vec<f32> = Vec::new();
        for i in 0..pts.len() {
            let (x1, y1) = (pts[i].0, pts[i].1);
            let (x2, y2) = (pts[(i + 1) % pts.len()].0, pts[(i + 1) % pts.len()].1);
            if (y1 <= py && y2 > py) || (y2 <= py && y1 > py) {
                let x = x1 + (py - y1) * (x2 - x1) / (y2 - y1);
                xs.push(x - ox);
            }
        }
        xs.sort_by(|a, b| a.partial_cmp(b).unwrap_or(std::cmp::Ordering::Equal));
        for pair in xs.chunks_exact(2) {
            let xa = pair[0].ceil().max(0.0) as usize;
            let xb = (pair[1].floor() as isize).min(bw as isize - 1).max(0) as usize;
            for x in xa..=xb.min(bw.saturating_sub(1)) {
                if xa < bw && xb >= xa { buf[y * bw + x] = 1.0; }
            }
        }
    }
    buf
}

pub fn stamp_poly(mask: &mut [f32], w: usize, h: usize, pts: &[(f32, f32)], feather: f32) {
    if pts.len() < 3 || w == 0 || h == 0 { return; }
    let pad = (feather * 3.0 + 2.0).ceil();
    let min_x = pts.iter().map(|p| p.0).fold(f32::MAX, f32::min) - pad;
    let max_x = pts.iter().map(|p| p.0).fold(f32::MIN, f32::max) + pad;
    let min_y = pts.iter().map(|p| p.1).fold(f32::MAX, f32::min) - pad;
    let max_y = pts.iter().map(|p| p.1).fold(f32::MIN, f32::max) + pad;
    let ox = min_x.floor().max(0.0) as usize;
    let oy = min_y.floor().max(0.0) as usize;
    let x1 = max_x.ceil().min(w as f32 - 1.0).max(ox as f32) as usize;
    let y1 = max_y.ceil().min(h as f32 - 1.0).max(oy as f32) as usize;
    if x1 < ox || y1 < oy || ox >= w || oy >= h { return; }
    let bw = x1 - ox + 1;
    let bh = y1 - oy + 1;
    let local = fill_poly_local(pts, bw, bh, ox as f32, oy as f32);
    let r = (feather.round() as usize).max(1).min((bw / 2).min(bh / 2).max(1));
    let b1 = box_filter(&local, bw, bh, r);
    let b2 = box_filter(&b1, bw, bh, r);
    for y in 0..bh {
        for x in 0..bw {
            let idx = (oy + y) * w + (ox + x);
            if b2[y * bw + x] > mask[idx] { mask[idx] = b2[y * bw + x]; }
        }
    }
}

fn lm_poly(lm: &[KeyPoint], idx: &[usize]) -> Vec<(f32, f32)> {
    idx.iter().map(|&i| (lm[i].x, lm[i].y)).collect()
}

fn sub_masks(a: &[f32], b: &[f32]) -> Vec<f32> {
    a.iter().zip(b.iter()).map(|(x, y)| (x - y).clamp(0.0, 1.0)).collect()
}

fn max_into(dst: &mut [f32], src: &[f32]) {
    for (d, s) in dst.iter_mut().zip(src.iter()) { if *s > *d { *d = *s; } }
}

pub fn build_feature_maps(det: &Detection, selfie_face_skin: &[f32], selfie_body_skin: &[f32], w: usize, h: usize) -> FeatureMaps {
    let n = w * h;
    let mut brow_eye = vec![0f32; n];
    let mut lip_protect = vec![0f32; n];
    let mut eyeball = vec![0f32; n];
    let mut under_eye = vec![0f32; n];
    let mut lips = vec![0f32; n];
    let mut inner_mouth = vec![0f32; n];

    for (fi, f) in det.faces.iter().enumerate() {
        if f.w <= 2.0 || f.h <= 2.0 { continue; }
        let lm = det.landmarks478.get(fi).filter(|v| v.len() == 478);
        if let Some(lm) = lm {
            let mut eb = vec![0f32; n];
            stamp_poly(&mut eb, w, h, &lm_poly(lm, &EYE_A), f.w * 0.012);
            stamp_poly(&mut eb, w, h, &lm_poly(lm, &EYE_B), f.w * 0.012);
            // Slight dilation of eyeball protection to cover lash line.
            stamp_poly(&mut eb, w, h, &lm_poly(lm, &EYE_A), f.w * 0.020);
            stamp_poly(&mut eb, w, h, &lm_poly(lm, &EYE_B), f.w * 0.020);
            max_into(&mut eyeball, &eb);
            max_into(&mut brow_eye, &eb);

            // Tight brow polygon fill with narrow feather instead of a wide
            // perimeter band: protects brow hairs without spilling onto stray hair.
            stamp_poly(&mut brow_eye, w, h, &lm_poly(lm, &BROW_A), f.w * 0.004);
            stamp_poly(&mut brow_eye, w, h, &lm_poly(lm, &BROW_B), f.w * 0.004);

            let mut lp = vec![0f32; n];
            stamp_poly(&mut lp, w, h, &lm_poly(lm, &LIPS_OUTER), f.w * 0.014);
            max_into(&mut lips, &lp);
            max_into(&mut lip_protect, &lp);

            let mut im = vec![0f32; n];
            stamp_poly(&mut im, w, h, &lm_poly(lm, &LIPS_INNER), f.w * 0.008);
            max_into(&mut inner_mouth, &im);

            for idxs in [&EYE_A[..], &EYE_B[..]] {
                let cx = idxs.iter().map(|&i| lm[i].x).sum::<f32>() / idxs.len() as f32;
                let cy = idxs.iter().map(|&i| lm[i].y).sum::<f32>() / idxs.len() as f32;
                stamp_ellipse(&mut under_eye, w, h, cx, cy + f.h * 0.105, f.w * 0.17, f.h * 0.085, 0.45);
            }
        } else {
            // YuNet 5-point geometric fallback.
            let rx = f.w * 0.135;
            let ry = f.h * 0.068;
            for eye in [f.kps[0], f.kps[1]] {
                stamp_ellipse(&mut eyeball, w, h, eye.x, eye.y, rx, ry, 0.6);
                stamp_ellipse(&mut brow_eye, w, h, eye.x, eye.y, rx * 1.15, ry * 1.25, 0.5);
                stamp_ellipse(&mut brow_eye, w, h, eye.x, eye.y - f.h * 0.110, f.w * 0.130, f.h * 0.034, 0.45);
                stamp_ellipse(&mut under_eye, w, h, eye.x, eye.y + f.h * 0.095, f.w * 0.14, f.h * 0.075, 0.4);
            }
            let mx = (f.kps[3].x + f.kps[4].x) * 0.5;
            let my = (f.kps[3].y + f.kps[4].y) * 0.5;
            let lrx = ((f.kps[4].x - f.kps[3].x).abs() * 0.62).max(f.w * 0.16);
            let lry = f.h * 0.078;
            stamp_ellipse(&mut lips, w, h, mx, my, lrx, lry, 0.55);
            stamp_ellipse(&mut lip_protect, w, h, mx, my, lrx * 1.1, lry * 1.15, 0.5);
            stamp_ellipse(&mut inner_mouth, w, h, mx, my - lry * 0.05, lrx * 0.62, lry * 0.42, 0.5);
        }
    }

    // Under-eye skin excludes eyeball itself.
    let under_eye = sub_masks(&under_eye, &eyeball);

    // Neck region: C1-smooth 2D soft falloff in both vertical and horizontal axes.
    // No hard rectangular y0 / x0 / x1 / y1 step (prevents horizontal bright/dark
    // cut lines below the chin in neck_skin and clothes-protection weights).
    let mut neck_zone = vec![0f32; n];
    let ss = |t: f32| { let t = t.clamp(0.0, 1.0); t * t * (3.0 - 2.0 * t) };
    for f in &det.faces {
        let xl = f.x + f.w * 0.18;
        let xr = f.x + f.w * 0.82;
        let mx = (f.w * 0.12).max(2.0);
        let y_start = f.y + f.h * 0.70;
        let y_full = f.y + f.h * 1.04;
        let y_end = f.y + f.h * 1.58;
        if w == 0 || h == 0 || y_full <= y_start || y_end <= y_full { continue; }
        let x0 = ((xl - mx).floor().max(0.0) as usize).min(w.saturating_sub(1));
        let x1 = ((xr + mx).ceil().min(w as f32 - 1.0)).max(0.0) as usize;
        let y0 = (y_start.floor().max(0.0) as usize).min(h.saturating_sub(1));
        let y1 = (y_end.ceil().min(h as f32 - 1.0)).max(0.0) as usize;
        if x1 > x0 && y1 > y0 {
            for y in y0..=y1 {
                let py = y as f32 + 0.5;
                let wy = ss((py - y_start) / (y_full - y_start)) * (1.0 - ss((py - y_full) / (y_end - y_full)));
                if wy <= 1e-6 { continue; }
                for x in x0..=x1 {
                    let px = x as f32 + 0.5;
                    let wx = ss((px - (xl - mx)) / mx) * ss(((xr + mx) - px) / mx);
                    let v = (wy * wx).clamp(0.0, 1.0);
                    let idx = y * w + x;
                    if v > neck_zone[idx] { neck_zone[idx] = v; }
                }
            }
        }
    }

    let mut face_zone = vec![0f32; n];
    let mut neck_skin = vec![0f32; n];
    let mut body_skin = vec![0f32; n];
    for i in 0..n {
        let nz = neck_zone[i].clamp(0.0, 1.0);
        face_zone[i] = (selfie_face_skin[i] * (1.0 - nz)).clamp(0.0, 1.0);
        neck_skin[i] = (selfie_face_skin[i].max(selfie_body_skin[i]) * nz).clamp(0.0, 1.0);
        body_skin[i] = (selfie_body_skin[i] * (1.0 - face_zone[i]).max(0.0)).clamp(0.0, 1.0);
    }

    let protect = combine_max(&[&brow_eye, &lip_protect]);
    let mut skin_combined = vec![0f32; n];
    for i in 0..n {
        let base = face_zone[i].max(neck_skin[i]).max(body_skin[i]);
        skin_combined[i] = (base * (1.0 - protect[i])).clamp(0.0, 1.0);
    }

    FeatureMaps {
        face_skin: face_zone,
        neck_skin,
        body_skin,
        skin_combined,
        brow_eye_protect: brow_eye,
        lip_teeth_protect: lip_protect,
        eyeball,
        under_eye,
        lips,
        inner_mouth,
    }
}

pub fn combine_max(layers: &[&Vec<f32>]) -> Vec<f32> {
    let mut out = vec![0f32; layers.first().map(|l| l.len()).unwrap_or(0)];
    for l in layers { for (o, v) in out.iter_mut().zip(l.iter()) { *o = o.max(*v).clamp(0.0, 1.0); } }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::nets::{KeyPoint};

    #[test]
    fn skin_mask_cuts_out_eyes_and_lips_geometry_fallback() {
        let kps = [
            KeyPoint { x: 40.0, y: 50.0 }, KeyPoint { x: 80.0, y: 50.0 }, KeyPoint { x: 60.0, y: 70.0 },
            KeyPoint { x: 46.0, y: 92.0 }, KeyPoint { x: 74.0, y: 92.0 },
        ];
        let f = FaceBox { x: 20.0, y: 25.0, w: 80.0, h: 100.0, score: 0.9, kps };
        let det = Detection { src_w: 140, src_h: 150, faces: vec![f], selfie: None, birefnet: None, eye_states: vec![0.8], landmarks478: vec![Vec::new()] };
        let skin = vec![1.0f32; 140 * 150];
        let maps = build_feature_maps(&det, &skin, &skin, 140, 150);
        assert!(maps.skin_combined[50 * 140 + 40] < 0.15, "eye must be cut out of skin mask");
        assert!(maps.skin_combined[92 * 140 + 60] < 0.15, "lips must be cut out of skin mask");
        assert!(maps.skin_combined[75 * 140 + 20] > 0.5, "cheek skin should remain retouchable");
        assert!(maps.brow_eye_protect[36 * 140 + 40] > 0.2, "brow protected");
    }

    #[test]
    fn neck_zone_row_to_row_difference_has_no_horizontal_cut_line() {
        let (w, h) = (200usize, 260usize);
        let kps = [
            KeyPoint { x: 70.0, y: 90.0 }, KeyPoint { x: 130.0, y: 90.0 },
            KeyPoint { x: 100.0, y: 115.0 }, KeyPoint { x: 80.0, y: 145.0 }, KeyPoint { x: 120.0, y: 145.0 },
        ];
        // Face box bottom = 70 + 170 = 240; old hard neck edge was 0.88*h = 149.6.
        let f = FaceBox { x: 40.0, y: 70.0, w: 120.0, h: 170.0, score: 0.99, kps };
        let det = Detection { src_w: w as u32, src_h: h as u32, faces: vec![f], selfie: None, birefnet: None, eye_states: vec![0.9], landmarks478: vec![Vec::new()] };
        let skin = vec![1.0f32; w * h];
        let maps = build_feature_maps(&det, &skin, &skin, w, h);
        // Check row-mean of neck_skin and of clothes-protection factor across neck rows.
        let xs: Vec<usize> = (60..140).collect();
        let row_mean = |vals: &[f32], y: usize| -> f32 {
            xs.iter().map(|&x| vals[y * w + x]).sum::<f32>() / xs.len() as f32
        };
        let mut max_neck_step = 0f32;
        let mut max_cloth_guard_step = 0f32;
        for y in 125..225 {
            let n0 = row_mean(&maps.neck_skin, y);
            let n1 = row_mean(&maps.neck_skin, y + 1);
            max_neck_step = max_neck_step.max((n1 - n0).abs());
            let c0 = 1.0 - 0.9 * n0;
            let c1 = 1.0 - 0.9 * n1;
            max_cloth_guard_step = max_cloth_guard_step.max((c1 - c0).abs());
        }
        // Specifically around the legacy y = f.y + 0.88*f.h = 219.6 boundary.
        let legacy_y = (70.0 + 170.0 * 0.88) as usize;
        let legacy_step = (row_mean(&maps.neck_skin, legacy_y + 1) - row_mean(&maps.neck_skin, legacy_y)).abs();
        assert!(legacy_step < 0.03, "legacy neck top boundary must be smooth, row step={legacy_step}");
        assert!(max_neck_step < 0.08, "neck_skin max adjacent row step too steep: {max_neck_step}");
        assert!(max_cloth_guard_step < 0.08, "clothes guard max adjacent row step too steep: {max_cloth_guard_step}");
    }
}
