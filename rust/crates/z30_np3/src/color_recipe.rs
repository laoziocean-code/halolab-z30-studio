//! Structured AI / local-statistical color grading recipe aligned with EXPEED 6 Direct-ISP.
//!
//! Zero external dependencies: fixed 107-float ABI layout shared directly with Flutter FFI.

use std::fmt::Write as _;

use z30_lut_yf4::{compile_direct_isp_1kb, CubeLut3D};

use crate::{hsl_to_rgb, rgb_to_hsl};

/// Total `f32` values in the flat FFI layout for [`AiColorRecipe`].
pub const AI_RECIPE_FLOAT_COUNT: usize = 107;
/// Equal-spaced tone curve samples per channel (master / R / G / B).
pub const AI_CURVE_POINTS: usize = 17;
/// 8-band HSL centers in degrees (aligned with `z30_np3` Color Blender).
pub const HSL_BAND_CENTERS: [f32; 8] = [0.0, 35.0, 65.0, 125.0, 185.0, 235.0, 280.0, 325.0];

/// Full Direct-ISP-aligned color grading recipe.
#[derive(Debug, Clone)]
pub struct AiColorRecipe {
    pub exposure: f32,
    pub contrast: f32,
    pub saturation: f32,
    pub temperature: f32,
    pub tint: f32,
    pub curve_master: [f32; AI_CURVE_POINTS],
    pub curve_r: [f32; AI_CURVE_POINTS],
    pub curve_g: [f32; AI_CURVE_POINTS],
    pub curve_b: [f32; AI_CURVE_POINTS],
    pub hsl_hue: [f32; 8],
    pub hsl_sat: [f32; 8],
    pub hsl_lum: [f32; 8],
    /// 3-way grading: `[shadows, midtones, highlights]`.
    pub grading_hue: [f32; 3],
    pub grading_sat: [f32; 3],
    pub grading_lum: [f32; 3],
    pub grading_balance: f32,
}

impl Default for AiColorRecipe {
    fn default() -> Self {
        let mut id = [0.0f32; AI_CURVE_POINTS];
        for (i, v) in id.iter_mut().enumerate() {
            *v = i as f32 / (AI_CURVE_POINTS - 1) as f32;
        }
        Self {
            exposure: 0.0,
            contrast: 0.0,
            saturation: 0.0,
            temperature: 0.0,
            tint: 0.0,
            curve_master: id,
            curve_r: id,
            curve_g: id,
            curve_b: id,
            hsl_hue: [0.0; 8],
            hsl_sat: [0.0; 8],
            hsl_lum: [0.0; 8],
            grading_hue: [0.0; 3],
            grading_sat: [0.0; 3],
            grading_lum: [0.0; 3],
            grading_balance: 0.0,
        }
    }
}

impl AiColorRecipe {
    /// Decodes a flat 107-float slice into a clamped, monotonic [`AiColorRecipe`].
    pub fn from_floats(v: &[f32]) -> Option<Self> {
        if v.len() < AI_RECIPE_FLOAT_COUNT {
            return None;
        }
        let mut r = Self {
            exposure: finite_clamp(v[0], -1.0, 1.0),
            contrast: finite_clamp(v[1], -1.0, 1.0),
            saturation: finite_clamp(v[2], -1.0, 1.0),
            temperature: finite_clamp(v[3], -1.0, 1.0),
            tint: finite_clamp(v[4], -1.0, 1.0),
            ..Self::default()
        };
        read_monotonic_curve(&v[5..22], &mut r.curve_master);
        read_monotonic_curve(&v[22..39], &mut r.curve_r);
        read_monotonic_curve(&v[39..56], &mut r.curve_g);
        read_monotonic_curve(&v[56..73], &mut r.curve_b);
        for i in 0..8 {
            r.hsl_hue[i] = finite_clamp(v[73 + i], -1.0, 1.0);
            r.hsl_sat[i] = finite_clamp(v[81 + i], -1.0, 1.0);
            r.hsl_lum[i] = finite_clamp(v[89 + i], -1.0, 1.0);
        }
        for i in 0..3 {
            let h = if v[97 + i].is_finite() { v[97 + i] } else { 0.0 };
            r.grading_hue[i] = h.rem_euclid(360.0);
            r.grading_sat[i] = finite_clamp(v[100 + i], 0.0, 1.0);
            r.grading_lum[i] = finite_clamp(v[103 + i], -1.0, 1.0);
        }
        r.grading_balance = finite_clamp(v[106], -1.0, 1.0);
        Some(r)
    }

