//! Classic retouch math (MIT-clean-room implementation, no third-party
//! retouch code): sRGB<->Lab, box filters, guided filter skin smoothing,
//! texture-preserving blemish cleanup, backdrop blur, dodge/burn, relight,
//! tone adjustments and mask rasterization.

use image::{Rgb, RgbImage};
use crate::imageio::Rgb16Image;
use rayon::prelude::*;

pub struct LabImage {
    pub w: usize,
    pub h: usize,
    pub l: Vec<f32>,
    pub a: Vec<f32>,
    pub b: Vec<f32>,
}

pub fn rgb_to_lab(rgb: &RgbImage) -> LabImage {
    let w = rgb.width() as usize;
    let h = rgb.height() as usize;
    let mut l = vec![0f32; w * h];
    let mut a = vec![0f32; w * h];
    let mut b = vec![0f32; w * h];
    for (i, px) in rgb.as_raw().chunks_exact(3).enumerate() {
        let (l_, a_, b_) = srgb_to_lab_f32(px[0] as f32 / 255.0, px[1] as f32 / 255.0, px[2] as f32 / 255.0);
        l[i] = l_;
        a[i] = a_;
        b[i] = b_;
    }
    LabImage { w, h, l, a, b }
}

/// True 16-bit -> CIE Lab f32 conversion (no intermediate 8-bit quantization).
pub fn rgb16_to_lab(rgb: &Rgb16Image) -> LabImage {
    let w = rgb.width() as usize;
    let h = rgb.height() as usize;
    let raw = rgb.as_raw();
    let triples: Vec<(f32, f32, f32)> = (0..w * h).into_par_iter().map(|i| {
        let p = &raw[i * 3..i * 3 + 3];
        srgb_to_lab_f32(p[0] as f32 / 65535.0, p[1] as f32 / 65535.0, p[2] as f32 / 65535.0)
    }).collect();
    let mut l = Vec::with_capacity(w * h);
    let mut a = Vec::with_capacity(w * h);
    let mut b = Vec::with_capacity(w * h);
    for (lv, av, bv) in triples { l.push(lv); a.push(av); b.push(bv); }
    LabImage { w, h, l, a, b }
}

pub fn lab_to_rgb(lab: &LabImage) -> RgbImage {
    let mut out = vec![0u8; lab.w * lab.h * 3];
    out.par_chunks_mut(3).enumerate().for_each(|(i, px)| {
        let (r, g, b) = lab_to_srgb(lab.l[i], lab.a[i], lab.b[i]);
        px[0] = r;
        px[1] = g;
        px[2] = b;
    });
    RgbImage::from_raw(lab.w as u32, lab.h as u32, out).unwrap()
}

/// CIE Lab f32 -> true 16-bit RGB (65535 full range).
pub fn lab_to_rgb16(lab: &LabImage) -> Rgb16Image {
    let mut out = vec![0u16; lab.w * lab.h * 3];
    out.par_chunks_mut(3).enumerate().for_each(|(i, px)| {
        let (r, g, b) = lab_to_srgb_f32(lab.l[i], lab.a[i], lab.b[i]);
        px[0] = (r.clamp(0.0, 1.0) * 65535.0).round() as u16;
        px[1] = (g.clamp(0.0, 1.0) * 65535.0).round() as u16;
        px[2] = (b.clamp(0.0, 1.0) * 65535.0).round() as u16;
    });
    Rgb16Image::from_raw(lab.w as u32, lab.h as u32, out).unwrap()
}

pub fn grey16(values: &[u16]) -> Vec<f32> {
    values
        .chunks_exact(3)
        .map(|px| {
            let lum = 0.2126 * px[0] as f32 + 0.7152 * px[1] as f32 + 0.0722 * px[2] as f32;
            lum / 65535.0 * 100.0
        })
        .collect()
}

// sRGB (0-255) -> CIE L*a*b* (D65), standard sRGB matrix.
fn srgb_to_lab(r: u8, g: u8, b: u8) -> (f32, f32, f32) {
    srgb_to_lab_f32(r as f32 / 255.0, g as f32 / 255.0, b as f32 / 255.0)
}

