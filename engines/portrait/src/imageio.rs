//! Image I/O for the portrait engine: decode via the `image` crate
//! (JPEG/PNG/BMP/TIFF, EXIF + ICC extraction, EXIF orientation applied),
//! encode (JPEG with EXIF/ICC re-injection, 16-bit little-endian TIFF with
//! optional zlib deflate, PNG), and atomic .tmp -> rename writes.
//! Original sources are never modified.

use std::fs;
use std::io::{Cursor, Seek, SeekFrom, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};

use image::{ColorType, DynamicImage, ImageEncoder, RgbImage};
pub type Rgb16Image = image::ImageBuffer<image::Rgb<u16>, Vec<u16>>;

pub const EXIF_ORIENTATION_TAG: u16 = 0x0112;

const ICC_PROFILE_SIG: &[u8] = b"ICC_PROFILE\0"; // 12-byte signature incl. NUL
const ICC_APP2_HDR_LEN: usize = 14; // signature(12) + seq(1) + count(1)
const MAX_ICC_CHUNK_DATA: usize = 65533 - ICC_APP2_HDR_LEN; // max ICC bytes per APP2 chunk

pub struct SourceImage {
    pub width: u32,
    pub height: u32,
    pub exif_orientation: u32,
    pub color_space: String,
    pub icc_profile: Vec<u8>,
    pub bit_depth: u32,
    pub file_size: u64,
    pub exif_app1: Vec<u8>,
}

fn rgb_from_dynamic(img: &DynamicImage) -> RgbImage {
    // to_rgb8 keeps RGB channels (drops alpha); 16-bit is downshifted to the
    // pipeline's 8-bit working space.
    img.to_rgb8()
}

// ── JPEG APP1 / APP2 extraction & assembly ──────────────────────────────────

struct JpegSegments {
    exif: Vec<u8>,
    icc: Vec<u8>,
}

fn parse_jpeg_metadata(data: &[u8]) -> JpegSegments {
    let mut exif: Vec<u8> = Vec::new();
    let mut icc_chunks: Vec<(u8, u8, Vec<u8>)> = Vec::new();
    if data.len() < 4 || &data[0..2] != b"\xff\xd8" {
        return JpegSegments { exif, icc: Vec::new() };
    }
    let mut i = 2usize;
    while i + 4 <= data.len() {
        if data[i] != 0xFF {
            break;
        }
        let marker = data[i + 1];
        if marker == 0xFF {
            i += 1;
            continue;
        }
        if marker == 0xD8 || marker == 0xD9 {
            i += 2;
            continue;
        }
        if marker == 0xDA {
            break; // SOS: entropy-coded data follows
        }
        let len = u16::from_be_bytes([data[i + 2], data[i + 3]]) as usize;
        if len < 2 || i + 2 + len > data.len() {
            break;
        }
        let seg = &data[i + 4..i + 2 + len];
        match marker {
            0xE1 => {
                if exif.is_empty() && seg.starts_with(b"Exif\x00\x00") {
                    exif = seg.to_vec();
                }
            }
            0xE2 => {
                if seg.len() >= ICC_APP2_HDR_LEN && seg.starts_with(ICC_PROFILE_SIG) {
                    icc_chunks.push((seg[12], seg[13], seg[ICC_APP2_HDR_LEN..].to_vec()));
                }
            }
            _ => {}
        }
        i += 2 + len;
    }

    let mut icc = Vec::new();
    if !icc_chunks.is_empty() {
        icc_chunks.sort_by_key(|(seq, _, _)| *seq);
        let expected_total = icc_chunks[0].1;
        let contiguous = icc_chunks.len() as u8 == expected_total
            && icc_chunks
                .iter()
                .enumerate()
                .all(|(idx, (seq, total, _))| *seq as usize == idx + 1 && *total == expected_total);
        if contiguous {
            for (_, _, part) in icc_chunks {
                icc.extend_from_slice(&part);
            }
        }
    }

    JpegSegments { exif, icc }
}

fn build_app1_segment(exif: &[u8]) -> Result<Vec<u8>, String> {
    let len = exif
        .len()
        .checked_add(2)
        .filter(|v| *v <= u16::MAX as usize)
        .ok_or_else(|| "EXIF payload too large for a JPEG APP1 segment".to_string())?;
    let mut seg = Vec::with_capacity(exif.len() + 4);
    seg.extend_from_slice(&[0xFF, 0xE1]);
    seg.extend_from_slice(&(len as u16).to_be_bytes());
    seg.extend_from_slice(exif);
    Ok(seg)
}

fn build_icc_app2_segments(icc: &[u8]) -> Result<Vec<Vec<u8>>, String> {
    if icc.is_empty() {
        return Ok(Vec::new());
    }
    let count = icc.len().div_ceil(MAX_ICC_CHUNK_DATA);
    if count > 255 {
        return Err("ICC profile too large for JPEG APP2 chunking".to_string());
    }
    let mut out = Vec::with_capacity(count);
    for (idx, chunk) in icc.chunks(MAX_ICC_CHUNK_DATA).enumerate() {
        let seg_len = 2 + ICC_APP2_HDR_LEN + chunk.len();
        let mut seg = Vec::with_capacity(seg_len + 2);
        seg.extend_from_slice(&[0xFF, 0xE2]);
        seg.extend_from_slice(&(seg_len as u16).to_be_bytes());
        seg.extend_from_slice(ICC_PROFILE_SIG);
        seg.push((idx + 1) as u8);
        seg.push(count as u8);
        seg.extend_from_slice(chunk);
        out.push(seg);
    }
    Ok(out)
}

// ── EXIF TIFF header helpers (works on the "Exif\0\0"-prefixed APP1 payload) ──

fn read_u16_endian(b: &[u8], off: usize, little: bool) -> Option<u16> {
    let s: [u8; 2] = b.get(off..off + 2)?.try_into().ok()?;
    Some(if little { u16::from_le_bytes(s) } else { u16::from_be_bytes(s) })
}

fn read_u32_endian(b: &[u8], off: usize, little: bool) -> Option<u32> {
    let s: [u8; 4] = b.get(off..off + 4)?.try_into().ok()?;
    Some(if little { u32::from_le_bytes(s) } else { u32::from_be_bytes(s) })
}

fn exif_orientation(exif: &[u8]) -> u32 {
    if !exif.starts_with(b"Exif\x00\x00") {
        return 1;
    }
    let tiff = &exif[6..];
    if tiff.len() < 8 {
        return 1;
    }
    let little = match &tiff[0..2] {
        b"II" => true,
        b"MM" => false,
        _ => return 1,
    };
    let ifd0_off = read_u32_endian(tiff, 4, little).unwrap_or(8) as usize;
    let Some(count) = read_u16_endian(tiff, ifd0_off, little) else {
        return 1;
    };
    let mut off = ifd0_off + 2;
    for _ in 0..count {
        let Some(tag) = read_u16_endian(tiff, off, little) else {
            return 1;
        };
        if tag == EXIF_ORIENTATION_TAG {
            return read_u16_endian(tiff, off + 8, little).unwrap_or(1).clamp(1, 8) as u32;
        }
        off += 12;
    }
    1
}

/// Set the IFD0 Orientation tag value to 1 in place, preserving all other bytes.
fn set_exif_orientation_to_one(exif: &mut [u8]) {
    if !exif.starts_with(b"Exif\x00\x00") {
        return;
    }
    let tiff = &mut exif[6..];
    if tiff.len() < 8 {
        return;
    }
    let little = match &tiff[0..2] {
        b"II" => true,
        b"MM" => false,
        _ => return,
    };
    let Some(ifd0_off) = read_u32_endian(tiff, 4, little).map(|v| v as usize) else {
        return;
    };
    let Some(count) = read_u16_endian(tiff, ifd0_off, little) else {
        return;
    };
    let mut off = ifd0_off + 2;
    for _ in 0..count {
        let Some(tag) = read_u16_endian(tiff, off, little) else {
            return;
        };
        if tag == EXIF_ORIENTATION_TAG {
            if off + 10 <= tiff.len() {
                let one = if little { 1u16.to_le_bytes() } else { 1u16.to_be_bytes() };
                tiff[off + 8..off + 10].copy_from_slice(&one);
            }
            return;
        }
        off += 12;
    }
}

// ── TIFF ICC profile tag (34675) extraction ─────────────────────────────────

fn tiff_icc_profile(data: &[u8]) -> Vec<u8> {
    if data.len() < 8 {
        return Vec::new();
    }
    let little = match &data[0..2] {
        b"II" => true,
        b"MM" => false,
        _ => return Vec::new(),
    };
    if read_u16_endian(data, 2, little) != Some(42) {
        return Vec::new();
    }
    let Some(ifd_off) = read_u32_endian(data, 4, little).map(|v| v as usize) else {
        return Vec::new();
    };
    let Some(count) = read_u16_endian(data, ifd_off, little) else {
        return Vec::new();
    };
    let mut off = ifd_off + 2;
    for _ in 0..count {
        if let (Some(tag), Some(typ), Some(cnt)) = (
            read_u16_endian(data, off, little),
            read_u16_endian(data, off + 2, little),
            read_u32_endian(data, off + 4, little),
        ) {
            if tag == 34675 {
                let cnt = cnt as usize;
                let inline_size = match typ {
                    1 | 6 | 7 => 1,
                    3 | 8 => 2,
                    _ => 4,
                };
                let total = cnt.saturating_mul(inline_size);
                if total == 0 {
                    return Vec::new();
                }
                if total <= 4 {
                    return data.get(off + 8..off + 8 + total).unwrap_or(&[]).to_vec();
                }
                if let Some(val_off) = read_u32_endian(data, off + 8, little).map(|v| v as usize) {
                    if let Some(bytes) = data.get(val_off..val_off.saturating_add(total)) {
                        return bytes.to_vec();
                    }
                }
            }
        }
        off += 12;
    }
    Vec::new()
}

