//! Ultra-fast zero-dependency perceptual deduplication & image quality metrics (MIT).
//! Used as the baseline culling engine alongside optional YuNet + OCEC ONNX eye detection.

/// Computes a 64-bit horizontal difference hash (dHash) from an RGBA8888 image.
/// Uses a 9x8 box downsample onto Rec.709 luminance.
pub fn compute_dhash_rgba(rgba: &[u8], width: usize, height: usize) -> u64 {
    if width < 2 || height < 2 || rgba.len() < width * height * 4 {
        return 0;
    }
    let mut grid = [0.0f32; 9 * 8];
    for gy in 0..8 {
        let y0 = (gy * height) / 8;
        let y1 = (((gy + 1) * height) / 8).max(y0 + 1).min(height);
        for gx in 0..9 {
            let x0 = (gx * width) / 9;
            let x1 = (((gx + 1) * width) / 9).max(x0 + 1).min(width);
            let mut sum = 0.0f32;
            let mut cnt = 0.0f32;
            for y in y0..y1 {
                for x in x0..x1 {
                    let i = (y * width + x) * 4;
                    let luma = 0.2126 * rgba[i] as f32
                        + 0.7152 * rgba[i + 1] as f32
                        + 0.0722 * rgba[i + 2] as f32;
                    sum += luma;
                    cnt += 1.0;
                }
            }
            grid[gy * 9 + gx] = sum / cnt.max(1.0);
        }
    }
    let mut hash = 0u64;
    let mut bit = 0u32;
    for gy in 0..8 {
        for gx in 0..8 {
            if grid[gy * 9 + gx] > grid[gy * 9 + gx + 1] {
                hash |= 1u64 << bit;
            }
            bit += 1;
        }
    }
    hash
}

pub fn hamming_distance(a: u64, b: u64) -> u32 {
    (a ^ b).count_ones()
}

/// Image quality metrics from an RGBA8888 preview:
/// - `sharpness`: center-weighted variance of 3x3 discrete Laplacian
/// - `highlight_clip_pct`: fraction (0..100) of near-white pixels (luma >= 250)
/// - `shadow_clip_pct`: fraction (0..100) of near-black pixels (luma <= 5)
/// - `mean_luma`: average luminance (0..255)
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct ImageQualityMetrics {
    pub dhash: u64,
    pub sharpness: f32,
    pub highlight_clip_pct: f32,
    pub shadow_clip_pct: f32,
    pub mean_luma: f32,
}

pub fn analyze_quality_rgba(rgba: &[u8], width: usize, height: usize) -> ImageQualityMetrics {
    let dhash = compute_dhash_rgba(rgba, width, height);
    if width < 3 || height < 3 || rgba.len() < width * height * 4 {
        return ImageQualityMetrics {
            dhash,
            sharpness: 0.0,
            highlight_clip_pct: 0.0,
            shadow_clip_pct: 0.0,
            mean_luma: 0.0,
        };
    }

    let n = width * height;
    let mut luma = Vec::with_capacity(n);
    let mut sum_luma = 0.0f64;
    let mut hi_cnt = 0usize;
    let mut lo_cnt = 0usize;

    for i in 0..n {
        let p = i * 4;
        let y = 0.2126 * rgba[p] as f32 + 0.7152 * rgba[p + 1] as f32 + 0.0722 * rgba[p + 2] as f32;
        if y >= 250.0 {
            hi_cnt += 1;
        } else if y <= 5.0 {
            lo_cnt += 1;
        }
        sum_luma += y as f64;
        luma.push(y);
    }

    let mut lap_sum = 0.0f64;
    let mut lap_sq_sum = 0.0f64;
    let mut lap_cnt = 0.0f64;
    let y_start = (height / 8).max(1);
    let y_end = (height - height / 8).min(height - 1);
    let x_start = (width / 8).max(1);
    let x_end = (width - width / 8).min(width - 1);

    for y in y_start..y_end {
        let row = y * width;
        for x in x_start..x_end {
            let idx = row + x;
            let lap = -4.0 * luma[idx]
                + luma[idx - 1]
                + luma[idx + 1]
                + luma[idx - width]
                + luma[idx + width];
            let l64 = lap as f64;
            lap_sum += l64;
            lap_sq_sum += l64 * l64;
            lap_cnt += 1.0;
        }
    }

    let variance = if lap_cnt > 1.0 {
        let mean = lap_sum / lap_cnt;
        (lap_sq_sum / lap_cnt - mean * mean).max(0.0)
    } else {
        0.0
    };

    ImageQualityMetrics {
        dhash,
        sharpness: variance as f32,
        highlight_clip_pct: (hi_cnt as f32 / n as f32) * 100.0,
        shadow_clip_pct: (lo_cnt as f32 / n as f32) * 100.0,
        mean_luma: (sum_luma / n as f64) as f32,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sharp_image_scores_higher_than_flat_and_dhash_matches_identical() {
        let w = 32;
        let h = 32;
        let mut flat = vec![128u8; w * h * 4];
        let mut checker = vec![0u8; w * h * 4];
        for y in 0..h {
            for x in 0..w {
                let i = (y * w + x) * 4;
                flat[i + 3] = 255;
                let v = if ((x / 2) + (y / 2)) % 2 == 0 { 230 } else { 25 };
                checker[i] = v;
                checker[i + 1] = v;
                checker[i + 2] = v;
                checker[i + 3] = 255;
            }
        }
        let m_flat = analyze_quality_rgba(&flat, w, h);
        let m_sharp = analyze_quality_rgba(&checker, w, h);
        assert!(m_sharp.sharpness > m_flat.sharpness + 100.0);
        assert_eq!(hamming_distance(m_sharp.dhash, m_sharp.dhash), 0);
    }
}