fn srgb_to_lab_f32(r: f32, g: f32, b: f32) -> (f32, f32, f32) {
    let rl = srgb_to_linear(r);
    let gl = srgb_to_linear(g);
    let bl = srgb_to_linear(b);
    let x = (rl * 0.4124564 + gl * 0.3575761 + bl * 0.1804375) / 0.95047;
    let y = (rl * 0.2126729 + gl * 0.7151522 + bl * 0.0721750) / 1.00000;
    let z = (rl * 0.0193339 + gl * 0.1191920 + bl * 0.9503041) / 1.08883;
    let (fx, fy, fz) = (lab_f(x), lab_f(y), lab_f(z));
    (
        116.0 * fy - 16.0,
        500.0 * (fx - fy),
        200.0 * (fy - fz),
    )
}

fn lab_to_linear_srgb(l: f32, a: f32, b: f32) -> (f32, f32, f32) {
    let fy = (l + 16.0) / 116.0;
    let fx = a / 500.0 + fy;
    let fz = fy - b / 200.0;
    let x = lab_inverse_f(fx) * 0.95047;
    let y = lab_inverse_f(fy);
    let z = lab_inverse_f(fz) * 1.08883;
    // Inverse XYZ(D65) -> linear sRGB matrix.
    let rl = 3.2404542 * x - 1.5371385 * y - 0.4985314 * z;
    let gl = -0.9692660 * x + 1.8760108 * y + 0.0415560 * z;
    let bl = 0.0556434 * x - 0.2040259 * y + 1.0572252 * z;
    (rl.max(0.0), gl.max(0.0), bl.max(0.0))
}

fn lab_to_srgb_f32(l: f32, a: f32, b: f32) -> (f32, f32, f32) {
    let (rl, gl, bl) = lab_to_linear_srgb(l, a, b);
    (linear_to_srgb(rl), linear_to_srgb(gl), linear_to_srgb(bl))
}

fn lab_to_srgb(l: f32, a: f32, b: f32) -> (u8, u8, u8) {
    let (r, g, b_) = lab_to_srgb_f32(l, a, b);
    (
        (r * 255.0).round().clamp(0.0, 255.0) as u8,
        (g * 255.0).round().clamp(0.0, 255.0) as u8,
        (b_ * 255.0).round().clamp(0.0, 255.0) as u8,
    )
}

fn srgb_to_linear(v: f32) -> f32 {
    if v <= 0.04045 {
        v / 12.92
    } else {
        ((v + 0.055) / 1.055).powf(2.4)
    }
}

fn linear_to_srgb(v: f32) -> f32 {
    if v <= 0.0031308 {
        v * 12.92
    } else {
        1.055 * v.powf(1.0 / 2.4) - 0.055
    }
}

fn lab_f(t: f32) -> f32 {
    let d = 6.0 / 29.0;
    if t > d * d * d {
        t.cbrt()
    } else {
        t / (3.0 * d * d) + 4.0 / 29.0
    }
}

fn lab_inverse_f(t: f32) -> f32 {
    let d = 6.0 / 29.0;
    if t > d {
        t * t * t
    } else {
        3.0 * d * d * (t - 4.0 / 29.0)
    }
}

// ── box filter (integral image, O(1) per pixel) ──────────────────────────────

pub fn box_filter(buf: &[f32], w: usize, h: usize, r: usize) -> Vec<f32> {
    if w == 0 || h == 0 {
        return Vec::new();
    }
    let r = r.min(w / 2).min(h / 2).max(1);
    let mut integral = vec![0f64; (w + 1) * (h + 1)];
    for y in 0..h {
        let mut row_sum = 0f64;
        for x in 0..w {
            row_sum += buf[y * w + x] as f64;
            integral[(y + 1) * (w + 1) + (x + 1)] =
                integral[y * (w + 1) + (x + 1)] + row_sum;
        }
    }
    let mut out = vec![0f32; w * h];
    out.par_chunks_mut(w).enumerate().for_each(|(y, row)| {
        let y0 = y.saturating_sub(r);
        let y1 = (y + r + 1).min(h);
        for x in 0..w {
            let x0 = x.saturating_sub(r);
            let x1 = (x + r + 1).min(w);
            let area = ((y1 - y0) * (x1 - x0)) as f64;
            let s = integral[y1 * (w + 1) + x1]
                - integral[y0 * (w + 1) + x1]
                - integral[y1 * (w + 1) + x0]
                + integral[y0 * (w + 1) + x0];
            row[x] = (s / area.max(1.0)) as f32;
        }
    });
    out
}

// ── guided filter skin smoothing ────────────────────────────────────────────