    /// Packs the recipe into the flat 107-float FFI layout.
    pub fn to_floats(&self, out: &mut [f32]) -> bool {
        if out.len() < AI_RECIPE_FLOAT_COUNT {
            return false;
        }
        out[0] = self.exposure;
        out[1] = self.contrast;
        out[2] = self.saturation;
        out[3] = self.temperature;
        out[4] = self.tint;
        out[5..22].copy_from_slice(&self.curve_master);
        out[22..39].copy_from_slice(&self.curve_r);
        out[39..56].copy_from_slice(&self.curve_g);
        out[56..73].copy_from_slice(&self.curve_b);
        out[73..81].copy_from_slice(&self.hsl_hue);
        out[81..89].copy_from_slice(&self.hsl_sat);
        out[89..97].copy_from_slice(&self.hsl_lum);
        out[97..100].copy_from_slice(&self.grading_hue);
        out[100..103].copy_from_slice(&self.grading_sat);
        out[103..106].copy_from_slice(&self.grading_lum);
        out[106] = self.grading_balance;
        true
    }
}

#[inline]
fn finite_clamp(x: f32, lo: f32, hi: f32) -> f32 {
    if x.is_finite() {
        x.clamp(lo, hi)
    } else {
        0.0
    }
}

fn read_monotonic_curve(src: &[f32], dst: &mut [f32; AI_CURVE_POINTS]) {
    let mut prev = 0.0f32;
    for i in 0..AI_CURVE_POINTS {
        let fallback = i as f32 / (AI_CURVE_POINTS - 1) as f32;
        let raw = if src[i].is_finite() { src[i] } else { fallback };
        let clamped = raw.clamp(0.0, 1.0).max(prev);
        dst[i] = clamped;
        prev = clamped;
    }
}

#[inline]
fn sample_curve_17(curve: &[f32; AI_CURVE_POINTS], x: f32) -> f32 {
    let pos = x.clamp(0.0, 1.0) * (AI_CURVE_POINTS - 1) as f32;
    let i0 = (pos.floor() as usize).min(AI_CURVE_POINTS - 1);
    let i1 = (i0 + 1).min(AI_CURVE_POINTS - 1);
    let t = pos - i0 as f32;
    (curve[i0] * (1.0 - t) + curve[i1] * t).clamp(0.0, 1.0)
}

