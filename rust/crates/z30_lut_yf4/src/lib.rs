//! `.cube` parser, trilinear sampler, and Nikon Z30 `.YF4` encoders/renderers (MIT).
//!
//! Supports:
//! - Calibrated 1 KB Direct-ISP `.YF4` (`MP01` + `HS01` + `RG01`) via CIEDE2000 joint fitting
//! - Full 16.5 MiB `DLTP v5` `.YF4` (`17,306,112 B`) for current Z30 Photo LUT slots
//! - Legacy 64 MiB `Linear v1` `.YF4` (`67,109,888 B`)
//! - Real-time RGBA8888 preview for `.cube`, 1 KB Direct-ISP, DLTP v5, and Linear v1 `.YF4`

pub mod direct_isp;
pub mod dltp;

pub use direct_isp::{
    apply_direct_isp_1kb_to_rgba, compile_direct_isp_1kb, compile_direct_isp_blocks,
    DirectIspBlocks,
};
pub use dltp::{
    apply_any_yf4_to_rgba, build_linear_ycbcr_table, compile_dltp_v5_yf4, compile_linear_v1_yf4,
    compress_linear_table_to_dltp_payload, dltp_permute_word, dltp_unpermute_word,
    expand_dltp_payload, DLTC_PAYLOAD_BYTES, DLTC_VERSION, DLTP_PAYLOAD_BYTES,
    DLTP_RGB65_FILE_BYTES, DLTP_TRAILER_BYTES, DLTP_VERSION, LINEAR_RGB65_FILE_BYTES,
};

pub const YF4_MAGIC: u32 = 0x3446_595A; // 'ZYF4'
pub const MIPU_MAGIC: u32 = 0x3130_504D; // 'MP01'
pub const HSL_MAGIC: u32 = 0x3130_5348; // 'HS01'
pub const RGB65_MAGIC: u32 = 0x3130_4752; // 'RG01'

pub const MIPU_FLAG_VALID: u32 = 1;
pub const MIPU_FLAG_BW: u32 = 2;
pub const MIPU_FLAG_DIRECT_ISP: u32 = 4;
pub const MIPU_FLAG_RGB65: u32 = 8;
pub const HSL_FLAG_VALID: u32 = 1;
pub const RGB65_FLAG_VALID: u32 = 1;

pub const YF4_HEADER_BYTES: usize = 512;
pub const MIPU_BLOCK_OFFSET: usize = 0x60;
pub const MIPU_BLOCK_BYTES: usize = 144;
pub const HSL_BLOCK_OFFSET: usize = 0xF0;
pub const HSL_SECTORS: usize = 32;
pub const HSL_BLOCK_BYTES: usize = 264;
pub const RGB65_POINTS: usize = 65;
pub const RGB65_BLOCK_BYTES: usize = 400;
pub const DIRECT_ISP_FILE_BYTES: usize = 1024;
pub const LINEAR_PAYLOAD_BYTES: usize = 256 * 256 * 256 * 4;
pub const LINEAR_FILE_BYTES: usize = YF4_HEADER_BYTES + LINEAR_PAYLOAD_BYTES;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Yf4Header {
    pub magic: u32,
    pub version: u32,
    pub header_len: u32,
    pub payload_len: u32,
}

#[derive(Debug, Clone, PartialEq)]
pub struct CubeLut3D {
    pub title: Option<String>,
    pub size: usize,
    /// Row-major RGB triplets, R fastest (Adobe `.cube` spec).
    pub data: Vec<[f32; 3]>,
}

