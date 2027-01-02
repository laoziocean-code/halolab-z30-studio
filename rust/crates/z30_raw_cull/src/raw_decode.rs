//! Pure-Rust Nikon `.NEF` raw Bayer decoder, 256-bin RGBA histogram,
//! and film darkroom pipeline (EV -> WB Temp -> .cube LUT -> Grain -> 35mm Organic Film Burn).
//!
//! Zero C toolchain dependencies so it cross-compiles cleanly to `aarch64-linux-android`.

use rawler::decoders::RawDecodeParams;
use rawler::imgop::chromatic_adaption::adapt_bradford;
use rawler::imgop::develop::{Intermediate, RawDevelop};
use rawler::imgop::matrix::{IDENTITY_MATRIX_3, multiply, normalize, pseudo_inverse, transform_1d};
use rawler::imgop::raw::clip_euclidean_norm_avg;
use rawler::imgop::sensor::SensorType;
use rawler::imgop::srgb::srgb_apply_gamma;
use rawler::imgop::xyz::{Illuminant, SRGB_TO_XYZ_D65};
use rawler::rawimage::{RawImage, RawImageData, RawPhotometricInterpretation};
use rawler::rawsource::RawSource;

const SIN16: [i32; 16] = [
    0, 98, 181, 237, 256, 237, 181, 98, 0, -98, -181, -237, -256, -237, -181, -98,
];

#[inline]
fn clamp_u8_i32(v: i32) -> u8 {
    v.clamp(0, 255) as u8
}

#[inline]
fn f32_to_u8(v: f32) -> u8 {
    (v.clamp(0.0, 1.0) * 255.0 + 0.5) as u8
}

/// Applies EXIF Orientation (1..=8) to a tightly packed row-major pixel buffer (`ch` channels per pixel).
fn apply_exif_orientation_buf<T: Copy>(
    src: &[T],
    w: usize,
    h: usize,
    ch: usize,
    orient: u16,
) -> (Vec<T>, u32, u32) {
    if orient <= 1 || orient > 8 || w == 0 || h == 0 || ch == 0 || src.len() < w * h * ch {
        return (src.to_vec(), w as u32, h as u32);
    }
    let swap = matches!(orient, 5 | 6 | 7 | 8);
    let (ow, oh) = if swap { (h, w) } else { (w, h) };
    let mut dst = vec![src[0]; ow * oh * ch];
    for sy in 0..h {
        for sx in 0..w {
            let (dx, dy) = match orient {
                2 => (w - 1 - sx, sy),           // FlipHorizontal
                3 => (w - 1 - sx, h - 1 - sy),   // Rotate180
                4 => (sx, h - 1 - sy),           // FlipVertical
                5 => (sy, sx),                   // Transpose
                6 => (h - 1 - sy, sx),           // Rotate90 CW
                7 => (h - 1 - sy, w - 1 - sx),   // Transverse
                8 => (sy, w - 1 - sx),           // Rotate270 CW
                _ => (sx, sy),
            };
            let s_off = (sy * w + sx) * ch;
            let d_off = (dy * ow + dx) * ch;
            dst[d_off..d_off + ch].copy_from_slice(&src[s_off..s_off + ch]);
        }
    }
    (dst, ow as u32, oh as u32)
}