/// Evaluates an [`AiColorRecipe`] on a single normalized sRGB pixel `[r, g, b]`.
pub fn eval_ai_recipe_rgb(recipe: &AiColorRecipe, rgb: [f32; 3]) -> [f32; 3] {
    let [mut r, mut g, mut b] = rgb;

    // 1. Exposure + white-balance shift (temperature & tint)
    let exp_mul = 2.0f32.powf(recipe.exposure * 1.1);
    let temp = recipe.temperature * 0.14;
    let tint = recipe.tint * 0.10;
    r = (r * exp_mul * (1.0 + temp + tint * 0.5)).clamp(0.0, 1.0);
    g = (g * exp_mul * (1.0 - tint)).clamp(0.0, 1.0);
    b = (b * exp_mul * (1.0 - temp + tint * 0.5)).clamp(0.0, 1.0);

    // 2. Contrast around mid-gray with smooth filmic shoulder
    if recipe.contrast.abs() > 1e-4 {
        let k = 1.0 + recipe.contrast * 0.65;
        r = ((r - 0.5) * k + 0.5).clamp(0.0, 1.0);
        g = ((g - 0.5) * k + 0.5).clamp(0.0, 1.0);
        b = ((b - 0.5) * k + 0.5).clamp(0.0, 1.0);
    }

    // 3. Per-channel RGB curves followed by master tone curve (luma-preserving blend)
    r = sample_curve_17(&recipe.curve_r, r);
    g = sample_curve_17(&recipe.curve_g, g);
    b = sample_curve_17(&recipe.curve_b, b);

    let y_in = (0.299 * r + 0.587 * g + 0.114 * b).clamp(0.0, 1.0);
    let y_out = sample_curve_17(&recipe.curve_master, y_in);
    let cr = sample_curve_17(&recipe.curve_master, r);
    let cg = sample_curve_17(&recipe.curve_master, g);
    let cb = sample_curve_17(&recipe.curve_master, b);
    let scale = if y_in > 1e-4 {
        (y_out / y_in).clamp(0.25, 2.5)
    } else {
        1.0
    };
    r = (0.60 * cr + 0.40 * (r * scale).clamp(0.0, 1.0)).clamp(0.0, 1.0);
    g = (0.60 * cg + 0.40 * (g * scale).clamp(0.0, 1.0)).clamp(0.0, 1.0);
    b = (0.60 * cb + 0.40 * (b * scale).clamp(0.0, 1.0)).clamp(0.0, 1.0);

    // 4. Global saturation + 8-band HSL Color Blender
    let (mut h, mut s, mut l) = rgb_to_hsl(r, g, b);
    s = (s * (1.0 + recipe.saturation * 0.75)).clamp(0.0, 1.0);

    let has_hsl = recipe.hsl_hue.iter().any(|v| v.abs() > 1e-3)
        || recipe.hsl_sat.iter().any(|v| v.abs() > 1e-3)
        || recipe.hsl_lum.iter().any(|v| v.abs() > 1e-3);
    if has_hsl && s > 0.02 {
        let mut dh = 0.0f32;
        let mut ds = 0.0f32;
        let mut dl = 0.0f32;
        let mut w_sum = 0.0f32;
        for i in 0..8 {
            let mut diff = (h - HSL_BAND_CENTERS[i]).abs();
            if diff > 180.0 {
                diff = 360.0 - diff;
            }
            let width = 48.0f32;
            if diff < width {
                let w = 0.5 * (1.0 + (std::f32::consts::PI * diff / width).cos());
                w_sum += w;
                dh += w * recipe.hsl_hue[i] * 32.0;
                ds += w * recipe.hsl_sat[i] * 0.70;
                dl += w * recipe.hsl_lum[i] * 0.22;
            }
        }
        if w_sum > 1e-4 {
            let norm = w_sum.max(1.0);
            let chroma_gate = (s / 0.15).clamp(0.0, 1.0);
            h = (h + (dh / norm) * chroma_gate).rem_euclid(360.0);
            s = (s * (1.0 + (ds / norm) * chroma_gate)).clamp(0.0, 1.0);
            l = (l + (dl / norm) * chroma_gate * (1.0 - (2.0 * l - 1.0).abs())).clamp(0.0, 1.0);
        }
    }

    let mut out = hsl_to_rgb(h, s, l);

    // 5. 3-way Color Grading (shadows / midtones / highlights)
    let y = (0.299 * out[0] + 0.587 * out[1] + 0.114 * out[2]).clamp(0.0, 1.0);
    let pivot = (0.5 + recipe.grading_balance * 0.25).clamp(0.2, 0.8);
    let w_sh = ((pivot - y) / pivot).clamp(0.0, 1.0).powf(1.5);
    let w_hi = ((y - pivot) / (1.0 - pivot)).clamp(0.0, 1.0).powf(1.5);
    let w_mid = (1.0 - w_sh - w_hi).clamp(0.0, 1.0);
    let weights = [w_sh, w_mid, w_hi];

    for i in 0..3 {
        let zw = weights[i];
        if zw <= 1e-4 || (recipe.grading_sat[i] <= 1e-4 && recipe.grading_lum[i].abs() <= 1e-4) {
            continue;
        }
        let tint_rgb = hsl_to_rgb(recipe.grading_hue[i], 1.0, 0.5);
        let mix = recipe.grading_sat[i] * zw * 0.24;
        for c in 0..3 {
            let delta = (tint_rgb[c] - 0.5) * mix + recipe.grading_lum[i] * 0.12 * zw;
            out[c] = (out[c] + delta).clamp(0.0, 1.0);
        }
    }

    out
}

