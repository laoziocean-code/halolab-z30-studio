//! Zero-dependency pure-Rust EXIF / TIFF / Nikon NEF metadata parser.
//! Extracts shooting parameters, timestamps, exposure bias (for HDR bracketing),
//! orientation, and best-effort Nikon MakerNote AF focus-point coordinates.

#[derive(Debug, Clone, Default, PartialEq)]
pub struct ExifMetadata {
    pub make: Option<String>,
    pub model: Option<String>,
    pub datetime_original: Option<String>,
    pub width: Option<u32>,
    pub height: Option<u32>,
    pub orientation: Option<u16>,
    pub aperture_f: Option<f32>,
    pub exposure_time_s: Option<f32>,
    pub iso: Option<u32>,
    pub focal_length_mm: Option<f32>,
    pub focal_length_35mm: Option<u32>,
    pub exposure_bias_ev: Option<f32>,
    /// Normalized AF focus-point coordinates in [0.0, 1.0] (best-effort Nikon AFInfo2).
    pub af_x: Option<f32>,
    pub af_y: Option<f32>,
    pub af_source: Option<String>,
}

impl ExifMetadata {
    pub fn to_json(&self) -> String {
        fn opt_str(v: &Option<String>) -> String {
            match v {
                Some(s) => format!("\"{}\"", escape_json(s)),
                None => "null".to_string(),
            }
        }
        fn opt_f32(v: Option<f32>) -> String {
            match v {
                Some(x) if x.is_finite() => format!("{x:.5}"),
                _ => "null".to_string(),
            }
        }
        fn opt_u32(v: Option<u32>) -> String {
            match v {
                Some(x) => x.to_string(),
                None => "null".to_string(),
            }
        }
        format!(
            "{{\"make\":{},\"model\":{},\"datetime\":{},\"width\":{},\"height\":{},\"orientation\":{},\"aperture\":{},\"shutter_s\":{},\"iso\":{},\"focal_mm\":{},\"focal_35mm\":{},\"ev_bias\":{},\"af_x\":{},\"af_y\":{},\"af_source\":{}}}",
            opt_str(&self.make),
            opt_str(&self.model),
            opt_str(&self.datetime_original),
            opt_u32(self.width),
            opt_u32(self.height),
            opt_u32(self.orientation.map(|o| o as u32)),
            opt_f32(self.aperture_f),
            opt_f32(self.exposure_time_s),
            opt_u32(self.iso),
            opt_f32(self.focal_length_mm),
            opt_u32(self.focal_length_35mm),
            opt_f32(self.exposure_bias_ev),
            opt_f32(self.af_x),
            opt_f32(self.af_y),
            opt_str(&self.af_source),
        )
    }
}

fn escape_json(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for ch in s.chars() {
        match ch {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c if (c as u32) < 0x20 => {}
            c => out.push(c),
        }
    }
    out
}

fn ru16(b: &[u8], off: usize, le: bool) -> Option<u16> {
    let s = b.get(off..off + 2)?;
    Some(if le {
        u16::from_le_bytes([s[0], s[1]])
    } else {
        u16::from_be_bytes([s[0], s[1]])
    })
}

fn ru32(b: &[u8], off: usize, le: bool) -> Option<u32> {
    let s = b.get(off..off + 4)?;
    Some(if le {
        u32::from_le_bytes([s[0], s[1], s[2], s[3]])
    } else {
        u32::from_be_bytes([s[0], s[1], s[2], s[3]])
    })
}

fn ri32(b: &[u8], off: usize, le: bool) -> Option<i32> {
    ru32(b, off, le).map(|v| v as i32)
}

fn read_u_scalar(tiff: &[u8], entry: usize, le: bool) -> Option<u32> {
    let ty = ru16(tiff, entry + 2, le)?;
    let cnt = ru32(tiff, entry + 4, le)?;
    if cnt == 0 {
        return None;
    }
    match ty {
        1 => tiff.get(entry + 8).map(|&v| v as u32),
        3 => ru16(tiff, entry + 8, le).map(|v| v as u32),
        4 => ru32(tiff, entry + 8, le),
        _ => ru32(tiff, entry + 8, le),
    }
}