/// Ultra-fast true 14-bit Bayer 2x2 preview decoder:
/// Directly samples only the target `out_w x out_h` 2x2 Bayer cells from the raw `u16` buffer,
/// bypassing full-resolution 20.9MP PPG demosaicing & 500MB intermediate allocations while
/// preserving exact rawler black/white levels, as-shot WB, D65 color matrix, and sRGB OETF.
fn fast_bayer_preview(rawimage: &RawImage, max_dim: u32) -> Option<(Vec<u8>, u32, u32)> {
    if max_dim == 0 || rawimage.cpp != 1 || rawimage.fuji_rotation_width.is_some() {
        return None;
    }
    let RawImageData::Integer(ref buf) = rawimage.data else {
        return None;
    };
    let RawPhotometricInterpretation::Cfa(ref cfg) = rawimage.photometric else {
        return None;
    };
    if !cfg.cfa.is_rgb() || cfg.sensor != SensorType::Bayer {
        return None;
    }
    let rw = rawimage.width;
    let rh = rawimage.height;
    if rw < 8 || rh < 8 || buf.len() < rw * rh {
        return None;
    }

    // Active/default crop region (aligned to 2x2 Bayer boundaries)
    let (mut rx, mut ry, mut cw, mut ch) = if let Some(crop) = rawimage.crop_area.or(rawimage.active_area) {
        (crop.p.x, crop.p.y, crop.d.w, crop.d.h)
    } else {
        (0, 0, rw, rh)
    };
    rx = (rx & !1).min(rw.saturating_sub(2));
    ry = (ry & !1).min(rh.saturating_sub(2));
    cw = cw.min(rw - rx) & !1;
    ch = ch.min(rh - ry) & !1;
    if cw < 8 || ch < 8 {
        return None;
    }

    // Only use 2x2 superpixel sampling when requested output fits within half-resolution
    let half_w = cw / 2;
    let half_h = ch / 2;
    let (out_w, out_h) = if cw.max(ch) > max_dim as usize {
        if cw >= ch {
            let nw = (max_dim as usize).min(half_w).max(1);
            let nh = ((ch as u64 * nw as u64) / cw as u64).max(1) as usize;
            (nw, nh.min(half_h))
        } else {
            let nh = (max_dim as usize).min(half_h).max(1);
            let nw = ((cw as u64 * nh as u64) / ch as u64).max(1) as usize;
            (nw.min(half_w), nh)
        }
    } else {
        return None;
    };

    // Map 2x2 Bayer cell offsets (0=(0,0), 1=(0,1), 2=(1,0), 3=(1,1)) to R, G1, G2, B
    let mut r_idx = None;
    let mut b_idx = None;
    let mut g_idx = [None, None];
    for dy in 0..2usize {
        for dx in 0..2usize {
            let slot = dy * 2 + dx;
            match cfg.cfa.color_at(dy, dx) {
                0 => r_idx = Some(slot),
                2 => b_idx = Some(slot),
                1 | 3 => {
                    if g_idx[0].is_none() {
                        g_idx[0] = Some(slot);
                    } else {
                        g_idx[1] = Some(slot);
                    }
                }
                _ => return None,
            }
        }
    }
    let (ri, bi, g1i, g2i) = (r_idx?, b_idx?, g_idx[0]?, g_idx[1]?);

    // Exact rawler blacklevel & whitelevel per Bayer slot
    let bl = rawimage.blacklevel.as_bayer_array();
    let wl = rawimage.whitelevel.as_bayer_array();
    let mut inv_span = [0.0f32; 4];
    for i in 0..4 {
        let span = wl[i] - bl[i];
        if span <= 1.0 {
            return None;
        }
        inv_span[i] = 1.0 / span;
    }

    // Exact rawler D65 cam2rgb matrix
    let mut xyz2cam: [[f32; 3]; 4] = [[0.0; 3]; 4];
    let (illu, matrix) = rawimage
        .color_matrix_find_first([
            Illuminant::D65,
            Illuminant::A,
            Illuminant::B,
            Illuminant::C,
            Illuminant::D50,
            Illuminant::D55,
            Illuminant::D75,
            Illuminant::Daylight,
            Illuminant::Flash,
        ])
        .unwrap_or_else(|| (Illuminant::D65, IDENTITY_MATRIX_3.as_flattened().to_vec()));
    let d65_matrix = if illu == Illuminant::D65 {
        matrix
    } else if matrix.len() == 9 {
        adapt_bradford(&illu, &Illuminant::D65, &transform_1d::<3, 3>(&matrix)?)
            .as_flattened()
            .to_vec()
    } else {
        return None;
    };
    if d65_matrix.len() != 9 {
        return None;
    }
    for i in 0..3 {
        for j in 0..3 {
            xyz2cam[i][j] = d65_matrix[i * 3 + j];
        }
    }
    let rgb2cam = normalize(multiply(&xyz2cam, &SRGB_TO_XYZ_D65));
    let cam2rgb = pseudo_inverse(rgb2cam);

    let wb = if rawimage.wb_coeffs[0].is_nan() || rawimage.wb_coeffs[0] <= 0.0 {
        [1.0f32, 1.0, 1.0]
    } else {
        [rawimage.wb_coeffs[0], rawimage.wb_coeffs[1], rawimage.wb_coeffs[2]]
    };

    // Pre-multiply WB into cam2rgb columns
    let m00 = cam2rgb[0][0] * wb[0];
    let m01 = cam2rgb[0][1] * wb[1];
    let m02 = cam2rgb[0][2] * wb[2];
    let m10 = cam2rgb[1][0] * wb[0];
    let m11 = cam2rgb[1][1] * wb[1];
    let m12 = cam2rgb[1][2] * wb[2];
    let m20 = cam2rgb[2][0] * wb[0];
    let m21 = cam2rgb[2][1] * wb[1];
    let m22 = cam2rgb[2][2] * wb[2];

    // Precompute 4096-entry sRGB OETF LUT (eliminates per-pixel powf)
    let mut srgb_lut = [0u8; 4097];
    for (i, slot) in srgb_lut.iter_mut().enumerate() {
        let lin = i as f32 / 4096.0;
        *slot = f32_to_u8(srgb_apply_gamma(lin));
    }

    let mut rgba = vec![255u8; out_w * out_h * 4];
    let cells_x = cw / 2;
    let cells_y = ch / 2;
    for oy in 0..out_h {
        let sy = ry + ((oy * cells_y) / out_h) * 2;
        let row0 = sy * rw;
        let row1 = row0 + rw;
        let dst_row = oy * out_w * 4;
        for ox in 0..out_w {
            let sx = rx + ((ox * cells_x) / out_w) * 2;
            let raw4 = [
                buf[row0 + sx] as f32,
                buf[row0 + sx + 1] as f32,
                buf[row1 + sx] as f32,
                buf[row1 + sx + 1] as f32,
            ];
            let r = ((raw4[ri] - bl[ri]).max(0.0)) * inv_span[ri];
            let g1 = ((raw4[g1i] - bl[g1i]).max(0.0)) * inv_span[g1i];
            let g2 = ((raw4[g2i] - bl[g2i]).max(0.0)) * inv_span[g2i];
            let g = 0.5 * (g1 + g2);
            let b = ((raw4[bi] - bl[bi]).max(0.0)) * inv_span[bi];

            let srgb = clip_euclidean_norm_avg(&[
                m00 * r + m01 * g + m02 * b,
                m10 * r + m11 * g + m12 * b,
                m20 * r + m21 * g + m22 * b,
            ]);
            let di = dst_row + ox * 4;
            rgba[di] = srgb_lut[(srgb[0].clamp(0.0, 1.0) * 4096.0 + 0.5) as usize];
            rgba[di + 1] = srgb_lut[(srgb[1].clamp(0.0, 1.0) * 4096.0 + 0.5) as usize];
            rgba[di + 2] = srgb_lut[(srgb[2].clamp(0.0, 1.0) * 4096.0 + 0.5) as usize];
            rgba[di + 3] = 255;
        }
    }

    let orient = rawimage.orientation.to_u16();
    Some(apply_exif_orientation_buf(&rgba, out_w, out_h, 4, orient))
}