/// Synthesizes a `CubeLut3D` (`size^3`, e.g. 17 or 33) from an [`AiColorRecipe`].
pub fn ai_recipe_to_cube_lut(recipe: &AiColorRecipe, size: usize, title: &str) -> CubeLut3D {
    let n = size.clamp(9, 33);
    let mut data = Vec::with_capacity(n * n * n);
    let denom = (n - 1) as f32;
    for b in 0..n {
        let bf = b as f32 / denom;
        for g in 0..n {
            let gf = g as f32 / denom;
            for r in 0..n {
                let rf = r as f32 / denom;
                data.push(eval_ai_recipe_rgb(recipe, [rf, gf, bf]));
            }
        }
    }
    CubeLut3D {
        title: Some(title.to_string()),
        size: n,
        data,
    }
}

/// Formats a `CubeLut3D` into standard Adobe `.cube` UTF-8 text.
pub fn cube_lut_to_text(lut: &CubeLut3D) -> String {
    let n = lut.size;
    let mut s = String::with_capacity(n * n * n * 28 + 128);
    let title = lut
        .title
        .as_deref()
        .unwrap_or("HaloLab AI Recipe")
        .replace(['\r', '\n', '"'], " ");
    let _ = writeln!(s, "TITLE \"{}\"", title);
    let _ = writeln!(s, "LUT_3D_SIZE {}", n);
    let _ = writeln!(s, "DOMAIN_MIN 0.0 0.0 0.0");
    let _ = writeln!(s, "DOMAIN_MAX 1.0 1.0 1.0");
    for px in &lut.data {
        let _ = writeln!(
            s,
            "{:.6} {:.6} {:.6}",
            px[0].clamp(0.0, 1.0),
            px[1].clamp(0.0, 1.0),
            px[2].clamp(0.0, 1.0)
        );
    }
    s
}

/// Compiles an [`AiColorRecipe`] directly to a calibrated 1,024-byte Z30 Direct-ISP `.YF4`.
pub fn compile_ai_recipe_to_direct_isp_1kb(recipe: &AiColorRecipe, label: Option<&str>) -> Vec<u8> {
    let lut = ai_recipe_to_cube_lut(recipe, 17, label.unwrap_or("AI_Recipe"));
    compile_direct_isp_1kb(&lut, label)
}

#[derive(Default)]
struct ImageStats {
    p01: f32,
    p05: f32,
    p50: f32,
    p95: f32,
    p99: f32,
    mean_sat: f32,
    warm: f32,
    tint: f32,
    zone_rgb: [[f64; 3]; 3],
    zone_cnt: [f64; 3],
    band_sat: [f64; 8],
    band_lum: [f64; 8],
    band_cnt: [f64; 8],
}

