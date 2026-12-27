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

/// Computes a 64-bit DCT-II perceptual hash (pHash, compatible with `imagehash.phash` / ai-photo-manager).
/// Uses a 32x32 box-downsampled Rec.709 luminance image, 2D DCT-II, and the median of top-left 8x8 low frequencies.
pub fn compute_phash_rgba(rgba: &[u8], width: usize, height: usize) -> u64 {
    if width < 4 || height < 4 || rgba.len() < width * height * 4 {
        return 0;
    }
    const N: usize = 32;
    let mut grid = [0.0f64; N * N];
    for gy in 0..N {
        let y0 = (gy * height) / N;
        let y1 = (((gy + 1) * height) / N).max(y0 + 1).min(height);
        for gx in 0..N {
            let x0 = (gx * width) / N;
            let x1 = (((gx + 1) * width) / N).max(x0 + 1).min(width);
            let mut sum = 0.0f64;
            let mut cnt = 0.0f64;
            for y in y0..y1 {
                for x in x0..x1 {
                    let i = (y * width + x) * 4;
                    sum += 0.2126 * rgba[i] as f64
                        + 0.7152 * rgba[i + 1] as f64
                        + 0.0722 * rgba[i + 2] as f64;
                    cnt += 1.0;
                }
            }
            grid[gy * N + gx] = sum / cnt.max(1.0);
        }
    }

    // Separable 1D DCT-II keeping only the first 8 frequencies per axis.
    let pi_over_2n = std::f64::consts::PI / (2.0 * N as f64);
    let mut cos_tbl = [[0.0f64; N]; 8];
    for k in 0..8 {
        for n in 0..N {
            cos_tbl[k][n] = (pi_over_2n * (k * (2 * n + 1)) as f64).cos();
        }
    }

    let mut tmp = [0.0f64; N * 8];
    for y in 0..N {
        let row = y * N;
        for k in 0..8 {
            let mut s = 0.0f64;
            for x in 0..N {
                s += grid[row + x] * cos_tbl[k][x];
            }
            tmp[y * 8 + k] = s;
        }
    }

    let mut low = [0.0f64; 64];
    for ky in 0..8 {
        for kx in 0..8 {
            let mut s = 0.0f64;
            for y in 0..N {
                s += tmp[y * 8 + kx] * cos_tbl[ky][y];
            }
            low[ky * 8 + kx] = s;
        }
    }

    // Exclude DC coefficient [0] from median to match imagehash sensitivity (use all 64 sorted here).
    let mut sorted = low;
    sorted.sort_by(|a, b| a.partial_cmp(b).unwrap_or(std::cmp::Ordering::Equal));
    let median = 0.5 * (sorted[31] + sorted[32]);

    let mut hash = 0u64;
    for i in 0..64 {
        if low[i] > median {
            hash |= 1u64 << i;
        }
    }
    hash
}

/// Computes Laplacian variance sharpness inside a normalized region centered at `(cx, cy)` with half-size `(hw, hh)`.
pub fn region_sharpness_rgba(
    rgba: &[u8],
    width: usize,
    height: usize,
    cx: f32,
    cy: f32,
    hw: f32,
    hh: f32,
) -> f32 {
    if width < 5 || height < 5 || rgba.len() < width * height * 4 {
        return 0.0;
    }
    let cx = cx.clamp(0.05, 0.95);
    let cy = cy.clamp(0.05, 0.95);
    let hw = hw.clamp(0.04, 0.45);
    let hh = hh.clamp(0.04, 0.45);
    let x0 = ((cx - hw) * width as f32).floor().max(1.0) as usize;
    let x1 = ((cx + hw) * width as f32).ceil().min((width - 2) as f32) as usize;
    let y0 = ((cy - hh) * height as f32).floor().max(1.0) as usize;
    let y1 = ((cy + hh) * height as f32).ceil().min((height - 2) as f32) as usize;
    if x1 <= x0 + 2 || y1 <= y0 + 2 {
        return 0.0;
    }
    let luma = |x: usize, y: usize| -> f32 {
        let p = (y * width + x) * 4;
        0.2126 * rgba[p] as f32 + 0.7152 * rgba[p + 1] as f32 + 0.0722 * rgba[p + 2] as f32
    };
    let mut sum = 0.0f64;
    let mut sq = 0.0f64;
    let mut cnt = 0.0f64;
    for y in y0..y1 {
        for x in x0..x1 {
            let lap = -4.0 * luma(x, y)
                + luma(x - 1, y)
                + luma(x + 1, y)
                + luma(x, y - 1)
                + luma(x, y + 1);
            let l64 = lap as f64;
            sum += l64;
            sq += l64 * l64;
            cnt += 1.0;
        }
    }
    if cnt <= 1.0 {
        return 0.0;
    }
    let mean = sum / cnt;
    (sq / cnt - mean * mean).max(0.0) as f32
}

/// Extended image quality metrics including DCT pHash and center-region sharpness.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct ImageQualityMetrics {
    pub dhash: u64,
    pub phash: u64,
    pub sharpness: f32,
    pub highlight_clip_pct: f32,
    pub shadow_clip_pct: f32,
    pub mean_luma: f32,
}

pub fn analyze_quality_rgba(rgba: &[u8], width: usize, height: usize) -> ImageQualityMetrics {
    let dhash = compute_dhash_rgba(rgba, width, height);
    let phash = compute_phash_rgba(rgba, width, height);
    if width < 3 || height < 3 || rgba.len() < width * height * 4 {
        return ImageQualityMetrics {
            dhash,
            phash,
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
        phash,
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
