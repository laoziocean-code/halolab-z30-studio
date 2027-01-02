//! Clean-room baseline 8-bit YCbCr JPEG encoder supporting true 4:4:4 (1x1)
//! and 4:2:0 (2x2) chroma subsampling using standard ITU-T T.81 Annex K tables.

use image::RgbImage;

const ZIGZAG: [usize; 64] = [
     0,  1,  5,  6, 14, 15, 27, 28,
     2,  4,  7, 13, 16, 26, 29, 42,
     3,  8, 12, 17, 25, 30, 41, 43,
     9, 11, 18, 24, 31, 40, 44, 53,
    10, 19, 23, 32, 39, 45, 52, 54,
    20, 22, 33, 38, 46, 51, 55, 60,
    21, 34, 37, 47, 50, 56, 59, 61,
    35, 36, 48, 49, 57, 58, 62, 63,
];

const UNZIGZAG: [usize; 64] = [
     0,  1,  8, 16,  9,  2,  3, 10,
    17, 24, 32, 25, 18, 11,  4,  5,
    12, 19, 26, 33, 40, 48, 41, 34,
    27, 20, 13,  6,  7, 14, 21, 28,
    35, 42, 49, 56, 57, 50, 43, 36,
    29, 22, 15, 23, 30, 37, 44, 51,
    58, 59, 52, 45, 38, 31, 39, 46,
    53, 60, 61, 54, 47, 55, 62, 63,
];

// ITU-T T.81 Table K.1 (luma) and Table K.2 (chroma), natural order.
const STD_LUMA_Q: [u8; 64] = [
    16, 11, 10, 16,  24,  40,  51,  61,
    12, 12, 14, 19,  26,  58,  60,  55,
    14, 13, 16, 24,  40,  57,  69,  56,
    14, 17, 22, 29,  51,  87,  80,  62,
    18, 22, 37, 56,  68, 109, 103,  77,
    24, 35, 55, 64,  81, 104, 113,  92,
    49, 64, 78, 87, 103, 121, 120, 101,
    72, 92, 95, 98, 112, 100, 103,  99,
];

const STD_CHROMA_Q: [u8; 64] = [
    17, 18, 24, 47, 99, 99, 99, 99,
    18, 21, 26, 66, 99, 99, 99, 99,
    24, 26, 56, 99, 99, 99, 99, 99,
    47, 66, 99, 99, 99, 99, 99, 99,
    99, 99, 99, 99, 99, 99, 99, 99,
    99, 99, 99, 99, 99, 99, 99, 99,
    99, 99, 99, 99, 99, 99, 99, 99,
    99, 99, 99, 99, 99, 99, 99, 99,
];

const LUMA_DC_BITS: [u8; 16] = [0, 1, 5, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0];
const LUMA_DC_VALS: [u8; 12] = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11];

const CHROMA_DC_BITS: [u8; 16] = [0, 3, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0];
const CHROMA_DC_VALS: [u8; 12] = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11];

const LUMA_AC_BITS: [u8; 16] = [0, 2, 1, 3, 3, 2, 4, 3, 5, 5, 4, 4, 0, 0, 1, 0x7D];
const LUMA_AC_VALS: [u8; 162] = [
    0x01, 0x02, 0x03, 0x00, 0x04, 0x11, 0x05, 0x12, 0x21, 0x31, 0x41, 0x06, 0x13, 0x51, 0x61, 0x07,
    0x22, 0x71, 0x14, 0x32, 0x81, 0x91, 0xA1, 0x08, 0x23, 0x42, 0xB1, 0xC1, 0x15, 0x52, 0xD1, 0xF0,
    0x24, 0x33, 0x62, 0x72, 0x82, 0x09, 0x0A, 0x16, 0x17, 0x18, 0x19, 0x1A, 0x25, 0x26, 0x27, 0x28,
    0x29, 0x2A, 0x34, 0x35, 0x36, 0x37, 0x38, 0x39, 0x3A, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48, 0x49,
    0x4A, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58, 0x59, 0x5A, 0x63, 0x64, 0x65, 0x66, 0x67, 0x68, 0x69,
    0x6A, 0x73, 0x74, 0x75, 0x76, 0x77, 0x78, 0x79, 0x7A, 0x83, 0x84, 0x85, 0x86, 0x87, 0x88, 0x89,
    0x8A, 0x92, 0x93, 0x94, 0x95, 0x96, 0x97, 0x98, 0x99, 0x9A, 0xA2, 0xA3, 0xA4, 0xA5, 0xA6, 0xA7,
    0xA8, 0xA9, 0xAA, 0xB2, 0xB3, 0xB4, 0xB5, 0xB6, 0xB7, 0xB8, 0xB9, 0xBA, 0xC2, 0xC3, 0xC4, 0xC5,
    0xC6, 0xC7, 0xC8, 0xC9, 0xCA, 0xD2, 0xD3, 0xD4, 0xD5, 0xD6, 0xD7, 0xD8, 0xD9, 0xDA, 0xE1, 0xE2,
    0xE3, 0xE4, 0xE5, 0xE6, 0xE7, 0xE8, 0xE9, 0xEA, 0xF1, 0xF2, 0xF3, 0xF4, 0xF5, 0xF6, 0xF7, 0xF8,
    0xF9, 0xFA,
];