fn compute_stats(rgba: &[u8], width: usize, height: usize) -> ImageStats {
    let mut stats = ImageStats::default();
    let total_px = width.saturating_mul(height);
    if total_px == 0 || rgba.len() < total_px * 4 {
        stats.p50 = 0.5;
        stats.p95 = 0.95;
        stats.p99 = 0.99;
        return stats;
    }

    let step = ((total_px as f64 / 24_000.0).sqrt().ceil() as usize).max(1);
    let mut hist = [0u64; 256];
    let mut total = 0u64;
    let mut sum_sat = 0.0f64;
    let mut sum_r = 0.0f64;
    let mut sum_g = 0.0f64;
    let mut sum_b = 0.0f64;

    for y in (0..height).step_by(step) {
        let row = y * width * 4;
        for x in (0..width).step_by(step) {
            let i = row + x * 4;
            let r = rgba[i] as f32 / 255.0;
            let g = rgba[i + 1] as f32 / 255.0;
            let b = rgba[i + 2] as f32 / 255.0;
            let luma = (0.2126 * r + 0.7152 * g + 0.0722 * b).clamp(0.0, 1.0);
            let li = (luma * 255.0).round() as usize;
            hist[li.min(255)] += 1;
            total += 1;

            sum_r += r as f64;
            sum_g += g as f64;
            sum_b += b as f64;

            let (h, s, l) = rgb_to_hsl(r, g, b);
            sum_sat += s as f64;

            // Tonal zone assignment: shadows (<0.30), midtones (0.30..0.72), highlights (>0.72)
            let zone = if luma < 0.30 {
                0
            } else if luma < 0.72 {
                1
            } else {
                2
            };
            stats.zone_rgb[zone][0] += r as f64;
            stats.zone_rgb[zone][1] += g as f64;
            stats.zone_rgb[zone][2] += b as f64;
            stats.zone_cnt[zone] += 1.0;

            if s > 0.08 {
                let mut best = 0usize;
                let mut best_d = 999.0f32;
                for (bi, &center) in HSL_BAND_CENTERS.iter().enumerate() {
                    let mut d = (h - center).abs();
                    if d > 180.0 {
                        d = 360.0 - d;
                    }
                    if d < best_d {
                        best_d = d;
                        best = bi;
                    }
                }
                if best_d < 40.0 {
                    stats.band_sat[best] += s as f64;
                    stats.band_lum[best] += l as f64;
                    stats.band_cnt[best] += 1.0;
                }
            }
        }
    }

    if total == 0 {
        return stats;
    }

    let pct = |p: f64| -> f32 {
        let target = (total as f64 * p) as u64;
        let mut acc = 0u64;
        for (i, &c) in hist.iter().enumerate() {
            acc += c;
            if acc >= target {
                return i as f32 / 255.0;
            }
        }
        1.0
    };

    stats.p01 = pct(0.01);
    stats.p05 = pct(0.05);
    stats.p50 = pct(0.50);
    stats.p95 = pct(0.95);
    stats.p99 = pct(0.99);
    stats.mean_sat = (sum_sat / total as f64) as f32;
    let mr = (sum_r / total as f64) as f32;
    let mg = (sum_g / total as f64) as f32;
    let mb = (sum_b / total as f64) as f32;
    stats.warm = (mr - mb).clamp(-0.5, 0.5);
    stats.tint = (0.5 * (mr + mb) - mg).clamp(-0.5, 0.5);
    stats
}

fn zone_tint(rgb: [f64; 3], cnt: f64) -> (f32, f32) {
    if cnt < 16.0 {
        return (0.0, 0.0);
    }
    let mr = (rgb[0] / cnt) as f32;
    let mg = (rgb[1] / cnt) as f32;
    let mb = (rgb[2] / cnt) as f32;
    let avg = (mr + mg + mb) / 3.0;
    let dr = mr - avg;
    let dg = mg - avg;
    let db = mb - avg;
    let (h, s, _) = rgb_to_hsl((0.5 + dr).clamp(0.0, 1.0), (0.5 + dg).clamp(0.0, 1.0), (0.5 + db).clamp(0.0, 1.0));
    (h, (s * 1.4).clamp(0.0, 0.75))
}