/// Decodes a raw `.NEF` (true Bayer sensor data via `rawler`, supporting modern bodies such as Nikon Z30
/// and bypassing in-camera JPEG Picture Control / LUT) into sRGB RGBA8888, downscaling longest edge
/// to `<= max_dim` when `max_dim > 0`.
pub fn decode_nef_to_rgba(nef_bytes: &[u8], max_dim: u32) -> Result<(Vec<u8>, u32, u32), i32> {
    if nef_bytes.len() < 16 {
        return Err(-1);
    }
    let rawsource = RawSource::new_from_slice(nef_bytes);
    let decoder = rawler::get_decoder(&rawsource).map_err(|_| -2)?;
    let params = RawDecodeParams::default();
    let rawimage = decoder.raw_image(&rawsource, &params, false).map_err(|_| -2)?;

    if max_dim > 0 {
        if let Some(fast) = fast_bayer_preview(&rawimage, max_dim) {
            return Ok(fast);
        }
    }

    let develop = RawDevelop::default();
    let inter = develop.develop_intermediate(&rawimage).map_err(|_| -3)?;

    let dim = inter.dim();
    let w = dim.w;
    let h = dim.h;
    if w < 8 || h < 8 {
        return Err(-2);
    }

    let (out_w, out_h) = if max_dim > 0 && w.max(h) > max_dim as usize {
        if w >= h {
            let nw = max_dim as usize;
            let nh = ((h as u64 * max_dim as u64) / w as u64).max(1) as usize;
            (nw, nh)
        } else {
            let nh = max_dim as usize;
            let nw = ((w as u64 * max_dim as u64) / h as u64).max(1) as usize;
            (nw, nh)
        }
    } else {
        (w, h)
    };

    let mut rgba = vec![255u8; out_w * out_h * 4];
    match inter {
        Intermediate::ThreeColor(pix) => {
            for oy in 0..out_h {
                let sy = (oy * h) / out_h;
                let row_off = sy * w;
                for ox in 0..out_w {
                    let sx = (ox * w) / out_w;
                    let rgb = pix.data[row_off + sx];
                    let di = (oy * out_w + ox) * 4;
                    rgba[di] = f32_to_u8(rgb[0]);
                    rgba[di + 1] = f32_to_u8(rgb[1]);
                    rgba[di + 2] = f32_to_u8(rgb[2]);
                    rgba[di + 3] = 255;
                }
            }
        }
        Intermediate::FourColor(pix) => {
            for oy in 0..out_h {
                let sy = (oy * h) / out_h;
                let row_off = sy * w;
                for ox in 0..out_w {
                    let sx = (ox * w) / out_w;
                    let c = pix.data[row_off + sx];
                    let di = (oy * out_w + ox) * 4;
                    rgba[di] = f32_to_u8(c[0]);
                    rgba[di + 1] = f32_to_u8(c[1]);
                    rgba[di + 2] = f32_to_u8(c[2]);
                    rgba[di + 3] = 255;
                }
            }
        }
        Intermediate::Monochrome(pix) => {
            for oy in 0..out_h {
                let sy = (oy * h) / out_h;
                let row_off = sy * w;
                for ox in 0..out_w {
                    let sx = (ox * w) / out_w;
                    let g = f32_to_u8(pix.data[row_off + sx]);
                    let di = (oy * out_w + ox) * 4;
                    rgba[di] = g;
                    rgba[di + 1] = g;
                    rgba[di + 2] = g;
                    rgba[di + 3] = 255;
                }
            }
        }
    }

    let orient = rawimage.orientation.to_u16();
    Ok(apply_exif_orientation_buf(&rgba, out_w, out_h, 4, orient))
}