impl CubeLut3D {
    /// Trilinearly samples the 3D LUT at normalized `[r, g, b] in [0, 1]`.
    pub fn sample(&self, r: f32, g: f32, b: f32) -> [f32; 3] {
        let n = self.size;
        let max_i = (n - 1) as f32;
        let rf = r.clamp(0.0, 1.0) * max_i;
        let gf = g.clamp(0.0, 1.0) * max_i;
        let bf = b.clamp(0.0, 1.0) * max_i;
        let r0 = (rf.floor() as usize).min(n - 1);
        let g0 = (gf.floor() as usize).min(n - 1);
        let b0 = (bf.floor() as usize).min(n - 1);
        let r1 = (r0 + 1).min(n - 1);
        let g1 = (g0 + 1).min(n - 1);
        let b1 = (b0 + 1).min(n - 1);
        let dr = rf - r0 as f32;
        let dg = gf - g0 as f32;
        let db = bf - b0 as f32;
        let at = |ri: usize, gi: usize, bi: usize| self.data[(bi * n + gi) * n + ri];

        let mut out = [0.0f32; 3];
        for c in 0..3 {
            let c00 = at(r0, g0, b0)[c] * (1.0 - dr) + at(r1, g0, b0)[c] * dr;
            let c10 = at(r0, g1, b0)[c] * (1.0 - dr) + at(r1, g1, b0)[c] * dr;
            let c01 = at(r0, g0, b1)[c] * (1.0 - dr) + at(r1, g0, b1)[c] * dr;
            let c11 = at(r0, g1, b1)[c] * (1.0 - dr) + at(r1, g1, b1)[c] * dr;
            let c0 = c00 * (1.0 - dg) + c10 * dg;
            let c1 = c01 * (1.0 - dg) + c11 * dg;
            out[c] = (c0 * (1.0 - db) + c1 * db).clamp(0.0, 1.0);
        }
        out
    }