/// Pure local statistical style fitting (works offline with zero API key).
///
/// - When `src` is `None`: extracts a tasteful style approximation from the reference image alone.
/// - When `src` is `Some`: fits a relative transfer recipe matching `src` toward `ref`.
pub fn fit_recipe_from_rgba(
    ref_rgba: &[u8],
    ref_w: usize,
    ref_h: usize,
    src: Option<(&[u8], usize, usize)>,
) -> AiColorRecipe {
    let rs = compute_stats(ref_rgba, ref_w, ref_h);
    let mut out = AiColorRecipe::default();

    if let Some((src_rgba, sw, sh)) = src {
        let ss = compute_stats(src_rgba, sw, sh);
        // Delta-based matching from source preview toward reference photo.
        out.exposure = ((rs.p50 - ss.p50) * 1.15).clamp(-0.55, 0.55);
        let r_spread = (rs.p95 - rs.p05).max(0.15);
        let s_spread = (ss.p95 - ss.p05).max(0.15);
        out.contrast = ((s_spread - r_spread) * -0.9).clamp(-0.50, 0.50);
        out.saturation = ((rs.mean_sat - ss.mean_sat) * 1.5).clamp(-0.55, 0.55);
        out.temperature = ((rs.warm - ss.warm) * 1.6).clamp(-0.45, 0.45);
        out.tint = ((rs.tint - ss.tint) * 1.4).clamp(-0.35, 0.35);

        // Gentle filmic lifted black / rolled highlight anchors matching reference dynamic range.
        let black_lift = ((rs.p01 - ss.p01) * 0.65).clamp(0.0, 0.14);
        let white_cap = (1.0 - (ss.p99 - rs.p99).max(0.0) * 0.65).clamp(0.84, 1.0);
        build_filmic_curve(&mut out.curve_master, black_lift, 0.5 + (rs.p50 - ss.p50) * 0.12, white_cap);

        // Per-zone delta tint into 3-way color grading.
        for z in 0..3 {
            if rs.zone_cnt[z] >= 16.0 && ss.zone_cnt[z] >= 16.0 {
                let rr = (rs.zone_rgb[z][0] / rs.zone_cnt[z]) as f32;
                let rg = (rs.zone_rgb[z][1] / rs.zone_cnt[z]) as f32;
                let rb = (rs.zone_rgb[z][2] / rs.zone_cnt[z]) as f32;
                let sr = (ss.zone_rgb[z][0] / ss.zone_cnt[z]) as f32;
                let sg = (ss.zone_rgb[z][1] / ss.zone_cnt[z]) as f32;
                let sb = (ss.zone_rgb[z][2] / ss.zone_cnt[z]) as f32;
                let dr = (rr - (rr + rg + rb) / 3.0) - (sr - (sr + sg + sb) / 3.0);
                let dg = (rg - (rr + rg + rb) / 3.0) - (sg - (sr + sg + sb) / 3.0);
                let db = (rb - (rr + rg + rb) / 3.0) - (sb - (sr + sg + sb) / 3.0);
                let (h, s, _) = rgb_to_hsl(
                    (0.5 + dr).clamp(0.0, 1.0),
                    (0.5 + dg).clamp(0.0, 1.0),
                    (0.5 + db).clamp(0.0, 1.0),
                );
                out.grading_hue[z] = h;
                out.grading_sat[z] = (s * 1.15).clamp(0.0, 0.55);
            }
        }

        // Band-wise saturation / luminance delta for HSL Color Blender.
        for i in 0..8 {
            if rs.band_cnt[i] >= 12.0 && ss.band_cnt[i] >= 12.0 {
                let r_bs = (rs.band_sat[i] / rs.band_cnt[i]) as f32;
                let s_bs = (ss.band_sat[i] / ss.band_cnt[i]) as f32;
                let r_bl = (rs.band_lum[i] / rs.band_cnt[i]) as f32;
                let s_bl = (ss.band_lum[i] / ss.band_cnt[i]) as f32;
                out.hsl_sat[i] = ((r_bs - s_bs) * 1.2).clamp(-0.45, 0.45);
                out.hsl_lum[i] = ((r_bl - s_bl) * 0.8).clamp(-0.35, 0.35);
            }
        }
        return out;
    }

    // Single-image heuristic style extraction.
    let spread = (rs.p95 - rs.p05).clamp(0.1, 1.0);
    out.exposure = ((rs.p50 - 0.48) * 0.55).clamp(-0.35, 0.35);
    out.contrast = ((spread - 0.68) * 0.9).clamp(-0.35, 0.40);
    out.saturation = ((rs.mean_sat - 0.34) * 1.1).clamp(-0.55, 0.45);
    out.temperature = (rs.warm * 1.1).clamp(-0.35, 0.35);
    out.tint = (rs.tint * 1.0).clamp(-0.28, 0.28);

    // Subtle filmic curve honoring lifted shadows & matte highlights.
    let black_lift = (rs.p01 * 0.72).clamp(0.0, 0.13);
    let mid_y = (0.5 + (rs.p50 - 0.48) * 0.18).clamp(0.42, 0.58);
    let white_cap = (0.86 + (rs.p99 - 0.86).max(0.0)).clamp(0.86, 1.0);
    build_filmic_curve(&mut out.curve_master, black_lift, mid_y, white_cap);

    // Tonal split from shadow / midtone / highlight chromatic averages.
    for z in 0..3 {
        let (h, s) = zone_tint(rs.zone_rgb[z], rs.zone_cnt[z]);
        out.grading_hue[z] = h;
        out.grading_sat[z] = (s * 0.65).clamp(0.0, 0.45);
    }

    // Gentle per-band saturation shaping anchored against image mean saturation.
    let ref_sat = rs.mean_sat.max(0.12);
    for i in 0..8 {
        if rs.band_cnt[i] >= 16.0 {
            let bs = (rs.band_sat[i] / rs.band_cnt[i]) as f32;
            out.hsl_sat[i] = ((bs - ref_sat) * 0.65).clamp(-0.35, 0.35);
        }
    }
    out
}

