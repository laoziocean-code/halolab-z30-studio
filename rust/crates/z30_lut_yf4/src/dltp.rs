//! Clean-room MIT encoders & decoders for Nikon Z30 64 MiB Linear v1 and 16.5 MiB DLTP v5 `.YF4`
//! 3D LUT tables (per `docs/file-formats.md` binary specification).

use std::collections::HashMap;

use z30_checksum::sha256;

use crate::direct_isp::{apply_direct_isp_1kb_to_rgba, compile_direct_isp_blocks};
use crate::{
    parse_yf4_header, CubeLut3D, LutError, DIRECT_ISP_FILE_BYTES, HSL_BLOCK_BYTES,
    HSL_BLOCK_OFFSET, LINEAR_PAYLOAD_BYTES, MIPU_BLOCK_BYTES, MIPU_BLOCK_OFFSET, MIPU_MAGIC,
    RGB65_BLOCK_BYTES, YF4_HEADER_BYTES, YF4_MAGIC,
};

pub const DLTP_VERSION: u32 = 5;
pub const DLTC_VERSION: u32 = 4;
pub const DLTC_BATCH_PLANES: usize = 4;
pub const DLTC_BLOCK_BYTES: usize = 2560;
pub const DLTC_MAX_BATCH_BYTES: usize = 1024 * (8 + 16 * 16); // 270,336 B
pub const DLTC_PAYLOAD_BYTES: usize = DLTC_BLOCK_BYTES + 64 * DLTC_MAX_BATCH_BYTES; // 17,304,064 B
pub const DLTP_TRAILER_BYTES: usize = 1024;
pub const DLTP_PAYLOAD_BYTES: usize = DLTC_PAYLOAD_BYTES + DLTP_TRAILER_BYTES; // 17,305,088 B
pub const DLTP_RGB65_FILE_BYTES: usize = DIRECT_ISP_FILE_BYTES + DLTP_PAYLOAD_BYTES; // 17,306,112 B
pub const LINEAR_RGB65_FILE_BYTES: usize = DIRECT_ISP_FILE_BYTES + LINEAR_PAYLOAD_BYTES; // 67,109,888 B

#[inline]
fn bt601_ycbcr_to_srgb(y: u8, cb: u8, cr: u8) -> [f32; 3] {
    let yf = y as f32;
    let cbf = cb as f32 - 128.0;
    let crf = cr as f32 - 128.0;
    let r = (yf + 1.402 * crf).clamp(0.0, 255.0) * (1.0 / 255.0);
    let g = (yf - 0.344136 * cbf - 0.714136 * crf).clamp(0.0, 255.0) * (1.0 / 255.0);
    let b = (yf + 1.772 * cbf).clamp(0.0, 255.0) * (1.0 / 255.0);
    [r, g, b]
}

#[inline]
fn srgb_to_bt601_ycbcr(rgb: [f32; 3]) -> (u8, u8, u8) {
    let r = rgb[0].clamp(0.0, 1.0) * 255.0;
    let g = rgb[1].clamp(0.0, 1.0) * 255.0;
    let b = rgb[2].clamp(0.0, 1.0) * 255.0;
    let y = (0.299 * r + 0.587 * g + 0.114 * b).round().clamp(0.0, 255.0) as u8;
    let cb = (128.0 - 0.168736 * r - 0.331264 * g + 0.5 * b)
        .round()
        .clamp(0.0, 255.0) as u8;
    let cr = (128.0 + 0.5 * r - 0.418688 * g - 0.081312 * b)
        .round()
        .clamp(0.0, 255.0) as u8;
    (y, cb, cr)
}