fn read_rational_u(tiff: &[u8], entry: usize, le: bool) -> Option<f32> {
    let ty = ru16(tiff, entry + 2, le)?;
    if ty != 5 {
        return read_u_scalar(tiff, entry, le).map(|v| v as f32);
    }
    let off = ru32(tiff, entry + 8, le)? as usize;
    let num = ru32(tiff, off, le)?;
    let den = ru32(tiff, off + 4, le)?;
    if den == 0 {
        return None;
    }
    Some(num as f32 / den as f32)
}

fn read_rational_s(tiff: &[u8], entry: usize, le: bool) -> Option<f32> {
    let ty = ru16(tiff, entry + 2, le)?;
    if ty == 10 {
        let off = ru32(tiff, entry + 8, le)? as usize;
        let num = ri32(tiff, off, le)?;
        let den = ri32(tiff, off + 4, le)?;
        if den == 0 {
            return None;
        }
        return Some(num as f32 / den as f32);
    }
    read_rational_u(tiff, entry, le)
}

fn read_ascii(tiff: &[u8], entry: usize, le: bool) -> Option<String> {
    let ty = ru16(tiff, entry + 2, le)?;
    if ty != 2 {
        return None;
    }
    let cnt = ru32(tiff, entry + 4, le)? as usize;
    if cnt == 0 || cnt > 256 {
        return None;
    }
    let raw = if cnt <= 4 {
        tiff.get(entry + 8..entry + 8 + cnt)?
    } else {
        let off = ru32(tiff, entry + 8, le)? as usize;
        tiff.get(off..off.checked_add(cnt)?)?
    };
    let trimmed = raw
        .split(|&c| c == 0)
        .next()
        .unwrap_or(&[]);
    let s = String::from_utf8_lossy(trimmed).trim().to_string();
    if s.is_empty() { None } else { Some(s) }
}

fn find_exif_tiff_slice(bytes: &[u8]) -> Option<&[u8]> {
    if bytes.len() < 8 {
        return None;
    }
    // Direct TIFF / Nikon NEF
    if &bytes[0..4] == b"II*\0" || &bytes[0..4] == b"MM\0*" {
        return Some(bytes);
    }
    // JPEG: scan APP1 Exif\0\0 segment
    if bytes.starts_with(&[0xFF, 0xD8]) {
        let mut pos = 2usize;
        while pos + 4 <= bytes.len() {
            if bytes[pos] != 0xFF {
                break;
            }
            let marker = bytes[pos + 1];
            if marker == 0xD9 || marker == 0xDA {
                break;
            }
            if marker == 0xFF {
                pos += 1;
                continue;
            }
            let seg_len = u16::from_be_bytes([bytes[pos + 2], bytes[pos + 3]]) as usize;
            if seg_len < 2 || pos + 2 + seg_len > bytes.len() {
                break;
            }
            if marker == 0xE1 && seg_len >= 14 {
                let payload = &bytes[pos + 4..pos + 2 + seg_len];
                if payload.starts_with(b"Exif\0\0") {
                    let tiff = &payload[6..];
                    if tiff.len() >= 8
                        && (&tiff[0..4] == b"II*\0" || &tiff[0..4] == b"MM\0*")
                    {
                        return Some(tiff);
                    }
                }
            }
            pos += 2 + seg_len;
        }
    }
    None
}

