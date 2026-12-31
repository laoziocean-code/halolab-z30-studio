//! EXPEED 6 Direct-ISP RGB65 joint CIEDE2000 compiler & hardware preview renderer (MIT).
//!
//! Ported from `Miku-Z/z30-direct-isp-tool` (`compiler.py`, MIT License,
//! Copyright (c) 2026 Mikuder & Wonder Lantern Z30 contributors).

use std::f64::consts::PI;

use z30_checksum::sha256;

use crate::{
    parse_yf4_header, CubeLut3D, LutError, DIRECT_ISP_FILE_BYTES, HSL_BLOCK_BYTES,
    HSL_BLOCK_OFFSET, HSL_FLAG_VALID, HSL_MAGIC, HSL_SECTORS, MIPU_BLOCK_BYTES, MIPU_BLOCK_OFFSET,
    MIPU_FLAG_BW, MIPU_FLAG_DIRECT_ISP, MIPU_FLAG_RGB65, MIPU_FLAG_VALID, MIPU_MAGIC,
    RGB65_BLOCK_BYTES, RGB65_FLAG_VALID, RGB65_MAGIC, RGB65_POINTS, YF4_HEADER_BYTES, YF4_MAGIC,
};

/// Verified Z30 C 1.20 Standard Picture Control downstream ROM tables (B16_0 & A6_0).
pub const Z30_STD_B16_33: [f64; 33] = [
    0.00000, 0.00467, 0.01996, 0.04266, 0.07581, 0.11728, 0.16645, 0.22379, 0.28755, 0.35426,
    0.42073, 0.48531, 0.54707, 0.60497, 0.65804, 0.70595, 0.74850, 0.78619, 0.81954, 0.84927,
    0.87640, 0.90002, 0.92056, 0.93854, 0.95444, 0.96844, 0.98038, 0.99069, 0.99939, 1.00000,
    1.00000, 1.00000, 1.00000,
];

pub const Z30_STD_A6_33: [f64; 33] = [
    0.2999, 0.9139, 1.5030, 2.0410, 2.5034, 2.8751, 3.1573, 3.3511, 3.4585, 3.4843, 3.4493, 3.3760,
    3.2890, 3.2071, 3.1294, 3.0503, 2.9663, 2.8818, 2.8046, 2.7363, 2.6752, 2.6197, 2.5679, 2.5179,
    2.4697, 2.4223, 2.3750, 2.3277, 2.2808, 2.2343, 2.1885, 2.1426, 2.0973,
];

/// EXPEED 6 32-sector HSL hardware quadrant indexing: CCW hue index `h=0..31` -> hw sector `k=0..31`.
/// Verified on Z30 hardware (B04 orthogonal HS01 probe + Call It Love / Pmango / Fabio):
/// Q1/Q3 reversed quadrants mirror via 2's-complement (24 - idx, 16 - idx), placing the four
/// cardinal axes at hw=8 (0 deg), hw=24 (90 deg), hw=0 (180 deg), hw=16 (270 deg).
pub const HSL_HUE_TO_HW: [usize; 32] = [
    8, 25, 26, 27, 28, 29, 30, 31, // Q0:   0.. 90 deg (Cb_709 >= 0, Cr_709 >= 0)
    24, 23, 22, 21, 20, 19, 18, 17, // Q1:  90..180 deg (Cb_709 <  0, Cr_709 >= 0)
    0, 1, 2, 3, 4, 5, 6, 7, // Q2: 180..270 deg (Cb_709 <  0, Cr_709 <  0)
    16, 15, 14, 13, 12, 11, 10, 9, // Q3: 270..360 deg (Cb_709 >= 0, Cr_709 <  0)
];

const HSL_EF_GAIN: f64 = 1.18;
const HSL_PHASE_OFFSET: f64 = 0.0;
const HSL_MAX_NORM: f64 = 1.50;

/// Maps BT.601 chroma `(cb, cr)` to EXPEED 6 32-sector CCW interpolation indices `(h0, h1, fr)`.
///
/// EXPEED 6 indexes the 32-sector HSL table on unnormalized BT.709 colour-difference axes
/// `(B - Y_709, R - Y_709)` using the per-quadrant L1 ratio `|Cr| / (|Cb| + |Cr|)` with zero
/// phase offset:
///   B - Y_709 = 1.890188 * cb + 0.212685 * cr
///   R - Y_709 = 0.118188 * cb + 1.614685 * cr
#[inline]
pub fn hsl_sector_index(cb: f64, cr: f64) -> (usize, usize, f64) {
    let cb7 = 1.890188 * cb + 0.212685 * cr;
    let cr7 = 0.118188 * cb + 1.614685 * cr;
    let acb = cb7.abs();
    let acr = cr7.abs();
    let denom = acb + acr;
    let u = if denom > 1e-12 { acr / denom } else { 0.0 };
    let q = if cr7 >= 0.0 {
        if cb7 >= 0.0 {
            0
        } else {
            1
        }
    } else if cb7 < 0.0 {
        2
    } else {
        3
    };
    let frac_q = if (q & 1) == 0 { u } else { 1.0 - u };
    let hf = (q as f64 * 8.0 + frac_q * 8.0 + HSL_PHASE_OFFSET).rem_euclid(HSL_SECTORS as f64);
    let h0 = (hf.floor() as usize) % HSL_SECTORS;
    let h1 = (h0 + 1) % HSL_SECTORS;
    let fr = hf - hf.floor();
    (h0, h1, fr)
}

/// Quantized hardware Direct-ISP blocks ready to pack into either 1 KB `.YF4` or DLTP v5 header.
#[derive(Debug, Clone)]
pub struct DirectIspBlocks {
    pub mp01: [u8; MIPU_BLOCK_BYTES],
    pub hs01: [u8; HSL_BLOCK_BYTES],
    pub rg01: [u8; RGB65_BLOCK_BYTES],
}

#[inline]
fn interp_uniform(x: f64, ys: &[f64]) -> f64 {
    let n = ys.len();
    let p = x.clamp(0.0, 1.0) * (n - 1) as f64;
    let i0 = (p.floor() as usize).min(n - 1);
    let i1 = (i0 + 1).min(n - 1);
    let t = p - i0 as f64;
    ys[i0] * (1.0 - t) + ys[i1] * t
}

#[inline]
fn interp_b16_inv(yp: f64) -> f64 {
    // Z30_STD_B16_33 reaches 1.0 at index 29 (indices 0..=29 strictly increasing).
    let y = yp.clamp(0.0, 1.0);
    let mut lo = 0usize;
    let mut hi = 29usize;
    while lo + 1 < hi {
        let mid = (lo + hi) / 2;
        if Z30_STD_B16_33[mid] <= y {
            lo = mid;
        } else {
            hi = mid;
        }
    }
    let y0 = Z30_STD_B16_33[lo];
    let y1 = Z30_STD_B16_33[hi];
    let t = if y1 > y0 + 1e-12 {
        ((y - y0) / (y1 - y0)).clamp(0.0, 1.0)
    } else {
        0.0
    };
    (lo as f64 + t) / 32.0
}

#[inline]
fn interp_b16_a6_by_y(y_post: f64) -> f64 {
    // Maps post-B16 luma directly through B16^-1 -> A6_0.
    let x = interp_b16_inv(y_post);
    interp_uniform(x, &Z30_STD_A6_33)
}

#[inline]
fn interp_y2c(y_raw: f64, y2c: &[f64; 5]) -> f64 {
    const AX: [f64; 7] = [0.0, 0.125, 0.25, 0.5, 0.75, 0.875, 1.0];
    let ay = [y2c[0], y2c[0], y2c[1], y2c[2], y2c[3], y2c[4], y2c[4]];
    let x = y_raw.clamp(0.0, 1.0);
    for i in 0..6 {
        if x <= AX[i + 1] {
            let t = (x - AX[i]) / (AX[i + 1] - AX[i]);
            return ay[i] * (1.0 - t) + ay[i + 1] * t;
        }
    }
    ay[6]
}