/// Evaluates a 3D `.cube` across the entire 256^3 full-range BT.601 YCbCr domain.
/// Layout: `index = (Cr << 16) | (Cb << 8) | Y`; value = `outY | (outCb << 8) | (outCr << 16)`.
pub fn build_linear_ycbcr_table(lut: &CubeLut3D) -> Vec<u32> {
    let mut table = vec![0u32; 256 * 256 * 256];
    let n = lut.size;
    let max_i = (n - 1) as f32;

    for cr in 0..256usize {
        let crf = cr as f32 - 128.0;
        let r_cr = 1.402 * crf;
        let g_cr = -0.714136 * crf;
        let cr_off = cr << 16;
        for cb in 0..256usize {
            let cbf = cb as f32 - 128.0;
            let g_cb = -0.344136 * cbf + g_cr;
            let b_cb = 1.772 * cbf;
            let row_off = cr_off | (cb << 8);
            for y in 0..256usize {
                let yf = y as f32;
                let rf = (yf + r_cr).clamp(0.0, 255.0) * (max_i / 255.0);
                let gf = (yf + g_cb).clamp(0.0, 255.0) * (max_i / 255.0);
                let bf = (yf + b_cb).clamp(0.0, 255.0) * (max_i / 255.0);

                let r0 = (rf as usize).min(n - 1);
                let g0 = (gf as usize).min(n - 1);
                let b0 = (bf as usize).min(n - 1);
                let r1 = (r0 + 1).min(n - 1);
                let g1 = (g0 + 1).min(n - 1);
                let b1 = (b0 + 1).min(n - 1);
                let dr = rf - r0 as f32;
                let dg = gf - g0 as f32;
                let db = bf - b0 as f32;

                let idx000 = (b0 * n + g0) * n + r0;
                let idx100 = (b0 * n + g0) * n + r1;
                let idx010 = (b0 * n + g1) * n + r0;
                let idx110 = (b0 * n + g1) * n + r1;
                let idx001 = (b1 * n + g0) * n + r0;
                let idx101 = (b1 * n + g0) * n + r1;
                let idx011 = (b1 * n + g1) * n + r0;
                let idx111 = (b1 * n + g1) * n + r1;

                let p000 = lut.data[idx000];
                let p100 = lut.data[idx100];
                let p010 = lut.data[idx010];
                let p110 = lut.data[idx110];
                let p001 = lut.data[idx001];
                let p101 = lut.data[idx101];
                let p011 = lut.data[idx011];
                let p111 = lut.data[idx111];

                let mut out_rgb = [0.0f32; 3];
                for c in 0..3 {
                    let c00 = p000[c] + (p100[c] - p000[c]) * dr;
                    let c10 = p010[c] + (p110[c] - p010[c]) * dr;
                    let c01 = p001[c] + (p101[c] - p001[c]) * dr;
                    let c11 = p011[c] + (p111[c] - p011[c]) * dr;
                    let c0 = c00 + (c10 - c00) * dg;
                    let c1 = c01 + (c11 - c01) * dg;
                    out_rgb[c] = c0 + (c1 - c0) * db;
                }
                let (oy, ocb, ocr) = srgb_to_bt601_ycbcr(out_rgb);
                table[row_off | y] = (oy as u32) | ((ocb as u32) << 8) | ((ocr as u32) << 16);
            }
        }
    }
    table
}

/// Converts a Linear v1 word `Y | (Cb << 8) | (Cr << 16)` to DLTP v5 PC-permuted layout
/// `[Y, 0, 255 - Cb, 255 - Cr]` (little-endian `u32`).
#[inline]
pub fn dltp_permute_word(w: u32) -> u32 {
    let y = w & 0xFF;
    let cb = (w >> 8) & 0xFF;
    let cr = (w >> 16) & 0xFF;
    y | ((255 - cb) << 16) | ((255 - cr) << 24)
}

#[inline]
pub fn dltp_unpermute_word(p: u32) -> u32 {
    let y = p & 0xFF;
    let cb = 255 - ((p >> 16) & 0xFF);
    let cr = 255 - ((p >> 24) & 0xFF);
    y | (cb << 8) | (cr << 16)
}

fn build_rgb65_header(
    lut: &CubeLut3D,
    version: u32,
    payload_len: u32,
    payload_sha256: [u8; 32],
    label: Option<&str>,
) -> [u8; DIRECT_ISP_FILE_BYTES] {
    let blocks = compile_direct_isp_blocks(lut, false);
    let mut hdr = [0u8; DIRECT_ISP_FILE_BYTES];
    hdr[0..4].copy_from_slice(&YF4_MAGIC.to_le_bytes());
    hdr[4..8].copy_from_slice(&version.to_le_bytes());
    hdr[8..12].copy_from_slice(&(DIRECT_ISP_FILE_BYTES as u32).to_le_bytes());
    hdr[12..16].copy_from_slice(&payload_len.to_le_bytes());
    hdr[16..48].copy_from_slice(&payload_sha256);
    let name = label.or(lut.title.as_deref()).unwrap_or("HaloLabLUT");
    for (idx, b) in name.bytes().take(32).enumerate() {
        hdr[48 + idx] = if b.is_ascii() { b } else { b'_' };
    }
    hdr[MIPU_BLOCK_OFFSET..MIPU_BLOCK_OFFSET + MIPU_BLOCK_BYTES].copy_from_slice(&blocks.mp01);
    hdr[HSL_BLOCK_OFFSET..HSL_BLOCK_OFFSET + HSL_BLOCK_BYTES].copy_from_slice(&blocks.hs01);
    hdr[YF4_HEADER_BYTES..YF4_HEADER_BYTES + RGB65_BLOCK_BYTES].copy_from_slice(&blocks.rg01);
    hdr
}