fn build_filmic_curve(dst: &mut [f32; AI_CURVE_POINTS], black_y: f32, mid_y: f32, white_y: f32) {
    let mut prev = 0.0f32;
    for (i, slot) in dst.iter_mut().enumerate() {
        let t = i as f32 / (AI_CURVE_POINTS - 1) as f32;
        // Smooth quadratic Bezier interpolating (0, black_y) -> (0.5, mid_y) -> (1, white_y)
        let ctrl_y = (2.0 * mid_y - 0.5 * (black_y + white_y)).clamp(0.0, 1.0);
        let y = (1.0 - t) * (1.0 - t) * black_y + 2.0 * (1.0 - t) * t * ctrl_y + t * t * white_y;
        let mono = y.clamp(0.0, 1.0).max(prev);
        *slot = mono;
        prev = mono;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn default_recipe_is_identity_and_roundtrips_floats() {
        let r = AiColorRecipe::default();
        let mut buf = [0.0f32; AI_RECIPE_FLOAT_COUNT];
        assert!(r.to_floats(&mut buf));
        let r2 = AiColorRecipe::from_floats(&buf).unwrap();
        let out = eval_ai_recipe_rgb(&r2, [0.25, 0.5, 0.75]);
        assert!((out[0] - 0.25).abs() < 0.01);
        assert!((out[1] - 0.50).abs() < 0.01);
        assert!((out[2] - 0.75).abs() < 0.01);
    }

    #[test]
    fn cube_export_and_direct_isp_compile_succeed() {
        let mut r = AiColorRecipe::default();
        r.temperature = 0.25;
        r.grading_hue[0] = 200.0;
        r.grading_sat[0] = 0.35;
        r.grading_hue[2] = 35.0;
        r.grading_sat[2] = 0.30;
        let lut = ai_recipe_to_cube_lut(&r, 17, "TealOrangeTest");
        let txt = cube_lut_to_text(&lut);
        assert!(txt.contains("LUT_3D_SIZE 17"));
        assert_eq!(txt.lines().count(), 4 + 17 * 17 * 17);
        let yf4 = compile_ai_recipe_to_direct_isp_1kb(&r, Some("TealOrange"));
        assert_eq!(yf4.len(), 1024);
    }

    #[test]
    fn local_fit_produces_valid_recipe() {
        let w = 16usize;
        let h = 16usize;
        let mut warm_img = vec![0u8; w * h * 4];
        for i in 0..(w * h) {
            warm_img[i * 4] = 210;
            warm_img[i * 4 + 1] = 155;
            warm_img[i * 4 + 2] = 100;
            warm_img[i * 4 + 3] = 255;
        }
        let r = fit_recipe_from_rgba(&warm_img, w, h, None);
        assert!(r.temperature > 0.05);
        assert!(r.curve_master[0] <= r.curve_master[AI_CURVE_POINTS - 1]);
    }
}