fn tiff_orientation(data: &[u8]) -> u32 {
    if data.len() < 8 {
        return 1;
    }
    let little = match &data[0..2] {
        b"II" => true,
        b"MM" => false,
        _ => return 1,
    };
    if read_u16_endian(data, 2, little) != Some(42) {
        return 1;
    }
    let Some(ifd_off) = read_u32_endian(data, 4, little).map(|v| v as usize) else {
        return 1;
    };
    let Some(count) = read_u16_endian(data, ifd_off, little) else {
        return 1;
    };
    let mut off = ifd_off + 2;
    for _ in 0..count {
        let Some(tag) = read_u16_endian(data, off, little) else {
            return 1;
        };
        if tag == EXIF_ORIENTATION_TAG {
            return read_u16_endian(data, off + 8, little).unwrap_or(1).clamp(1, 8) as u32;
        }
        off += 12;
    }
    1
}

fn find_subslice(hay: &[u8], needle: &[u8]) -> Option<usize> {
    hay.windows(needle.len()).position(|w| w == needle)
}

pub fn detect_color_space_from_icc(icc: &[u8]) -> String {
    guess_color_space(icc)
}

/// Convert 16-bit RGB buffer from wide-gamut (`adobe-rgb` or `display-p3`) to sRGB in-place.
/// Returns `true` if a conversion was applied.
pub fn convert_wide_gamut_to_srgb16(raw: &mut [u16], src_color_space: &str) -> bool {
    let is_adobe = src_color_space == "adobe-rgb";
    let is_p3 = src_color_space == "display-p3";
    if !is_adobe && !is_p3 {
        return false;
    }
    let srgb_to_lin = |v: f32| -> f32 {
        if v <= 0.04045 { v / 12.92 } else { ((v + 0.055) / 1.055).powf(2.4) }
    };
    let lin_to_srgb = |v: f32| -> f32 {
        let v = v.clamp(0.0, 1.0);
        if v <= 0.0031308 { v * 12.92 } else { 1.055 * v.powf(1.0 / 2.4) - 0.055 }
    };
    for px in raw.chunks_exact_mut(3) {
        let r = px[0] as f32 / 65535.0;
        let g = px[1] as f32 / 65535.0;
        let b = px[2] as f32 / 65535.0;
        let (sr, sg, sb) = if is_adobe {
            let rl = r.powf(2.19921875);
            let gl = g.powf(2.19921875);
            let bl = b.powf(2.19921875);
            // Linear Adobe RGB (1998) D65 -> Linear sRGB D65
            (
                1.39835 * rl - 0.39835 * gl,
                gl,
                -0.04294 * gl + 1.04294 * bl,
            )
        } else {
            let rl = srgb_to_lin(r);
            let gl = srgb_to_lin(g);
            let bl = srgb_to_lin(b);
            // Linear Display P3 D65 -> Linear sRGB D65
            (
                1.22494 * rl - 0.22494 * gl,
                -0.04206 * rl + 1.04206 * gl,
                -0.01964 * rl - 0.07864 * gl + 1.09828 * bl,
            )
        };
        px[0] = (lin_to_srgb(sr) * 65535.0).round() as u16;
        px[1] = (lin_to_srgb(sg) * 65535.0).round() as u16;
        px[2] = (lin_to_srgb(sb) * 65535.0).round() as u16;
    }
    true
}

fn guess_color_space(icc: &[u8]) -> String {
    if find_subslice(icc, b"Adobe").is_some() {
        return "adobe-rgb".to_string();
    }
    if find_subslice(icc, b"Display P3").is_some() || find_subslice(icc, b"P3 D65").is_some() {
        return "display-p3".to_string();
    }
    "srgb".to_string()
}

pub fn decode_tiff(bytes: &[u8]) -> Option<RgbImage> {
    image::load_from_memory_with_format(bytes, image::ImageFormat::Tiff)
        .ok()
        .map(|img| img.to_rgb8())
}

pub fn decode_png(bytes: &[u8]) -> Option<RgbImage> {
    image::load_from_memory_with_format(bytes, image::ImageFormat::Png)
        .ok()
        .map(|img| img.to_rgb8())
}

/// Decode a source image to 8-bit RGB (16-bit downshifted), applying EXIF
/// orientation to pixels. `SourceImage.width/height` are post-rotation sizes,
/// `exif_app1` carries Orientation=1, `icc_profile` holds raw ICC bytes.
pub fn import_image(path: &Path) -> Result<(RgbImage, SourceImage), String> {
    let meta = fs::metadata(path)
        .map_err(|e| format!("Failed to stat source image {}: {e}", path.display()))?;
    let ext = path
        .extension()
        .and_then(|e| e.to_str())
        .unwrap_or("")
        .to_ascii_lowercase();
    if matches!(ext.as_str(), "nef" | "nrw" | "cr2" | "cr3" | "arw" | "dng") {
        return Err(format!(
            "RAW ({}) requires extractNefJpeg or a RAW decoder; engine stays read-only",
            ext
        ));
    }

    let bytes = fs::read(path).map_err(|e| e.to_string())?;
    let (mut exif_blob, icc_profile, orientation) = if bytes.starts_with(b"\xff\xd8") {
        let seg = parse_jpeg_metadata(&bytes);
        let ori = exif_orientation(&seg.exif);
        (seg.exif, seg.icc, ori)
    } else if bytes.starts_with(b"II") || bytes.starts_with(b"MM") {
        (exif_app1_from_tiff(&bytes), tiff_icc_profile(&bytes), tiff_orientation(&bytes))
    } else {
        (Vec::new(), Vec::new(), 1)
    };

    let decoded: DynamicImage = image::load_from_memory(&bytes)
        .map_err(|e| format!("Decode failed for {}: {e}", path.display()))?;
    let bit_depth = match decoded.color() {
        ColorType::L16 | ColorType::La16 | ColorType::Rgb16 | ColorType::Rgba16 => 16,
        _ => 8,
    };

    let rgb = apply_orientation(rgb_from_dynamic(&decoded), orientation);
    let (width, height) = (rgb.width(), rgb.height());
    set_exif_orientation_to_one(&mut exif_blob);

    Ok((
        rgb,
        SourceImage {
            width,
            height,
            exif_orientation: orientation,
            color_space: guess_color_space(&icc_profile),
            icc_profile,
            bit_depth,
            file_size: meta.len(),
            exif_app1: exif_blob,
        },
    ))
}

/// Return `(exif_app1_payload_with_orientation_1, raw_icc_bytes)` for export.
pub fn metadata_for_path(path: &Path) -> (Vec<u8>, Vec<u8>) {
    let Ok(bytes) = fs::read(path) else {
        return (Vec::new(), Vec::new());
    };
    if bytes.starts_with(b"\xff\xd8") {
        let seg = parse_jpeg_metadata(&bytes);
        let mut exif = seg.exif;
        set_exif_orientation_to_one(&mut exif);
        (exif, seg.icc)
    } else if bytes.starts_with(b"II") || bytes.starts_with(b"MM") {
        (exif_app1_from_tiff(&bytes), tiff_icc_profile(&bytes))
    } else {
        (Vec::new(), Vec::new())
    }
}

pub fn apply_orientation(img: RgbImage, orientation: u32) -> RgbImage {
    match orientation {
        2 => image::imageops::flip_horizontal(&img),
        3 => image::imageops::rotate180(&img),
        4 => image::imageops::flip_vertical(&img),
        5 => image::imageops::rotate270(&image::imageops::flip_horizontal(&img)),
        6 => image::imageops::rotate90(&img),
        7 => image::imageops::rotate90(&image::imageops::flip_horizontal(&img)),
        8 => image::imageops::rotate270(&img),
        _ => img,
    }
}

pub fn apply_orientation16(img: Rgb16Image, orientation: u32) -> Rgb16Image {
    match orientation {
        2 => image::imageops::flip_horizontal(&img),
        3 => image::imageops::rotate180(&img),
        4 => image::imageops::flip_vertical(&img),
        5 => image::imageops::rotate270(&image::imageops::flip_horizontal(&img)),
        6 => image::imageops::rotate90(&img),
        7 => image::imageops::rotate90(&image::imageops::flip_horizontal(&img)),
        8 => image::imageops::rotate270(&img),
        _ => img,
    }
}

pub fn u16_to_u8(v: u16) -> u8 {
    ((v as u32 + 128) / 257) as u8
}

pub fn u8_to_u16(v: u8) -> u16 {
    (v as u16) * 257
}

pub fn rgb16_to_rgb8(img: &Rgb16Image) -> RgbImage {
    let raw: Vec<u8> = img.as_raw().iter().map(|&v| u16_to_u8(v)).collect();
    RgbImage::from_raw(img.width(), img.height(), raw).unwrap()
}

/// Decode source preserving full 16-bit precision (16-bit inputs stay u16;
/// 8-bit inputs are expanded by exact *257 mapping). EXIF orientation applied.
pub fn import_image16(path: &Path) -> Result<(Rgb16Image, SourceImage), String> {
    let meta = fs::metadata(path)
        .map_err(|e| format!("Failed to stat source image {}: {e}", path.display()))?;
    let ext = path
        .extension()
        .and_then(|e| e.to_str())
        .unwrap_or("")
        .to_ascii_lowercase();
    if matches!(ext.as_str(), "nef" | "nrw" | "cr2" | "cr3" | "arw" | "dng") {
        return Err(format!(
            "RAW ({}) requires extractNefJpeg or a RAW decoder; engine stays read-only",
            ext
        ));
    }

    let bytes = fs::read(path).map_err(|e| e.to_string())?;
    let (mut exif_blob, icc_profile, orientation) = if bytes.starts_with(b"\xff\xd8") {
        let seg = parse_jpeg_metadata(&bytes);
        let ori = exif_orientation(&seg.exif);
        (seg.exif, seg.icc, ori)
    } else if bytes.starts_with(b"II") || bytes.starts_with(b"MM") {
        (exif_app1_from_tiff(&bytes), tiff_icc_profile(&bytes), tiff_orientation(&bytes))
    } else {
        (Vec::new(), Vec::new(), 1)
    };

    let decoded: DynamicImage = image::load_from_memory(&bytes)
        .map_err(|e| format!("Decode failed for {}: {e}", path.display()))?;
    let bit_depth = match decoded.color() {
        ColorType::L16 | ColorType::La16 | ColorType::Rgb16 | ColorType::Rgba16 => 16,
        _ => 8,
    };
    let rgb16 = if bit_depth == 16 {
        decoded.to_rgb16()
    } else {
        let u8img = decoded.to_rgb8();
        let (w, h) = u8img.dimensions();
        let raw16: Vec<u16> = u8img.into_raw().into_iter().map(u8_to_u16).collect();
        Rgb16Image::from_raw(w, h, raw16).unwrap()
    };
    let rgb16 = apply_orientation16(rgb16, orientation);
    let (width, height) = (rgb16.width(), rgb16.height());
    set_exif_orientation_to_one(&mut exif_blob);

    Ok((
        rgb16,
        SourceImage {
            width,
            height,
            exif_orientation: orientation,
            color_space: guess_color_space(&icc_profile),
            icc_profile,
            bit_depth,
            file_size: meta.len(),
            exif_app1: exif_blob,
        },
    ))
}