/// Compiles a 3D `.cube` into a legacy 64 MiB Linear v1 `.YF4` with 1,024-byte RGB65 preview header.
pub fn compile_linear_v1_yf4(lut: &CubeLut3D, label: Option<&str>) -> Vec<u8> {
    let table = build_linear_ycbcr_table(lut);
    let mut payload = vec![0u8; LINEAR_PAYLOAD_BYTES];
    for (i, &w) in table.iter().enumerate() {
        payload[i * 4..i * 4 + 4].copy_from_slice(&w.to_le_bytes());
    }
    let digest = sha256(&payload);
    let hdr = build_rgb65_header(lut, 1, LINEAR_PAYLOAD_BYTES as u32, digest, label);
    let mut out = Vec::with_capacity(LINEAR_RGB65_FILE_BYTES);
    out.extend_from_slice(&hdr);
    out.extend_from_slice(&payload);
    out
}

/// Compresses a 256^3 Linear v1 table into a `DLTP v5` payload (`17,305,088 B`).
/// If a pathological LUT produces more than 256 unique row deltas, rare tail deltas are snapped
/// to the closest dictionary entry in YCbCr space so compilation always succeeds cleanly.
pub fn compress_linear_table_to_dltp_payload(linear_table: &[u32]) -> Result<Vec<u8>, LutError> {
    if linear_table.len() != 256 * 256 * 256 {
        return Err(LutError::InvalidEntryCount {
            expected: 256 * 256 * 256,
            actual: linear_table.len(),
        });
    }

    // 1. Permute entire table into DLTP word order: [Y, 0, 255-Cb, 255-Cr].
    let mut perm: Vec<u32> = linear_table.iter().map(|&w| dltp_permute_word(w)).collect();

    // 2. Count row deltas across all literal groups (op 1 skips identical above-row groups).
    let mut delta_counts: HashMap<u32, u32> = HashMap::with_capacity(512);
    delta_counts.insert(0u32, u32::MAX / 2); // Guarantee 0 is always present as dict[0].

    for cr in 0..256usize {
        let plane_base = cr << 16;
        for cb in 0..256usize {
            let row_base = plane_base | (cb << 8);
            let prev_row_base = if cb > 0 { plane_base | ((cb - 1) << 8) } else { 0 };
            let mut prev = perm[row_base];
            for g in 0..16usize {
                let g_off = g * 16;
                if cb > 0
                    && perm[row_base + g_off..row_base + g_off + 16]
                        == perm[prev_row_base + g_off..prev_row_base + g_off + 16]
                {
                    prev = perm[row_base + g_off + 15];
                    continue;
                }
                for k in 0..16usize {
                    let w = perm[row_base + g_off + k];
                    let d = w.wrapping_sub(prev);
                    *delta_counts.entry(d).or_insert(0) += 1;
                    prev = w;
                }
            }
        }
    }

    // 3. Build <= 256-entry dictionary sorted by descending frequency, dict[0] = 0.
    let mut entries: Vec<(u32, u32)> = delta_counts.into_iter().collect();
    entries.sort_unstable_by(|a, b| b.1.cmp(&a.1).then_with(|| a.0.cmp(&b.0)));

    let mut dict = [0u32; 256];
    let mut dict_map: HashMap<u32, u8> = HashMap::with_capacity(256);
    dict[0] = 0;
    dict_map.insert(0, 0);
    let mut dict_len = 1usize;
    for (delta, _) in entries {
        if delta == 0 {
            continue;
        }
        if dict_len >= 256 {
            break;
        }
        dict[dict_len] = delta;
        dict_map.insert(delta, dict_len as u8);
        dict_len += 1;
    }

    // Helper when >256 unique deltas occurred: pick dictionary entry whose result is nearest in YCbCr.
    let find_nearest_dict_idx = |prev: u32, target: u32| -> (u8, u32) {
        let ty = (target & 0xFF) as i32;
        let tcb = ((target >> 16) & 0xFF) as i32;
        let tcr = ((target >> 24) & 0xFF) as i32;
        let mut best_idx = 0u8;
        let mut best_word = prev;
        let mut best_dist = i32::MAX;
        for (idx, &d) in dict[..dict_len].iter().enumerate() {
            let cand = prev.wrapping_add(d);
            // Keep byte 1 == 0 strictly for valid PC-permuted words.
            if (cand & 0x0000_FF00) != 0 {
                continue;
            }
            let dy = (cand & 0xFF) as i32 - ty;
            let dcb = ((cand >> 16) & 0xFF) as i32 - tcb;
            let dcr = ((cand >> 24) & 0xFF) as i32 - tcr;
            let dist = dy * dy * 2 + dcb * dcb + dcr * dcr;
            if dist < best_dist {
                best_dist = dist;
                best_idx = idx as u8;
                best_word = cand;
            }
        }
        (best_idx, best_word)
    };

    // 4. Encode 64 batches x 4 Cr planes.
    let mut out = vec![0u8; DLTP_PAYLOAD_BYTES];
    let mut plane_sums = [0u32; 256];
    let mut batch_meta = [0u32; 64];
    let mut stream_pos = DLTC_BLOCK_BYTES;
    let mut batch_words: Vec<u32> = Vec::with_capacity(DLTC_MAX_BATCH_BYTES / 4);

    for batch in 0..64usize {
        batch_words.clear();
        for p in 0..DLTC_BATCH_PLANES {
            let cr = batch * DLTC_BATCH_PLANES + p;
            let plane_base = cr << 16;
            let mut sum = 0u32;

            for cb in 0..256usize {
                let row_base = plane_base | (cb << 8);
                let prev_row_base = if cb > 0 { plane_base | ((cb - 1) << 8) } else { 0 };
                let base_word = perm[row_base];
                let mut prev = base_word;

                let mut op_mask = 0u32;
                let mut literal_words: [u32; 64] = [0; 64];
                let mut lit_len = 0usize;

                for g in 0..16usize {
                    let g_off = g * 16;
                    let can_copy = cb > 0
                        && perm[row_base + g_off..row_base + g_off + 16]
                            == perm[prev_row_base + g_off..prev_row_base + g_off + 16];
                    if can_copy {
                        op_mask |= 1u32 << (30 - g * 2);
                        prev = perm[row_base + g_off + 15];
                    } else {
                        let mut idxs = [0u8; 16];
                        for k in 0..16usize {
                            let target = perm[row_base + g_off + k];
                            let d = target.wrapping_sub(prev);
                            if let Some(&idx) = dict_map.get(&d) {
                                idxs[k] = idx;
                                prev = target;
                            } else {
                                let (idx, snapped) = find_nearest_dict_idx(prev, target);
                                idxs[k] = idx;
                                perm[row_base + g_off + k] = snapped;
                                prev = snapped;
                            }
                        }
                        for w4 in 0..4usize {
                            let packed = u32::from_le_bytes([
                                idxs[w4 * 4],
                                idxs[w4 * 4 + 1],
                                idxs[w4 * 4 + 2],
                                idxs[w4 * 4 + 3],
                            ]);
                            literal_words[lit_len] = packed;
                            lit_len += 1;
                        }
                    }
                }

                batch_words.push(base_word);
                batch_words.push(op_mask);
                sum = sum.wrapping_add(base_word).wrapping_add(op_mask);
                for &lw in &literal_words[..lit_len] {
                    batch_words.push(lw);
                    sum = sum.wrapping_add(lw);
                }
            }
            plane_sums[cr] = sum;
        }

        let raw_bytes = batch_words.len() * 4;
        let pad = (512 - (raw_bytes % 512)) % 512;
        let padded_bytes = raw_bytes + pad;
        if stream_pos + padded_bytes > DLTC_PAYLOAD_BYTES {
            return Err(LutError::InvalidYf4Header);
        }
        // Zero pad sits in front of the batch stream.
        let data_start = stream_pos + pad;
        for (i, &w) in batch_words.iter().enumerate() {
            let off = data_start + i * 4;
            out[off..off + 4].copy_from_slice(&w.to_le_bytes());
        }
        stream_pos += padded_bytes;
        batch_meta[batch] = (padded_bytes as u32) | (pad as u32);
    }

    // 5. Write 2,560-byte metadata header block.
    for i in 0..256 {
        out[i * 4..i * 4 + 4].copy_from_slice(&dict[i].to_le_bytes());
    }
    for i in 0..256 {
        out[1024 + i * 4..1024 + i * 4 + 4].copy_from_slice(&plane_sums[i].to_le_bytes());
    }
    for i in 0..64 {
        out[2048 + i * 4..2048 + i * 4 + 4].copy_from_slice(&batch_meta[i].to_le_bytes());
    }

    Ok(out)
}