const CHROMA_AC_BITS: [u8; 16] = [0, 2, 1, 2, 4, 4, 3, 4, 7, 5, 4, 4, 0, 1, 2, 0x77];
const CHROMA_AC_VALS: [u8; 162] = [
    0x00, 0x01, 0x02, 0x03, 0x11, 0x04, 0x05, 0x21, 0x31, 0x06, 0x12, 0x41, 0x51, 0x07, 0x61, 0x71,
    0x13, 0x22, 0x32, 0x81, 0x08, 0x14, 0x42, 0x91, 0xA1, 0xB1, 0xC1, 0x09, 0x23, 0x33, 0x52, 0xF0,
    0x15, 0x62, 0x72, 0xD1, 0x0A, 0x16, 0x24, 0x34, 0xE1, 0x25, 0xF1, 0x17, 0x18, 0x19, 0x1A, 0x26,
    0x27, 0x28, 0x29, 0x2A, 0x35, 0x36, 0x37, 0x38, 0x39, 0x3A, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48,
    0x49, 0x4A, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58, 0x59, 0x5A, 0x63, 0x64, 0x65, 0x66, 0x67, 0x68,
    0x69, 0x6A, 0x73, 0x74, 0x75, 0x76, 0x77, 0x78, 0x79, 0x7A, 0x82, 0x83, 0x84, 0x85, 0x86, 0x87,
    0x88, 0x89, 0x8A, 0x92, 0x93, 0x94, 0x95, 0x96, 0x97, 0x98, 0x99, 0x9A, 0xA2, 0xA3, 0xA4, 0xA5,
    0xA6, 0xA7, 0xA8, 0xA9, 0xAA, 0xB2, 0xB3, 0xB4, 0xB5, 0xB6, 0xB7, 0xB8, 0xB9, 0xBA, 0xC2, 0xC3,
    0xC4, 0xC5, 0xC6, 0xC7, 0xC8, 0xC9, 0xCA, 0xD2, 0xD3, 0xD4, 0xD5, 0xD6, 0xD7, 0xD8, 0xD9, 0xDA,
    0xE2, 0xE3, 0xE4, 0xE5, 0xE6, 0xE7, 0xE8, 0xE9, 0xEA, 0xF2, 0xF3, 0xF4, 0xF5, 0xF6, 0xF7, 0xF8,
    0xF9, 0xFA,
];

fn build_huff_lut(bits: &[u8; 16], vals: &[u8]) -> [(u8, u16); 256] {
    let mut lut = [(0u8, 0u16); 256];
    let mut code: u16 = 0;
    let mut idx = 0usize;
    for len in 1..=16u8 {
        let cnt = bits[(len - 1) as usize] as usize;
        for _ in 0..cnt {
            if idx < vals.len() {
                lut[vals[idx] as usize] = (len, code);
                idx += 1;
            }
            code = code.wrapping_add(1);
        }
        code <<= 1;
    }
    lut
}

fn scale_qtable(base: &[u8; 64], quality: u8) -> [u8; 64] {
    let q = quality.clamp(1, 100) as i32;
    let scale = if q < 50 { 5000 / q } else { 200 - q * 2 };
    let mut out = [1u8; 64];
    for i in 0..64 {
        let v = ((base[i] as i32 * scale + 50) / 100).clamp(1, 255);
        out[i] = v as u8;
    }
    out
}

fn build_cos_table() -> [[f32; 8]; 8] {
    let mut c = [[0f32; 8]; 8];
    let inv_sqrt2 = std::f32::consts::FRAC_1_SQRT_2;
    for u in 0..8 {
        let alpha = if u == 0 { inv_sqrt2 } else { 1.0 };
        for x in 0..8 {
            c[u][x] = alpha * 0.5 * (((2 * x + 1) * u) as f32 * std::f32::consts::PI / 16.0).cos();
        }
    }
    c
}