/// Edge-aware smoothing of channel `src` guided by grayscale `guide`.
/// `mask` (0..1) controls blend strength per pixel.
pub fn guided_filter(
    guide: &[f32],
    src: &[f32],
    mask: Option<&[f32]>,
    w: usize,
    h: usize,
    r: usize,
    eps: f32,
) -> Vec<f32> {
    let n = w * h;
    let mean_i = box_filter(guide, w, h, r);
    let mean_p = box_filter(src, w, h, r);
    let ip: Vec<f32> = guide.iter().zip(src.iter()).map(|(g, s)| g * s).collect();
    let corr_ip = box_filter(&ip, w, h, r);
    let ii: Vec<f32> = guide.iter().map(|g| g * g).collect();
    let corr_ii = box_filter(&ii, w, h, r);

    let mean_a: Vec<f32> = (0..n)
        .map(|i| {
            let var = (corr_ii[i] - mean_i[i] * mean_i[i]).max(0.0);
            let cov = corr_ip[i] - mean_i[i] * mean_p[i];
            cov / (var + eps)
        })
        .collect();
    let mean_b: Vec<f32> = (0..n)
        .map(|i| {
            let var = (corr_ii[i] - mean_i[i] * mean_i[i]).max(0.0);
            let cov = corr_ip[i] - mean_i[i] * mean_p[i];
            let a_i = cov / (var + eps);
            -a_i * mean_i[i] + mean_p[i]
        })
        .collect();

    let mean_a_f = box_filter(&mean_a, w, h, r);
    let mean_b_f = box_filter(&mean_b, w, h, r);

    (0..n)
        .into_par_iter()
        .map(|i| {
            let q = mean_a_f[i] * guide[i] + mean_b_f[i];
            match mask {
                Some(m) => src[i] + (q - src[i]) * m[i],
                None => q,
            }
        })
        .collect()
}

// ── tone adjustments (Lab) ─────────────────────────────────────────────────

pub struct ToneParams {
    pub exposure_ev: f32,
    pub contrast: f32,
    pub highlights: f32,
    pub shadows: f32,
    pub warmth: f32,
    pub saturation: f32,
}

pub fn apply_tone(lab: &mut LabImage, p: &ToneParams) {
    let exp_scale = 2.0f32.powf(p.exposure_ev / 2.0); // 1 EV ≈ ×2 in L
    lab.l.par_iter_mut().for_each(|v| {
        let mut l = *v;
        l *= exp_scale;
        // contrast around mid-gray (L=50)
        l = (l - 50.0) * (1.0 + p.contrast) + 50.0;
        // highlights/shadows asymmetric lift
        if l > 50.0 {
            l += p.highlights * (l - 50.0).max(0.0) / 50.0;
        } else {
            l -= p.shadows * (50.0 - l).max(0.0) / 50.0;
        }
        *v = l.clamp(0.0, 100.0);
    });
    lab.a.par_iter_mut().for_each(|v| {
        *v += p.warmth * 2.0;
    });
    lab.b.par_iter_mut().for_each(|v| {
        *v += p.warmth * 1.5;
    });
    let sat = p.saturation.max(0.0);
    lab.a.par_iter_mut().for_each(|v| {
        *v = (*v) * sat + 0.0 * (1.0 - sat);
    });
    lab.b.par_iter_mut().for_each(|v| {
        *v = (*v) * sat;
    });
}

// ── masks ───────────────────────────────────────────────────────────────────

#[derive(Debug, Clone, Copy)]
pub struct StrokePoint {
    pub x: f32,
    pub y: f32,
    pub pressure: f32,
}

#[derive(Debug, Clone)]
pub struct Stroke {
    pub points: Vec<StrokePoint>,
    pub radius: f32,
    pub hardness: f32,
    pub opacity: f32,
    pub mode: String, // "add" | "erase"
}

/// Rasterize strokes into a 0..1 mask (proportional coordinates -> pixel).
/// Points outside [0, 1] are NOT clamped so cropped/banded strokes never smear along edges.
pub fn rasterize_strokes(
    strokes: &[Stroke],
    w: usize,
    h: usize,
    base: Option<&[f32]>,
) -> Vec<f32> {
    rasterize_strokes_mapped(strokes, w, h, 0.0, 0.0, w as f32, h as f32, w as f32, h as f32, base)
}