#[inline]
fn f32_to_u16(v: f32) -> u16 {
    if !v.is_finite() {
        return 0;
    }
    (v.clamp(0.0, 1.0) * 65535.0 + 0.5) as u16
}

/// Streams row-major RGB16 (`u16` per channel) directly into a 16-bit TIFF writer without
/// duplicating a full ~125 MB byte Vec in RAM.
fn write_rgb16_uncompressed_tiff<W: std::io::Write>(
    mut wtr: W,
    raw16: &[u16],
    w: u32,
    h: u32,
) -> std::io::Result<()> {
    let pixel_bytes = (raw16.len() * 2) as u32;
    let ifd_off: u32 = 8;
    let bps_off: u32 = 134;
    let strip_off: u32 = 140;
    wtr.write_all(b"II*\0")?;
    wtr.write_all(&ifd_off.to_le_bytes())?;
    let entries: [(u16, u16, u32, u32); 10] = [
        (256, 4, 1, w),
        (257, 4, 1, h),
        (258, 3, 3, bps_off),
        (259, 3, 1, 1),
        (262, 3, 1, 2),
        (273, 4, 1, strip_off),
        (274, 3, 1, 1),
        (277, 3, 1, 3),
        (278, 4, 1, h),
        (279, 4, 1, pixel_bytes),
    ];
    wtr.write_all(&(entries.len() as u16).to_le_bytes())?;
    for (tag, typ, cnt, val) in entries {
        wtr.write_all(&tag.to_le_bytes())?;
        wtr.write_all(&typ.to_le_bytes())?;
        wtr.write_all(&cnt.to_le_bytes())?;
        if typ == 3 && cnt == 1 {
            wtr.write_all(&(val as u16).to_le_bytes())?;
            wtr.write_all(&0u16.to_le_bytes())?;
        } else {
            wtr.write_all(&val.to_le_bytes())?;
        }
    }
    wtr.write_all(&0u32.to_le_bytes())?;
    wtr.write_all(&16u16.to_le_bytes())?;
    wtr.write_all(&16u16.to_le_bytes())?;
    wtr.write_all(&16u16.to_le_bytes())?;
    let mut row_buf = vec![0u8; (w as usize) * 6];
    let row_u16 = (w as usize) * 3;
    for row in raw16.chunks(row_u16) {
        let mut o = 0;
        for &v in row {
            let b = v.to_le_bytes();
            row_buf[o] = b[0];
            row_buf[o + 1] = b[1];
            o += 2;
        }
        wtr.write_all(&row_buf[..o])?;
    }
    wtr.flush()
}