#[inline]
fn invert_stock_to_pre_lin(rgb: [f64; 3]) -> [f64; 3] {
    let yp = 0.299 * rgb[0] + 0.587 * rgb[1] + 0.114 * rgb[2];
    let cbp = -0.168736 * rgb[0] - 0.331264 * rgb[1] + 0.5 * rgb[2];
    let crp = 0.5 * rgb[0] - 0.418688 * rgb[1] - 0.081312 * rgb[2];
    let yr = interp_b16_inv(yp);
    let gp = interp_uniform(yr, &Z30_STD_A6_33).max(0.2);
    let cbr = cbp / gp;
    let crr = crp / gp;
    let r = (yr + 1.402 * crr).clamp(0.0, 1.0);
    let g = (yr - 0.344136 * cbr - 0.714136 * crr).clamp(0.0, 1.0);
    let b = (yr + 1.772 * cbr).clamp(0.0, 1.0);
    [r.powf(2.2), g.powf(2.2), b.powf(2.2)]
}

#[inline]
fn srgb_to_lab(rgb: [f64; 3]) -> [f64; 3] {
    let to_lin = |c: f64| {
        let v = c.clamp(0.0, 1.0);
        if v <= 0.04045 {
            v / 12.92
        } else {
            ((v + 0.055) / 1.055).powf(2.4)
        }
    };
    let r = to_lin(rgb[0]);
    let g = to_lin(rgb[1]);
    let b = to_lin(rgb[2]);
    let x = (0.4124564 * r + 0.3575761 * g + 0.1804375 * b) / 0.95047;
    let y = 0.2126729 * r + 0.7151522 * g + 0.0721750 * b;
    let z = (0.0193339 * r + 0.1191920 * g + 0.9503041 * b) / 1.08883;
    let f = |t: f64| {
        const EPS: f64 = 216.0 / 24389.0;
        const K: f64 = 841.0 / 108.0;
        if t > EPS {
            t.cbrt()
        } else {
            K * t + 4.0 / 29.0
        }
    };
    let fx = f(x);
    let fy = f(y);
    let fz = f(z);
    [116.0 * fy - 16.0, 500.0 * (fx - fy), 200.0 * (fy - fz)]
}

#[inline]
fn photo_weight(rgb: [f64; 3]) -> f64 {
    let mx = rgb[0].max(rgb[1]).max(rgb[2]);
    let mn = rgb[0].min(rgb[1]).min(rgb[2]);
    let chroma = mx - mn;
    let luma = (0.299 * rgb[0] + 0.587 * rgb[1] + 0.114 * rgb[2]).clamp(0.05, 0.95);
    (1.0 / (0.20 + chroma * chroma)) * (0.4 + 0.6 * (PI * luma).sin())
}

#[inline]
fn de2000_weights(lab: [f64; 3]) -> (f64, f64, f64, f64, f64) {
    let lr = lab[0];
    let cr = (lab[1] * lab[1] + lab[2] * lab[2]).sqrt();
    let d50 = lr - 50.0;
    let sl = 1.0 + 0.015 * d50 * d50 / (20.0 + d50 * d50).sqrt();
    let sc = 1.0 + 0.045 * cr;
    let sh = 1.0 + 0.015 * cr;
    let (ch, s_h) = if cr > 1e-4 {
        (lab[1] / cr, lab[2] / cr)
    } else {
        (1.0, 0.0)
    };
    (1.0 / sl, 1.0 / sc, 1.0 / sh, ch, s_h)
}

#[inline]
fn forward_stage12_ycc(
    pre: [f64; 3],
    c65: &[[f64; 65]; 3],
    cmat6: &[f64; 6],
) -> (f64, f64, f64, f64) {
    let [a01, a02, a10, a12, a20, a21] = *cmat6;
    let cm0 = ((1.0 - a01 - a02) * pre[0] + a01 * pre[1] + a02 * pre[2]).clamp(0.0, 1.0);
    let cm1 = (a10 * pre[0] + (1.0 - a10 - a12) * pre[1] + a12 * pre[2]).clamp(0.0, 1.0);
    let cm2 = (a20 * pre[0] + a21 * pre[1] + (1.0 - a20 - a21) * pre[2]).clamp(0.0, 1.0);
    let x0 = cm0.powf(1.0 / 2.2);
    let x1 = cm1.powf(1.0 / 2.2);
    let x2 = cm2.powf(1.0 / 2.2);
    let o0 = interp_uniform(x0, &c65[0]);
    let o1 = interp_uniform(x1, &c65[1]);
    let o2 = interp_uniform(x2, &c65[2]);
    let y_raw = 0.299 * o0 + 0.587 * o1 + 0.114 * o2;
    let cb_raw = -0.168736 * o0 - 0.331264 * o1 + 0.5 * o2;
    let cr_raw = 0.5 * o0 - 0.418688 * o1 - 0.081312 * o2;
    let y_post = interp_uniform(y_raw, &Z30_STD_B16_33);
    let g_post = interp_uniform(y_raw, &Z30_STD_A6_33);
    (y_post, cb_raw * g_post, cr_raw * g_post, y_raw)
}

#[inline]
fn forward_rgb65_hsl(
    pre: [f64; 3],
    c65: &[[f64; 65]; 3],
    cmat6: &[f64; 6],
    y2c5: &[f64; 5],
    hw_sectors_q8: Option<&[[i16; 4]; 32]>,
) -> [f64; 3] {
    let (mut y, mut cb, mut cr, y_raw) = forward_stage12_ycc(pre, c65, cmat6);
    if let Some(sec) = hw_sectors_q8 {
        let g0 = interp_uniform(y_raw, &Z30_STD_A6_33);
        let (h0, h1, fr) = hsl_sector_index(cb, cr);
        let s0 = sec[HSL_HUE_TO_HW[h0]];
        let s1 = sec[HSL_HUE_TO_HW[h1]];
        let a = (s0[0] as f64 * (1.0 - fr) + s1[0] as f64 * fr) / 256.0;
        let b = (s0[1] as f64 * (1.0 - fr) + s1[1] as f64 * fr) / 256.0;
        let e = (s0[2] as f64 * (1.0 - fr) + s1[2] as f64 * fr) / 256.0;
        let f = (s0[3] as f64 * (1.0 - fr) + s1[3] as f64 * fr) / 256.0;
        y += HSL_EF_GAIN * (e * cb + f * cr);
        let g_eff = interp_b16_a6_by_y(y);
        let ratio = if g0 > 1e-4 { g_eff / g0 } else { 1.0 };
        let ncb = (a * cb + b * cr) * ratio;
        let ncr = (-b * cb + a * cr) * ratio;
        cb = ncb;
        cr = ncr;
        y = y.clamp(0.0, 1.0);
    }
    let scale = interp_y2c(y_raw, y2c5);
    cb *= scale;
    cr *= scale;
    [
        (y + 1.402 * cr).clamp(0.0, 1.0),
        (y - 0.344136 * cb - 0.714136 * cr).clamp(0.0, 1.0),
        (y + 1.772 * cb).clamp(0.0, 1.0),
    ]
}

/// Solves `A * x = b` in-place via Gaussian elimination with partial pivoting (`n x n`).
fn solve_linear(n: usize, a: &mut [f64], b: &mut [f64]) -> Option<Vec<f64>> {
    for k in 0..n {
        let mut piv = k;
        let mut max_v = a[k * n + k].abs();
        for i in (k + 1)..n {
            let v = a[i * n + k].abs();
            if v > max_v {
                max_v = v;
                piv = i;
            }
        }
        if max_v < 1e-14 {
            return None;
        }
        if piv != k {
            for j in k..n {
                a.swap(k * n + j, piv * n + j);
            }
            b.swap(k, piv);
        }
        let diag = a[k * n + k];
        for i in (k + 1)..n {
            let factor = a[i * n + k] / diag;
            if factor == 0.0 {
                continue;
            }
            a[i * n + k] = 0.0;
            for j in (k + 1)..n {
                a[i * n + j] -= factor * a[k * n + j];
            }
            b[i] -= factor * b[k];
        }
    }
    let mut x = vec![0.0f64; n];
    for i in (0..n).rev() {
        let mut s = b[i];
        for j in (i + 1)..n {
            s -= a[i * n + j] * x[j];
        }
        x[i] = s / a[i * n + i];
    }
    Some(x)
}