/// Downscale Rgb16Image with bilinear sampling without going through 8-bit.
pub fn resize16(src: &Rgb16Image, w1: u32, h1: u32) -> Rgb16Image {
    let (w0, h0) = (src.width() as usize, src.height() as usize);
    let (w1u, h1u) = (w1.max(1) as usize, h1.max(1) as usize);
    if w0 == w1u && h0 == h1u {
        return src.clone();
    }
    let raw0 = src.as_raw();
    let mut out = vec![0u16; w1u * h1u * 3];
    for y in 0..h1u {
        let gy = ((y as f32 + 0.5) * h0 as f32 / h1u as f32 - 0.5).clamp(0.0, (h0 - 1) as f32);
        let y0 = gy.floor() as usize;
        let y1 = (y0 + 1).min(h0 - 1);
        let fy = gy - y0 as f32;
        for x in 0..w1u {
            let gx = ((x as f32 + 0.5) * w0 as f32 / w1u as f32 - 0.5).clamp(0.0, (w0 - 1) as f32);
            let x0 = gx.floor() as usize;
            let x1 = (x0 + 1).min(w0 - 1);
            let fx = gx - x0 as f32;
            for c in 0..3 {
                let p00 = raw0[(y0 * w0 + x0) * 3 + c] as f32;
                let p10 = raw0[(y0 * w0 + x1) * 3 + c] as f32;
                let p01 = raw0[(y1 * w0 + x0) * 3 + c] as f32;
                let p11 = raw0[(y1 * w0 + x1) * 3 + c] as f32;
                let v = (p00 * (1.0 - fx) + p10 * fx) * (1.0 - fy)
                    + (p01 * (1.0 - fx) + p11 * fx) * fy;
                out[(y * w1u + x) * 3 + c] = v.round().clamp(0.0, 65535.0) as u16;
            }
        }
    }
    Rgb16Image::from_raw(w1 as u32, h1 as u32, out).unwrap()
}

// ── JPEG encode with EXIF/ICC injection right after SOI ─────────────────────

pub fn build_jpeg(
    rgb: &RgbImage,
    quality: u32,
    exif: &[u8],
    icc: &[u8],
    work_dir: &Path,
) -> Result<Vec<u8>, String> {
    build_jpeg_with_subsampling(rgb, quality, "444", exif, icc, work_dir)
}

pub fn build_jpeg_with_subsampling(
    rgb: &RgbImage,
    quality: u32,
    subsampling: &str,
    exif: &[u8],
    icc: &[u8],
    _work_dir: &Path,
) -> Result<Vec<u8>, String> {
    let quality = quality.clamp(1, 100) as u8;
    let use_420 = subsampling.trim().eq_ignore_ascii_case("420") || subsampling.trim() == "4:2:0";
    let encoded = crate::jpeg_enc::encode_baseline_jpeg(rgb, quality, use_420)?;
    if encoded.len() < 2 || encoded[0..2] != [0xFF, 0xD8] {
        return Err("JPEG encoder output missing SOI".to_string());
    }

    let app1 = if exif.is_empty() {
        Vec::new()
    } else {
        build_app1_segment(exif)?
    };
    let app2s = build_icc_app2_segments(icc)?;

    let mut out: Vec<u8> = Vec::with_capacity(
        encoded.len() + app1.len() + app2s.iter().map(|s| s.len()).sum::<usize>(),
    );
    out.extend_from_slice(&[0xFF, 0xD8]);
    out.extend_from_slice(&app1);
    for seg in &app2s {
        out.extend_from_slice(seg);
    }

    // Copy the encoder's own segments verbatim (preserving DQT/DHT/SOF/…),
    // dropping any pre-existing APP1/APP2 segments to avoid duplicates.
    let mut i = 2usize;
    while i < encoded.len() {
        if encoded[i] != 0xFF {
            out.extend_from_slice(&encoded[i..]);
            break;
        }
        let mut marker_pos = i + 1;
        while marker_pos < encoded.len() && encoded[marker_pos] == 0xFF {
            marker_pos += 1;
        }
        if marker_pos >= encoded.len() {
            break;
        }
        let marker = encoded[marker_pos];
        if marker == 0xDA {
            out.extend_from_slice(&encoded[i..]); // SOS through end of stream
            break;
        }
        if marker == 0xD9 || marker == 0xD8 {
            out.extend_from_slice(&encoded[i..marker_pos + 1]);
            i = marker_pos + 1;
            continue;
        }
        if marker_pos + 3 > encoded.len() {
            return Err("Malformed JPEG segment from encoder".to_string());
        }
        let seg_len = u16::from_be_bytes([encoded[marker_pos + 1], encoded[marker_pos + 2]]) as usize;
        let end = marker_pos + 1 + seg_len;
        if seg_len < 2 || end > encoded.len() {
            return Err("Malformed JPEG segment length from encoder".to_string());
        }
        if marker != 0xE1 && marker != 0xE2 {
            out.extend_from_slice(&encoded[i..end]);
        }
        i = end;
    }
    Ok(out)
}

// ── TIFF 16-bit little-endian classic encode (none / deflate) ───────────────

fn push_u16_le(out: &mut Vec<u8>, v: u16) {
    out.extend_from_slice(&v.to_le_bytes());
}

fn push_u32_le(out: &mut Vec<u8>, v: u32) {
    out.extend_from_slice(&v.to_le_bytes());
}

fn push_ifd_entry_le(out: &mut Vec<u8>, tag: u16, typ: u16, count: u32, value_field: [u8; 4]) {
    push_u16_le(out, tag);
    push_u16_le(out, typ);
    push_u32_le(out, count);
    out.extend_from_slice(&value_field);
}

#[cfg(test)]
fn short_value_le(v: u16) -> [u8; 4] {
    let b = v.to_le_bytes();
    [b[0], b[1], 0, 0]
}

#[derive(Clone, Debug)]
struct ExifTag {
    tag: u16,
    typ: u16,
    count: u32,
    /// Canonical little-endian value bytes (unconverted for ASCII/bytes).
    data: Vec<u8>,
}

fn exif_type_size(typ: u16) -> Option<usize> {
    match typ {
        1 | 2 | 6 | 7 => Some(1),
        3 | 8 => Some(2),
        4 | 9 => Some(4),
        5 | 10 => Some(8),
        _ => None,
    }
}

fn ifd0_exif_tag_wanted(tag: u16) -> bool {
    matches!(tag, 0x010E | 0x010F | 0x0110 | 0x0112 | 0x0131 | 0x0132)
}

fn sub_exif_tag_wanted(tag: u16) -> bool {
    matches!(
        tag,
        0x829A
            | 0x829D
            | 0x8827
            | 0x9000
            | 0x9003
            | 0x9004
            | 0x9201
            | 0x9202
            | 0x9204
            | 0x920A
            | 0xA002
            | 0xA003
            | 0xA434
    )
}

fn short_exif_tag(tag: u16, v: u16) -> ExifTag {
    ExifTag { tag, typ: 3, count: 1, data: v.to_le_bytes().to_vec() }
}

fn long_exif_tag(tag: u16, v: u32) -> ExifTag {
    ExifTag { tag, typ: 4, count: 1, data: v.to_le_bytes().to_vec() }
}

fn shorts_exif_tag(tag: u16, vals: &[u16]) -> ExifTag {
    let mut data = Vec::with_capacity(vals.len() * 2);
    for v in vals {
        data.extend_from_slice(&v.to_le_bytes());
    }
    ExifTag { tag, typ: 3, count: vals.len() as u32, data }
}

fn normalize_exif_tag(mut t: ExifTag) -> Option<ExifTag> {
    if t.typ == 2 && !t.data.is_empty() && *t.data.last().unwrap_or(&1) != 0 {
        t.data.push(0);
        t.count = t.data.len() as u32;
    }
    if t.count == 0 || exif_type_size(t.typ).is_none() {
        return None;
    }
    Some(t)
}

/// Parse a classic TIFF byte stream (starting at II/MM), returning IFD0 EXIF tags
/// (without Orientation) and Exif SubIFD (tag 34665) tags, converted to LE bytes.
fn parse_tiff_exif_tags(tiff: &[u8]) -> (Vec<ExifTag>, Vec<ExifTag>) {
    if tiff.len() < 8 {
        return (Vec::new(), Vec::new());
    }
    let little = match &tiff[0..2] {
        b"II" => true,
        b"MM" => false,
        _ => return (Vec::new(), Vec::new()),
    };
    if read_u16_endian(tiff, 2, little) != Some(42) {
        return (Vec::new(), Vec::new());
    }
    let ifd0_off = match read_u32_endian(tiff, 4, little) {
        Some(v) => v as usize,
        None => return (Vec::new(), Vec::new()),
    };
    let entries = read_ifd_raw_entries(tiff, ifd0_off, little);
    let mut ifd0 = Vec::new();
    let mut sub_ifd_ptr: Option<usize> = None;
    for (tag, typ, count, val_off, inline) in entries {
        if tag == 34665 {
            if typ == 4 && count >= 1 {
                if let Some(p) = read_u32_endian(&inline, 0, little) {
                    sub_ifd_ptr = Some(p as usize);
                }
            }
            continue;
        }
        if !ifd0_exif_tag_wanted(tag) {
            continue;
        }
        if tag != EXIF_ORIENTATION_TAG {
            if let Some(t) = extract_exif_tag(tiff, tag, typ, count, val_off, &inline, little) {
                if let Some(t) = normalize_exif_tag(t) {
                    ifd0.push(t);
                }
            }
        }
    }
    let mut sub = Vec::new();
    if let Some(ptr) = sub_ifd_ptr {
        for (tag, typ, count, val_off, inline) in read_ifd_raw_entries(tiff, ptr, little) {
            if !sub_exif_tag_wanted(tag) {
                continue;
            }
            if let Some(t) = extract_exif_tag(tiff, tag, typ, count, val_off, &inline, little) {
                if let Some(t) = normalize_exif_tag(t) {
                    sub.push(t);
                }
            }
        }
    }
    sort_and_dedup_tags(&mut ifd0);
    sort_and_dedup_tags(&mut sub);
    (ifd0, sub)
}