/// Decodes a raw `.NEF`/RAW image via `rawler` into oriented RGB16 pixels (`Vec<u16>`, w, h).
fn decode_nef_to_rgb16_pixels(nef_bytes: &[u8]) -> Result<(Vec<u16>, u32, u32), i32> {
    if nef_bytes.len() < 16 {
        return Err(-1);
    }
    let rawsource = RawSource::new_from_slice(nef_bytes);
    let decoder = rawler::get_decoder(&rawsource).map_err(|_| -2)?;
    let params = RawDecodeParams::default();
    let rawimage = decoder.raw_image(&rawsource, &params, false).map_err(|_| -2)?;
    let orient = rawimage.orientation.to_u16();
    let develop = RawDevelop::default();
    let inter = develop.develop_intermediate(&rawimage).map_err(|_| -3)?;
    drop(rawimage);
    let dim = inter.dim();
    let w = dim.w;
    let h = dim.h;
    if w < 8 || h < 8 {
        return Err(-2);
    }
    let mut raw16 = vec![0u16; w * h * 3];
    match inter {
        Intermediate::ThreeColor(pix) => {
            for (i, rgb) in pix.data.iter().enumerate() {
                let d = i * 3;
                raw16[d] = f32_to_u16(rgb[0]);
                raw16[d + 1] = f32_to_u16(rgb[1]);
                raw16[d + 2] = f32_to_u16(rgb[2]);
            }
        }
        Intermediate::FourColor(pix) => {
            for (i, c) in pix.data.iter().enumerate() {
                let d = i * 3;
                raw16[d] = f32_to_u16(c[0]);
                raw16[d + 1] = f32_to_u16(c[1]);
                raw16[d + 2] = f32_to_u16(c[2]);
            }
        }
        Intermediate::Monochrome(pix) => {
            for (i, &g) in pix.data.iter().enumerate() {
                let v = f32_to_u16(g);
                let d = i * 3;
                raw16[d] = v;
                raw16[d + 1] = v;
                raw16[d + 2] = v;
            }
        }
    }
    if orient <= 1 || orient > 8 {
        return Ok((raw16, w as u32, h as u32));
    }
    let (oriented16, ow, oh) = apply_exif_orientation_buf(&raw16, w, h, 3, orient);
    drop(raw16);
    Ok((oriented16, ow, oh))
}

/// Decodes a raw `.NEF`/RAW image via `rawler` full Bayer demosaicing into a true 16-bit sRGB TIFF
/// byte buffer (preserving full 16-bit dynamic range and sensor orientation for portrait darkroom).
pub fn decode_nef_to_tiff16(nef_bytes: &[u8]) -> Result<(Vec<u8>, u32, u32), i32> {
    let (pixels, ow, oh) = decode_nef_to_rgb16_pixels(nef_bytes)?;
    let mut out = Vec::with_capacity(140 + pixels.len() * 2);
    write_rgb16_uncompressed_tiff(&mut out, &pixels, ow, oh).map_err(|_| -5)?;
    Ok((out, ow, oh))
}

/// Decodes a raw `.NEF` file on disk directly into a 16-bit TIFF file atomically using streaming I/O
/// (saves ~125 MB peak RAM vs buffering the entire TIFF in memory).
pub fn decode_nef_to_tiff16_file(src_path: &std::path::Path, dst_path: &std::path::Path) -> Result<(u32, u32), i32> {
    let bytes = std::fs::read(src_path).map_err(|_| -4)?;
    let (pixels, w, h) = decode_nef_to_rgb16_pixels(&bytes)?;
    drop(bytes);
    if let Some(parent) = dst_path.parent() {
        let _ = std::fs::create_dir_all(parent);
    }
    let tmp_name = format!(
        "{}.tmp.{}",
        dst_path.file_name().and_then(|n| n.to_str()).unwrap_or("raw16.tif"),
        std::process::id()
    );
    let tmp_path = dst_path.with_file_name(tmp_name);
    {
        let file = std::fs::File::create(&tmp_path).map_err(|_| -5)?;
        let writer = std::io::BufWriter::with_capacity(1024 * 1024, file);
        write_rgb16_uncompressed_tiff(writer, &pixels, w, h).map_err(|_| -5)?;
    }
    drop(pixels);
    if std::fs::rename(&tmp_path, dst_path).is_err() {
        let _ = std::fs::remove_file(dst_path);
        std::fs::rename(&tmp_path, dst_path).map_err(|_| {
            let _ = std::fs::remove_file(&tmp_path);
            -5
        })?;
    }
    Ok((w, h))
}