fn pack_mp01(
    flags: u32,
    cmat: &[i16; 9],
    tone_r: &[u16; 17],
    tone_g: &[u16; 17],
    tone_b: &[u16; 17],
    y2c: &[u16; 5],
) -> [u8; MIPU_BLOCK_BYTES] {
    let mut out = [0u8; MIPU_BLOCK_BYTES];
    out[0..4].copy_from_slice(&MIPU_MAGIC.to_le_bytes());
    out[4..8].copy_from_slice(&flags.to_le_bytes());
    for (i, &v) in cmat.iter().enumerate() {
        out[8 + i * 2..10 + i * 2].copy_from_slice(&v.to_le_bytes());
    }
    for i in 0..17 {
        out[28 + i * 2..30 + i * 2].copy_from_slice(&tone_r[i].to_le_bytes());
        out[62 + i * 2..64 + i * 2].copy_from_slice(&tone_g[i].to_le_bytes());
        out[96 + i * 2..98 + i * 2].copy_from_slice(&tone_b[i].to_le_bytes());
    }
    for (i, &v) in y2c.iter().enumerate() {
        out[130 + i * 2..132 + i * 2].copy_from_slice(&v.to_le_bytes());
    }
    out
}

fn pack_hs01(valid: bool, sectors: &[[i16; 4]; 32]) -> [u8; HSL_BLOCK_BYTES] {
    let mut out = [0u8; HSL_BLOCK_BYTES];
    if !valid {
        return out;
    }
    out[0..4].copy_from_slice(&HSL_MAGIC.to_le_bytes());
    out[4..8].copy_from_slice(&HSL_FLAG_VALID.to_le_bytes());
    for (s, &[a, b, e, f]) in sectors.iter().enumerate() {
        let off = 8 + s * 8;
        out[off..off + 2].copy_from_slice(&a.to_le_bytes());
        out[off + 2..off + 4].copy_from_slice(&b.to_le_bytes());
        out[off + 4..off + 6].copy_from_slice(&e.to_le_bytes());
        out[off + 6..off + 8].copy_from_slice(&f.to_le_bytes());
    }
    out
}

fn pack_rg01(rgb_r: &[u16; 65], rgb_g: &[u16; 65], rgb_b: &[u16; 65]) -> [u8; RGB65_BLOCK_BYTES] {
    let mut out = [0u8; RGB65_BLOCK_BYTES];
    out[0..4].copy_from_slice(&RGB65_MAGIC.to_le_bytes());
    out[4..8].copy_from_slice(&RGB65_FLAG_VALID.to_le_bytes());
    for i in 0..RGB65_POINTS {
        out[8 + i * 2..10 + i * 2].copy_from_slice(&rgb_r[i].to_le_bytes());
        out[138 + i * 2..140 + i * 2].copy_from_slice(&rgb_g[i].to_le_bytes());
        out[268 + i * 2..270 + i * 2].copy_from_slice(&rgb_b[i].to_le_bytes());
    }
    out
}