/// Best-effort Nikon MakerNote AFInfo2 (tag `0x00B7`) parser for Z-series / DSLRs.
/// Returns normalized `(x, y)` in `0..=1` if header layout matches documented AFInfo2 v0100/v0300.
fn parse_nikon_makernote(tiff: &[u8], mn_off: usize, mn_len: usize, meta: &mut ExifMetadata) {
    let end = match mn_off.checked_add(mn_len) {
        Some(e) if e <= tiff.len() => e,
        _ => return,
    };
    let mn = &tiff[mn_off..end];
    // Nikon type 3 MakerNote starts with "Nikon\0\x02\x10\0\0" (10 bytes) followed by embedded TIFF header.
    if mn.len() < 26 || !mn.starts_with(b"Nikon\0") {
        return;
    }
    let sub_tiff = &mn[10..];
    if sub_tiff.len() < 8 {
        return;
    }
    let le = match &sub_tiff[0..4] {
        b"II*\0" => true,
        b"MM\0*" => false,
        _ => return,
    };
    let Some(ifd0) = ru32(sub_tiff, 4, le).map(|v| v as usize) else { return };
    if ifd0 + 2 > sub_tiff.len() {
        return;
    }
    let Some(count) = ru16(sub_tiff, ifd0, le).map(|v| v as usize) else { return };
    for i in 0..count {
        let e = ifd0 + 2 + i * 12;
        if e + 12 > sub_tiff.len() {
            break;
        }
        let Some(tag) = ru16(sub_tiff, e, le) else { break };
        if tag == 0x00B7 {
            let cnt = ru32(sub_tiff, e + 4, le).unwrap_or(0) as usize;
            let off = ru32(sub_tiff, e + 8, le).unwrap_or(0) as usize;
            if cnt >= 24 && off.checked_add(cnt).map(|x| x <= sub_tiff.len()).unwrap_or(false) {
                let af = &sub_tiff[off..off + cnt];
                // AFInfo2 header version ASCII bytes (e.g., "0100", "0101", "0300")
                if af.starts_with(b"01") || af.starts_with(b"03") {
                    // For v0100/v0101: AFImageWidth/Height at 16..20, AFAreaX/YPosition at 20..24
                    if af.len() >= 24 && af.starts_with(b"01") {
                        if let (Some(img_w), Some(img_h), Some(ax), Some(ay)) = (
                            ru16(af, 16, le),
                            ru16(af, 18, le),
                            ru16(af, 20, le),
                            ru16(af, 22, le),
                        ) {
                            if img_w >= 100 && img_h >= 100 && ax <= img_w && ay <= img_h {
                                meta.af_x = Some(ax as f32 / img_w as f32);
                                meta.af_y = Some(ay as f32 / img_h as f32);
                                meta.af_source = Some("Nikon AFInfo2".to_string());
                            }
                        }
                    } else if af.len() >= 30 && af.starts_with(b"03") {
                        // Mirrorless Z-series AFInfo2 v0300 uses u16 pairs near offsets 20..28 (best-effort bounds check)
                        if let (Some(img_w), Some(img_h), Some(ax), Some(ay)) = (
                            ru16(af, 20, le),
                            ru16(af, 22, le),
                            ru16(af, 24, le),
                            ru16(af, 26, le),
                        ) {
                            if img_w >= 640 && img_h >= 480 && ax <= img_w && ay <= img_h && (ax > 0 || ay > 0) {
                                meta.af_x = Some(ax as f32 / img_w as f32);
                                meta.af_y = Some(ay as f32 / img_h as f32);
                                meta.af_source = Some("Nikon Z AFInfo2".to_string());
                            }
                        }
                    }
                }
            }
            break;
        }
    }
}