/// Rasterize full-image normalized [0, 1] strokes into a crop/band window `(crop_cx, crop_cy, crop_cw, crop_ch)`
/// rendered at output dimensions `w x h` of an image whose full size is `full_w x full_h`.
pub fn rasterize_strokes_mapped(
    strokes: &[Stroke],
    w: usize,
    h: usize,
    crop_cx: f32,
    crop_cy: f32,
    crop_cw: f32,
    crop_ch: f32,
    full_w: f32,
    full_h: f32,
    base: Option<&[f32]>,
) -> Vec<f32> {
    let mut mask = match base {
        Some(b) => b.to_vec(),
        None => vec![0f32; w * h],
    };
    if w == 0 || h == 0 { return mask; }
    let sx = w as f32 / crop_cw.max(1.0);
    let sy = h as f32 / crop_ch.max(1.0);
    let map_pt = |pt: StrokePoint| -> (f32, f32) {
        let fx = pt.x * (full_w - 1.0).max(0.0);
        let fy = pt.y * (full_h - 1.0).max(0.0);
        ((fx - crop_cx) * sx, (fy - crop_cy) * sy)
    };
    for s in strokes {
        if s.points.is_empty() { continue; }
        let mode_add = s.mode != "erase";
        let rad_f = (s.radius * full_w * sx).max(2.0);
        let rad = rad_f.ceil() as usize;
        let r2 = rad_f * rad_f;
        let hard = s.hardness.clamp(0.0, 1.0);
        let op = s.opacity.clamp(0.0, 1.0);
        let mut centers = Vec::new();
        if let Some(first) = s.points.first() {
            centers.push(map_pt(*first));
        }
        for pair in s.points.windows(2) {
            let (ax, ay) = map_pt(pair[0]);
            let (bx, by) = map_pt(pair[1]);
            // Quick bounding-box cull against current output window expanded by rad_f.
            let min_x = ax.min(bx) - rad_f;
            let max_x = ax.max(bx) + rad_f;
            let min_y = ay.min(by) - rad_f;
            let max_y = ay.max(by) + rad_f;
            if max_x < 0.0 || min_x >= w as f32 || max_y < 0.0 || min_y >= h as f32 {
                continue;
            }
            let dist = ((bx - ax).powi(2) + (by - ay).powi(2)).sqrt();
            let step = (rad_f * 0.4).max(1.0);
            let n = (dist / step).ceil().max(1.0) as usize;
            for k in 1..=n {
                let t = k as f32 / n as f32;
                centers.push((ax + (bx - ax) * t, ay + (by - ay) * t));
            }
        }
        for (cx, cy) in centers {
            if cx + rad_f < 0.0 || cx - rad_f >= w as f32 || cy + rad_f < 0.0 || cy - rad_f >= h as f32 {
                continue;
            }
            let icx = cx.round() as i64;
            let icy = cy.round() as i64;
            let ir = rad as i64;
            let y0 = (icy - ir).max(0) as usize;
            let y1 = ((icy + ir + 1).min(h as i64).max(0)) as usize;
            let x0 = (icx - ir).max(0) as usize;
            let x1 = ((icx + ir + 1).min(w as i64).max(0)) as usize;
            for y in y0..y1 {
                for x in x0..x1 {
                    let dx = x as f32 - cx;
                    let dy = y as f32 - cy;
                    let d2 = dx * dx + dy * dy;
                    if d2 > r2 { continue; }
                    let d = d2.sqrt() / rad_f;
                    let falloff = if d <= hard { 1.0 } else { (1.0 - (d - hard) / (1.0 - hard).max(1e-6)).clamp(0.0, 1.0) };
                    let contrib = falloff * op;
                    let i = y * w + x;
                    mask[i] = if mode_add { (mask[i] + contrib * (1.0 - mask[i])).min(1.0) } else { (mask[i] * (1.0 - contrib)).max(0.0) };
                }
            }
        }
    }
    mask
}