/// Fits a 3D `.cube` LUT into calibrated EXPEED 6 `MP01 + HS01 + RG01` blocks using
/// alternating Levenberg-Marquardt (CMAT + 3x33 curves + Y2C) and 32-sector HS01 solve.
/// Set `direct_isp_mode = true` for 1 KB Cloud/Direct-ISP files (`B01..B16`),
/// or `false` when embedding live-view preview blocks inside a `DLTP v5` photo LUT header.
pub fn compile_direct_isp_blocks(lut: &CubeLut3D, direct_isp_mode: bool) -> DirectIspBlocks {
    let is_bw = lut.is_monochrome();
    let mut y_pre65 = [0.0f64; 65];
    let mut tgt_diag65 = [[0.0f64; 3]; 65];
    for i in 0..65 {
        let u = i as f64 / 64.0;
        let s = interp_uniform(u, &Z30_STD_B16_33) as f32;
        let t = lut.sample(s, s, s);
        tgt_diag65[i] = [t[0] as f64, t[1] as f64, t[2] as f64];
        let yt = 0.299 * tgt_diag65[i][0] + 0.587 * tgt_diag65[i][1] + 0.114 * tgt_diag65[i][2];
        y_pre65[i] = interp_b16_inv(yt);
    }

    // Smooth highlight shoulder floor above 0.875 (matching compiler.py).
    let k0 = 56usize; // 56/64 = 0.875
    let k1 = 52usize;
    let slope = ((y_pre65[k0] - y_pre65[k1]) / ((k0 - k1) as f64 / 64.0)).clamp(0.0, 1.0);
    for k in (k0 + 1)..65 {
        let u = k as f64 / 64.0;
        let follow = y_pre65[k0] + slope * (u - k0 as f64 / 64.0);
        y_pre65[k] = y_pre65[k].max(follow.min(u));
    }

    if is_bw {
        let mut mono65 = [0.0f64; 65];
        let mut prev = 0.0f64;
        for i in 0..65 {
            prev = prev.max(y_pre65[i].clamp(0.0, 1.0));
            mono65[i] = prev;
        }
        let mut q65 = [0u16; 65];
        for i in 0..65 {
            q65[i] = (mono65[i] * 4095.0).round().clamp(0.0, 4095.0) as u16;
        }
        let mut q17 = [0u16; 17];
        for i in 0..17 {
            q17[i] = (mono65[i * 4] * 4096.0).round().clamp(0.0, 4096.0) as u16;
        }
        let mut flags = MIPU_FLAG_VALID | MIPU_FLAG_BW | MIPU_FLAG_RGB65;
        if direct_isp_mode {
            flags |= MIPU_FLAG_DIRECT_ISP;
        }
        return DirectIspBlocks {
            mp01: pack_mp01(flags, &[1024, 0, 0, 0, 1024, 0, 0, 0, 1024], &q17, &q17, &q17, &[0; 5]),
            hs01: pack_hs01(false, &[[256, 0, 0, 0]; 32]),
            rg01: pack_rg01(&q65, &q65, &q65),
        };
    }

    // Initial 3x65 RGB curves from neutral diagonal.
    let mut init_c65 = [[0.0f64; 65]; 3];
    for i in 0..65 {
        let u = i as f64 / 64.0;
        let g = interp_uniform(y_pre65[i], &Z30_STD_A6_33).max(0.8);
        let damp = ((u - 0.03) / 0.10).clamp(0.0, 1.0);
        let cb = damp * (-0.168736 * tgt_diag65[i][0] - 0.331264 * tgt_diag65[i][1] + 0.5 * tgt_diag65[i][2]) / g;
        let cr = damp * (0.5 * tgt_diag65[i][0] - 0.418688 * tgt_diag65[i][1] - 0.081312 * tgt_diag65[i][2]) / g;
        init_c65[0][i] = (y_pre65[i] + 1.402 * cr).clamp(0.0, 1.0);
        init_c65[1][i] = (y_pre65[i] - 0.344136 * cb - 0.714136 * cr).clamp(0.0, 1.0);
        init_c65[2][i] = (y_pre65[i] + 1.772 * cb).clamp(0.0, 1.0);
    }
    for ch in 0..3 {
        for i in 1..65 {
            init_c65[ch][i] = init_c65[ch][i].max(init_c65[ch][i - 1]);
        }
    }

    // Fine residual between 65-pt luma and its 33-pt piecewise linear interpolation.
    let mut y_mono = [0.0f64; 65];
    for i in 0..65 {
        y_mono[i] = y_pre65[i].clamp(0.0, 1.0);
        if i > 0 {
            y_mono[i] = y_mono[i].max(y_mono[i - 1]);
        }
    }
    let mut y_mono33 = [0.0f64; 33];
    for i in 0..33 {
        y_mono33[i] = y_mono[i * 2];
    }
    let mut fine_luma65 = [0.0f64; 65];
    for i in 0..65 {
        fine_luma65[i] = y_mono[i] - interp_uniform(i as f64 / 64.0, &y_mono33);
    }

    // Build 11^3 = 1,331 chromatic samples in post-stock sRGB space + 33 neutral samples.
    const GRID_N: usize = 11;
    let mut rgb_pre = Vec::with_capacity(GRID_N * GRID_N * GRID_N);
    let mut tgt_rgb = Vec::with_capacity(GRID_N * GRID_N * GRID_N);
    let mut tgt_lab = Vec::with_capacity(GRID_N * GRID_N * GRID_N);
    let mut raw_w = Vec::with_capacity(GRID_N * GRID_N * GRID_N);
    let mut de_w = Vec::with_capacity(GRID_N * GRID_N * GRID_N);

    for bi in 0..GRID_N {
        let b = 0.015 + 0.97 * (bi as f64 / (GRID_N - 1) as f64);
        for gi in 0..GRID_N {
            let g = 0.015 + 0.97 * (gi as f64 / (GRID_N - 1) as f64);
            for ri in 0..GRID_N {
                let r = 0.015 + 0.97 * (ri as f64 / (GRID_N - 1) as f64);
                let st = [r, g, b];
                rgb_pre.push(invert_stock_to_pre_lin(st));
                let t = lut.sample(r as f32, g as f32, b as f32);
                let tf = [t[0] as f64, t[1] as f64, t[2] as f64];
                let lab = srgb_to_lab(tf);
                tgt_rgb.push(tf);
                tgt_lab.push(lab);
                raw_w.push(photo_weight(st));
                de_w.push(de2000_weights(lab));
            }
        }
    }
    let mean_w: f64 = raw_w.iter().sum::<f64>() / raw_w.len() as f64;
    let sw: Vec<f64> = raw_w.iter().map(|&w| (w / mean_w).sqrt()).collect();

    let mut neut_pre = [[0.0f64; 3]; 33];
    let mut neut_lab = [[0.0f64; 3]; 33];
    let mut neut_w = [(0.0, 0.0, 0.0, 0.0, 0.0); 33];
    for i in 0..33 {
        let u = i as f64 / 32.0;
        let p = u.powf(2.2);
        neut_pre[i] = [p, p, p];
        let s = interp_uniform(u, &Z30_STD_B16_33) as f32;
        let t = lut.sample(s, s, s);
        let lab = srgb_to_lab([t[0] as f64, t[1] as f64, t[2] as f64]);
        neut_lab[i] = lab;
        neut_w[i] = de2000_weights(lab);
    }

    let blk = lut.sample(0.0, 0.0, 0.0);
    let blk_y = 0.299 * blk[0] as f64 + 0.587 * blk[1] as f64 + 0.114 * blk[2] as f64;
    let blk_pre = interp_b16_inv(blk_y);

    // Parameter vector `p` (length 110):
    //   [0..6]    cmat off-diagonals
    //   [6..105]  3 x 33 tone curves
    //   [105..110] 5 Y2C anchors
    const NP: usize = 110;
    let params_to_c65 = |p: &[f64; NP]| -> [[f64; 65]; 3] {
        let mut c65 = [[0.0f64; 65]; 3];
        for ch in 0..3 {
            let base = 6 + ch * 33;
            for i in 0..65 {
                let v = if i % 2 == 0 {
                    p[base + i / 2]
                } else {
                    0.5 * (p[base + i / 2] + p[base + i / 2 + 1])
                };
                let mut q = (v + fine_luma65[i]).clamp(0.0, 1.0);
                if i > 0 {
                    q = q.max(c65[ch][i - 1]);
                }
                c65[ch][i] = q;
            }
        }
        c65
    };

    let project_clean = |p: &mut [f64; NP]| {
        for v in &mut p[0..6] {
            *v = v.clamp(-0.30, 0.30);
        }
        for ch in 0..3 {
            let base = 6 + ch * 33;
            p[base] = p[base].clamp(0.0, (blk_pre + 0.015).min(1.0));
            for j in 1..33 {
                p[base + j] = p[base + j].clamp(p[base + j - 1], 1.0);
            }
        }
        p[105] = p[105].clamp(0.65, 1.05);
        for v in &mut p[106..110] {
            *v = v.clamp(0.60, 1.25);
        }
    };

    let solve_hs = |p: &[f64; NP]| -> [[i16; 4]; 32] {
        let c65 = params_to_c65(p);
        let cmat6 = [p[0], p[1], p[2], p[3], p[4], p[5]];
        let y2c5 = [p[105], p[106], p[107], p[108], p[109]];
        let n = rgb_pre.len();

        let mut h_ab = vec![0.0f64; 64 * 64];
        let mut rhs_ab = vec![0.0f64; 64];
        let mut y_arr = vec![0.0f64; n];
        let mut cb_arr = vec![0.0f64; n];
        let mut cr_arr = vec![0.0f64; n];
        let mut y2c_arr = vec![0.0f64; n];
        let mut h0_arr = vec![0usize; n];
        let mut h1_arr = vec![0usize; n];
        let mut fr_arr = vec![0.0f64; n];

        for i in 0..n {
            let (y, cb, cr, y_raw) = forward_stage12_ycc(rgb_pre[i], &c65, &cmat6);
            let ys = interp_y2c(y_raw, &y2c5);
            y_arr[i] = y;
            cb_arr[i] = cb;
            cr_arr[i] = cr;
            y2c_arr[i] = ys;

            let (h0, h1, fr) = hsl_sector_index(cb, cr);
            h0_arr[i] = h0;
            h1_arr[i] = h1;
            fr_arr[i] = fr;

            let cbt = -0.168736 * tgt_rgb[i][0] - 0.331264 * tgt_rgb[i][1] + 0.5 * tgt_rgb[i][2];
            let crt = 0.5 * tgt_rgb[i][0] - 0.418688 * tgt_rgb[i][1] - 0.081312 * tgt_rgb[i][2];
            let w = sw[i];
            let c1 = ys * cb * w;
            let c2 = ys * cr * w;
            let b1 = cbt * w;
            let b2 = crt * w;

            let pairs = [(h0, 1.0 - fr), (h1, fr)];
            for &(hi, wi) in &pairs {
                // Row 1: a_hi * (wi * c1) + b_hi * (wi * c2) = b1
                // Row 2: a_hi * (wi * c2) + b_hi * (-wi * c1) = b2
                rhs_ab[hi] += wi * (c1 * b1 + c2 * b2);
                rhs_ab[32 + hi] += wi * (c2 * b1 - c1 * b2);
                for &(hj, wj) in &pairs {
                    let ww = wi * wj;
                    let d = ww * (c1 * c1 + c2 * c2);
                    h_ab[hi * 64 + hj] += d;
                    h_ab[(32 + hi) * 64 + (32 + hj)] += d;
                }
            }
        }
        // Smoothness + identity ridge regularization on a32, b32.
        for k in 0..32 {
            let kn = (k + 1) % 32;
            let kp = (k + 31) % 32;
            for blk in [0usize, 32usize] {
                let r = blk + k;
                h_ab[r * 64 + r] += 0.40 + 0.02;
                h_ab[r * 64 + (blk + kn)] -= 0.20;
                h_ab[r * 64 + (blk + kp)] -= 0.20;
            }
            rhs_ab[k] += 0.02;
        }
        let sol_ab = solve_linear(64, &mut h_ab, &mut rhs_ab).unwrap_or_else(|| {
            let mut d = vec![0.0; 64];
            for k in 0..32 {
                d[k] = 1.0;
            }
            d
        });

        let mut a32 = [1.0f64; 32];
        let mut b32 = [0.0f64; 32];
        for h in 0..32 {
            let mut a = sol_ab[h].clamp(0.25, HSL_MAX_NORM);
            let mut b = sol_ab[32 + h].clamp(-1.0, 1.0);
            let mag = a.hypot(b);
            if mag > HSL_MAX_NORM {
                let s = HSL_MAX_NORM / mag;
                a *= s;
                b *= s;
            }
            a32[h] = a;
            b32[h] = b;
        }

        // Solve (E, F) via 2-step Gauss-Newton minimizing weighted post-HS01 CIE L* error.
        let mut cb_rot = vec![0.0f64; n];
        let mut cr_rot = vec![0.0f64; n];
        for i in 0..n {
            let w0 = 1.0 - fr_arr[i];
            let w1 = fr_arr[i];
            let a = a32[h0_arr[i]] * w0 + a32[h1_arr[i]] * w1;
            let b = b32[h0_arr[i]] * w0 + b32[h1_arr[i]] * w1;
            cb_rot[i] = (a * cb_arr[i] + b * cr_arr[i]) * y2c_arr[i];
            cr_rot[i] = (-b * cb_arr[i] + a * cr_arr[i]) * y2c_arr[i];
        }

        let mut e32 = [0.0f64; 32];
        let mut f32 = [0.0f64; 32];
        for _ in 0..2 {
            let mut h_ef = vec![0.0f64; 64 * 64];
            let mut rhs_ef = vec![0.0f64; 64];
            for i in 0..n {
                let h0 = h0_arr[i];
                let h1 = h1_arr[i];
                let w0 = 1.0 - fr_arr[i];
                let w1 = fr_arr[i];
                let e = e32[h0] * w0 + e32[h1] * w1;
                let f = f32[h0] * w0 + f32[h1] * w1;
                let y_cur = y_arr[i] + HSL_EF_GAIN * (e * cb_arr[i] + f * cr_arr[i]);
                let rgb_cur = [
                    (y_cur + 1.402 * cr_rot[i]).clamp(0.0, 1.0),
                    (y_cur - 0.344136 * cb_rot[i] - 0.714136 * cr_rot[i]).clamp(0.0, 1.0),
                    (y_cur + 1.772 * cb_rot[i]).clamp(0.0, 1.0),
                ];
                let l_cur = srgb_to_lab(rgb_cur)[0];
                let y_eps = y_cur + 1e-3;
                let rgb_eps = [
                    (y_eps + 1.402 * cr_rot[i]).clamp(0.0, 1.0),
                    (y_eps - 0.344136 * cb_rot[i] - 0.714136 * cr_rot[i]).clamp(0.0, 1.0),
                    (y_eps + 1.772 * cb_rot[i]).clamp(0.0, 1.0),
                ];
                let dl_dy = ((srgb_to_lab(rgb_eps)[0] - l_cur) / 1e-3).max(10.0);
                let wt = sw[i] * de_w[i].0;
                let rl = (tgt_lab[i][0] - l_cur) * wt;
                let je = HSL_EF_GAIN * cb_arr[i] * dl_dy * wt;
                let jf = HSL_EF_GAIN * cr_arr[i] * dl_dy * wt;
                let pairs = [(h0, w0), (h1, w1)];
                for &(hi, wi) in &pairs {
                    rhs_ef[hi] += wi * je * rl;
                    rhs_ef[32 + hi] += wi * jf * rl;
                    for &(hj, wj) in &pairs {
                        let ww = wi * wj;
                        h_ef[hi * 64 + hj] += ww * je * je;
                        h_ef[hi * 64 + (32 + hj)] += ww * je * jf;
                        h_ef[(32 + hi) * 64 + hj] += ww * jf * je;
                        h_ef[(32 + hi) * 64 + (32 + hj)] += ww * jf * jf;
                    }
                }
            }
            for k in 0..32 {
                let kn = (k + 1) % 32;
                let kp = (k + 31) % 32;
                for blk in [0usize, 32usize] {
                    let r = blk + k;
                    h_ef[r * 64 + r] += (0.24 + 0.008) * 1500.0;
                    h_ef[r * 64 + (blk + kn)] -= 0.12 * 1500.0;
                    h_ef[r * 64 + (blk + kp)] -= 0.12 * 1500.0;
                }
            }
            if let Some(delta) = solve_linear(64, &mut h_ef, &mut rhs_ef) {
                for h in 0..32 {
                    e32[h] = (e32[h] + delta[h]).clamp(-1.85, 1.85);
                    f32[h] = (f32[h] + delta[32 + h]).clamp(-1.85, 1.85);
                }
            }
        }

        let max_q8 = (HSL_MAX_NORM * 256.0).round() as i32;
        let mut hw = [[256i16, 0, 0, 0]; 32];
        for h in 0..32 {
            let mut aq = (a32[h] * 256.0).round().clamp(64.0, max_q8 as f64) as i32;
            let mut bq = (b32[h] * 256.0).round().clamp(-256.0, 256.0) as i32;
            let mag = ((aq * aq + bq * bq) as f64).sqrt();
            if mag > max_q8 as f64 {
                let s = max_q8 as f64 / mag;
                aq = ((aq as f64 * s).floor() as i32).clamp(64, max_q8);
                bq = ((bq as f64 * s).round() as i32).clamp(-256, 256);
                while aq * aq + bq * bq > max_q8 * max_q8 && aq > 64 {
                    aq -= 1;
                }
            }
            let eq = (e32[h] * 256.0).round().clamp(-475.0, 475.0) as i16;
            let fq = (f32[h] * 256.0).round().clamp(-475.0, 475.0) as i16;
            hw[HSL_HUE_TO_HW[h]] = [aq as i16, bq as i16, eq, fq];
        }
        hw
    };

    let n_chr = rgb_pre.len();
    let n_neu = 33usize;
    let n_res = 3 * n_chr + 3 * n_neu + 2 * n_neu + 90 + 6 + 9 + 4 + 5 + 3;

    let eval_residuals = |p: &[f64; NP], sectors: Option<&[[i16; 4]; 32]>, out: &mut Vec<f64>| {
        out.clear();
        out.reserve(n_res);
        let c65 = params_to_c65(p);
        let cmat6 = [p[0], p[1], p[2], p[3], p[4], p[5]];
        let y2c5 = [p[105], p[106], p[107], p[108], p[109]];

        for i in 0..n_chr {
            let pred = srgb_to_lab(forward_rgb65_hsl(rgb_pre[i], &c65, &cmat6, &y2c5, sectors));
            let dl = pred[0] - tgt_lab[i][0];
            let da = pred[1] - tgt_lab[i][1];
            let db = pred[2] - tgt_lab[i][2];
            let (wl, wc, wh, ch, sh) = de_w[i];
            let w = sw[i];
            out.push(dl * wl * w);
            out.push((da * ch + db * sh) * wc * w);
            out.push((-da * sh + db * ch) * wh * w);
        }
        for i in 0..n_neu {
            let pred = srgb_to_lab(forward_rgb65_hsl(neut_pre[i], &c65, &cmat6, &y2c5, sectors));
            let dl = pred[0] - neut_lab[i][0];
            let da = pred[1] - neut_lab[i][1];
            let db = pred[2] - neut_lab[i][2];
            let (wl, wc, wh, ch, sh) = neut_w[i];
            let nw = if i < 4 { 18.0 } else { 10.0 };
            out.push(dl * wl * nw);
            out.push((da * ch + db * sh) * wc * nw);
            out.push((-da * sh + db * ch) * wh * nw);
        }
        for i in 0..n_neu {
            let pred0 = srgb_to_lab(forward_rgb65_hsl(neut_pre[i], &c65, &cmat6, &y2c5, None));
            out.push((pred0[1] - neut_lab[i][1]) * 6.0);
            out.push((pred0[2] - neut_lab[i][2]) * 6.0);
        }
        for ch in 0..3 {
            let base = 6 + ch * 33;
            for j in 0..30 {
                out.push((p[base + j + 3] - 2.0 * p[base + j + 2] + p[base + j + 1]) * 16.0);
            }
        }
        for k in 0..6 {
            out.push(p[k] * 22.0);
        }
        for j in 0..3 {
            let mean = (p[6 + j] + p[39 + j] + p[72 + j]) / 3.0;
            for ch in 0..3 {
                out.push((p[6 + ch * 33 + j] - mean) * 140.0);
            }
        }
        for k in 0..4 {
            out.push((p[106 + k] - p[105 + k]) * 12.0);
        }
        for k in 0..5 {
            out.push((p[105 + k] - 1.0) * 8.0);
        }
        // PR #107 black-point anchor: pin j=0 of all 3 RGB curves toward blk_pre to prevent blue/purple shadow lift.
        for ch in 0..3 {
            out.push((p[6 + ch * 33] - blk_pre) * 160.0);
        }
    };

    let lm_fit = |start: [f64; NP], sectors: Option<&[[i16; 4]; 32]>, iters: usize| -> [f64; NP] {
        let mut p = start;
        project_clean(&mut p);
        let mut r = Vec::with_capacity(n_res);
        let mut r_tmp = Vec::with_capacity(n_res);
        eval_residuals(&p, sectors, &mut r);
        let mut cost: f64 = r.iter().map(|v| v * v).sum();
        let mut lam = 1e-3f64;
        let eps = 1e-4f64;

        // Compact Jacobian stored column-major (`NP` columns of length `n_res`) for cache-friendly JtJ.
        let mut jac = vec![0.0f64; NP * n_res];
        let mut jtj = vec![0.0f64; NP * NP];
        let mut jtr = vec![0.0f64; NP];

        for _ in 0..iters {
            // Compute Jacobian columns: exact FD for CMAT(0..6) & Y2C(105..110),
            // and 2-color grouped FD for tone curves (only 6 evaluations instead of 99!).
            jac.fill(0.0);
            for k in (0..6).chain(105..110) {
                let mut q = p;
                q[k] += eps;
                eval_residuals(&q, sectors, &mut r_tmp);
                let col = &mut jac[k * n_res..(k + 1) * n_res];
                for i in 0..n_res {
                    col[i] = (r_tmp[i] - r[i]) / eps;
                }
            }

            // Precompute per-sample u index in [0..32] for grouped curve FD.
            let [a01, a02, a10, a12, a20, a21] = [p[0], p[1], p[2], p[3], p[4], p[5]];
            let mut u_chr = vec![[0.0f64; 3]; n_chr];
            for i in 0..n_chr {
                let pre = rgb_pre[i];
                u_chr[i] = [
                    ((1.0 - a01 - a02) * pre[0] + a01 * pre[1] + a02 * pre[2]).clamp(0.0, 1.0).powf(1.0 / 2.2) * 32.0,
                    (a10 * pre[0] + (1.0 - a10 - a12) * pre[1] + a12 * pre[2]).clamp(0.0, 1.0).powf(1.0 / 2.2) * 32.0,
                    (a20 * pre[0] + a21 * pre[1] + (1.0 - a20 - a21) * pre[2]).clamp(0.0, 1.0).powf(1.0 / 2.2) * 32.0,
                ];
            }
            let mut u_neu = [[0.0f64; 3]; 33];
            for i in 0..33 {
                let pre = neut_pre[i];
                u_neu[i] = [
                    ((1.0 - a01 - a02) * pre[0] + a01 * pre[1] + a02 * pre[2]).clamp(0.0, 1.0).powf(1.0 / 2.2) * 32.0,
                    (a10 * pre[0] + (1.0 - a10 - a12) * pre[1] + a12 * pre[2]).clamp(0.0, 1.0).powf(1.0 / 2.2) * 32.0,
                    (a20 * pre[0] + a21 * pre[1] + (1.0 - a20 - a21) * pre[2]).clamp(0.0, 1.0).powf(1.0 / 2.2) * 32.0,
                ];
            }

            let o_nd = 3 * n_chr;
            let o_n0 = o_nd + 3 * n_neu;
            let o_bend = o_n0 + 2 * n_neu;
            let o_stoe = o_bend + 90 + 6;
            let o_blk = o_stoe + 9 + 4 + 5;

            for ch in 0..3 {
                for parity in 0..2 {
                    let mut q = p;
                    let mut k = parity;
                    while k < 33 {
                        q[6 + ch * 33 + k] += eps;
                        k += 2;
                    }
                    eval_residuals(&q, sectors, &mut r_tmp);
                    for i in 0..n_chr {
                        let u = u_chr[i][ch];
                        let k0 = u.floor() as usize;
                        for cand in [k0, k0 + 1] {
                            if cand < 33 && (cand & 1) == parity && (u - cand as f64).abs() < 1.0 {
                                let col_off = (6 + ch * 33 + cand) * n_res;
                                jac[col_off + i * 3] = (r_tmp[i * 3] - r[i * 3]) / eps;
                                jac[col_off + i * 3 + 1] = (r_tmp[i * 3 + 1] - r[i * 3 + 1]) / eps;
                                jac[col_off + i * 3 + 2] = (r_tmp[i * 3 + 2] - r[i * 3 + 2]) / eps;
                            }
                        }
                    }
                    for i in 0..n_neu {
                        let u = u_neu[i][ch];
                        let k0 = u.floor() as usize;
                        for cand in [k0, k0 + 1] {
                            if cand < 33 && (cand & 1) == parity && (u - cand as f64).abs() < 1.0 {
                                let col_off = (6 + ch * 33 + cand) * n_res;
                                jac[col_off + o_nd + i * 3] = (r_tmp[o_nd + i * 3] - r[o_nd + i * 3]) / eps;
                                jac[col_off + o_nd + i * 3 + 1] = (r_tmp[o_nd + i * 3 + 1] - r[o_nd + i * 3 + 1]) / eps;
                                jac[col_off + o_nd + i * 3 + 2] = (r_tmp[o_nd + i * 3 + 2] - r[o_nd + i * 3 + 2]) / eps;
                                jac[col_off + o_n0 + i * 2] = (r_tmp[o_n0 + i * 2] - r[o_n0 + i * 2]) / eps;
                                jac[col_off + o_n0 + i * 2 + 1] = (r_tmp[o_n0 + i * 2 + 1] - r[o_n0 + i * 2 + 1]) / eps;
                            }
                        }
                    }
                }
                // Exact analytical derivatives for bend & shadow toe regularizers.
                for j in 0..30 {
                    let row = o_bend + ch * 30 + j;
                    jac[(6 + ch * 33 + j + 1) * n_res + row] = 16.0;
                    jac[(6 + ch * 33 + j + 2) * n_res + row] = -32.0;
                    jac[(6 + ch * 33 + j + 3) * n_res + row] = 16.0;
                }
                for j in 0..3 {
                    for ch2 in 0..3 {
                        let row = o_stoe + j * 3 + ch2;
                        let coef = if ch2 == ch { 2.0 / 3.0 } else { -1.0 / 3.0 } * 140.0;
                        jac[(6 + ch * 33 + j) * n_res + row] = coef;
                    }
                }
                jac[(6 + ch * 33) * n_res + o_blk + ch] = 160.0;
            }

            // Form normal equations J^T J and -J^T r.
            jtj.fill(0.0);
            for c1 in 0..NP {
                let col1 = &jac[c1 * n_res..(c1 + 1) * n_res];
                let mut g = 0.0;
                for i in 0..n_res {
                    g += col1[i] * r[i];
                }
                jtr[c1] = -g;
                for c2 in c1..NP {
                    let col2 = &jac[c2 * n_res..(c2 + 1) * n_res];
                    let mut s = 0.0;
                    for i in 0..n_res {
                        s += col1[i] * col2[i];
                    }
                    jtj[c1 * NP + c2] = s;
                    jtj[c2 * NP + c1] = s;
                }
            }

            let mut improved = false;
            for _ in 0..6 {
                let mut mat = jtj.clone();
                let mut rhs = jtr.clone();
                for k in 0..NP {
                    mat[k * NP + k] += lam * (jtj[k * NP + k] + 1e-9);
                }
                if let Some(step) = solve_linear(NP, &mut mat, &mut rhs) {
                    let mut cand = p;
                    for k in 0..NP {
                        cand[k] += step[k];
                    }
                    project_clean(&mut cand);
                    eval_residuals(&cand, sectors, &mut r_tmp);
                    let cc: f64 = r_tmp.iter().map(|v| v * v).sum();
                    if cc < cost {
                        p = cand;
                        std::mem::swap(&mut r, &mut r_tmp);
                        cost = cc;
                        lam = (lam / 3.0).max(1e-7);
                        improved = true;
                        break;
                    }
                }
                lam *= 4.0;
            }
            if !improved || lam > 1e6 {
                break;
            }
        }
        p
    };

    let mut p0 = [0.0f64; NP];
    for ch in 0..3 {
        for j in 0..33 {
            p0[6 + ch * 33 + j] = init_c65[ch][j * 2];
        }
    }
    for k in 0..5 {
        p0[105 + k] = 1.0;
    }

    let p1 = lm_fit(p0, None, 8);
    let sec1 = solve_hs(&p1);
    let p2 = lm_fit(p1, Some(&sec1), 8);
    let sec2 = solve_hs(&p2);

    let mut c65_final = params_to_c65(&p2);
    // Final PR #107 shadow toe guard: if source LUT's pure black is neutral, clamp any residual
    // optimizer chroma divergence on RG01 nodes j=0..2 so blacks never turn blue/purple on EXPEED 6.
    let blk_spread = blk[0].max(blk[1]).max(blk[2]) - blk[0].min(blk[1]).min(blk[2]);
    if blk_spread < 0.04 {
        let damp_w = [1.0f64, 0.75, 0.40];
        for (j, &dw) in damp_w.iter().enumerate() {
            let y_ref = 0.299 * c65_final[0][j] + 0.587 * c65_final[1][j] + 0.114 * c65_final[2][j];
            for ch in 0..3 {
                c65_final[ch][j] = c65_final[ch][j] * (1.0 - dw) + y_ref * dw;
            }
        }
        for ch in 0..3 {
            for i in 1..65 {
                c65_final[ch][i] = c65_final[ch][i].max(c65_final[ch][i - 1]);
            }
        }
    }

    // Quantize CMAT (row sums locked to 1024).
    let rows_f = [
        [1.0 - p2[0] - p2[1], p2[0], p2[1]],
        [p2[2], 1.0 - p2[2] - p2[3], p2[3]],
        [p2[4], p2[5], 1.0 - p2[4] - p2[5]],
    ];
    let mut cmat_q = [0i16; 9];
    for r in 0..3 {
        let mut row = [0i32; 3];
        for c in 0..3 {
            row[c] = (rows_f[r][c] * 1024.0).round().clamp(-4096.0, 4095.0) as i32;
        }
        let diff = 1024 - (row[0] + row[1] + row[2]);
        row[r] = (row[r] + diff).clamp(-4096, 4095);
        for c in 0..3 {
            cmat_q[r * 3 + c] = row[c] as i16;
        }
    }

    let mut tone_r = [0u16; 17];
    let mut tone_g = [0u16; 17];
    let mut tone_b = [0u16; 17];
    let mut rgb_r = [0u16; 65];
    let mut rgb_g = [0u16; 65];
    let mut rgb_b = [0u16; 65];
    for ch in 0..3 {
        let mut prev65 = 0u16;
        for i in 0..65 {
            let q = ((c65_final[ch][i] * 4095.0).round().clamp(0.0, 4095.0) as u16).max(prev65);
            prev65 = q;
            match ch {
                0 => rgb_r[i] = q,
                1 => rgb_g[i] = q,
                _ => rgb_b[i] = q,
            }
        }
        let mut prev17 = 0u16;
        for i in 0..17 {
            let q = ((c65_final[ch][i * 4] * 4096.0).round().clamp(0.0, 4096.0) as u16).max(prev17);
            prev17 = q;
            match ch {
                0 => tone_r[i] = q,
                1 => tone_g[i] = q,
                _ => tone_b[i] = q,
            }
        }
    }
    let mut y2c_q = [1024u16; 5];
    for k in 0..5 {
        y2c_q[k] = (p2[105 + k] * 1024.0).round().clamp(0.0, 2560.0) as u16;
    }

    let mut flags = MIPU_FLAG_VALID | MIPU_FLAG_RGB65;
    if direct_isp_mode {
        flags |= MIPU_FLAG_DIRECT_ISP;
    }
    DirectIspBlocks {
        mp01: pack_mp01(flags, &cmat_q, &tone_r, &tone_g, &tone_b, &y2c_q),
        hs01: pack_hs01(true, &sec2),
        rg01: pack_rg01(&rgb_r, &rgb_g, &rgb_b),
    }
}