/// Returns `(tag, typ, count, value_offset_if_external, inline_4_bytes)`.
fn read_ifd_raw_entries(
    tiff: &[u8],
    ifd_off: usize,
    little: bool,
) -> Vec<(u16, u16, u32, usize, [u8; 4])> {
    let mut out = Vec::new();
    let Some(count) = read_u16_endian(tiff, ifd_off, little).map(|v| v as usize) else {
        return out;
    };
    let Some(table_end) = ifd_off
        .checked_add(2)
        .and_then(|v| v.checked_add(count.saturating_mul(12)))
        .and_then(|v| v.checked_add(4))
    else {
        return out;
    };
    if table_end > tiff.len() {
        return out;
    }
    let mut off = ifd_off + 2;
    for _ in 0..count {
        let tag = read_u16_endian(tiff, off, little).unwrap_or(0);
        let typ = read_u16_endian(tiff, off + 2, little).unwrap_or(0);
        let cnt = read_u32_endian(tiff, off + 4, little).unwrap_or(0);
        let mut inline = [0u8; 4];
        if let Some(s) = tiff.get(off + 8..off + 12) {
            inline.copy_from_slice(s);
        }
        let val_off = read_u32_endian(tiff, off + 8, little).unwrap_or(0) as usize;
        out.push((tag, typ, cnt, val_off, inline));
        off += 12;
    }
    out
}

fn extract_exif_tag(
    tiff: &[u8],
    tag: u16,
    typ: u16,
    count: u32,
    val_off: usize,
    inline: &[u8; 4],
    little: bool,
) -> Option<ExifTag> {
    let unit = exif_type_size(typ)?;
    if count == 0 {
        return None;
    }
    let total = (count as usize).checked_mul(unit)?;
    let raw: &[u8] = if total <= 4 {
        inline.get(..total)?
    } else {
        tiff.get(val_off..val_off.checked_add(total)?)?
    };
    let mut data = Vec::with_capacity(total);
    match typ {
        3 | 8 => {
            for c in raw.chunks_exact(2) {
                let v = if little {
                    u16::from_le_bytes([c[0], c[1]])
                } else {
                    u16::from_be_bytes([c[0], c[1]])
                };
                data.extend_from_slice(&v.to_le_bytes());
            }
        }
        4 | 9 => {
            for c in raw.chunks_exact(4) {
                let v = if little {
                    u32::from_le_bytes([c[0], c[1], c[2], c[3]])
                } else {
                    u32::from_be_bytes([c[0], c[1], c[2], c[3]])
                };
                data.extend_from_slice(&v.to_le_bytes());
            }
        }
        5 | 10 => {
            for c in raw.chunks_exact(8) {
                for part in 0..2 {
                    let i = part * 4;
                    let v = if little {
                        u32::from_le_bytes([c[i], c[i + 1], c[i + 2], c[i + 3]])
                    } else {
                        u32::from_be_bytes([c[i], c[i + 1], c[i + 2], c[i + 3]])
                    };
                    data.extend_from_slice(&v.to_le_bytes());
                }
            }
        }
        _ => data.extend_from_slice(raw),
    }
    Some(ExifTag { tag, typ, count, data })
}

fn sort_and_dedup_tags(tags: &mut Vec<ExifTag>) {
    tags.sort_by_key(|t| t.tag);
    tags.dedup_by_key(|t| t.tag);
}

fn exif_app1_from_tiff(tiff: &[u8]) -> Vec<u8> {
    let (mut ifd0, sub) = parse_tiff_exif_tags(tiff);
    if ifd0.is_empty() && sub.is_empty() {
        return Vec::new();
    }
    ifd0.retain(|t| t.tag != EXIF_ORIENTATION_TAG);
    ifd0.push(short_exif_tag(EXIF_ORIENTATION_TAG, 1));
    sort_and_dedup_tags(&mut ifd0);
    let has_sub = !sub.is_empty();
    let layout = build_tiff_ifd_layout(&ifd0, &sub, 8);
    let mut tiff_out = Vec::with_capacity(layout.end_off);
    tiff_out.extend_from_slice(b"II\x2a\x00\x08\x00\x00\x00");
    append_tiff_ifds_and_blocks(&mut tiff_out, &layout, has_sub);
    let mut out = Vec::with_capacity(tiff_out.len() + 6);
    out.extend_from_slice(b"Exif\x00\x00");
    out.extend_from_slice(&tiff_out);
    out
}

struct TiffIfdEntry {
    tag: u16,
    typ: u16,
    count: u32,
    value: [u8; 4],
    extra: Vec<u8>,
}

struct TiffIfdLayout {
    ifd0_off: usize,
    sub_ifd_off: usize,
    ifd0_entries: Vec<TiffIfdEntry>,
    sub_entries: Vec<TiffIfdEntry>,
    end_off: usize,
}

fn align2(v: usize) -> usize {
    (v + 1) & !1
}

fn build_tiff_ifd_layout(ifd0_specs: &[ExifTag], sub_specs: &[ExifTag], base: usize) -> TiffIfdLayout {
    let has_sub = !sub_specs.is_empty();
    let mut specs0 = ifd0_specs.to_vec();
    specs0.sort_by_key(|t| t.tag);
    specs0.dedup_by_key(|t| t.tag);
    if has_sub {
        specs0.retain(|t| t.tag != 34665);
    }
    let n0 = specs0.len() + if has_sub { 1 } else { 0 };
    let ifd0_off = base;
    let ifd0_end = ifd0_off + 2 + n0 * 12 + 4;
    let sub_ifd_off = if has_sub { align2(ifd0_end) } else { 0 };
    let sub_end = if has_sub { sub_ifd_off + 2 + sub_specs.len() * 12 + 4 } else { ifd0_end };

    if has_sub {
        specs0.push(long_exif_tag(34665, sub_ifd_off as u32));
        specs0.sort_by_key(|t| t.tag);
    }

    let mut cursor = sub_end;
    let build_entries = |specs: &[ExifTag], cursor: &mut usize| -> Vec<TiffIfdEntry> {
        specs
            .iter()
            .map(|t| {
                if t.data.len() <= 4 {
                    let mut value = [0u8; 4];
                    value[..t.data.len()].copy_from_slice(&t.data);
                    TiffIfdEntry { tag: t.tag, typ: t.typ, count: t.count, value, extra: Vec::new() }
                } else {
                    let off = align2(*cursor);
                    *cursor = off + t.data.len();
                    TiffIfdEntry {
                        tag: t.tag,
                        typ: t.typ,
                        count: t.count,
                        value: (off as u32).to_le_bytes(),
                        extra: t.data.clone(),
                    }
                }
            })
            .collect()
    };

    let ifd0_entries = build_entries(&specs0, &mut cursor);
    let mut sorted_sub = sub_specs.to_vec();
    sorted_sub.sort_by_key(|t| t.tag);
    sorted_sub.dedup_by_key(|t| t.tag);
    let sub_entries = build_entries(&sorted_sub, &mut cursor);
    TiffIfdLayout { ifd0_off, sub_ifd_off, ifd0_entries, sub_entries, end_off: cursor }
}

fn append_tiff_ifd_entries(out: &mut Vec<u8>, entries: &[TiffIfdEntry]) {
    push_u16_le(out, entries.len() as u16);
    for e in entries {
        push_ifd_entry_le(out, e.tag, e.typ, e.count, e.value);
    }
    push_u32_le(out, 0); // next IFD = none
}

fn append_tiff_ifds_and_blocks(out: &mut Vec<u8>, layout: &TiffIfdLayout, has_sub: bool) {
    while out.len() < layout.ifd0_off {
        out.push(0);
    }
    append_tiff_ifd_entries(out, &layout.ifd0_entries);
    if has_sub {
        while out.len() < layout.sub_ifd_off {
            out.push(0);
        }
        append_tiff_ifd_entries(out, &layout.sub_entries);
    }
    for e in layout.ifd0_entries.iter().chain(layout.sub_entries.iter()) {
        if !e.extra.is_empty() {
            while out.len() % 2 != 0 {
                out.push(0);
            }
            out.extend_from_slice(&e.extra);
        }
    }
    debug_assert_eq!(out.len(), layout.end_off);
}

