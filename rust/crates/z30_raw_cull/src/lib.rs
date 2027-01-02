//! Fast RAW culling primitives:
//! - Nikon `.NEF` / TIFF embedded full-size JPEG preview extraction (zero full demosaicing)
//! - Adobe XMP sidecar generation for Lightroom / Capture One / Darktable
//! - Zero-dependency perceptual dHash deduplication & Laplacian sharpness metrics

pub mod exif;
pub mod md5;
pub mod quality;
pub mod raw_decode;
pub use exif::{parse_exif_metadata, ExifMetadata};
pub use md5::{md5_digest, md5_hex};
pub use quality::{
    analyze_quality_rgba, compute_dhash_rgba, compute_phash_rgba, hamming_distance,
    region_sharpness_rgba, ImageQualityMetrics,
};
pub use raw_decode::{
    apply_ev_temp_rgba, apply_film_burn_rgba, apply_film_grain_rgba, compute_histogram_rgba,
    decode_nef_to_rgba, decode_nef_to_tiff16, decode_nef_to_tiff16_file,
};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PickFlag {
    Unflagged,
    Pick,
    Reject,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CullDecision {
    pub rating: u8,
    pub pick: PickFlag,
    pub label: Option<String>,
}

impl CullDecision {
    pub fn to_xmp(&self, use_negative_rating_for_reject: bool) -> String {
        let effective_rating: i8 = match self.pick {
            PickFlag::Reject if use_negative_rating_for_reject => -1,
            _ => self.rating.min(5) as i8,
        };
        let label_attr = match &self.label {
            Some(l) if !l.trim().is_empty() => format!(" xmp:Label=\"{}\"", escape_xml(l.trim())),
            _ => String::new(),
        };
        let pick_tag = match self.pick {
            PickFlag::Pick => "\n      <photoshop:Urgency>1</photoshop:Urgency>",
            PickFlag::Reject => "\n      <photoshop:Urgency>8</photoshop:Urgency>",
            PickFlag::Unflagged => "",
        };
        format!(
            "<?xpacket begin=\"\u{feff}\" id=\"W5M0MpCehiHzreSzNTczkc9d\"?>\n\
<x:xmpmeta xmlns:x=\"adobe:ns:meta/\">\n\
  <rdf:RDF xmlns:rdf=\"http://www.w3.org/1999/02/22-rdf-syntax-ns#\">\n\
    <rdf:Description rdf:about=\"\"\n\
      xmlns:xmp=\"http://ns.adobe.com/xap/1.0/\"\n\
      xmlns:photoshop=\"http://ns.adobe.com/photoshop/1.0/\"\n\
      xmp:Rating=\"{effective_rating}\"{label_attr}>{pick_tag}\n\
    </rdf:Description>\n\
  </rdf:RDF>\n\
</x:xmpmeta>\n\
<?xpacket end=\"w\"?>\n"
        )
    }
}

fn escape_xml(input: &str) -> String {
    input
        .replace('&', "&amp;")
        .replace('"', "&quot;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
}

fn read_u16(bytes: &[u8], off: usize, le: bool) -> Option<u16> {
    let s = bytes.get(off..off + 2)?;
    Some(if le {
        u16::from_le_bytes([s[0], s[1]])
    } else {
        u16::from_be_bytes([s[0], s[1]])
    })
}

fn read_u32(bytes: &[u8], off: usize, le: bool) -> Option<u32> {
    let s = bytes.get(off..off + 4)?;
    Some(if le {
        u32::from_le_bytes([s[0], s[1], s[2], s[3]])
    } else {
        u32::from_be_bytes([s[0], s[1], s[2], s[3]])
    })
}

fn read_ifd_value_u32(bytes: &[u8], entry: usize, le: bool) -> Option<u32> {
    let ty = read_u16(bytes, entry + 2, le)?;
    let count = read_u32(bytes, entry + 4, le)?;
    if count == 0 {
        return None;
    }
    match ty {
        3 if count == 1 => read_u16(bytes, entry + 8, le).map(|v| v as u32),
        4 => read_u32(bytes, entry + 8, le),
        _ => read_u32(bytes, entry + 8, le),
    }
}

fn scan_ifd_for_jpegs(bytes: &[u8], ifd_off: usize, le: bool, depth: u8, best: &mut Option<(usize, usize)>) {
    if depth > 4 || ifd_off + 2 > bytes.len() {
        return;
    }
    let Some(entries) = read_u16(bytes, ifd_off, le) else { return };
    let mut jpg_off: Option<usize> = None;
    let mut jpg_len: Option<usize> = None;
    let mut sub_ifds: Vec<usize> = Vec::new();

    for i in 0..(entries as usize) {
        let e = ifd_off + 2 + i * 12;
        if e + 12 > bytes.len() {
            break;
        }
        let Some(tag) = read_u16(bytes, e, le) else { break };
        match tag {
            0x0201 => jpg_off = read_ifd_value_u32(bytes, e, le).map(|v| v as usize),
            0x0202 => jpg_len = read_ifd_value_u32(bytes, e, le).map(|v| v as usize),
            0x014A => {
                let ty = read_u16(bytes, e + 2, le).unwrap_or(0);
                let count = read_u32(bytes, e + 4, le).unwrap_or(0) as usize;
                if ty == 4 || ty == 13 {
                    if count == 1 {
                        if let Some(v) = read_u32(bytes, e + 8, le) {
                            sub_ifds.push(v as usize);
                        }
                    } else if count <= 16 {
                        if let Some(arr_off) = read_u32(bytes, e + 8, le) {
                            let base = arr_off as usize;
                            for k in 0..count {
                                if let Some(v) = read_u32(bytes, base + k * 4, le) {
                                    sub_ifds.push(v as usize);
                                }
                            }
                        }
                    }
                }
            }
            _ => {}
        }
    }

    if let (Some(off), Some(len)) = (jpg_off, jpg_len) {
        if len >= 4 && off.checked_add(len).map(|end| end <= bytes.len()).unwrap_or(false) {
            if bytes[off..off + 3] == [0xFF, 0xD8, 0xFF] {
                let better = best.map(|(_, bl)| len > bl).unwrap_or(true);
                if better {
                    *best = Some((off, len));
                }
            }
        }
    }

    for sub in sub_ifds {
        scan_ifd_for_jpegs(bytes, sub, le, depth + 1, best);
    }

    let next_ptr_off = ifd_off + 2 + (entries as usize) * 12;
    if let Some(next) = read_u32(bytes, next_ptr_off, le) {
        if next != 0 && (next as usize) != ifd_off {
            scan_ifd_for_jpegs(bytes, next as usize, le, depth + 1, best);
        }
    }
}

/// Extracts the largest embedded JPEG preview from a Nikon `.NEF` / TIFF byte slice.
/// Returns `None` if no valid embedded JPEG is present.
pub fn extract_embedded_jpeg(bytes: &[u8]) -> Option<&[u8]> {
    if bytes.len() < 8 {
        return None;
    }
    // Pass-through for standard JPEGs
    if bytes.starts_with(&[0xFF, 0xD8, 0xFF]) {
        return Some(bytes);
    }
    let le = match &bytes[0..4] {
        b"II*\0" => true,
        b"MM\0*" => false,
        _ => return None,
    };
    let ifd0 = read_u32(bytes, 4, le)? as usize;
    let mut best: Option<(usize, usize)> = None;
    scan_ifd_for_jpegs(bytes, ifd0, le, 0, &mut best);
    best.map(|(off, len)| &bytes[off..off + len])
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn generates_expected_xmp_rating_and_reject() {
        let pick = CullDecision {
            rating: 4,
            pick: PickFlag::Pick,
            label: Some("Green".into()),
        };
        let xml = pick.to_xmp(true);
        assert!(xml.contains("xmp:Rating=\"4\""));
        assert!(xml.contains("xmp:Label=\"Green\""));
        assert!(xml.contains("<photoshop:Urgency>1</photoshop:Urgency>"));

        let rej = CullDecision {
            rating: 2,
            pick: PickFlag::Reject,
            label: None,
        };
        assert!(rej.to_xmp(true).contains("xmp:Rating=\"-1\""));
    }

    #[test]
    fn extracts_largest_jpeg_from_synthetic_nef_tiff() {
        let fake_jpg = [0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3, 4, 0xFF, 0xD9];
        let mut tiff = Vec::new();
        tiff.extend_from_slice(b"II*\0");
        tiff.extend_from_slice(&8u32.to_le_bytes()); // IFD0 @ 8
        tiff.extend_from_slice(&2u16.to_le_bytes()); // 2 entries
        // 0x0201 JpegIFOffset -> 38
        tiff.extend_from_slice(&0x0201u16.to_le_bytes());
        tiff.extend_from_slice(&4u16.to_le_bytes());
        tiff.extend_from_slice(&1u32.to_le_bytes());
        tiff.extend_from_slice(&38u32.to_le_bytes());
        // 0x0202 JpegIFByteCount -> len(fake_jpg)
        tiff.extend_from_slice(&0x0202u16.to_le_bytes());
        tiff.extend_from_slice(&4u16.to_le_bytes());
        tiff.extend_from_slice(&1u32.to_le_bytes());
        tiff.extend_from_slice(&(fake_jpg.len() as u32).to_le_bytes());
        tiff.extend_from_slice(&0u32.to_le_bytes()); // next IFD = 0
        assert_eq!(tiff.len(), 38);
        tiff.extend_from_slice(&fake_jpg);

        assert_eq!(extract_embedded_jpeg(&tiff), Some(&fake_jpg[..]));
    }
}