#[inline]
fn fdct_8x8(block: &[f32; 64], cos: &[[f32; 8]; 8], qtable: &[u8; 64], out_zz: &mut [i16; 64]) {
    let mut tmp = [0f32; 64];
    for y in 0..8 {
        let row = y * 8;
        for u in 0..8 {
            let cu = &cos[u];
            let mut sum = 0.0f32;
            for x in 0..8 {
                sum += block[row + x] * cu[x];
            }
            tmp[row + u] = sum;
        }
    }
    for u in 0..8 {
        for v in 0..8 {
            let cv = &cos[v];
            let mut sum = 0.0f32;
            for y in 0..8 {
                sum += tmp[y * 8 + u] * cv[y];
            }
            let nat = v * 8 + u;
            let q = qtable[nat] as f32;
            out_zz[ZIGZAG[nat]] = (sum / q).round().clamp(-2047.0, 2047.0) as i16;
        }
    }
}

struct BitWriter {
    buf: Vec<u8>,
    bit_buf: u32,
    bit_cnt: u8,
}

impl BitWriter {
    fn new(cap: usize) -> Self {
        Self { buf: Vec::with_capacity(cap), bit_buf: 0, bit_cnt: 0 }
    }

    #[inline]
    fn write_bits(&mut self, bits: u16, n: u8) {
        if n == 0 { return; }
        self.bit_buf = (self.bit_buf << n) | (bits as u32 & ((1u32 << n) - 1));
        self.bit_cnt += n;
        while self.bit_cnt >= 8 {
            self.bit_cnt -= 8;
            let b = ((self.bit_buf >> self.bit_cnt) & 0xFF) as u8;
            self.buf.push(b);
            if b == 0xFF {
                self.buf.push(0x00);
            }
        }
    }

    fn flush_to_byte(&mut self) {
        if self.bit_cnt > 0 {
            let pad = 8 - self.bit_cnt;
            self.write_bits((1u16 << pad) - 1, pad);
        }
    }
}

#[inline]
fn category_and_bits(v: i16) -> (u8, u16) {
    if v == 0 { return (0, 0); }
    let abs_v = v.unsigned_abs();
    let cat = (16 - abs_v.leading_zeros()) as u8;
    let bits = if v > 0 {
        v as u16
    } else {
        ((v as i32) + ((1 << cat) - 1)) as u16
    };
    (cat, bits)
}

#[inline]
fn encode_block(
    zz: &[i16; 64],
    prev_dc: &mut i16,
    dc_lut: &[(u8, u16); 256],
    ac_lut: &[(u8, u16); 256],
    bw: &mut BitWriter,
) {
    let diff = zz[0] - *prev_dc;
    *prev_dc = zz[0];
    let (dc_cat, dc_bits) = category_and_bits(diff);
    let (hlen, hcode) = dc_lut[dc_cat as usize];
    bw.write_bits(hcode, hlen);
    if dc_cat > 0 {
        bw.write_bits(dc_bits, dc_cat);
    }

    let mut zero_run = 0u8;
    let mut last_nz = 63usize;
    while last_nz > 0 && zz[last_nz] == 0 {
        last_nz -= 1;
    }
    for i in 1..=last_nz {
        let val = zz[i];
        if val == 0 {
            zero_run += 1;
            if zero_run == 16 {
                let (l, c) = ac_lut[0xF0];
                bw.write_bits(c, l);
                zero_run = 0;
            }
        } else {
            let (cat, bits) = category_and_bits(val);
            let sym = ((zero_run << 4) | cat) as usize;
            let (l, c) = ac_lut[sym];
            bw.write_bits(c, l);
            bw.write_bits(bits, cat);
            zero_run = 0;
        }
    }
    if last_nz < 63 {
        let (l, c) = ac_lut[0x00];
        bw.write_bits(c, l);
    }
}

fn push_segment(out: &mut Vec<u8>, marker: u8, payload: &[u8]) {
    out.push(0xFF);
    out.push(marker);
    let len = (payload.len() + 2) as u16;
    out.extend_from_slice(&len.to_be_bytes());
    out.extend_from_slice(payload);
}

#[inline]
fn rgb_to_ycbcr(r: u8, g: u8, b: u8) -> (f32, f32, f32) {
    let rf = r as f32;
    let gf = g as f32;
    let bf = b as f32;
    let y = 0.299 * rf + 0.587 * gf + 0.114 * bf - 128.0;
    let cb = -0.168736 * rf - 0.331264 * gf + 0.5 * bf;
    let cr = 0.5 * rf - 0.418688 * gf - 0.081312 * bf;
    (y, cb, cr)
}