fn build_tiff16_impl(
    pixels_u16: &[u16],
    w: u32,
    h: u32,
    compression: &str,
    exif: &[u8],
    icc: &[u8],
) -> Result<Vec<u8>, String> {
    if w == 0 || h == 0 || pixels_u16.len() < (w as usize) * (h as usize) * 3 {
        return Err("empty or undersized 16-bit image buffer".to_string());
    }
    let mut raw = Vec::with_capacity(pixels_u16.len() * 2);
    for &v in pixels_u16 {
        push_u16_le(&mut raw, v);
    }

    let use_deflate = compression.eq_ignore_ascii_case("deflate")
        || compression.eq_ignore_ascii_case("zlib")
        || compression.eq_ignore_ascii_case("adobe-deflate");
    let strip_data: Vec<u8> = if use_deflate {
        let mut enc = libflate::zlib::Encoder::new(Vec::new())
            .map_err(|e| format!("zlib encoder init failed: {e}"))?;
        enc.write_all(&raw).map_err(|e| format!("zlib write failed: {e}"))?;
        enc.finish()
            .into_result()
            .map_err(|e| format!("zlib finish failed: {e}"))?
    } else {
        raw
    };

    let mut ifd0_specs = tiff_base_specs(w, h, use_deflate, strip_data.len() as u32, if h > 0 { h } else { 1 }, icc, true);
    if let Some(e) = ifd0_specs.iter_mut().find(|t| t.tag == 278) {
        e.data = h.to_le_bytes().to_vec();
    }
    if let Some(e) = ifd0_specs.iter_mut().find(|t| t.tag == 273) {
        e.data = 0u32.to_le_bytes().to_vec();
    }

    let mut exif_ifd0 = Vec::new();
    let mut exif_sub = Vec::new();
    if exif.starts_with(b"Exif\x00\x00") {
        let (i0, sub) = parse_tiff_exif_tags(&exif[6..]);
        exif_ifd0 = i0;
        exif_sub = sub;
    }
    if !exif_ifd0.is_empty() || !exif_sub.is_empty() {
        exif_ifd0.retain(|t| t.tag != EXIF_ORIENTATION_TAG);
        exif_ifd0.push(short_exif_tag(EXIF_ORIENTATION_TAG, 1));
        ifd0_specs.extend(exif_ifd0);
    }

    let has_sub = !exif_sub.is_empty();
    let mut layout = build_tiff_ifd_layout(&ifd0_specs, &exif_sub, 8);
    let strip_off = layout.end_off;
    if let Some(e) = layout.ifd0_entries.iter_mut().find(|e| e.tag == 273) {
        e.value = (strip_off as u32).to_le_bytes();
    }

    let mut out = Vec::with_capacity(strip_off + strip_data.len());
    out.extend_from_slice(b"II\x2a\x00\x08\x00\x00\x00");
    append_tiff_ifds_and_blocks(&mut out, &layout, has_sub);
    debug_assert_eq!(out.len(), strip_off);
    out.extend_from_slice(&strip_data);
    Ok(out)
}

fn tiff_base_specs(
    w: u32,
    h: u32,
    use_deflate: bool,
    strip_byte_count: u32,
    rows_per_strip: u32,
    icc: &[u8],
    single_strip: bool,
) -> Vec<ExifTag> {
    let (so_typ, so_cnt, so_data) = if single_strip {
        (4u16, 1u32, 0u32.to_le_bytes().to_vec())
    } else {
        let n = (h + rows_per_strip - 1) / rows_per_strip;
        (4u16, n, vec![0u8; (n as usize) * 4])
    };
    let (bc_cnt, bc_data) = if single_strip {
        (1u32, strip_byte_count.to_le_bytes().to_vec())
    } else {
        let n = (h + rows_per_strip - 1) / rows_per_strip;
        (n, vec![0u8; (n as usize) * 4])
    };
    let mut specs = vec![
        long_exif_tag(256, w),
        long_exif_tag(257, h),
        shorts_exif_tag(258, &[16, 16, 16]),
        short_exif_tag(259, if use_deflate { 8 } else { 1 }),
        short_exif_tag(262, 2),
        ExifTag { tag: 273, typ: so_typ, count: so_cnt, data: so_data },
        short_exif_tag(277, 3),
        long_exif_tag(278, rows_per_strip),
        ExifTag { tag: 279, typ: 4, count: bc_cnt, data: bc_data },
        short_exif_tag(284, 1),
        shorts_exif_tag(339, &[1, 1, 1]),
    ];
    if !icc.is_empty() {
        specs.push(ExifTag { tag: 34675, typ: 7, count: icc.len() as u32, data: icc.to_vec() });
    }
    specs
}

pub fn build_tiff16(rgb: &RgbImage, compression: &str) -> Result<Vec<u8>, String> {
    let u16s: Vec<u16> = rgb.as_raw().iter().map(|&v| u8_to_u16(v)).collect();
    build_tiff16_impl(&u16s, rgb.width(), rgb.height(), compression, &[], &[])
}

pub fn build_tiff16_with_metadata(
    rgb: &RgbImage,
    compression: &str,
    exif: &[u8],
    icc: &[u8],
) -> Result<Vec<u8>, String> {
    let u16s: Vec<u16> = rgb.as_raw().iter().map(|&v| u8_to_u16(v)).collect();
    build_tiff16_impl(&u16s, rgb.width(), rgb.height(), compression, exif, icc)
}

pub fn build_tiff16_from_u16(
    pixels_u16: &[u16],
    w: u32,
    h: u32,
    compression: &str,
    exif: &[u8],
    icc: &[u8],
) -> Result<Vec<u8>, String> {
    build_tiff16_impl(pixels_u16, w, h, compression, exif, icc)
}

/// Stream horizontal bands directly into a multi-strip 16-bit TIFF on disk.
/// `fill_band(y0, y1, out_u16)` must fill `(y1 - y0) * w * 3` little-endian u16
/// values for rows `y0..y1` in global image coordinates. Peak RAM is one band.
pub fn write_tiff16_strips_atomic<F>(
    final_path: &Path,
    w: u32,
    h: u32,
    rows_per_strip: u32,
    compression: &str,
    exif: &[u8],
    icc: &[u8],
    mut fill_band: F,
) -> Result<u64, String>
where
    F: FnMut(u32, u32, &mut Vec<u16>) -> Result<(), String>,
{
    if w == 0 || h == 0 { return Err("empty image dimensions for TIFF".to_string()); }
    let rps = rows_per_strip.clamp(16, h).max(1);
    let use_deflate = !compression.eq_ignore_ascii_case("none");
    let dir = final_path.parent().filter(|p| !p.as_os_str().is_empty()).unwrap_or_else(|| Path::new("."));
    fs::create_dir_all(dir).map_err(|e| format!("Failed to create dir {}: {e}", dir.display()))?;
    let stem = final_path.file_stem().and_then(|s| s.to_str()).unwrap_or("export");
    let seq = TMP_COUNTER.fetch_add(1, Ordering::Relaxed);
    let tmp = dir.join(format!("{stem}.tmp-{}-{seq}.tif", std::process::id()));

    let res = (|| -> Result<u64, String> {
        let n_strips = (h + rps - 1) / rps;
        let mut ifd0_specs = tiff_base_specs(w, h, use_deflate, 0, rps, icc, false);
        debug_assert_eq!(ifd0_specs.iter().find(|t| t.tag == 273).map(|t| t.count).unwrap_or(0), n_strips);

        let mut exif_ifd0 = Vec::new();
        let mut exif_sub = Vec::new();
        if exif.starts_with(b"Exif\x00\x00") {
            let (i0, sub) = parse_tiff_exif_tags(&exif[6..]);
            exif_ifd0 = i0;
            exif_sub = sub;
        }
        if !exif_ifd0.is_empty() || !exif_sub.is_empty() {
            exif_ifd0.retain(|t| t.tag != EXIF_ORIENTATION_TAG);
            exif_ifd0.push(short_exif_tag(EXIF_ORIENTATION_TAG, 1));
            ifd0_specs.extend(exif_ifd0);
        }
        let has_sub = !exif_sub.is_empty();
        let layout = build_tiff_ifd_layout(&ifd0_specs, &exif_sub, 8);

        let mut so_array_off: Option<u64> = None;
        let mut bc_array_off: Option<u64> = None;
        // For count==1 (data fits in 4 bytes) the value is inline inside the IFD
        // entry at ifd0_off + 2 + idx*12 + 8; otherwise e.value is the array offset.
        for (idx, e) in layout.ifd0_entries.iter().enumerate() {
            if e.tag == 273 || e.tag == 279 {
                let off = if e.extra.is_empty() {
                    (layout.ifd0_off + 2 + idx * 12 + 8) as u64
                } else {
                    u32::from_le_bytes(e.value) as u64
                };
                if e.tag == 273 { so_array_off = Some(off); } else { bc_array_off = Some(off); }
            }
        }
        let so_pos = so_array_off.ok_or_else(|| "missing StripOffsets entry".to_string())?;
        let bc_pos = bc_array_off.ok_or_else(|| "missing StripByteCounts entry".to_string())?;

        let file = fs::File::create(&tmp).map_err(|e| format!("Failed to create temp TIFF: {e}"))?;
        let mut writer = std::io::BufWriter::new(file);
        let mut header_and_ifd = Vec::with_capacity(layout.end_off);
        header_and_ifd.extend_from_slice(b"II\x2a\x00\x08\x00\x00\x00");
        append_tiff_ifds_and_blocks(&mut header_and_ifd, &layout, has_sub);
        writer.write_all(&header_and_ifd).map_err(|e| format!("TIFF header write failed: {e}"))?;

        let mut offsets: Vec<u32> = Vec::with_capacity(n_strips as usize);
        let mut counts: Vec<u32> = Vec::with_capacity(n_strips as usize);
        let mut cur_off: u64 = layout.end_off as u64;
        let mut band_u16: Vec<u16> = Vec::with_capacity((rps as usize) * (w as usize) * 3);
        let mut raw_bytes: Vec<u8> = Vec::with_capacity(band_u16.capacity() * 2);

        let mut y0 = 0u32;
        while y0 < h {
            let y1 = (y0 + rps).min(h);
            fill_band(y0, y1, &mut band_u16)?;
            let expected_len = ((y1 - y0) as usize) * (w as usize) * 3;
            if band_u16.len() != expected_len {
                return Err(format!("band filler returned {} u16 values, expected {expected_len}", band_u16.len()));
            }
            raw_bytes.clear();
            raw_bytes.reserve(band_u16.len() * 2);
            for &v in &band_u16 {
                raw_bytes.extend_from_slice(&v.to_le_bytes());
            }
            if use_deflate {
                let mut enc = libflate::zlib::Encoder::new(Vec::new()).map_err(|e| format!("zlib init: {e}"))?;
                enc.write_all(&raw_bytes).map_err(|e| format!("zlib write: {e}"))?;
                let comp = enc.finish().into_result().map_err(|e| format!("zlib finish: {e}"))?;
                writer.write_all(&comp).map_err(|e| format!("strip write: {e}"))?;
                offsets.push(cur_off as u32);
                counts.push(comp.len() as u32);
                cur_off += comp.len() as u64;
            } else {
                writer.write_all(&raw_bytes).map_err(|e| format!("strip write: {e}"))?;
                offsets.push(cur_off as u32);
                counts.push(raw_bytes.len() as u32);
                cur_off += raw_bytes.len() as u64;
            }
            y0 = y1;
        }
        writer.flush().map_err(|e| format!("TIFF flush failed: {e}"))?;
        drop(writer);

        // Patch StripOffsets and StripByteCounts arrays in place.
        let mut f = fs::OpenOptions::new().read(true).write(true).open(&tmp)
            .map_err(|e| format!("reopen temp TIFF failed: {e}"))?;
        let mut arr_bytes = Vec::with_capacity(offsets.len() * 4);
        for &v in &offsets { arr_bytes.extend_from_slice(&v.to_le_bytes()); }
        f.seek(SeekFrom::Start(so_pos)).map_err(|e| e.to_string())?;
        f.write_all(&arr_bytes).map_err(|e| format!("patch StripOffsets failed: {e}"))?;
        arr_bytes.clear();
        for &v in &counts { arr_bytes.extend_from_slice(&v.to_le_bytes()); }
        f.seek(SeekFrom::Start(bc_pos)).map_err(|e| e.to_string())?;
        f.write_all(&arr_bytes).map_err(|e| format!("patch StripByteCounts failed: {e}"))?;
        f.sync_all().map_err(|e| format!("sync TIFF failed: {e}"))?;
        drop(f);

        fs::rename(&tmp, final_path).map_err(|e| format!("Atomic rename failed: {e}"))?;
        fs::metadata(final_path).map(|m| m.len()).map_err(|e| e.to_string())
    })();

    if res.is_err() { let _ = fs::remove_file(&tmp); }
    res
}