/// Compiles any 3D `.cube` into a full calibrated 1,024-byte Z30 Direct-ISP `.YF4` (`MP01 + HS01 + RG01`).
pub fn compile_direct_isp_1kb(lut: &CubeLut3D, label: Option<&str>) -> Vec<u8> {
    let blocks = compile_direct_isp_blocks(lut, true);
    let mut digest_in = Vec::with_capacity(MIPU_BLOCK_BYTES + HSL_BLOCK_BYTES + RGB65_BLOCK_BYTES);
    digest_in.extend_from_slice(&blocks.mp01);
    digest_in.extend_from_slice(&blocks.hs01);
    digest_in.extend_from_slice(&blocks.rg01);
    let digest = sha256(&digest_in);

    let mut out = vec![0u8; DIRECT_ISP_FILE_BYTES];
    out[0..4].copy_from_slice(&YF4_MAGIC.to_le_bytes());
    out[4..8].copy_from_slice(&1u32.to_le_bytes());
    out[8..12].copy_from_slice(&(YF4_HEADER_BYTES as u32).to_le_bytes());
    out[12..16].copy_from_slice(&0u32.to_le_bytes());
    out[16..48].copy_from_slice(&digest);

    let name = label.or(lut.title.as_deref()).unwrap_or("HaloLabLUT");
    for (idx, b) in name.bytes().take(32).enumerate() {
        out[48 + idx] = if b.is_ascii() { b } else { b'_' };
    }

    out[MIPU_BLOCK_OFFSET..MIPU_BLOCK_OFFSET + MIPU_BLOCK_BYTES].copy_from_slice(&blocks.mp01);
    out[HSL_BLOCK_OFFSET..HSL_BLOCK_OFFSET + HSL_BLOCK_BYTES].copy_from_slice(&blocks.hs01);
    out[YF4_HEADER_BYTES..YF4_HEADER_BYTES + RGB65_BLOCK_BYTES].copy_from_slice(&blocks.rg01);
    out
}