/// Resize a mask with bilinear sampling (proportional-safe).
pub fn resize_mask(mask: &[f32], w0: usize, h0: usize, w1: usize, h1: usize) -> Vec<f32> {
    if w0 == w1 && h0 == h1 {
        return mask.to_vec();
    }
    let mut out = vec![0f32; w1 * h1];
    out.par_chunks_mut(w1).enumerate().for_each(|(y, row)| {
        let gy = if h0 > 1 {
            (y as f32 * (h0 - 1) as f32 / (h1 - 1) as f32).min(h0 as f32 - 1.0)
        } else {
            0.0
        };
        let y0 = gy as usize;
        let y1 = (y0 + 1).min(h0 - 1);
        let fy = gy - y0 as f32;
        for x in 0..w1 {
            let gx = if w0 > 1 {
                (x as f32 * (w0 - 1) as f32 / (w1 - 1) as f32).min(w0 as f32 - 1.0)
            } else {
                0.0
            };
            let x0 = gx as usize;
            let x1 = (x0 + 1).min(w0 - 1);
            let fx = gx - x0 as f32;
            let v = mask[y0 * w0 + x0] * (1.0 - fx) * (1.0 - fy)
                + mask[y0 * w0 + x1] * fx * (1.0 - fy)
                + mask[y1 * w0 + x0] * (1.0 - fx) * fy
                + mask[y1 * w0 + x1] * fx * fy;
            row[x] = v;
        }
    });
    out
}

/// Resize an RgbImage mask (alpha channel) with nearest sampling.
pub fn resize_image_nearest(img: &RgbImage, w1: u32, h1: u32) -> RgbImage {
    if img.width() == w1 && img.height() == h1 {
        return img.clone();
    }
    let (w0, h0) = (img.width().max(1), img.height().max(1));
    let mut out = RgbImage::new(w1, h1);
    out.par_chunks_mut(3).enumerate().for_each(|(i, px)| {
        let dy = (i / w1.max(1) as usize) as u64;
        let dx = (i % w1.max(1) as usize) as u64;
        let sx = ((dx * w0 as u64) / w1.max(1) as u64).min(w0 as u64 - 1) as u32;
        let sy = ((dy * h0 as u64) / h1.max(1) as u64).min(h0 as u64 - 1) as u32;
        let s = img.get_pixel(sx, sy);
        px.copy_from_slice(&s.0);
    });
    out
}

// ── compositing helpers ────────────────────────────────────────────────────

/// Blend `src` over `dst` with per-pixel alpha `mask` (0..1) into `out`.
pub fn blend_over(dst: &[u8], src: &[u8], mask: &[f32], out: &mut [u8]) {
    let n = dst.len() / 3;
    for i in 0..n {
        let a = mask[i].clamp(0.0, 1.0);
        let d = &dst[i * 3..i * 3 + 3];
        let s = &src[i * 3..i * 3 + 3];
        let o = &mut out[i * 3..i * 3 + 3];
        o[0] = (s[0] as f32 * a + d[0] as f32 * (1.0 - a)).round() as u8;
        o[1] = (s[1] as f32 * a + d[1] as f32 * (1.0 - a)).round() as u8;
        o[2] = (s[2] as f32 * a + d[2] as f32 * (1.0 - a)).round() as u8;
    }
}

pub fn grey(values: &[u8]) -> Vec<f32> {
    values
        .chunks_exact(3)
        .map(|px| {
            let lum = 0.2126 * px[0] as f32 + 0.7152 * px[1] as f32 + 0.0722 * px[2] as f32;
            lum / 255.0 * 100.0
        })
        .collect()
}

pub fn clamp01(v: f32) -> f32 {
    v.clamp(0.0, 1.0)
}

pub fn rgb_pixel(p: Rgb<u8>) -> [u8; 3] {
    p.0
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn lab_srgb_roundtrip_preserves_neutral_and_saturated_colors() {
        let img = RgbImage::from_fn(4, 4, |x, y| {
            let colors = [
                [128u8, 128, 128], [230, 185, 170], [40, 120, 200], [190, 60, 40],
                [250, 245, 235], [20, 25, 30], [60, 150, 80], [150, 110, 90],
                [210, 175, 160], [80, 90, 110], [170, 140, 120], [95, 105, 95],
                [120, 80, 60], [200, 200, 210], [50, 60, 45], [230, 120, 60],
            ];
            Rgb(colors[(y * 4 + x) as usize])
        });
        let out = lab_to_rgb(&rgb_to_lab(&img));
        for (a, b) in img.as_raw().chunks_exact(3).zip(out.as_raw().chunks_exact(3)) {
            for c in 0..3 {
                assert!((a[c] as i32 - b[c] as i32).abs() <= 2, "roundtrip mismatch {a:?} -> {b:?}");
            }
        }
    }
}