/// Parallel-band variant of `write_tiff16_strips_atomic`: renders and zlib-compresses
/// up to `max_in_flight` (clamped to 1..=4) bands concurrently via rayon, then writes
/// compressed strips strictly in band order so strip offsets/byte counts stay exact.
pub fn write_tiff16_strips_parallel<F>(
    final_path: &Path,
    w: u32,
    h: u32,
    rows_per_strip: u32,
    compression: &str,
    exif: &[u8],
    icc: &[u8],
    max_in_flight: usize,
    render_band: F,
) -> Result<u64, String>
where
    F: Fn(u32, u32) -> Result<Vec<u16>, String> + Sync,
{
    use rayon::prelude::*;
    if w == 0 || h == 0 { return Err("empty image dimensions for TIFF".to_string()); }
    let rps = rows_per_strip.clamp(16, h).max(1);
    let in_flight = max_in_flight.clamp(1, 4);
    let use_deflate = !compression.eq_ignore_ascii_case("none");
    let dir = final_path.parent().filter(|p| !p.as_os_str().is_empty()).unwrap_or_else(|| Path::new("."));
    fs::create_dir_all(dir).map_err(|e| format!("Failed to create dir {}: {e}", dir.display()))?;
    let stem = final_path.file_stem().and_then(|s| s.to_str()).unwrap_or("export");
    let seq = TMP_COUNTER.fetch_add(1, Ordering::Relaxed);
    let tmp = dir.join(format!("{stem}.tmp-{}-{seq}.tif", std::process::id()));

    let res = (|| -> Result<u64, String> {
        let n_strips = (h + rps - 1) / rps;
        let mut ifd0_specs = tiff_base_specs(w, h, use_deflate, 0, rps, icc, false);
        debug_assert_eq!(ifd0_specs.iter().find(|t| t.tag == 273).map(|t| t.count).unwrap_or(0), n_strips);

        let mut exif_ifd0 = Vec::new();
        let mut exif_sub = Vec::new();
        if exif.starts_with(b"Exif\x00\x00") {
            let (i0, sub) = parse_tiff_exif_tags(&exif[6..]);
            exif_ifd0 = i0;
            exif_sub = sub;
        }
        if !exif_ifd0.is_empty() || !exif_sub.is_empty() {
            exif_ifd0.retain(|t| t.tag != EXIF_ORIENTATION_TAG);
            exif_ifd0.push(short_exif_tag(EXIF_ORIENTATION_TAG, 1));
            ifd0_specs.extend(exif_ifd0);
        }
        let has_sub = !exif_sub.is_empty();
        let layout = build_tiff_ifd_layout(&ifd0_specs, &exif_sub, 8);

        let mut so_array_off: Option<u64> = None;
        let mut bc_array_off: Option<u64> = None;
        for (idx, e) in layout.ifd0_entries.iter().enumerate() {
            if e.tag == 273 || e.tag == 279 {
                let off = if e.extra.is_empty() { (layout.ifd0_off + 2 + idx * 12 + 8) as u64 } else { u32::from_le_bytes(e.value) as u64 };
                if e.tag == 273 { so_array_off = Some(off); } else { bc_array_off = Some(off); }
            }
        }
        let so_pos = so_array_off.ok_or_else(|| "missing StripOffsets entry".to_string())?;
        let bc_pos = bc_array_off.ok_or_else(|| "missing StripByteCounts entry".to_string())?;

        let file = fs::File::create(&tmp).map_err(|e| format!("Failed to create temp TIFF: {e}"))?;
        let mut writer = std::io::BufWriter::new(file);
        let mut header_and_ifd = Vec::with_capacity(layout.end_off);
        header_and_ifd.extend_from_slice(b"II\x2a\x00\x08\x00\x00\x00");
        append_tiff_ifds_and_blocks(&mut header_and_ifd, &layout, has_sub);
        writer.write_all(&header_and_ifd).map_err(|e| format!("TIFF header write failed: {e}"))?;

        let mut ranges: Vec<(u32, u32)> = Vec::with_capacity(n_strips as usize);
        let mut y0 = 0u32;
        while y0 < h { let y1 = (y0 + rps).min(h); ranges.push((y0, y1)); y0 = y1; }

        let mut offsets: Vec<u32> = Vec::with_capacity(n_strips as usize);
        let mut counts: Vec<u32> = Vec::with_capacity(n_strips as usize);
        let mut cur_off: u64 = layout.end_off as u64;

        for group in ranges.chunks(in_flight) {
            let encoded: Vec<Vec<u8>> = group.par_iter().map(|&(gy0, gy1)| -> Result<Vec<u8>, String> {
                let band_u16 = render_band(gy0, gy1)?;
                let expected_len = ((gy1 - gy0) as usize) * (w as usize) * 3;
                if band_u16.len() != expected_len {
                    return Err(format!("band returned {} u16 values, expected {expected_len}", band_u16.len()));
                }
                let mut raw_bytes = Vec::with_capacity(band_u16.len() * 2);
                for &v in &band_u16 { raw_bytes.extend_from_slice(&v.to_le_bytes()); }
                if use_deflate {
                    let mut enc = libflate::zlib::Encoder::new(Vec::new()).map_err(|e| format!("zlib init: {e}"))?;
                    enc.write_all(&raw_bytes).map_err(|e| format!("zlib write: {e}"))?;
                    enc.finish().into_result().map_err(|e| format!("zlib finish: {e}"))
                } else { Ok(raw_bytes) }
            }).collect::<Result<Vec<Vec<u8>>, String>>()?;
            for comp in encoded {
                writer.write_all(&comp).map_err(|e| format!("strip write: {e}"))?;
                offsets.push(cur_off as u32);
                counts.push(comp.len() as u32);
                cur_off += comp.len() as u64;
            }
        }
        writer.flush().map_err(|e| format!("TIFF flush failed: {e}"))?;
        drop(writer);

        let mut f = fs::OpenOptions::new().read(true).write(true).open(&tmp)
            .map_err(|e| format!("reopen temp TIFF failed: {e}"))?;
        let mut arr_bytes = Vec::with_capacity(offsets.len() * 4);
        for &v in &offsets { arr_bytes.extend_from_slice(&v.to_le_bytes()); }
        f.seek(SeekFrom::Start(so_pos)).map_err(|e| e.to_string())?;
        f.write_all(&arr_bytes).map_err(|e| format!("patch StripOffsets failed: {e}"))?;
        arr_bytes.clear();
        for &v in &counts { arr_bytes.extend_from_slice(&v.to_le_bytes()); }
        f.seek(SeekFrom::Start(bc_pos)).map_err(|e| e.to_string())?;
        f.write_all(&arr_bytes).map_err(|e| format!("patch StripByteCounts failed: {e}"))?;
        f.sync_all().map_err(|e| format!("sync TIFF failed: {e}"))?;
        drop(f);

        fs::rename(&tmp, final_path).map_err(|e| format!("Atomic rename failed: {e}"))?;
        fs::metadata(final_path).map(|m| m.len()).map_err(|e| e.to_string())
    })();

    if res.is_err() { let _ = fs::remove_file(&tmp); }
    res
}

// ── PNG 8-bit RGB encode ────────────────────────────────────────────────────

pub fn build_png(rgb: &RgbImage) -> Vec<u8> {
    let mut out = Vec::new();
    {
        let encoder = image::codecs::png::PngEncoder::new(&mut out);
        encoder
            .write_image(
                rgb.as_raw(),
                rgb.width(),
                rgb.height(),
                image::ExtendedColorType::Rgb8,
            )
            .expect("PNG encode of valid RgbImage buffer");
    }
    out
}

// ── atomic write ─────────────────────────────────────────────────────────────

static TMP_COUNTER: AtomicU64 = AtomicU64::new(0);

pub fn atomic_write(path: &Path, data: &[u8]) -> Result<(), String> {
    let dir = path.parent().filter(|p| !p.as_os_str().is_empty()).unwrap_or_else(|| Path::new("."));
    fs::create_dir_all(dir).map_err(|e| format!("Failed to create dir {}: {e}", dir.display()))?;
    let stem = path.file_stem().and_then(|s| s.to_str()).unwrap_or("export");
    let seq = TMP_COUNTER.fetch_add(1, Ordering::Relaxed);
    let tmp = dir.join(format!("{stem}.tmp-{}-{seq}.tmp", std::process::id()));

    let write_res = (|| -> Result<(), String> {
        let mut f = fs::File::create(&tmp)
            .map_err(|e| format!("Failed to create {}: {e}", tmp.display()))?;
        f.write_all(data).map_err(|e| format!("Failed to write {}: {e}", tmp.display()))?;
        f.sync_all().map_err(|e| format!("Failed to sync {}: {e}", tmp.display()))?;
        drop(f);
        fs::rename(&tmp, path)
            .map_err(|e| format!("Atomic rename failed ({}) -> ({}): {e}", tmp.display(), path.display()))?;
        Ok(())
    })();

    if write_res.is_err() {
        let _ = fs::remove_file(&tmp);
    }
    write_res
}