/// Computes 256-bin histogram: `[R[0..256], G[0..256], B[0..256], Luma[0..256]]`.
pub fn compute_histogram_rgba(rgba: &[u8], w: u32, h: u32) -> [u32; 1024] {
    let mut bins = [0u32; 1024];
    let px_count = (w as usize).saturating_mul(h as usize);
    let max_bytes = px_count.saturating_mul(4).min(rgba.len());
    let mut i = 0;
    while i + 3 < max_bytes {
        let r = rgba[i] as usize;
        let g = rgba[i + 1] as usize;
        let b = rgba[i + 2] as usize;
        let luma = ((54 * r + 183 * g + 19 * b + 128) >> 8).min(255);
        bins[r] += 1;
        bins[256 + g] += 1;
        bins[512 + b] += 1;
        bins[768 + luma] += 1;
        i += 4;
    }
    bins
}

#[inline]
fn leak_wave(u: u32, phase: u32) -> u32 {
    let s1 = SIN16[((u >> 4) & 15) as usize];
    let s2 = SIN16[(((u >> 3) + phase) & 15) as usize];
    let w = 200 + ((s1 * 38 + s2 * 18) >> 8);
    w.clamp(144, 256) as u32
}

fn build_burn_luts(span: usize) -> (Vec<u16>, Vec<u8>, Vec<u8>) {
    let mut w_lut = vec![0u16; span];
    let mut cb_lut = vec![128u8; span];
    let mut cr_lut = vec![128u8; span];
    let span_u = span.max(1) as u32;
    for d in 0..span {
        let t = (((span - d) as u32) * 256) / span_u;
        let t2 = (t * t) >> 8;
        let w = ((t2 * (t + 64)) >> 8).min(256);
        w_lut[d] = w as u16;
        if t < 96 {
            cb_lut[d] = (92 - (t * 28) / 96) as u8;
            cr_lut[d] = (158 + (t * 38) / 96) as u8;
        } else if t < 192 {
            let p = t - 96;
            cb_lut[d] = (64 - (p * 18) / 96) as u8;
            cr_lut[d] = (196 + (p * 32) / 96) as u8;
        } else {
            let p = t - 192;
            cb_lut[d] = (46 + (p * 10) / 64) as u8;
            cr_lut[d] = (228 + (p * 18) / 64).min(246) as u8;
        }
    }
    (w_lut, cb_lut, cr_lut)
}

fn apply_burn_edge_rgba(
    rgba: &mut [u8],
    w: usize,
    h: usize,
    edge: u32,
    span_div: usize,
    peak: u32,
    cy_third: usize,
    phase: u32,
) {
    if peak == 0 || w < 8 || h < 8 {
        return;
    }
    let edge = edge & 3;
    if edge == 0 || edge == 1 {
        let span = (w / span_div).max(2).min(w);
        let (w_lut, cb_lut, cr_lut) = build_burn_luts(span);
        let x0 = if edge == 0 { 0 } else { w - span };
        let x1 = x0 + span;
        let cy = ((h * cy_third) / 6) as i32;
        let half_h = ((h * 3) / 5).max(1) as i32;
        for y in 0..h {
            let vy = (y as i32 - cy).abs();
            let v_w = if vy >= half_h {
                48u32
            } else {
                48u32 + (((half_h - vy) * 208) / half_h) as u32
            };
            let row_pk = (v_w * peak) >> 8;
            if row_pk == 0 {
                continue;
            }
            let wave = leak_wave(((y * 255) / h.max(1)) as u32, phase);
            for x in x0..x1 {
                let dist = if edge == 0 { x - x0 } else { x1 - 1 - x };
                let a = ((w_lut[dist] as u32 * row_pk * wave) >> 16).min(255);
                if a == 0 {
                    continue;
                }
                blend_burn_pixel(rgba, (y * w + x) * 4, a, cb_lut[dist] as i32, cr_lut[dist] as i32);
            }
        }
    } else {
        let span = (h / span_div).max(2).min(h);
        let (w_lut, cb_lut, cr_lut) = build_burn_luts(span);
        let y0 = if edge == 2 { 0 } else { h - span };
        let y1 = y0 + span;
        let cx = ((w * cy_third) / 6) as i32;
        let half_w = ((w * 3) / 5).max(1) as i32;
        for y in y0..y1 {
            let dist = if edge == 2 { y - y0 } else { y1 - 1 - y };
            let wy = (w_lut[dist] as u32 * peak) >> 8;
            if wy == 0 {
                continue;
            }
            for x in 0..w {
                let vx = (x as i32 - cx).abs();
                let v_w = if vx >= half_w {
                    48u32
                } else {
                    48u32 + (((half_w - vx) * 208) / half_w) as u32
                };
                let wave = leak_wave(((x * 255) / w.max(1)) as u32, phase);
                let a = ((wy * v_w * wave) >> 16).min(255);
                if a == 0 {
                    continue;
                }
                blend_burn_pixel(rgba, (y * w + x) * 4, a, cb_lut[dist] as i32, cr_lut[dist] as i32);
            }
        }
    }
}

