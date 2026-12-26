//! Clean-room MIT Nikon `.NP3` / `.NCP` Picture Control parser & 3D LUT synthesizer.
//!
//! Parses Nikon's big-endian `NCP\0` TLV container (classic `.NCP` and Flexible Color `0310` `.NP3`),
//! including basic tone/color sliders, 257-point custom tone curve (`tag 0x0000`),
//! 8-hue Color Blender (`tag 0x001F`), and 3-way Color Grading (`tag 0x0020`), then synthesizes
//! a `17^3` `CubeLut3D` ready for real-time preview or Z30 Direct-ISP 1 KB `.YF4` compilation.

use z30_lut_yf4::{compile_direct_isp_1kb, CubeLut3D};

pub mod color_recipe;
pub use color_recipe::{
    ai_recipe_to_cube_lut, compile_ai_recipe_to_direct_isp_1kb, cube_lut_to_text,
    eval_ai_recipe_rgb, fit_recipe_from_rgba, AiColorRecipe, AI_CURVE_POINTS,
    AI_RECIPE_FLOAT_COUNT, HSL_BAND_CENTERS,
};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RecipeFormat {
    Np3,
    Ncp,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RecipeSummary {
    pub format: RecipeFormat,
    pub bytes: usize,
    pub name: String,
    pub version: String,
    pub is_monochrome: bool,
    pub has_curve: bool,
    pub has_blender: bool,
    pub has_grading: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Np3Error {
    TooSmall(usize),
    UnrecognizedHeader,
    MalformedTlv,
}

#[derive(Debug, Clone)]
pub struct ColorWheel {
    pub enabled: bool,
    /// Hue angle in degrees `[0, 360)`.
    pub hue_deg: f32,
    /// Saturation strength `[0, 1]`.
    pub sat: f32,
    /// Luminance shift `[-1, 1]`.
    pub lum: f32,
}

impl Default for ColorWheel {
    fn default() -> Self {
        Self {
            enabled: false,
            hue_deg: 0.0,
            sat: 0.0,
            lum: 0.0,
        }
    }
}

#[derive(Debug, Clone)]
pub struct Np3Recipe {
    pub format: RecipeFormat,
    pub version: String,
    pub name: String,
    pub base_id: u16,
    pub is_monochrome: bool,
    /// Normalized sliders centered at `0.0` (typically `[-1.0, 1.0]`).
    pub contrast: f32,
    pub brightness: f32,
    pub saturation: f32,
    pub hue: f32,
    pub highlights: f32,
    pub shadows: f32,
    pub whites: f32,
    pub blacks: f32,
    /// 8-band Color Blender (R, O, Y, G, C, B, P, M), each in `[-1.0, 1.0]`.
    pub blender_enabled: [bool; 3],
    pub blender_hue: [f32; 8],
    pub blender_sat: [f32; 8],
    pub blender_lum: [f32; 8],
    /// 3-way Color Grading (shadows, midtones, highlights).
    pub grading_shadows: ColorWheel,
    pub grading_midtones: ColorWheel,
    pub grading_highlights: ColorWheel,
    pub grading_blending: f32,
    pub grading_balance: f32,
    /// Optional 257-point custom tone curve normalized to `[0.0, 1.0]`.
    pub custom_curve: Option<Vec<f32>>,
}

pub fn detect_recipe_format(bytes: &[u8]) -> Result<RecipeSummary, Np3Error> {
    let r = parse_np3(bytes)?;
    Ok(RecipeSummary {
        format: r.format,
        bytes: bytes.len(),
        name: r.name,
        version: r.version,
        is_monochrome: r.is_monochrome,
        has_curve: r.custom_curve.is_some(),
        has_blender: r.blender_enabled.iter().any(|&b| b),
        has_grading: r.grading_shadows.enabled
            || r.grading_midtones.enabled
            || r.grading_highlights.enabled,
    })
}

#[inline]
fn decode_slider(val: &[u8], full_range: f32) -> Option<f32> {
    if val.is_empty() || val[0] == 0xFF {
        return None;
    }
    let raw = val[0] as f32 - 128.0;
    Some((raw / full_range).clamp(-1.5, 1.5))
}

#[inline]
fn decode_signed_u8(b: u8, span: f32) -> f32 {
    ((b as f32 - 128.0) / span).clamp(-1.0, 1.0)
}

/// Parses a Nikon `.NP3` or `.NCP` file into a structured `Np3Recipe`.
pub fn parse_np3(bytes: &[u8]) -> Result<Np3Recipe, Np3Error> {
    if bytes.len() < 16 {
        return Err(Np3Error::TooSmall(bytes.len()));
    }
    if !bytes.starts_with(b"NCP\0") && !bytes.starts_with(b"NP3") && !bytes.starts_with(b"NIPI") {
        return Err(Np3Error::UnrecognizedHeader);
    }

    let mut version = String::from("0310");
    let mut name = String::from("NikonNP3");
    let mut base_id = 0x0020u16;
    let mut contrast = 0.0f32;
    let mut brightness = 0.0f32;
    let mut saturation = 0.0f32;
    let mut hue = 0.0f32;
    let mut highlights = 0.0f32;
    let mut shadows = 0.0f32;
    let mut whites = 0.0f32;
    let mut blacks = 0.0f32;
    let mut blender_enabled = [false; 3];
    let mut blender_hue = [0.0f32; 8];
    let mut blender_sat = [0.0f32; 8];
    let mut blender_lum = [0.0f32; 8];
    let mut grading_shadows = ColorWheel::default();
    let mut grading_midtones = ColorWheel::default();
    let mut grading_highlights = ColorWheel::default();
    let mut grading_blending = 0.5f32;
    let mut grading_balance = 0.0f32;
    let mut custom_curve: Option<Vec<f32>> = None;

    if bytes.starts_with(b"NCP\0") {
        let mut off = 4usize;
        while off + 8 <= bytes.len() {
            let tag = ((bytes[off] as u32) << 16)
                | ((bytes[off + 1] as u32) << 8)
                | (bytes[off + 2] as u32);
            let flag = bytes[off + 3];
            let len = u32::from_be_bytes(bytes[off + 4..off + 8].try_into().unwrap()) as usize;
            off += 8;
            if off + len > bytes.len() {
                break;
            }
            let val = &bytes[off..off + len];
            off += len;

            match (tag, flag) {
                (0x0001, _) if len >= 4 => {
                    version = String::from_utf8_lossy(&val[..4]).trim_end_matches('\0').to_string();
                }
                (0x0002, _) => {
                    let s = String::from_utf8_lossy(val)
                        .trim_end_matches('\0')
                        .trim()
                        .to_string();
                    if !s.is_empty() {
                        name = s;
                    }
                }
                (0x0003, _) if len >= 2 => {
                    base_id = u16::from_be_bytes([val[0], val[1]]);
                }
                (0x000E, _) => {
                    if let Some(v) = decode_slider(val, 40.0) {
                        contrast += v;
                    }
                }
                (0x0010, _) => {
                    if let Some(v) = decode_slider(val, 40.0) {
                        brightness += v;
                    }
                }
                (0x0012, _) => {
                    if let Some(v) = decode_slider(val, 40.0) {
                        saturation += v;
                    }
                }
                (0x0013, _) => {
                    if let Some(v) = decode_slider(val, 40.0) {
                        hue += v;
                    }
                }
                (0x0016, _) => {
                    if let Some(v) = decode_slider(val, 48.0) {
                        contrast += v * 0.45;
                    }
                }
                // Flexible Color tone/saturation sliders (0x0019..0x001E)
                (0x0019, _) => {
                    if let Some(v) = decode_slider(val, 100.0) {
                        highlights = v;
                    }
                }
                (0x001A, _) => {
                    if let Some(v) = decode_slider(val, 100.0) {
                        shadows = v;
                    }
                }
                (0x001B, _) => {
                    if let Some(v) = decode_slider(val, 100.0) {
                        whites = v;
                    }
                }
                (0x001C, _) => {
                    if let Some(v) = decode_slider(val, 100.0) {
                        blacks = v;
                    }
                }
                (0x001D, _) => {
                    if let Some(v) = decode_slider(val, 100.0) {
                        contrast += v;
                    }
                }
                (0x001E, _) => {
                    if let Some(v) = decode_slider(val, 100.0) {
                        saturation += v;
                    }
                }
                // 8-band Color Blender (24 bytes HSL + 4 flag bytes)
                (0x001F, _) if len >= 28 => {
                    blender_enabled = [val[24] != 0, val[25] != 0, val[26] != 0];
                    for i in 0..8 {
                        blender_hue[i] = decode_signed_u8(val[i], 100.0);
                        blender_sat[i] = decode_signed_u8(val[8 + i], 100.0);
                        blender_lum[i] = decode_signed_u8(val[16 + i], 100.0);
                    }
                }
                // 3-way Color Grading (3 x 4B wheels + 4B flags + blending + balance)
                (0x0020, _) if len >= 20 => {
                    let wheels = [
                        (val[12] != 0, &val[0..4]),
                        (val[13] != 0, &val[4..8]),
                        (val[14] != 0, &val[8..12]),
                    ];
                    let parse_wheel = |(en, sl): (bool, &[u8])| ColorWheel {
                        enabled: en && (sl[2] != 0x80 || sl[3] != 0x80),
                        hue_deg: (sl[1] as f32 / 256.0) * 360.0,
                        sat: ((sl[2] as f32 - 128.0).abs() / 100.0).clamp(0.0, 1.0),
                        lum: decode_signed_u8(sl[3], 100.0),
                    };
                    grading_shadows = parse_wheel(wheels[0]);
                    grading_midtones = parse_wheel(wheels[1]);
                    grading_highlights = parse_wheel(wheels[2]);
                    grading_blending = (val[16] as f32 / 255.0).clamp(0.1, 1.0);
                    grading_balance = decode_signed_u8(val[18], 100.0);
                }
                // Custom Tone Curve (tail 514 bytes = 257 BE u16 entries in 0..=0x7FFF)
                (0x0000, 2) if len >= 514 => {
                    let tbl_start = len - 514;
                    let mut curve = Vec::with_capacity(257);
                    let mut prev = 0.0f32;
                    for i in 0..257 {
                        let raw = u16::from_be_bytes([
                            val[tbl_start + i * 2],
                            val[tbl_start + i * 2 + 1],
                        ]);
                        let v = (raw as f32 / 32767.0).clamp(0.0, 1.0).max(prev);
                        prev = v;
                        curve.push(v);
                    }
                    custom_curve = Some(curve);
                }
                _ => {}
            }
        }
    }

    let format = if version.starts_with("03") {
        RecipeFormat::Np3
    } else {
        RecipeFormat::Ncp
    };
    let is_monochrome = base_id == 0x0004 || base_id == 0x000D || base_id == 0x001D;

    Ok(Np3Recipe {
        format,
        version,
        name,
        base_id,
        is_monochrome,
        contrast: contrast.clamp(-1.0, 1.0),
        brightness: brightness.clamp(-1.0, 1.0),
        saturation: saturation.clamp(-1.0, 1.0),
        hue: hue.clamp(-1.0, 1.0),
        highlights: highlights.clamp(-1.0, 1.0),
        shadows: shadows.clamp(-1.0, 1.0),
        whites: whites.clamp(-1.0, 1.0),
        blacks: blacks.clamp(-1.0, 1.0),
        blender_enabled,
        blender_hue,
        blender_sat,
        blender_lum,
        grading_shadows,
        grading_midtones,
        grading_highlights,
        grading_blending,
        grading_balance,
        custom_curve,
    })
}

pub(crate) fn rgb_to_hsl(r: f32, g: f32, b: f32) -> (f32, f32, f32) {
    let max = r.max(g).max(b);
    let min = r.min(g).min(b);
    let l = 0.5 * (max + min);
    let d = max - min;
    if d < 1e-6 {
        return (0.0, 0.0, l);
    }
    let s = if l > 0.5 {
        d / (2.0 - max - min).max(1e-6)
    } else {
        d / (max + min).max(1e-6)
    };
    let h = if (max - r).abs() < 1e-6 {
        let mut t = (g - b) / d;
        if g < b {
            t += 6.0;
        }
        t * 60.0
    } else if (max - g).abs() < 1e-6 {
        ((b - r) / d + 2.0) * 60.0
    } else {
        ((r - g) / d + 4.0) * 60.0
    };
    (h.rem_euclid(360.0), s.clamp(0.0, 1.0), l.clamp(0.0, 1.0))
}

pub(crate) fn hsl_to_rgb(h_deg: f32, s: f32, l: f32) -> [f32; 3] {
    let s = s.clamp(0.0, 1.0);
    let l = l.clamp(0.0, 1.0);
    if s < 1e-6 {
        return [l, l, l];
    }
    let q = if l < 0.5 { l * (1.0 + s) } else { l + s - l * s };
    let p = 2.0 * l - q;
    let hk = h_deg.rem_euclid(360.0) / 360.0;
    let tc = |mut t: f32| {
        if t < 0.0 {
            t += 1.0;
        }
        if t > 1.0 {
            t -= 1.0;
        }
        if t < 1.0 / 6.0 {
            p + (q - p) * 6.0 * t
        } else if t < 0.5 {
            q
        } else if t < 2.0 / 3.0 {
            p + (q - p) * (2.0 / 3.0 - t) * 6.0
        } else {
            p
        }
    };
    [
        tc(hk + 1.0 / 3.0).clamp(0.0, 1.0),
        tc(hk).clamp(0.0, 1.0),
        tc(hk - 1.0 / 3.0).clamp(0.0, 1.0),
    ]
}

#[inline]
fn sample_curve(curve: &[f32], x: f32) -> f32 {
    let n = curve.len();
    let pos = x.clamp(0.0, 1.0) * (n - 1) as f32;
    let i0 = (pos.floor() as usize).min(n - 1);
    let i1 = (i0 + 1).min(n - 1);
    let t = pos - i0 as f32;
    (curve[i0] * (1.0 - t) + curve[i1] * t).clamp(0.0, 1.0)
}

/// Evaluates an `Np3Recipe` on a single normalized sRGB pixel `[r, g, b]`.
pub fn eval_np3_rgb(recipe: &Np3Recipe, rgb: [f32; 3]) -> [f32; 3] {
    let [mut r, mut g, mut b] = rgb;

    // 1. Tone sliders (blacks/shadows/highlights/whites/brightness/contrast)
    let apply_tone = |v: f32| -> f32 {
        let mut x = v.clamp(0.0, 1.0);
        // Shadow & highlight recovery curves
        let sh_w = (1.0 - x) * (1.0 - x) * x * 4.0;
        let hi_w = x * x * (1.0 - x) * 4.0;
        let blk_w = (1.0 - x).powi(3);
        let wht_w = x.powi(3);
        x += recipe.shadows * 0.22 * sh_w
            + recipe.highlights * 0.22 * hi_w
            + recipe.blacks * 0.14 * blk_w
            + recipe.whites * 0.14 * wht_w
            + recipe.brightness * 0.15;
        x = x.clamp(0.0, 1.0);
        // S-curve contrast
        if recipe.contrast.abs() > 1e-4 {
            let k = 1.0 + recipe.contrast * 0.65;
            x = ((x - 0.5) * k + 0.5).clamp(0.0, 1.0);
        }
        x
    };
    r = apply_tone(r);
    g = apply_tone(g);
    b = apply_tone(b);

    // 2. Custom 257-point tone curve (luminance-preserving blend to avoid chroma blow-up)
    if let Some(curve) = &recipe.custom_curve {
        let y_in = (0.299 * r + 0.587 * g + 0.114 * b).clamp(0.0, 1.0);
        let y_out = sample_curve(curve, y_in);
        let cr = sample_curve(curve, r);
        let cg = sample_curve(curve, g);
        let cb = sample_curve(curve, b);
        let scale = if y_in > 1e-4 { (y_out / y_in).clamp(0.25, 2.5) } else { 1.0 };
        let lr = (r * scale).clamp(0.0, 1.0);
        let lg = (g * scale).clamp(0.0, 1.0);
        let lb = (b * scale).clamp(0.0, 1.0);
        // 60% per-channel curve + 40% luma-ratio curve matches Nikon's natural filmic saturation roll-off.
        r = (0.60 * cr + 0.40 * lr).clamp(0.0, 1.0);
        g = (0.60 * cg + 0.40 * lg).clamp(0.0, 1.0);
        b = (0.60 * cb + 0.40 * lb).clamp(0.0, 1.0);
    }

    // 3. Global hue/saturation + 8-band Color Blender
    let (mut h, mut s, mut l) = rgb_to_hsl(r, g, b);
    h = (h + recipe.hue * 24.0).rem_euclid(360.0);
    s = (s * (1.0 + recipe.saturation * 0.65)).clamp(0.0, 1.0);

    if recipe.blender_enabled.iter().any(|&en| en) && s > 0.02 {
        // Band centers in degrees: Red, Orange, Yellow, Green, Cyan, Blue, Purple, Magenta
        const CENTERS: [f32; 8] = [0.0, 35.0, 65.0, 125.0, 185.0, 235.0, 280.0, 325.0];
        let mut dh = 0.0f32;
        let mut ds = 0.0f32;
        let mut dl = 0.0f32;
        let mut w_sum = 0.0f32;
        for i in 0..8 {
            let mut diff = (h - CENTERS[i]).abs();
            if diff > 180.0 {
                diff = 360.0 - diff;
            }
            let width = 48.0f32;
            if diff < width {
                let w = 0.5 * (1.0 + (std::f32::consts::PI * diff / width).cos());
                w_sum += w;
                if recipe.blender_enabled[0] {
                    dh += w * recipe.blender_hue[i] * 32.0;
                }
                if recipe.blender_enabled[1] {
                    ds += w * recipe.blender_sat[i] * 0.70;
                }
                if recipe.blender_enabled[2] {
                    dl += w * recipe.blender_lum[i] * 0.22;
                }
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

    // 4. 3-way Color Grading (shadows / midtones / highlights)
    let y = (0.299 * out[0] + 0.587 * out[1] + 0.114 * out[2]).clamp(0.0, 1.0);
    let pivot = (0.5 + recipe.grading_balance * 0.25).clamp(0.2, 0.8);
    let w_sh = ((pivot - y) / pivot).clamp(0.0, 1.0).powf(1.5);
    let w_hi = ((y - pivot) / (1.0 - pivot)).clamp(0.0, 1.0).powf(1.5);
    let w_mid = (1.0 - w_sh - w_hi).clamp(0.0, 1.0);
    let strength = 0.24 * recipe.grading_blending;

    for (wheel, zone_w) in [
        (&recipe.grading_shadows, w_sh),
        (&recipe.grading_midtones, w_mid),
        (&recipe.grading_highlights, w_hi),
    ] {
        if !wheel.enabled || zone_w <= 1e-4 {
            continue;
        }
        let tint = hsl_to_rgb(wheel.hue_deg, 1.0, 0.5);
        let mix = wheel.sat * zone_w * strength;
        for c in 0..3 {
            let delta = (tint[c] - 0.5) * mix + wheel.lum * 0.12 * zone_w;
            out[c] = (out[c] + delta).clamp(0.0, 1.0);
        }
    }

    if recipe.is_monochrome {
        let gray = (0.299 * out[0] + 0.587 * out[1] + 0.114 * out[2]).clamp(0.0, 1.0);
        return [gray, gray, gray];
    }

    out
}

/// Synthesizes a `17^3` 3D LUT from an `Np3Recipe`.
pub fn np3_to_cube_lut(recipe: &Np3Recipe) -> CubeLut3D {
    const N: usize = 17;
    let mut data = Vec::with_capacity(N * N * N);
    for b in 0..N {
        let bf = b as f32 / (N - 1) as f32;
        for g in 0..N {
            let gf = g as f32 / (N - 1) as f32;
            for r in 0..N {
                let rf = r as f32 / (N - 1) as f32;
                data.push(eval_np3_rgb(recipe, [rf, gf, bf]));
            }
        }
    }
    CubeLut3D {
        title: Some(recipe.name.clone()),
        size: N,
        data,
    }
}

/// Compiles raw `.NP3` / `.NCP` bytes directly into a calibrated 1,024-byte Z30 Direct-ISP `.YF4`.
pub fn compile_np3_to_direct_isp_1kb(bytes: &[u8]) -> Result<(RecipeSummary, Vec<u8>), Np3Error> {
    let recipe = parse_np3(bytes)?;
    let summary = RecipeSummary {
        format: recipe.format,
        bytes: bytes.len(),
        name: recipe.name.clone(),
        version: recipe.version.clone(),
        is_monochrome: recipe.is_monochrome,
        has_curve: recipe.custom_curve.is_some(),
        has_blender: recipe.blender_enabled.iter().any(|&b| b),
        has_grading: recipe.grading_shadows.enabled
            || recipe.grading_midtones.enabled
            || recipe.grading_highlights.enabled,
    };
    let lut = np3_to_cube_lut(&recipe);
    let yf4 = compile_direct_isp_1kb(&lut, Some(&recipe.name));
    Ok((summary, yf4))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn synthetic_np3() -> Vec<u8> {
        let mut buf = Vec::new();
        buf.extend_from_slice(b"NCP\0");
        let push_tlv = |b: &mut Vec<u8>, tag: u32, flag: u8, val: &[u8]| {
            b.push(((tag >> 16) & 0xFF) as u8);
            b.push(((tag >> 8) & 0xFF) as u8);
            b.push((tag & 0xFF) as u8);
            b.push(flag);
            b.extend_from_slice(&(val.len() as u32).to_be_bytes());
            b.extend_from_slice(val);
        };
        push_tlv(&mut buf, 0x0001, 0, b"0310");
        let mut name = [0u8; 20];
        name[..8].copy_from_slice(b"WarmFilm");
        push_tlv(&mut buf, 0x0002, 0, &name);
        push_tlv(&mut buf, 0x0003, 0, &[0x00, 0x20]);
        push_tlv(&mut buf, 0x001D, 0, &[0x98, 0x01]); // +contrast
        push_tlv(&mut buf, 0x001E, 0, &[0x90, 0x01]); // +saturation
        let mut blender = [0x80u8; 28];
        blender[0] = 0x90; // shift red hue
        blender[24] = 1;
        blender[25] = 1;
        blender[26] = 1;
        blender[27] = 0;
        push_tlv(&mut buf, 0x001F, 0, &blender);
        // 257-point gentle S-curve
        let mut curve_blob = vec![0u8; 64];
        for i in 0..257 {
            let x = i as f32 / 256.0;
            let y = (x - 0.08 * (2.0 * std::f32::consts::PI * x).sin()).clamp(0.0, 1.0);
            let q = (y * 32767.0).round() as u16;
            curve_blob.extend_from_slice(&q.to_be_bytes());
        }
        push_tlv(&mut buf, 0x0000, 2, &curve_blob);
        buf
    }

    #[test]
    fn parses_synthetic_np3_and_compiles_1kb_yf4() {
        let raw = synthetic_np3();
        let (summary, yf4) = compile_np3_to_direct_isp_1kb(&raw).expect("np3 compiles");
        assert_eq!(summary.name, "WarmFilm");
        assert_eq!(summary.format, RecipeFormat::Np3);
        assert!(summary.has_curve);
        assert!(summary.has_blender);
        assert_eq!(yf4.len(), 1024);
        assert_eq!(&yf4[0..4], b"ZYF4");
    }
}