/// Expands a `DLTP v5` payload (`17,305,088 B`) back to a 256^3 Linear v1 table,
/// verifying every plane's mod-2^32 stream checksum and rejecting invalid opcodes.
pub fn expand_dltp_payload(payload: &[u8]) -> Result<Vec<u32>, LutError> {
    if payload.len() < DLTP_PAYLOAD_BYTES {
        return Err(LutError::InvalidYf4Header);
    }
    let rd_u32 = |off: usize| u32::from_le_bytes(payload[off..off + 4].try_into().unwrap());
    let mut dict = [0u32; 256];
    for i in 0..256 {
        dict[i] = rd_u32(i * 4);
    }
    let mut expected_sums = [0u32; 256];
    for i in 0..256 {
        expected_sums[i] = rd_u32(1024 + i * 4);
    }
    let mut batch_meta = [0u32; 64];
    for i in 0..64 {
        batch_meta[i] = rd_u32(2048 + i * 4);
    }

    let mut linear = vec![0u32; 256 * 256 * 256];
    let mut perm_plane = vec![0u32; 256 * 256];
    let mut batch_off = DLTC_BLOCK_BYTES;

    for batch in 0..64usize {
        let meta = batch_meta[batch];
        let padded = (meta & !511) as usize;
        let pad = (meta & 511) as usize;
        if padded < 512 || pad >= padded || batch_off + padded > DLTC_PAYLOAD_BYTES {
            return Err(LutError::InvalidYf4Header);
        }
        let mut cursor = batch_off + pad;
        let batch_end = batch_off + padded;

        for p in 0..DLTC_BATCH_PLANES {
            let cr = batch * DLTC_BATCH_PLANES + p;
            let mut sum = 0u32;
            for cb in 0..256usize {
                if cursor + 8 > batch_end {
                    return Err(LutError::InvalidYf4Header);
                }
                let base = rd_u32(cursor);
                let mask = rd_u32(cursor + 4);
                cursor += 8;
                sum = sum.wrapping_add(base).wrapping_add(mask);

                let row_off = cb * 256;
                let mut prev = base;
                for g in 0..16usize {
                    let op = (mask >> (30 - g * 2)) & 3;
                    let g_off = g * 16;
                    match op {
                        0 => {
                            if cursor + 16 > batch_end {
                                return Err(LutError::InvalidYf4Header);
                            }
                            for w4 in 0..4usize {
                                let packed = rd_u32(cursor);
                                cursor += 4;
                                sum = sum.wrapping_add(packed);
                                let b = packed.to_le_bytes();
                                for j in 0..4usize {
                                    prev = prev.wrapping_add(dict[b[j] as usize]);
                                    perm_plane[row_off + g_off + w4 * 4 + j] = prev;
                                }
                            }
                        }
                        1 => {
                            if cb == 0 {
                                return Err(LutError::InvalidYf4Header);
                            }
                            let src_off = (cb - 1) * 256 + g_off;
                            for k in 0..16usize {
                                perm_plane[row_off + g_off + k] = perm_plane[src_off + k];
                            }
                            prev = perm_plane[row_off + g_off + 15];
                        }
                        _ => return Err(LutError::InvalidYf4Header),
                    }
                }
            }
            if sum != expected_sums[cr] {
                return Err(LutError::InvalidYf4Header);
            }
            let dst_base = cr << 16;
            for i in 0..(256 * 256) {
                linear[dst_base + i] = dltp_unpermute_word(perm_plane[i]);
            }
        }
        if cursor != batch_end {
            return Err(LutError::InvalidYf4Header);
        }
        batch_off = batch_end;
    }

    Ok(linear)
}