#[inline]
fn blend_burn_pixel(rgba: &mut [u8], idx: usize, a: u32, target_cb: i32, target_cr: i32) {
    let r = rgba[idx] as i32;
    let g = rgba[idx + 1] as i32;
    let b = rgba[idx + 2] as i32;
    // BT.601 RGB -> YCbCr
    let y = (77 * r + 150 * g + 29 * b) >> 8;
    let cb = 128 + ((-43 * r - 85 * g + 128 * b) >> 8);
    let cr = 128 + ((128 * r - 107 * g - 20 * b) >> 8);

    let fog = ((a * 28) >> 8) as i32;
    let y_lift = (((255 - y) as u32 * a * 200) >> 16) as i32;
    let ny = (y + fog + y_lift).clamp(0, 255);
    let ac = a.min(230) as i32;
    let inv = 256 - ac;
    let ncb = ((cb * inv + target_cb * ac) >> 8) - 128;
    let ncr = ((cr * inv + target_cr * ac) >> 8) - 128;

    let nr = ny + ((359 * ncr) >> 8);
    let ng = ny - ((88 * ncb + 183 * ncr) >> 8);
    let nb = ny + ((454 * ncb) >> 8);
    rgba[idx] = clamp_u8_i32(nr);
    rgba[idx + 1] = clamp_u8_i32(ng);
    rgba[idx + 2] = clamp_u8_i32(nb);
}

/// Applies the exact 4-mode 35mm organic film burn matching firmware T1.5 (`film_finish.c`).
pub fn apply_film_burn_rgba(rgba: &mut [u8], w: u32, h: u32, burn_mode: u32, seed: u32) {
    let wu = w as usize;
    let hu = h as usize;
    let phase = seed & 15;
    match burn_mode {
        1 => apply_burn_edge_rgba(rgba, wu, hu, 0, 9, 110, 2, phase),
        2 => {
            apply_burn_edge_rgba(rgba, wu, hu, 1, 6, 210, 3, phase);
            apply_burn_edge_rgba(rgba, wu, hu, 0, 12, 75, 5, (phase + 5) & 15);
        }
        3 => {
            apply_burn_edge_rgba(rgba, wu, hu, 1, 7, 175, 1, phase);
            apply_burn_edge_rgba(rgba, wu, hu, 0, 8, 145, 5, (phase + 7) & 15);
        }
        4 => {
            let e1 = seed & 3;
            let e2 = (e1 + 1 + ((seed >> 2) & 1)) & 3;
            let span_div = (6 + ((seed >> 3) & 3)) as usize;
            let peak = 135 + ((seed >> 5) & 63);
            let c1 = if (seed & 4) != 0 { 2 } else { 4 };
            let c2 = if (seed & 4) != 0 { 5 } else { 1 };
            apply_burn_edge_rgba(rgba, wu, hu, e1, span_div, peak, c1, phase);
            apply_burn_edge_rgba(rgba, wu, hu, e2, span_div + 2, (peak * 3) >> 2, c2, (phase + 6) & 15);
        }
        _ => {}
    }
}

/// Applies deterministic film grain in-place on RGBA (`level` in `0.0..=1.0`).
pub fn apply_film_grain_rgba(rgba: &mut [u8], w: u32, h: u32, level: f32, seed: u32) {
    let lv = level.clamp(0.0, 1.0);
    if lv <= 0.001 {
        return;
    }
    let amp = lv * 22.0;
    let wu = w as usize;
    let hu = h as usize;
    for y in 0..hu {
        for x in 0..wu {
            let idx = (y * wu + x) * 4;
            let mut n = (x as u32)
                .wrapping_mul(374_761_393)
                .wrapping_add((y as u32).wrapping_mul(668_265_263))
                .wrapping_add(seed.wrapping_mul(2_246_822_519));
            n = (n ^ (n >> 13)).wrapping_mul(1_274_126_177);
            n ^= n >> 16;
            let noise = ((n & 0xFFFF) as f32 / 32767.5) - 1.0;
            let luma = (rgba[idx] as f32 * 0.299 + rgba[idx + 1] as f32 * 0.587 + rgba[idx + 2] as f32 * 0.114) / 255.0;
            let mid_w = 0.25 + 0.75 * (1.0 - (2.0 * luma - 1.0).powi(2)).max(0.0);
            let delta = (noise * amp * mid_w) as i32;
            rgba[idx] = clamp_u8_i32(rgba[idx] as i32 + delta);
            rgba[idx + 1] = clamp_u8_i32(rgba[idx + 1] as i32 + delta);
            rgba[idx + 2] = clamp_u8_i32(rgba[idx + 2] as i32 + delta);
        }
    }
}