    pub fn is_monochrome(&self) -> bool {
        self.data.iter().all(|rgb| {
            let mx = rgb[0].max(rgb[1]).max(rgb[2]);
            let mn = rgb[0].min(rgb[1]).min(rgb[2]);
            (mx - mn) <= (1.0 / 255.0)
        })
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum LutError {
    MissingSize,
    InvalidSize(usize),
    InvalidEntryCount { expected: usize, actual: usize },
    InvalidFloat(String),
    InvalidYf4Header,
    UnsupportedLut1D,
    UnsupportedDomain(String),
}

pub fn parse_yf4_header(bytes: &[u8]) -> Result<Yf4Header, LutError> {
    if bytes.len() < 16 {
        return Err(LutError::InvalidYf4Header);
    }
    let read = |off: usize| u32::from_le_bytes(bytes[off..off + 4].try_into().unwrap());
    let header = Yf4Header {
        magic: read(0),
        version: read(4),
        header_len: read(8),
        payload_len: read(12),
    };
    if header.magic != YF4_MAGIC || (header.header_len != 512 && header.header_len != 1024) {
        return Err(LutError::InvalidYf4Header);
    }
    Ok(header)
}

pub fn parse_cube_text(text: &str) -> Result<CubeLut3D, LutError> {
    let mut title = None;
    let mut size: Option<usize> = None;
    let mut seen_domain_min = false;
    let mut seen_domain_max = false;
    let mut data = Vec::new();

    for raw in text.lines() {
        let line = raw.split('#').next().unwrap_or("").trim();
        if line.is_empty() {
            continue;
        }
        if let Some(rest) = line.strip_prefix("TITLE") {
            title = Some(rest.trim().trim_matches('"').to_string());
            continue;
        }
        if line.starts_with("LUT_1D_SIZE") || line.starts_with("LUT_1D_INPUT_RANGE") {
            return Err(LutError::UnsupportedLut1D);
        }
        if let Some(rest) = line.strip_prefix("LUT_3D_SIZE") {
            if size.is_some() {
                return Err(LutError::InvalidFloat(line.to_string()));
            }
            let n = rest
                .trim()
                .parse::<usize>()
                .map_err(|_| LutError::InvalidFloat(line.to_string()))?;
            if !(2..=129).contains(&n) {
                return Err(LutError::InvalidSize(n));
            }
            size = Some(n);
            continue;
        }
        if let Some(rest) = line.strip_prefix("DOMAIN_MIN") {
            if seen_domain_min {
                return Err(LutError::UnsupportedDomain(line.to_string()));
            }
            seen_domain_min = true;
            let vals: Vec<f32> = rest
                .split_whitespace()
                .map(|s| s.parse::<f32>().map_err(|_| LutError::InvalidFloat(line.to_string())))
                .collect::<Result<_, _>>()?;
            if vals.len() != 3 || !vals.iter().all(|v| v.is_finite()) {
                return Err(LutError::InvalidFloat(line.to_string()));
            }
            if vals.iter().any(|&v| (v - 0.0).abs() > 1e-6) {
                return Err(LutError::UnsupportedDomain(format!(
                    "DOMAIN_MIN {:?} (expected [0, 0, 0])",
                    vals
                )));
            }
            continue;
        }
        if let Some(rest) = line.strip_prefix("DOMAIN_MAX") {
            if seen_domain_max {
                return Err(LutError::UnsupportedDomain(line.to_string()));
            }
            seen_domain_max = true;
            let vals: Vec<f32> = rest
                .split_whitespace()
                .map(|s| s.parse::<f32>().map_err(|_| LutError::InvalidFloat(line.to_string())))
                .collect::<Result<_, _>>()?;
            if vals.len() != 3 || !vals.iter().all(|v| v.is_finite()) {
                return Err(LutError::InvalidFloat(line.to_string()));
            }
            if vals.iter().any(|&v| (v - 1.0).abs() > 1e-6) {
                return Err(LutError::UnsupportedDomain(format!(
                    "DOMAIN_MAX {:?} (expected [1, 1, 1])",
                    vals
                )));
            }
            continue;
        }
        let mut parts = line.split_whitespace();
        let (Some(r), Some(g), Some(b)) = (parts.next(), parts.next(), parts.next()) else {
            return Err(LutError::InvalidFloat(line.to_string()));
        };
        if parts.next().is_some() {
            return Err(LutError::InvalidFloat(line.to_string()));
        }
        let rf = r
            .parse::<f32>()
            .map_err(|_| LutError::InvalidFloat(line.to_string()))?;
        let gf = g
            .parse::<f32>()
            .map_err(|_| LutError::InvalidFloat(line.to_string()))?;
        let bf = b
            .parse::<f32>()
            .map_err(|_| LutError::InvalidFloat(line.to_string()))?;
        if !rf.is_finite() || !gf.is_finite() || !bf.is_finite() {
            return Err(LutError::InvalidFloat(line.to_string()));
        }
        data.push([rf, gf, bf]);
    }

    let n = size.ok_or(LutError::MissingSize)?;
    let expected = n * n * n;
    if data.len() != expected {
        return Err(LutError::InvalidEntryCount {
            expected,
            actual: data.len(),
        });
    }
    Ok(CubeLut3D {
        title,
        size: n,
        data,
    })
}

/// Applies a parsed `.cube` 3D LUT in-place on an RGBA8888 pixel buffer.
pub fn apply_cube_to_rgba(lut: &CubeLut3D, rgba: &mut [u8]) {
    for px in rgba.chunks_exact_mut(4) {
        let r = px[0] as f32 / 255.0;
        let g = px[1] as f32 / 255.0;
        let b = px[2] as f32 / 255.0;
        let out = lut.sample(r, g, b);
        px[0] = (out[0] * 255.0).round().clamp(0.0, 255.0) as u8;
        px[1] = (out[1] * 255.0).round().clamp(0.0, 255.0) as u8;
        px[2] = (out[2] * 255.0).round().clamp(0.0, 255.0) as u8;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_golden_cube_and_compiles_calibrated_1kb_yf4() {
        let cube_text = include_str!("../../../../fixtures/sample.cube");
        let lut = parse_cube_text(cube_text).expect("sample.cube must parse");
        assert_eq!(lut.size, 17);
        assert_eq!(lut.data.len(), 17 * 17 * 17);

        let golden = include_bytes!("../../../../fixtures/golden_direct_isp_1kb.yf4");
        let hdr_g = parse_yf4_header(golden).expect("golden yf4 header must parse");
        assert_eq!(hdr_g.magic, YF4_MAGIC);

        let compiled = compile_direct_isp_1kb(&lut, Some("SyntheticWarm"));
        assert_eq!(compiled.len(), DIRECT_ISP_FILE_BYTES);
        let hdr_c = parse_yf4_header(&compiled).unwrap();
        assert_eq!(hdr_c.version, 1);
        assert_eq!(hdr_c.header_len, 512);
        assert_eq!(hdr_c.payload_len, 0);
        assert_eq!(
            u32::from_le_bytes(compiled[MIPU_BLOCK_OFFSET..MIPU_BLOCK_OFFSET + 4].try_into().unwrap()),
            MIPU_MAGIC
        );
        assert_eq!(
            u32::from_le_bytes(compiled[HSL_BLOCK_OFFSET..HSL_BLOCK_OFFSET + 4].try_into().unwrap()),
            HSL_MAGIC
        );
        assert_eq!(
            u32::from_le_bytes(compiled[YF4_HEADER_BYTES..YF4_HEADER_BYTES + 4].try_into().unwrap()),
            RGB65_MAGIC
        );
        // Verify HS01 preview rendering executes cleanly on test pixels.
        let mut px = [220u8, 120, 80, 255, 40, 180, 210, 255];
        apply_direct_isp_1kb_to_rgba(&compiled, &mut px).unwrap();
        assert_eq!(px[3], 255);
        assert_eq!(px[7], 255);
    }

    #[test]
    fn dltp_v5_roundtrip_matches_linear_table_exactly() {
        let cube_text = include_str!("../../../../fixtures/sample.cube");
        let lut = parse_cube_text(cube_text).expect("sample.cube must parse");
        let linear = build_linear_ycbcr_table(&lut);
        let dltp_payload = compress_linear_table_to_dltp_payload(&linear).expect("dltp compress");
        assert_eq!(dltp_payload.len(), DLTP_PAYLOAD_BYTES);

        let expanded = expand_dltp_payload(&dltp_payload).expect("dltp expand");
        assert_eq!(expanded.len(), linear.len());
        // Sample 1024 deterministic points across the entire 256^3 cube.
        for i in (0..linear.len()).step_by(16384) {
            assert_eq!(expanded[i], linear[i], "mismatch at index {i}");
        }
    }

    #[test]
    fn rejects_unsupported_domain_1d_lut_and_non_finite() {
        let lut_1d = "LUT_1D_SIZE 2\n0 0 0\n1 1 1\n";
        assert_eq!(parse_cube_text(lut_1d), Err(LutError::UnsupportedLut1D));

        let bad_min = "LUT_3D_SIZE 2\nDOMAIN_MIN -0.1 0 0\n0 0 0\n1 0 0\n0 1 0\n1 1 0\n0 0 1\n1 0 1\n0 1 1\n1 1 1\n";
        assert!(matches!(parse_cube_text(bad_min), Err(LutError::UnsupportedDomain(_))));

        let bad_max = "LUT_3D_SIZE 2\nDOMAIN_MAX 1 1 2\n0 0 0\n1 0 0\n0 1 0\n1 1 0\n0 0 1\n1 0 1\n0 1 1\n1 1 1\n";
        assert!(matches!(parse_cube_text(bad_max), Err(LutError::UnsupportedDomain(_))));

        let ok_dom = "LUT_3D_SIZE 2\nDOMAIN_MIN 0.0 0.0 0.0\nDOMAIN_MAX 1.0 1.0 1.0\n0 0 0\n1 0 0\n0 1 0\n1 1 0\n0 0 1\n1 0 1\n0 1 1\n1 1 1\n";
        assert!(parse_cube_text(ok_dom).is_ok());

        let nan_lut = "LUT_3D_SIZE 2\n0 0 0\nNaN 0 0\n0 1 0\n1 1 0\n0 0 1\n1 0 1\n0 1 1\n1 1 1\n";
        assert!(matches!(parse_cube_text(nan_lut), Err(LutError::InvalidFloat(_))));
    }
}