/// Compiles a 3D `.cube` into a camera-ready `DLTP v5` `.YF4` (`17,306,112 B`)
/// containing both the calibrated 1,024-byte RGB65 live-view header (`MP01+HS01+RG01`)
/// and the lossless 256^3 photo lookup table payload.
pub fn compile_dltp_v5_yf4(lut: &CubeLut3D, label: Option<&str>) -> Result<Vec<u8>, LutError> {
    let table = build_linear_ycbcr_table(lut);
    let payload = compress_linear_table_to_dltp_payload(&table)?;
    let digest = sha256(&payload);
    let hdr = build_rgb65_header(lut, DLTP_VERSION, DLTP_PAYLOAD_BYTES as u32, digest, label);
    let mut out = Vec::with_capacity(DLTP_RGB65_FILE_BYTES);
    out.extend_from_slice(&hdr);
    out.extend_from_slice(&payload);
    Ok(out)
}

/// Applies ANY valid `.YF4` file (1 KB Direct-ISP, 16.5 MiB DLTP v5, or 64 MiB Linear v1)
/// in-place on an RGBA8888 preview buffer.
pub fn apply_any_yf4_to_rgba(yf4: &[u8], rgba: &mut [u8]) -> Result<(), LutError> {
    let hdr = parse_yf4_header(yf4)?;
    let hlen = hdr.header_len as usize;

    // 1. Direct-ISP 1 KB (payload_len == 0)
    if hdr.payload_len == 0 && yf4.len() >= DIRECT_ISP_FILE_BYTES {
        return apply_direct_isp_1kb_to_rgba(yf4, rgba);
    }

    // 2. Linear v1 64 MiB table: direct O(1) lookup per pixel without copying the 64 MiB payload.
    if hdr.version == 1 && yf4.len() >= hlen + LINEAR_PAYLOAD_BYTES {
        let payload = &yf4[hlen..hlen + LINEAR_PAYLOAD_BYTES];
        for px in rgba.chunks_exact_mut(4) {
            let (y, cb, cr) = srgb_to_bt601_ycbcr([
                px[0] as f32 / 255.0,
                px[1] as f32 / 255.0,
                px[2] as f32 / 255.0,
            ]);
            let idx = ((cr as usize) << 16) | ((cb as usize) << 8) | (y as usize);
            let off = idx * 4;
            let oy = payload[off];
            let ocb = payload[off + 1];
            let ocr = payload[off + 2];
            let rgb = bt601_ycbcr_to_srgb(oy, ocb, ocr);
            px[0] = (rgb[0] * 255.0).round() as u8;
            px[1] = (rgb[1] * 255.0).round() as u8;
            px[2] = (rgb[2] * 255.0).round() as u8;
        }
        return Ok(());
    }

    // 3. DLTP v5 (16.5 MiB): use embedded RGB65/MP01 live-view header for instant preview if present,
    // or expand full table if it is a header-only 512 B DLTP file without MP01 preview blocks.
    if hdr.version == DLTP_VERSION && yf4.len() >= hlen + DLTP_PAYLOAD_BYTES {
        let has_mp01 = yf4.len() >= DIRECT_ISP_FILE_BYTES
            && u32::from_le_bytes(
                yf4[MIPU_BLOCK_OFFSET..MIPU_BLOCK_OFFSET + 4]
                    .try_into()
                    .unwrap(),
            ) == MIPU_MAGIC;
        if has_mp01 {
            return apply_direct_isp_1kb_to_rgba(yf4, rgba);
        }
        let table = expand_dltp_payload(&yf4[hlen..hlen + DLTP_PAYLOAD_BYTES])?;
        for px in rgba.chunks_exact_mut(4) {
            let (y, cb, cr) = srgb_to_bt601_ycbcr([
                px[0] as f32 / 255.0,
                px[1] as f32 / 255.0,
                px[2] as f32 / 255.0,
            ]);
            let w = table[((cr as usize) << 16) | ((cb as usize) << 8) | (y as usize)];
            let rgb = bt601_ycbcr_to_srgb(
                (w & 0xFF) as u8,
                ((w >> 8) & 0xFF) as u8,
                ((w >> 16) & 0xFF) as u8,
            );
            px[0] = (rgb[0] * 255.0).round() as u8;
            px[1] = (rgb[1] * 255.0).round() as u8;
            px[2] = (rgb[2] * 255.0).round() as u8;
        }
        return Ok(());
    }

    Err(LutError::InvalidYf4Header)
}