/// Applies a 1 KB Direct-ISP `.YF4` (or the 1 KB preview header of any DLTP/Linear `.YF4`)
/// including full `MP01` CMAT + `RG01` 65-pt curves + `HS01` 32-sector HSL + `Y2C` on RGBA8888.
pub fn apply_direct_isp_1kb_to_rgba(yf4: &[u8], rgba: &mut [u8]) -> Result<(), LutError> {
    let hdr = parse_yf4_header(yf4)?;
    if yf4.len() < DIRECT_ISP_FILE_BYTES || (hdr.header_len != 512 && hdr.header_len != 1024) {
        return Err(LutError::InvalidYf4Header);
    }
    let rd_u16 = |off: usize| u16::from_le_bytes([yf4[off], yf4[off + 1]]);
    let rd_i16 = |off: usize| i16::from_le_bytes([yf4[off], yf4[off + 1]]);
    let rd_u32 = |off: usize| u32::from_le_bytes(yf4[off..off + 4].try_into().unwrap());

    let mp_ok = rd_u32(MIPU_BLOCK_OFFSET) == MIPU_MAGIC;
    let mp_flags = if mp_ok { rd_u32(MIPU_BLOCK_OFFSET + 4) } else { 0 };
    let is_bw = (mp_flags & MIPU_FLAG_BW) != 0;

    let mut cmat6 = [0.0f64; 6];
    if mp_ok {
        cmat6 = [
            rd_i16(MIPU_BLOCK_OFFSET + 8 + 2) as f64 / 1024.0,
            rd_i16(MIPU_BLOCK_OFFSET + 8 + 4) as f64 / 1024.0,
            rd_i16(MIPU_BLOCK_OFFSET + 8 + 6) as f64 / 1024.0,
            rd_i16(MIPU_BLOCK_OFFSET + 8 + 10) as f64 / 1024.0,
            rd_i16(MIPU_BLOCK_OFFSET + 8 + 12) as f64 / 1024.0,
            rd_i16(MIPU_BLOCK_OFFSET + 8 + 14) as f64 / 1024.0,
        ];
    }

    let rg_ok =
        rd_u32(YF4_HEADER_BYTES) == RGB65_MAGIC && (rd_u32(YF4_HEADER_BYTES + 4) & RGB65_FLAG_VALID) != 0;
    let mut c65 = [[0.0f64; 65]; 3];
    if rg_ok {
        let base = YF4_HEADER_BYTES + 8;
        for i in 0..65 {
            c65[0][i] = rd_u16(base + i * 2) as f64 / 4095.0;
            c65[1][i] = rd_u16(base + 130 + i * 2) as f64 / 4095.0;
            c65[2][i] = rd_u16(base + 260 + i * 2) as f64 / 4095.0;
        }
    } else if mp_ok {
        let base = MIPU_BLOCK_OFFSET + 28;
        let mut t17 = [[0.0f64; 17]; 3];
        for i in 0..17 {
            t17[0][i] = rd_u16(base + i * 2) as f64 / 4096.0;
            t17[1][i] = rd_u16(base + 34 + i * 2) as f64 / 4096.0;
            t17[2][i] = rd_u16(base + 68 + i * 2) as f64 / 4096.0;
        }
        for ch in 0..3 {
            for i in 0..65 {
                c65[ch][i] = interp_uniform(i as f64 / 64.0, &t17[ch]);
            }
        }
    } else {
        for ch in 0..3 {
            for i in 0..65 {
                c65[ch][i] = i as f64 / 64.0;
            }
        }
    }

    let mut y2c5 = [1.0f64; 5];
    if is_bw {
        y2c5 = [0.0; 5];
    } else if mp_ok {
        let mut sum = 0u32;
        for k in 0..5 {
            let v = rd_u16(MIPU_BLOCK_OFFSET + 130 + k * 2);
            sum += v as u32;
            y2c5[k] = v as f64 / 1024.0;
        }
        if sum == 0 {
            y2c5 = [1.0; 5];
        } else if sum <= 1500 && y2c5.iter().all(|&v| v <= 0.35) {
            // Backward compatibility with legacy Q8 (256=1.0) Y2C files.
            for v in &mut y2c5 {
                *v *= 4.0;
            }
        }
    }

    let hs_ok = rd_u32(HSL_BLOCK_OFFSET) == HSL_MAGIC
        && (rd_u32(HSL_BLOCK_OFFSET + 4) & HSL_FLAG_VALID) != 0;
    let mut hs_sectors = [[256i16, 0, 0, 0]; 32];
    if hs_ok {
        for s in 0..32 {
            let off = HSL_BLOCK_OFFSET + 8 + s * 8;
            hs_sectors[s] = [
                rd_i16(off),
                rd_i16(off + 2),
                rd_i16(off + 4),
                rd_i16(off + 6),
            ];
        }
    }

    let hs_opt = if hs_ok && !is_bw {
        Some(&hs_sectors)
    } else {
        None
    };

    for px in rgba.chunks_exact_mut(4) {
        let rgb = [px[0] as f64 / 255.0, px[1] as f64 / 255.0, px[2] as f64 / 255.0];
        let pre = invert_stock_to_pre_lin(rgb);
        let out = forward_rgb65_hsl(pre, &c65, &cmat6, &y2c5, hs_opt);
        px[0] = (out[0] * 255.0).round().clamp(0.0, 255.0) as u8;
        px[1] = (out[1] * 255.0).round().clamp(0.0, 255.0) as u8;
        px[2] = (out[2] * 255.0).round().clamp(0.0, 255.0) as u8;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn bt709u_to_bt601(cb7: f64, cr7: f64) -> (f64, f64) {
        // Exact inverse of the 2x2 BT.601 -> BT.709u matrix in `hsl_sector_index`.
        let det = 1.890188 * 1.614685 - 0.212685 * 0.118188;
        let cb = (1.614685 * cb7 - 0.212685 * cr7) / det;
        let cr = (-0.118188 * cb7 + 1.890188 * cr7) / det;
        (cb, cr)
    }

    #[test]
    fn hs01_cardinal_axes_match_expeed6_hw_layout() {
        let cases = [
            (1.0, 0.0, 8usize),   // 0 deg:   +Cb_709
            (0.0, 1.0, 24usize),  // 90 deg:  +Cr_709
            (-1.0, 0.0, 0usize),  // 180 deg: -Cb_709
            (0.0, -1.0, 16usize), // 270 deg: -Cr_709
        ];
        for (cb7, cr7, want_hw) in cases {
            let (cb, cr) = bt709u_to_bt601(cb7, cr7);
            let (h0, _h1, fr) = hsl_sector_index(cb, cr);
            let picked_hw = if fr < 0.5 {
                HSL_HUE_TO_HW[h0]
            } else {
                HSL_HUE_TO_HW[(h0 + 1) % 32]
            };
            assert_eq!(picked_hw, want_hw, "axis ({cb7}, {cr7}) mapped to hw={picked_hw}");
        }
    }

    #[test]
    fn hs01_bt601_to_bt709u_matrix_matches_direct_rgb() {
        let samples: [(f64, f64, f64); 4] = [
            (0.9, 0.2, 0.1),
            (0.1, 0.8, 0.3),
            (0.15, 0.45, 0.95),
            (0.85, 0.75, 0.2),
        ];
        for (r, g, b) in samples {
            let cb601 = -0.168736 * r - 0.331264 * g + 0.5 * b;
            let cr601 = 0.5 * r - 0.418688 * g - 0.081312 * b;
            let y709 = 0.2126 * r + 0.7152 * g + 0.0722 * b;
            let cb7_direct = b - y709;
            let cr7_direct = r - y709;
            let cb7_mat = 1.890188 * cb601 + 0.212685 * cr601;
            let cr7_mat = 0.118188 * cb601 + 1.614685 * cr601;
            assert!((cb7_direct - cb7_mat).abs() < 1e-3);
            assert!((cr7_direct - cr7_mat).abs() < 1e-3);
        }
    }

    #[test]
    fn hs01_neutral_grey_is_safe() {
        let (h0, h1, fr) = hsl_sector_index(0.0, 0.0);
        assert!(h0 < 32 && h1 < 32);
        assert!(fr.is_finite() && (0.0..1.0).contains(&fr));
    }

    #[test]
    fn hs01_quadrant_seams_are_continuous() {
        let eps = 1e-5;
        let seams = [
            ((1.0, eps), (1.0, -eps)),   // 0 / 360 deg
            ((eps, 1.0), (-eps, 1.0)),   // 90 deg
            ((-1.0, eps), (-1.0, -eps)), // 180 deg
            ((-eps, -1.0), (eps, -1.0)), // 270 deg
        ];
        for ((cb7_a, cr7_a), (cb7_b, cr7_b)) in seams {
            let (cba, cra) = bt709u_to_bt601(cb7_a, cr7_a);
            let (cbb, crb) = bt709u_to_bt601(cb7_b, cr7_b);
            let (h0a, h1a, fra) = hsl_sector_index(cba, cra);
            let (h0b, h1b, frb) = hsl_sector_index(cbb, crb);
            let p_a = (h0a as f64 + fra).rem_euclid(32.0);
            let p_b = (h0b as f64 + frb).rem_euclid(32.0);
            let diff = (p_a - p_b).abs();
            let wrap_diff = diff.min(32.0 - diff);
            assert!(wrap_diff < 1e-2, "seam jump {wrap_diff} between ({h0a},{h1a},{fra}) and ({h0b},{h1b},{frb})");
        }
    }
}