/// Applies EV exposure & WB temperature shift in-place on RGBA.
pub fn apply_ev_temp_rgba(rgba: &mut [u8], w: u32, h: u32, exposure_ev: f32, temp_shift: f32) {
    let ev = exposure_ev.clamp(-2.0, 2.0);
    let temp = temp_shift.clamp(-1.0, 1.0);
    if ev.abs() < 0.001 && temp.abs() < 0.001 {
        return;
    }
    let gain = 2.0f32.powf(ev);
    let r_gain = gain * (1.0 + temp * 0.14);
    let g_gain = gain;
    let b_gain = gain * (1.0 - temp * 0.14);
    let px = (w as usize).saturating_mul(h as usize) * 4;
    let end = px.min(rgba.len());
    let mut i = 0;
    while i + 3 < end {
        rgba[i] = (rgba[i] as f32 * r_gain).clamp(0.0, 255.0) as u8;
        rgba[i + 1] = (rgba[i + 1] as f32 * g_gain).clamp(0.0, 255.0) as u8;
        rgba[i + 2] = (rgba[i + 2] as f32 * b_gain).clamp(0.0, 255.0) as u8;
        i += 4;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn apply_exif_orientation_rotates_90_and_270_cleanly() {
        // 3x2 image with distinct markers: (0,0)=1, (2,0)=2, (0,1)=3, (2,1)=4
        let mut src = vec![0u16; 3 * 2 * 3];
        src[0] = 1;
        src[2 * 3] = 2;
        src[3 * 3] = 3;
        src[5 * 3] = 4;

        let (r90, w90, h90) = apply_exif_orientation_buf(&src, 3, 2, 3, 6);
        assert_eq!((w90, h90), (2, 3));
        // Rotate90 CW: old (0,0) -> (1,0), old (0,1) -> (0,0), old (2,0) -> (1,2)
        assert_eq!(r90[(0 * 2 + 1) * 3], 1);
        assert_eq!(r90[(0 * 2 + 0) * 3], 3);
        assert_eq!(r90[(2 * 2 + 1) * 3], 2);

        let (r270, w270, h270) = apply_exif_orientation_buf(&src, 3, 2, 3, 8);
        assert_eq!((w270, h270), (2, 3));
        // Rotate270 CW: old (0,0) -> (0,2), old (2,0) -> (0,0)
        assert_eq!(r270[(2 * 2 + 0) * 3], 1);
        assert_eq!(r270[(0 * 2 + 0) * 3], 2);
    }

    #[test]
    fn decodes_real_z30_nef_if_present() {
        let sample = std::env::var("Z30_SAMPLE_NEF").unwrap_or_default();
        if sample.is_empty() || !std::path::Path::new(&sample).exists() {
            return;
        }
        let bytes = std::fs::read(&sample).expect("read sample nef");
        let t0 = std::time::Instant::now();
        let (rgba, w, h) = decode_nef_to_rgba(&bytes, 1600).expect("rawler decode Z30 NEF");
        let dt_ms = t0.elapsed().as_millis();
        assert_eq!(rgba.len(), (w as usize) * (h as usize) * 4);
        assert!(w >= 1000 && h >= 600, "unexpected dims: {w}x{h}");
        let sum: u64 = rgba.chunks_exact(4).map(|p| (p[0] as u64 + p[1] as u64 + p[2] as u64) / 3).sum();
        let mean = sum as f64 / ((w as u64 * h as u64) as f64);
        assert!(mean > 10.0 && mean < 245.0, "unexpected mean luma: {mean:.1}");
        eprintln!("[OK] Real Z30 NEF decoded via rawler: {w}x{h}, mean_luma={mean:.1}, elapsed={dt_ms}ms");
    }
}