fn parse_exif_subifd(tiff: &[u8], off: usize, le: bool, meta: &mut ExifMetadata) {
    let Some(count) = ru16(tiff, off, le).map(|v| v as usize) else { return };
    for i in 0..count {
        let e = off + 2 + i * 12;
        if e + 12 > tiff.len() {
            break;
        }
        let Some(tag) = ru16(tiff, e, le) else { break };
        match tag {
            0x829A => {
                if meta.exposure_time_s.is_none() {
                    meta.exposure_time_s = read_rational_u(tiff, e, le).filter(|&v| v > 0.0);
                }
            }
            0x829D => {
                if meta.aperture_f.is_none() {
                    meta.aperture_f = read_rational_u(tiff, e, le).filter(|&v| v > 0.0);
                }
            }
            0x8827 => {
                if meta.iso.is_none() {
                    meta.iso = read_u_scalar(tiff, e, le).filter(|&v| v > 0 && v < 10_000_000);
                }
            }
            0x9003 => {
                if meta.datetime_original.is_none() {
                    meta.datetime_original = read_ascii(tiff, e, le);
                }
            }
            0x9204 => {
                if meta.exposure_bias_ev.is_none() {
                    meta.exposure_bias_ev = read_rational_s(tiff, e, le).filter(|v| v.abs() <= 20.0);
                }
            }
            0x920A => {
                if meta.focal_length_mm.is_none() {
                    meta.focal_length_mm = read_rational_u(tiff, e, le).filter(|&v| v > 0.0);
                }
            }
            0xA002 => {
                let w = read_u_scalar(tiff, e, le).unwrap_or(0);
                if w > meta.width.unwrap_or(0) {
                    meta.width = Some(w);
                }
            }
            0xA003 => {
                let h = read_u_scalar(tiff, e, le).unwrap_or(0);
                if h > meta.height.unwrap_or(0) {
                    meta.height = Some(h);
                }
            }
            0xA405 => {
                if meta.focal_length_35mm.is_none() {
                    meta.focal_length_35mm = read_u_scalar(tiff, e, le).filter(|&v| v > 0);
                }
            }
            0x927C => {
                let cnt = ru32(tiff, e + 4, le).unwrap_or(0) as usize;
                let mn_off = ru32(tiff, e + 8, le).unwrap_or(0) as usize;
                if cnt >= 26 && meta.af_x.is_none() {
                    parse_nikon_makernote(tiff, mn_off, cnt, meta);
                }
            }
            _ => {}
        }
    }
}

fn parse_ifd0(tiff: &[u8], off: usize, le: bool, meta: &mut ExifMetadata, depth: u8) {
    if depth > 2 || off + 2 > tiff.len() {
        return;
    }
    let Some(count) = ru16(tiff, off, le).map(|v| v as usize) else { return };
    for i in 0..count {
        let e = off + 2 + i * 12;
        if e + 12 > tiff.len() {
            break;
        }
        let Some(tag) = ru16(tiff, e, le) else { break };
        match tag {
            0x0100 => {
                let w = read_u_scalar(tiff, e, le).unwrap_or(0);
                if w > meta.width.unwrap_or(0) {
                    meta.width = Some(w);
                }
            }
            0x0101 => {
                let h = read_u_scalar(tiff, e, le).unwrap_or(0);
                if h > meta.height.unwrap_or(0) {
                    meta.height = Some(h);
                }
            }
            0x010F => {
                if meta.make.is_none() {
                    meta.make = read_ascii(tiff, e, le);
                }
            }
            0x0110 => {
                if meta.model.is_none() {
                    meta.model = read_ascii(tiff, e, le);
                }
            }
            0x0112 => {
                if meta.orientation.is_none() {
                    meta.orientation = read_u_scalar(tiff, e, le).map(|v| v as u16);
                }
            }
            0x0132 => {
                if meta.datetime_original.is_none() {
                    meta.datetime_original = read_ascii(tiff, e, le);
                }
            }
            0x014A => {
                // Scan SubIFDs so Nikon NEF reports full RAW dimensions (e.g. 5600x3728) instead of 160x120 thumbnail.
                let ty = ru16(tiff, e + 2, le).unwrap_or(0);
                let cnt = ru32(tiff, e + 4, le).unwrap_or(0) as usize;
                if (ty == 4 || ty == 13) && cnt > 0 && cnt <= 16 {
                    if cnt == 1 {
                        if let Some(sub) = ru32(tiff, e + 8, le).map(|v| v as usize) {
                            parse_ifd0(tiff, sub, le, meta, depth + 1);
                        }
                    } else if let Some(arr_off) = ru32(tiff, e + 8, le).map(|v| v as usize) {
                        for k in 0..cnt {
                            if let Some(sub) = ru32(tiff, arr_off + k * 4, le).map(|v| v as usize) {
                                parse_ifd0(tiff, sub, le, meta, depth + 1);
                            }
                        }
                    }
                }
            }
            0x8769 => {
                if let Some(sub) = ru32(tiff, e + 8, le).map(|v| v as usize) {
                    parse_exif_subifd(tiff, sub, le, meta);
                }
            }
            _ => {}
        }
    }
}