/// Encode `rgb` to a standalone baseline JPEG byte stream (SOI..EOI) with true
/// `4:4:4` (`subsampling_420 == false`, SOF0 `0x11`) or `4:2:0` (`subsampling_420 == true`, SOF0 `0x22`).
pub fn encode_baseline_jpeg(rgb: &RgbImage, quality: u8, subsampling_420: bool) -> Result<Vec<u8>, String> {
    let w = rgb.width() as usize;
    let h = rgb.height() as usize;
    if w == 0 || h == 0 || w > 65535 || h > 65535 {
        return Err(format!("JPEG dimensions out of bounds: {w}x{h}"));
    }

    let q_luma = scale_qtable(&STD_LUMA_Q, quality);
    let q_chroma = scale_qtable(&STD_CHROMA_Q, quality);
    let cos = build_cos_table();
    let dc_y = build_huff_lut(&LUMA_DC_BITS, &LUMA_DC_VALS);
    let ac_y = build_huff_lut(&LUMA_AC_BITS, &LUMA_AC_VALS);
    let dc_c = build_huff_lut(&CHROMA_DC_BITS, &CHROMA_DC_VALS);
    let ac_c = build_huff_lut(&CHROMA_AC_BITS, &CHROMA_AC_VALS);

    let mut out = Vec::with_capacity((w * h) / 2 + 1024);
    out.extend_from_slice(&[0xFF, 0xD8]); // SOI

    // JFIF APP0
    let app0 = [b'J', b'F', b'I', b'F', 0, 1, 1, 0, 0, 1, 0, 1, 0, 0];
    push_segment(&mut out, 0xE0, &app0);

    // DQT (0 = luma, 1 = chroma) in zigzag order
    let mut dqt0 = [0u8; 65];
    dqt0[0] = 0;
    for i in 0..64 { dqt0[1 + i] = q_luma[UNZIGZAG[i]]; }
    push_segment(&mut out, 0xDB, &dqt0);

    let mut dqt1 = [0u8; 65];
    dqt1[0] = 1;
    for i in 0..64 { dqt1[1 + i] = q_chroma[UNZIGZAG[i]]; }
    push_segment(&mut out, 0xDB, &dqt1);

    // SOF0
    let y_samp: u8 = if subsampling_420 { 0x22 } else { 0x11 };
    let sof0 = [
        8,
        ((h >> 8) & 0xFF) as u8, (h & 0xFF) as u8,
        ((w >> 8) & 0xFF) as u8, (w & 0xFF) as u8,
        3,
        1, y_samp, 0,
        2, 0x11, 1,
        3, 0x11, 1,
    ];
    push_segment(&mut out, 0xC0, &sof0);

    // DHT segments
    let write_dht = |out: &mut Vec<u8>, id: u8, bits: &[u8; 16], vals: &[u8]| {
        let mut p = Vec::with_capacity(1 + 16 + vals.len());
        p.push(id);
        p.extend_from_slice(bits);
        p.extend_from_slice(vals);
        push_segment(out, 0xC4, &p);
    };
    write_dht(&mut out, 0x00, &LUMA_DC_BITS, &LUMA_DC_VALS);
    write_dht(&mut out, 0x10, &LUMA_AC_BITS, &LUMA_AC_VALS);
    write_dht(&mut out, 0x01, &CHROMA_DC_BITS, &CHROMA_DC_VALS);
    write_dht(&mut out, 0x11, &CHROMA_AC_BITS, &CHROMA_AC_VALS);

    // SOS
    let sos = [3, 1, 0x00, 2, 0x11, 3, 0x11, 0, 63, 0];
    push_segment(&mut out, 0xDA, &sos);

    let raw = rgb.as_raw();
    let sample_px = |x: usize, y: usize| -> (f32, f32, f32) {
        let cx = x.min(w - 1);
        let cy = y.min(h - 1);
        let i = (cy * w + cx) * 3;
        rgb_to_ycbcr(raw[i], raw[i + 1], raw[i + 2])
    };

    let mut bw = BitWriter::new((w * h) / 3 + 256);
    let mut prev_y = 0i16;
    let mut prev_cb = 0i16;
    let mut prev_cr = 0i16;
    let mut zz = [0i16; 64];

    if subsampling_420 {
        let mut my = 0usize;
        while my < h {
            let mut mx = 0usize;
            while mx < w {
                let mut cb_blk = [0f32; 64];
                let mut cr_blk = [0f32; 64];
                for by in 0..2 {
                    for bx in 0..2 {
                        let mut y_blk = [0f32; 64];
                        for dy in 0..8 {
                            let py = my + by * 8 + dy;
                            for dx in 0..8 {
                                let px = mx + bx * 8 + dx;
                                let (yv, cbv, crv) = sample_px(px, py);
                                y_blk[dy * 8 + dx] = yv;
                                let cidx = (by * 4 + (dy >> 1)) * 8 + (bx * 4 + (dx >> 1));
                                cb_blk[cidx] += cbv * 0.25;
                                cr_blk[cidx] += crv * 0.25;
                            }
                        }
                        fdct_8x8(&y_blk, &cos, &q_luma, &mut zz);
                        encode_block(&zz, &mut prev_y, &dc_y, &ac_y, &mut bw);
                    }
                }
                fdct_8x8(&cb_blk, &cos, &q_chroma, &mut zz);
                encode_block(&zz, &mut prev_cb, &dc_c, &ac_c, &mut bw);
                fdct_8x8(&cr_blk, &cos, &q_chroma, &mut zz);
                encode_block(&zz, &mut prev_cr, &dc_c, &ac_c, &mut bw);
                mx += 16;
            }
            my += 16;
        }
    } else {
        let mut my = 0usize;
        while my < h {
            let mut mx = 0usize;
            while mx < w {
                let mut y_blk = [0f32; 64];
                let mut cb_blk = [0f32; 64];
                let mut cr_blk = [0f32; 64];
                for dy in 0..8 {
                    let py = my + dy;
                    for dx in 0..8 {
                        let px = mx + dx;
                        let (yv, cbv, crv) = sample_px(px, py);
                        let k = dy * 8 + dx;
                        y_blk[k] = yv;
                        cb_blk[k] = cbv;
                        cr_blk[k] = crv;
                    }
                }
                fdct_8x8(&y_blk, &cos, &q_luma, &mut zz);
                encode_block(&zz, &mut prev_y, &dc_y, &ac_y, &mut bw);
                fdct_8x8(&cb_blk, &cos, &q_chroma, &mut zz);
                encode_block(&zz, &mut prev_cb, &dc_c, &ac_c, &mut bw);
                fdct_8x8(&cr_blk, &cos, &q_chroma, &mut zz);
                encode_block(&zz, &mut prev_cr, &dc_c, &ac_c, &mut bw);
                mx += 8;
            }
            my += 8;
        }
    }

    bw.flush_to_byte();
    out.extend_from_slice(&bw.buf);
    out.extend_from_slice(&[0xFF, 0xD9]); // EOI
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn find_sof0_y_sampling(jpeg: &[u8]) -> Option<u8> {
        let mut i = 2usize;
        while i + 4 < jpeg.len() {
            if jpeg[i] != 0xFF { break; }
            let marker = jpeg[i + 1];
            if marker == 0xDA || marker == 0xD9 { break; }
            let len = u16::from_be_bytes([jpeg[i + 2], jpeg[i + 3]]) as usize;
            if marker == 0xC0 && i + 11 < jpeg.len() {
                return Some(jpeg[i + 11]);
            }
            i += 2 + len;
        }
        None
    }

    #[test]
    fn encodes_true_444_and_420_and_decodes_cleanly() {
        let img = RgbImage::from_fn(73, 51, |x, y| {
            image::Rgb([
                ((x * 3 + y * 2) % 256) as u8,
                ((x * 5 + 40) % 256) as u8,
                ((y * 4 + 80) % 256) as u8,
            ])
        });
        let j444 = encode_baseline_jpeg(&img, 95, false).unwrap();
        let j420 = encode_baseline_jpeg(&img, 95, true).unwrap();
        assert_eq!(find_sof0_y_sampling(&j444), Some(0x11));
        assert_eq!(find_sof0_y_sampling(&j420), Some(0x22));
        assert!(j420.len() < j444.len(), "4:2:0 ({}) should be smaller than 4:4:4 ({})", j420.len(), j444.len());
        let dec444 = image::load_from_memory(&j444).unwrap().to_rgb8();
        let dec420 = image::load_from_memory(&j420).unwrap().to_rgb8();
        assert_eq!(dec444.dimensions(), img.dimensions());
        assert_eq!(dec420.dimensions(), img.dimensions());
        let mean_err_444 = img.as_raw().iter().zip(dec444.as_raw()).map(|(a, b)| (*a as i32 - *b as i32).abs() as f64).sum::<f64>()
            / (img.as_raw().len() as f64);
        assert!(mean_err_444 <= 2.0, "4:4:4 Q95 mean channel error too large: {mean_err_444}");
    }
}