pub fn default_cache_dir() -> PathBuf {
    if let Ok(v) = std::env::var("HALOLAB_PORTRAIT_CACHE") {
        let t = v.trim();
        if !t.is_empty() {
            return PathBuf::from(t);
        }
    }
    if let Ok(local) = std::env::var("LOCALAPPDATA") {
        let t = local.trim();
        if !t.is_empty() {
            return PathBuf::from(t).join("HaloLabZ30Studio").join("portrait_cache");
        }
    }
    if cfg!(target_os = "macos") {
        if let Ok(home) = std::env::var("HOME") {
            let t = home.trim();
            if !t.is_empty() {
                return PathBuf::from(t)
                    .join("Library")
                    .join("Caches")
                    .join("HaloLabZ30Studio")
                    .join("portrait_cache");
            }
        }
    }
    std::env::temp_dir().join("halolab_portrait_cache")
}

pub fn default_models_dir() -> PathBuf {
    if let Ok(v) = std::env::var("HALOLAB_PORTRAIT_MODELS") {
        let t = v.trim();
        if !t.is_empty() {
            return PathBuf::from(t);
        }
    }
    if let Ok(exe) = std::env::current_exe() {
        if let Some(exe_dir) = exe.parent() {
            // macOS .app bundle: <App.app>/Contents/MacOS/halolab-portrait-engine -> Contents/Resources/models/portrait
            let bundle_models = exe_dir.join("..").join("Resources").join("models").join("portrait");
            if bundle_models.join("manifest.json").is_file() || bundle_models.is_dir() {
                return bundle_models;
            }
            // Portable bundle: <dist>\engines\portrait\halolab-portrait-engine.exe -> <dist>\models\portrait
            let dist_models = exe_dir.join("..").join("..").join("models").join("portrait");
            if dist_models.join("manifest.json").is_file() || dist_models.is_dir() {
                return dist_models;
            }
            let sibling_models = exe_dir.join("models").join("portrait");
            if sibling_models.join("manifest.json").is_file() || sibling_models.is_dir() {
                return sibling_models;
            }
        }
    }
    if cfg!(target_os = "macos") {
        if let Ok(home) = std::env::var("HOME") {
            let t = home.trim();
            if !t.is_empty() {
                let user_models = PathBuf::from(t)
                    .join("Library")
                    .join("Application Support")
                    .join("HaloLabZ30Studio")
                    .join("models")
                    .join("portrait");
                if user_models.join("manifest.json").is_file() || user_models.is_dir() {
                    return user_models;
                }
            }
        }
    }
    let dev_models = PathBuf::from(r"E:\HaloLabModels\portrait");
    if dev_models.is_dir() {
        return dev_models;
    }
    if cfg!(target_os = "macos") {
        if let Ok(home) = std::env::var("HOME") {
            let t = home.trim();
            if !t.is_empty() {
                return PathBuf::from(t)
                    .join("Library")
                    .join("Application Support")
                    .join("HaloLabZ30Studio")
                    .join("models")
                    .join("portrait");
            }
        }
    }
    if let Ok(exe) = std::env::current_exe() {
        if let Some(exe_dir) = exe.parent() {
            return exe_dir.join("..").join("..").join("models").join("portrait");
        }
    }
    PathBuf::from("models").join("portrait")
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample_image(w: u32, h: u32) -> RgbImage {
        let mut img = RgbImage::new(w, h);
        let mut state = 0x12345678u32;
        for y in 0..h {
            for x in 0..w {
                state ^= state << 13;
                state ^= state >> 17;
                state ^= state << 5;
                let r = ((state & 0xFF) as u8).wrapping_add((x * 3) as u8);
                let g = (((state >> 8) & 0xFF) as u8).wrapping_add((y * 5) as u8);
                let b = ((state >> 16) as u8) ^ (x as u8);
                img.put_pixel(x, y, image::Rgb([r, g, b]));
            }
        }
        img
    }

    fn temp_dir(tag: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!(
            "halolab-imageio-test-{tag}-{}-{}",
            std::process::id(),
            TMP_COUNTER.fetch_add(1, Ordering::Relaxed)
        ));
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn parallel_tiff_strips_match_serial_bytes_and_roundtrip() {
        let (w, h) = (256u32, 500u32);
        let raw: Vec<u16> = (0..w * h * 3).map(|i| (i % 65535) as u16).collect();
        let dir = std::env::temp_dir().join(format!("halolab_par_tiff_{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let p1 = dir.join("serial.tif");
        let p2 = dir.join("parallel.tif");
        write_tiff16_strips_atomic(&p1, w, h, 64, "deflate", &[], &[], |y0, y1, out| {
            let s = (y0 as usize) * w as usize * 3;
            let e = (y1 as usize) * w as usize * 3;
            out.clear(); out.extend_from_slice(&raw[s..e]); Ok(())
        }).unwrap();
        write_tiff16_strips_parallel(&p2, w, h, 64, "deflate", &[], &[], 4, |y0, y1| {
            let s = (y0 as usize) * w as usize * 3;
            let e = (y1 as usize) * w as usize * 3;
            Ok(raw[s..e].to_vec())
        }).unwrap();
        assert_eq!(std::fs::read(&p1).unwrap(), std::fs::read(&p2).unwrap());
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn tiff16_none_and_deflate_roundtrip() {
        let img = sample_image(37, 21);
        for comp in ["none", "deflate"] {
            let bytes = build_tiff16(&img, comp).unwrap();
            assert_eq!(&bytes[0..2], b"II");
            let decoded = image::load_from_memory_with_format(&bytes, image::ImageFormat::Tiff).unwrap();
            assert_eq!((decoded.width(), decoded.height()), (37, 21));
            assert!(
                matches!(decoded.color(), ColorType::Rgb16),
                "expected 16-bit color type for {comp}, got {:?}",
                decoded.color()
            );
            let rgb16 = decoded.to_rgb16();
            let p0 = rgb16.get_pixel(0, 0);
            assert_eq!(p0[0], (img.get_pixel(0, 0)[0] as u16) * 257);
        }
    }

    #[test]
    fn tiff16_icc_metadata_tag_readable() {
        let img = sample_image(8, 5);
        let icc = b"fake-icc-profile-payload-for-tag-34675".to_vec();
        let bytes = build_tiff16_with_metadata(&img, "deflate", &[], &icc).unwrap();
        assert_eq!(tiff_icc_profile(&bytes), icc);
        let decoded = image::load_from_memory(&bytes).unwrap();
        assert_eq!((decoded.width(), decoded.height()), (8, 5));
    }

    #[test]
    fn jpeg_quality_20_vs_95_size_difference() {
        let img = sample_image(128, 128);
        let dir = temp_dir("jpeg-quality");
        let low = build_jpeg(&img, 20, &[], &[], &dir).unwrap();
        let high = build_jpeg(&img, 95, &[], &[], &dir).unwrap();
        assert!(high.len() > low.len(), "q95 ({}) should exceed q20 ({})", high.len(), low.len());
        let decoded = image::load_from_memory(&low).unwrap();
        assert_eq!((decoded.width(), decoded.height()), (128, 128));
        fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn multi_chunk_icc_roundtrip_and_exif_injection() {
        let img = sample_image(16, 12);
        let icc: Vec<u8> = (0..(MAX_ICC_CHUNK_DATA * 2 + 1234)).map(|i| (i % 251) as u8).collect();
        let mut exif = b"Exif\x00\x00".to_vec();
        exif.extend_from_slice(b"II\x2a\x00\x08\x00\x00\x00");
        exif.extend_from_slice(&1u16.to_le_bytes());
        exif.extend_from_slice(&EXIF_ORIENTATION_TAG.to_le_bytes());
        exif.extend_from_slice(&3u16.to_le_bytes());
        exif.extend_from_slice(&1u32.to_le_bytes());
        exif.extend_from_slice(&1u16.to_le_bytes());
        exif.extend_from_slice(&[0, 0]);
        exif.extend_from_slice(&0u32.to_le_bytes());

        let dir = temp_dir("icc-roundtrip");
        let jpeg = build_jpeg(&img, 90, &exif, &icc, &dir).unwrap();
        let parsed = parse_jpeg_metadata(&jpeg);
        assert_eq!(parsed.exif, exif);
        assert_eq!(parsed.icc, icc, "reassembled ICC must match original raw ICC");

        // Write to disk and verify import_image / metadata_for_path extract raw ICC.
        let path = dir.join("meta.jpg");
        fs::write(&path, &jpeg).unwrap();
        let (exif_for_export, icc_for_export) = metadata_for_path(&path);
        assert_eq!(exif_for_export, exif);
        assert_eq!(icc_for_export, icc);
        let (_rgb, src) = import_image(&path).unwrap();
        assert_eq!(src.icc_profile, icc);
        fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn png_decode_does_not_panic() {
        let img = sample_image(33, 19);
        let png = build_png(&img);
        let decoded = decode_png(&png).expect("PNG roundtrip decode");
        assert_eq!(decoded, img);
        assert!(decode_png(&png[..png.len() / 2]).is_none());
        assert!(decode_png(b"not a png").is_none());
        let dir = temp_dir("png-import");
        let p = dir.join("a.png");
        fs::write(&p, &png).unwrap();
        let (imported, src) = import_image(&p).unwrap();
        assert_eq!(imported, img);
        assert_eq!(src.bit_depth, 8);
        fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn orientation_6_swaps_dimensions_and_resets_tag() {
        let mut raw = RgbImage::new(4, 7);
        for y in 0..7 {
            for x in 0..4 {
                raw.put_pixel(x, y, image::Rgb([(x * 40) as u8, (y * 30) as u8, 0]));
            }
        }
        let rotated = apply_orientation(raw.clone(), 6);
        assert_eq!((rotated.width(), rotated.height()), (7, 4));

        // Build JPEG with EXIF orientation = 6, import, verify dimensions and patched EXIF.
        let dir = temp_dir("orientation6");
        let mut exif = b"Exif\x00\x00".to_vec();
        exif.extend_from_slice(b"II\x2a\x00\x08\x00\x00\x00");
        exif.extend_from_slice(&1u16.to_le_bytes());
        exif.extend_from_slice(&EXIF_ORIENTATION_TAG.to_le_bytes());
        exif.extend_from_slice(&3u16.to_le_bytes());
        exif.extend_from_slice(&1u32.to_le_bytes());
        exif.extend_from_slice(&6u16.to_le_bytes());
        exif.extend_from_slice(&[0, 0]);
        exif.extend_from_slice(&0u32.to_le_bytes());
        let jpeg = build_jpeg(&raw, 100, &exif, &[], &dir).unwrap();
        let path = dir.join("orient6.jpg");
        fs::write(&path, &jpeg).unwrap();
        let (rgb, src) = import_image(&path).unwrap();
        assert_eq!((src.width, src.height), (7, 4));
        assert_eq!((rgb.width(), rgb.height()), (7, 4));
        assert_eq!(src.exif_orientation, 6);
        assert_eq!(exif_orientation(&src.exif_app1), 1);
        assert_eq!(src.exif_app1.len(), exif.len());
        fs::remove_dir_all(&dir).ok();
    }

    /// Build a little-endian APP1 EXIF payload with IFD0 Make/Model/DateTime
    /// (plus Orientation=6 to verify reset) and SubIFD FNumber=28/10, ISO=200.
    fn sample_exif_app1() -> Vec<u8> {
        // TIFF-relative offsets: IFD0 @ 8 (5 entries -> ends at 74),
        // SubIFD @ 74 (2 entries -> ends at 104), external data from 104.
        let make = b"Nikon\0";
        let model = b"Nikon Z30\0";
        let datetime = b"2025:06:07 08:09:10\0";
        let sub_off = 8 + 2 + 5 * 12 + 4;
        let make_off = sub_off + 2 + 2 * 12 + 4;
        let model_off = make_off + make.len();
        let dt_off = model_off + model.len();
        let rat_off = (dt_off + datetime.len() + 1) & !1;

        let mut t = Vec::new();
        t.extend_from_slice(b"II\x2a\x00\x08\x00\x00\x00");
        push_u16_le(&mut t, 5);
        push_ifd_entry_le(&mut t, 0x010F, 2, make.len() as u32, (make_off as u32).to_le_bytes());
        push_ifd_entry_le(&mut t, 0x0110, 2, model.len() as u32, (model_off as u32).to_le_bytes());
        push_ifd_entry_le(&mut t, 0x0112, 3, 1, short_value_le(6));
        push_ifd_entry_le(&mut t, 0x0132, 2, datetime.len() as u32, (dt_off as u32).to_le_bytes());
        push_ifd_entry_le(&mut t, 34665, 4, 1, (sub_off as u32).to_le_bytes());
        push_u32_le(&mut t, 0);

        push_u16_le(&mut t, 2);
        push_ifd_entry_le(&mut t, 0x829D, 5, 1, (rat_off as u32).to_le_bytes());
        push_ifd_entry_le(&mut t, 0x8827, 3, 1, short_value_le(200));
        push_u32_le(&mut t, 0);

        t.extend_from_slice(make);
        t.extend_from_slice(model);
        t.extend_from_slice(datetime);
        while t.len() < rat_off {
            t.push(0);
        }
        push_u32_le(&mut t, 28);
        push_u32_le(&mut t, 10);
        let mut exif = b"Exif\x00\x00".to_vec();
        exif.extend_from_slice(&t);
        exif
    }

    fn find_ifd_entry(tiff: &[u8], ifd_off: usize, wanted: u16) -> Option<(u16, u32, Vec<u8>)> {
        let little = match tiff.get(0..2)? {
            b"II" => true,
            b"MM" => false,
            _ => return None,
        };
        let count = read_u16_endian(tiff, ifd_off, little)? as usize;
        for idx in 0..count {
            let off = ifd_off + 2 + idx * 12;
            let tag = read_u16_endian(tiff, off, little)?;
            if tag == wanted {
                let typ = read_u16_endian(tiff, off + 2, little)?;
                let cnt = read_u32_endian(tiff, off + 4, little)?;
                let unit = exif_type_size(typ)?;
                let total = (cnt as usize).checked_mul(unit)?;
                let bytes = if total <= 4 {
                    tiff.get(off + 8..off + 8 + total)?.to_vec()
                } else {
                    let p = read_u32_endian(tiff, off + 8, little)? as usize;
                    tiff.get(p..p.checked_add(total)?)?.to_vec()
                };
                return Some((typ, cnt, bytes));
            }
        }
        None
    }

    #[test]
    fn tiff16_writes_exif_and_icc_tags_with_orientation_one() {
        let img = sample_image(19, 11);
        let exif = sample_exif_app1();
        let icc: Vec<u8> = (0..70000).map(|i| (i % 253) as u8).collect();
        for comp in ["none", "deflate"] {
            let tiff = build_tiff16_with_metadata(&img, comp, &exif, &icc).unwrap();
            assert_eq!(tiff_icc_profile(&tiff), icc);
            let (typ, _, orient) = find_ifd_entry(&tiff, 8, EXIF_ORIENTATION_TAG).unwrap();
            assert_eq!(typ, 3);
            assert_eq!(u16::from_le_bytes([orient[0], orient[1]]), 1);

            let make = find_ifd_entry(&tiff, 8, 0x010F).unwrap();
            assert_eq!(make.0, 2);
            assert_eq!(make.2, b"Nikon\0");
            assert_eq!(find_ifd_entry(&tiff, 8, 0x0110).unwrap().2, b"Nikon Z30\0");
            assert_eq!(find_ifd_entry(&tiff, 8, 0x0132).unwrap().2, b"2025:06:07 08:09:10\0");

            let (_, _, sub_ptr) = find_ifd_entry(&tiff, 8, 34665).unwrap();
            let sub_off = u32::from_le_bytes([sub_ptr[0], sub_ptr[1], sub_ptr[2], sub_ptr[3]]) as usize;
            let fnum = find_ifd_entry(&tiff, sub_off, 0x829D).unwrap();
            assert_eq!((fnum.0, fnum.1), (5, 1));
            assert_eq!(
                &fnum.2,
                &[28u32.to_le_bytes(), 10u32.to_le_bytes()].concat()
            );
            let iso = find_ifd_entry(&tiff, sub_off, 0x8827).unwrap();
            assert_eq!(u16::from_le_bytes([iso.2[0], iso.2[1]]), 200);
            assert_eq!(read_u32_endian(&tiff, sub_off + 2 + 12 * 2, true), Some(0));

            let decoded = image::load_from_memory_with_format(&tiff, image::ImageFormat::Tiff).unwrap();
            assert_eq!((decoded.width(), decoded.height()), (19, 11));
            assert_eq!(decoded.color(), ColorType::Rgb16);
        }
    }

    #[test]
    fn tiff_source_exif_roundtrips_through_jpeg_app1() {
        let img = sample_image(12, 9);
        let exif = sample_exif_app1();
        let icc: Vec<u8> = (0..(MAX_ICC_CHUNK_DATA + 77)).map(|i| (i % 239) as u8).collect();
        let tiff = build_tiff16_with_metadata(&img, "deflate", &exif, &icc).unwrap();
        let dir = temp_dir("tiff-exif-src");
        let tiff_path = dir.join("src_exif.tiff");
        fs::write(&tiff_path, &tiff).unwrap();

        let (app1, got_icc) = metadata_for_path(&tiff_path);
        assert!(app1.starts_with(b"Exif\x00\x00"));
        assert_eq!(exif_orientation(&app1), 1);
        assert_eq!(got_icc, icc);

        // Roundtrip TIFF -> APP1 -> TIFF again (exercises APP1 as input to TIFF export).
        let tiff2 = build_tiff16_with_metadata(&img, "none", &app1, &icc).unwrap();
        assert_eq!(tiff_icc_profile(&tiff2), icc);
        assert_eq!(find_ifd_entry(&tiff2, 8, 0x010F).unwrap().2, b"Nikon\0");
        assert_eq!(exif_orientation(&exif_app1_from_tiff(&tiff2)), 1);

        let jpeg = build_jpeg(&img, 92, &app1, &got_icc, &dir).unwrap();
        let parsed = parse_jpeg_metadata(&jpeg);
        assert_eq!(parsed.exif, app1);
        assert_eq!(parsed.icc, icc);
        let jpg_path = dir.join("from_tiff.jpg");
        fs::write(&jpg_path, &jpeg).unwrap();
        let (rt_exif, rt_icc) = metadata_for_path(&jpg_path);
        assert_eq!(rt_exif, app1);
        assert_eq!(rt_icc, icc);
        fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn big_endian_tiff_exif_parses_without_panic_on_truncation() {
        // Minimal MM TIFF: IFD0 with Orientation=4 and Make="MM" (inline).
        let mut mm = b"MM\x00\x2a\x00\x00\x00\x08".to_vec();
        mm.extend_from_slice(&2u16.to_be_bytes());
        mm.extend_from_slice(&0x0112u16.to_be_bytes());
        mm.extend_from_slice(&3u16.to_be_bytes());
        mm.extend_from_slice(&1u32.to_be_bytes());
        mm.extend_from_slice(&[0, 4, 0, 0]);
        mm.extend_from_slice(&0x010Fu16.to_be_bytes());
        mm.extend_from_slice(&2u16.to_be_bytes());
        mm.extend_from_slice(&3u32.to_be_bytes());
        mm.extend_from_slice(b"MM\0\0");
        mm.extend_from_slice(&0u32.to_be_bytes());
        let (ifd0, sub) = parse_tiff_exif_tags(&mm);
        assert!(sub.is_empty());
        assert_eq!(ifd0.len(), 1);
        assert_eq!(ifd0[0].data, b"MM\0");
        let app1 = exif_app1_from_tiff(&mm);
        assert_eq!(exif_orientation(&app1), 1);

        for cut in 0..mm.len() {
            let _ = parse_tiff_exif_tags(&mm[..cut]);
            let _ = exif_app1_from_tiff(&mm[..cut]);
        }
    }
}