/// Parses EXIF metadata from raw JPEG or TIFF/NEF bytes. Never panics on malformed files.
pub fn parse_exif_metadata(bytes: &[u8]) -> ExifMetadata {
    let mut meta = ExifMetadata::default();
    let Some(tiff) = find_exif_tiff_slice(bytes) else {
        return meta;
    };
    let le = match &tiff[0..4] {
        b"II*\0" => true,
        b"MM\0*" => false,
        _ => return meta,
    };
    if let Some(ifd0) = ru32(tiff, 4, le).map(|v| v as usize) {
        parse_ifd0(tiff, ifd0, le, &mut meta, 0);
    }
    meta
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_synthetic_jpeg_app1_exif() {
        let mut tiff = Vec::new();
        tiff.extend_from_slice(b"II*\0");
        tiff.extend_from_slice(&8u32.to_le_bytes()); // IFD0 @ 8
        tiff.extend_from_slice(&2u16.to_le_bytes()); // 2 entries: Model + ExifIFD
        // Model (0x0110) -> offset 38
        tiff.extend_from_slice(&0x0110u16.to_le_bytes());
        tiff.extend_from_slice(&2u16.to_le_bytes());
        tiff.extend_from_slice(&10u32.to_le_bytes());
        tiff.extend_from_slice(&38u32.to_le_bytes());
        // ExifIFD (0x8769) -> offset 48
        tiff.extend_from_slice(&0x8769u16.to_le_bytes());
        tiff.extend_from_slice(&4u16.to_le_bytes());
        tiff.extend_from_slice(&1u32.to_le_bytes());
        tiff.extend_from_slice(&48u32.to_le_bytes());
        tiff.extend_from_slice(&0u32.to_le_bytes()); // next IFD
        assert_eq!(tiff.len(), 38);
        tiff.extend_from_slice(b"NIKON Z30\0");
        assert_eq!(tiff.len(), 48);
        // ExifSubIFD: 2 entries (ISO=400, EV=-1.0)
        tiff.extend_from_slice(&2u16.to_le_bytes());
        tiff.extend_from_slice(&0x8827u16.to_le_bytes());
        tiff.extend_from_slice(&3u16.to_le_bytes());
        tiff.extend_from_slice(&1u32.to_le_bytes());
        tiff.extend_from_slice(&400u32.to_le_bytes());
        tiff.extend_from_slice(&0x9204u16.to_le_bytes());
        tiff.extend_from_slice(&10u16.to_le_bytes());
        tiff.extend_from_slice(&1u32.to_le_bytes());
        tiff.extend_from_slice(&78u32.to_le_bytes());
        tiff.extend_from_slice(&0u32.to_le_bytes());
        assert_eq!(tiff.len(), 78);
        tiff.extend_from_slice(&(-3i32).to_le_bytes());
        tiff.extend_from_slice(&3i32.to_le_bytes());

        let mut jpg = vec![0xFF, 0xD8, 0xFF, 0xE1];
        let seg_len = (2 + 6 + tiff.len()) as u16;
        jpg.extend_from_slice(&seg_len.to_be_bytes());
        jpg.extend_from_slice(b"Exif\0\0");
        jpg.extend_from_slice(&tiff);
        jpg.extend_from_slice(&[0xFF, 0xD9]);

        let m = parse_exif_metadata(&jpg);
        assert_eq!(m.model.as_deref(), Some("NIKON Z30"));
        assert_eq!(m.iso, Some(400));
        assert!((m.exposure_bias_ev.unwrap() + 1.0).abs() < 1e-4);
        assert!(m.to_json().contains("NIKON Z30"));
    }
}
