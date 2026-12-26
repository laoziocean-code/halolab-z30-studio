//! High-clarity lossless monoline pose extractor (v2) for custom `POSE.BIN` frames.
//!
//! Pure Rust with zero image-crate dependencies. Mirrors the validated Python v2 pipeline:
//!   1. Threshold foreground strokes & crop tight bounding box, centered onto a <= 512px canvas.
//!   2. Small-component noise removal + Zhang-Suen skeletonization.
//!   3. Iterative dangling spur pruning (eliminates T/Y thinning hairs).
//!   4. Redundant L-corner cleanup + lossless degree-aware edge tracing (`min_chain_len = 2`).
//!   5. Spatial-grid collinear chain stitching + light Laplacian curve smoothing.
//!   6. Exterior flood-fill silhouette priority scoring (protects outer body contours over
//!      short interior wrinkles when enforcing `max_segments`).
//!   7. Mild adaptive RDP simplification + nearest-neighbor contiguous chain ordering so
//!      Z30 firmware & Studio viewfinder dash phases flow smoothly.

use std::collections::{HashMap, HashSet, VecDeque};

use crate::{Segment, COORD_MAX};

const TARGET_CANVAS: usize = 512;
const PAD_FRAC: f64 = 0.045;
const DIRS: [(isize, isize); 8] = [
    (1, 0),
    (0, 1),
    (-1, 0),
    (0, -1),
    (1, 1),
    (-1, 1),
    (-1, -1),
    (1, -1),
];

/// Extracts clean, continuous, silhouette-prioritized vector segments normalized to `0..=1000`.
pub fn extract_segments_from_gray(
    gray: &[u8],
    width: usize,
    height: usize,
    threshold: u8,
    dark_is_stroke: bool,
    max_segments: usize,
) -> Vec<Segment> {
    if width < 3 || height < 3 || gray.len() < width * height || max_segments == 0 {
        return Vec::new();
    }

    // 1. Threshold source image & locate tight foreground bounding box.
    let mut min_x = width;
    let mut min_y = height;
    let mut max_x = 0usize;
    let mut max_y = 0usize;
    let is_on = |v: u8| if dark_is_stroke { v < threshold } else { v >= threshold };

    for y in 0..height {
        let row = y * width;
        for x in 0..width {
            if is_on(gray[row + x]) {
                min_x = min_x.min(x);
                max_x = max_x.max(x);
                min_y = min_y.min(y);
                max_y = max_y.max(y);
            }
        }
    }
    if min_x > max_x || min_y > max_y {
        return Vec::new();
    }

    let bw = max_x - min_x + 1;
    let bh = max_y - min_y + 1;
    let canvas = TARGET_CANVAS.min(bw.max(bh).saturating_add(48).max(64));
    let fit = ((canvas as f64) * (1.0 - 2.0 * PAD_FRAC)).max(8.0);
    let scale = (fit / bw as f64).min(fit / bh as f64);
    let nw = ((bw as f64 * scale).round() as usize).clamp(1, canvas - 2);
    let nh = ((bh as f64 * scale).round() as usize).clamp(1, canvas - 2);
    let ox = (canvas - nw) / 2;
    let oy = (canvas - nh) / 2;

    // Area-averaged grayscale downsample into centered square canvas.
    let bg_val: u8 = if dark_is_stroke { 255 } else { 0 };
    let mut sq = vec![bg_val; canvas * canvas];
    for dy in 0..nh {
        let sy0 = min_y + ((dy as f64) / scale).floor() as usize;
        let sy1 = (min_y + (((dy + 1) as f64) / scale).ceil() as usize).min(max_y + 1);
        for dx in 0..nw {
            let sx0 = min_x + ((dx as f64) / scale).floor() as usize;
            let sx1 = (min_x + (((dx + 1) as f64) / scale).ceil() as usize).min(max_x + 1);
            let mut sum = 0u64;
            let mut cnt = 0u64;
            for sy in sy0..sy1.max(sy0 + 1).min(height) {
                let row = sy * width;
                for sx in sx0..sx1.max(sx0 + 1).min(width) {
                    sum += gray[row + sx] as u64;
                    cnt += 1;
                }
            }
            sq[(oy + dy) * canvas + (ox + dx)] = if cnt > 0 { (sum / cnt) as u8 } else { bg_val };
        }
    }

    // 2. Binarize on canvas & remove tiny noise specks.
    let mut bin = vec![0u8; canvas * canvas];
    for i in 0..bin.len() {
        bin[i] = if is_on(sq[i]) { 1 } else { 0 };
    }
    let min_area = if canvas >= 256 { 8 } else { 4 };
    clean_small_components(&mut bin, canvas, canvas, min_area);

    // 3. Zhang-Suen skeletonization + spur pruning + redundant L-corner cleanup.
    let mut skel = bin.clone();
    zhang_suen_thin(&mut skel, canvas, canvas, 90);
    prune_spurs(&mut skel, canvas, canvas, if canvas >= 256 { 9 } else { 4 });
    clean_l_corners(&mut skel, canvas, canvas);

    // 4. Lossless edge tracing + spatial-hash collinear chain stitching.
    let raw_chains = trace_polylines(&skel, canvas, canvas);
    if raw_chains.is_empty() {
        return Vec::new();
    }
    let merged = merge_collinear_chains(raw_chains, 4.5, 0.68);

    // 5. Exterior flood-fill band for silhouette-prioritized scoring.
    let band_px = if canvas >= 256 { 9 } else { 4 };
    let ext_band = build_exterior_band(&bin, canvas, canvas, band_px);
    let mut scored: Vec<(f64, Vec<(f64, f64)>)> = merged
        .into_iter()
        .filter_map(|ch| {
            let sm = smooth_chain(&ch, 2);
            let arc = chain_arc_len(&sm);
            if arc < 6.0 {
                return None;
            }
            let on_ext = ch
                .iter()
                .filter(|&&(x, y)| ext_band[y * canvas + x] != 0)
                .count();
            let ext_frac = on_ext as f64 / ch.len().max(1) as f64;
            let avg_y = ch.iter().map(|&(_, y)| y as f64).sum::<f64>()
                / ch.len().max(1) as f64
                / canvas as f64;
            let head_boost = if avg_y < 0.34 {
                1.45
            } else if avg_y < 0.65 {
                1.15
            } else {
                1.0
            };
            let mut sil_boost = 1.0 + 3.0 * ext_frac;
            if ext_frac < 0.25 && arc < 26.0 {
                sil_boost *= 0.35;
            }
            Some((arc * sil_boost * head_boost, sm))
        })
        .collect();
    scored.sort_by(|a, b| b.0.partial_cmp(&a.0).unwrap_or(std::cmp::Ordering::Equal));
    if scored.is_empty() {
        return Vec::new();
    }

    // 6. Adaptive RDP + silhouette-preserving budget fitting.
    let eps_scale = (canvas as f64) / 512.0;
    let base_eps = (2.0 * eps_scale).max(0.85);
    let min_coord_step = 6.0;
    let all_refs: Vec<&[(f64, f64)]> = scored.iter().map(|(_, c)| c.as_slice()).collect();
    let mut segs = chains_to_ordered_segs(&all_refs, base_eps, canvas, min_coord_step);

    if segs.len() > max_segments {
        let mut fitted = segs.clone();
        let mut found = false;
        for mult in [1.15, 1.35, 1.55] {
            let eps = base_eps * mult;
            let cand_all = chains_to_ordered_segs(&all_refs, eps, canvas, 7.0);
            if cand_all.len() <= max_segments {
                fitted = cand_all;
                found = true;
                break;
            }
            let (mut lo, mut hi) = (1usize, all_refs.len());
            let mut best_local: Option<Vec<Segment>> = None;
            while lo <= hi {
                let mid = (lo + hi) / 2;
                let cand = chains_to_ordered_segs(&all_refs[..mid], eps, canvas, 7.0);
                if cand.len() <= max_segments {
                    best_local = Some(cand);
                    lo = mid + 1;
                } else {
                    if mid == 0 {
                        break;
                    }
                    hi = mid - 1;
                }
            }
            if let Some(best) = best_local {
                fitted = best;
                found = true;
                if mult >= 1.35 {
                    break;
                }
            }
        }
        if !found {
            fitted.truncate(max_segments);
        }
        segs = fitted;
    } else if segs.len() < (max_segments * 3) / 4 && max_segments >= 16 {
        let (mut lo, mut hi) = (0.85 * eps_scale, base_eps);
        let mut best = segs;
        for _ in 0..8 {
            let mid = (lo + hi) * 0.5;
            let cand = chains_to_ordered_segs(&all_refs, mid, canvas, 5.0);
            if cand.len() <= max_segments {
                if cand.len() >= best.len() {
                    best = cand;
                }
                hi = mid;
            } else {
                lo = mid;
            }
        }
        segs = best;
    }

    segs.truncate(max_segments);
    segs
}

fn clean_small_components(mask: &mut [u8], w: usize, h: usize, min_area: usize) {
    let mut visited = vec![false; w * h];
    let mut stack = Vec::new();
    let mut comp = Vec::new();
    for y in 0..h {
        for x in 0..w {
            let idx = y * w + x;
            if mask[idx] == 0 || visited[idx] {
                continue;
            }
            visited[idx] = true;
            stack.push((x, y));
            comp.clear();
            while let Some((cx, cy)) = stack.pop() {
                comp.push(cy * w + cx);
                let y0 = cy.saturating_sub(1);
                let y1 = (cy + 2).min(h);
                let x0 = cx.saturating_sub(1);
                let x1 = (cx + 2).min(w);
                for ny in y0..y1 {
                    for nx in x0..x1 {
                        let nidx = ny * w + nx;
                        if mask[nidx] != 0 && !visited[nidx] {
                            visited[nidx] = true;
                            stack.push((nx, ny));
                        }
                    }
                }
            }
            if comp.len() < min_area {
                for &p in &comp {
                    mask[p] = 0;
                }
            }
        }
    }
}

fn zhang_suen_thin(img: &mut [u8], w: usize, h: usize, max_iter: usize) {
    for x in 0..w {
        img[x] = 0;
        img[(h - 1) * w + x] = 0;
    }
    for y in 0..h {
        img[y * w] = 0;
        img[y * w + (w - 1)] = 0;
    }
    let mut to_clear = Vec::new();
    for _ in 0..max_iter {
        let mut changed = false;
        for pass in 0..2 {
            to_clear.clear();
            for y in 1..(h - 1) {
                for x in 1..(w - 1) {
                    let idx = y * w + x;
                    if img[idx] == 0 {
                        continue;
                    }
                    let p2 = img[(y - 1) * w + x];
                    let p3 = img[(y - 1) * w + x + 1];
                    let p4 = img[y * w + x + 1];
                    let p5 = img[(y + 1) * w + x + 1];
                    let p6 = img[(y + 1) * w + x];
                    let p7 = img[(y + 1) * w + x - 1];
                    let p8 = img[y * w + x - 1];
                    let p9 = img[(y - 1) * w + x - 1];
                    let b = p2 + p3 + p4 + p5 + p6 + p7 + p8 + p9;
                    if !(2..=6).contains(&b) {
                        continue;
                    }
                    let nbrs = [p2, p3, p4, p5, p6, p7, p8, p9, p2];
                    let mut a = 0u8;
                    for k in 0..8 {
                        if nbrs[k] == 0 && nbrs[k + 1] == 1 {
                            a += 1;
                        }
                    }
                    if a != 1 {
                        continue;
                    }
                    let cond = if pass == 0 {
                        (p2 * p4 * p6) == 0 && (p4 * p6 * p8) == 0
                    } else {
                        (p2 * p4 * p8) == 0 && (p2 * p6 * p8) == 0
                    };
                    if cond {
                        to_clear.push(idx);
                    }
                }
            }
            if !to_clear.is_empty() {
                changed = true;
                for &idx in &to_clear {
                    img[idx] = 0;
                }
            }
        }
        if !changed {
            break;
        }
    }
}

fn degree_at(img: &[u8], w: usize, h: usize, x: usize, y: usize) -> u8 {
    let mut d = 0u8;
    for &(dx, dy) in &DIRS {
        let nx = x as isize + dx;
        let ny = y as isize + dy;
        if nx >= 0 && ny >= 0 && nx < w as isize && ny < h as isize {
            if img[ny as usize * w + nx as usize] != 0 {
                d += 1;
            }
        }
    }
    d
}

fn prune_spurs(img: &mut [u8], w: usize, h: usize, max_spur_len: usize) {
    for _ in 0..max_spur_len {
        let mut endpoints = Vec::new();
        for y in 1..(h - 1) {
            for x in 1..(w - 1) {
                if img[y * w + x] != 0 && degree_at(img, w, h, x, y) == 1 {
                    endpoints.push((x, y));
                }
            }
        }
        if endpoints.is_empty() {
            break;
        }
        let mut removed = false;
        for (sx, sy) in endpoints {
            if img[sy * w + sx] == 0 {
                continue;
            }
            let mut path = vec![(sx, sy)];
            let mut prev = None;
            let (mut cx, mut cy) = (sx, sy);
            let mut hit_junction = false;
            while path.len() <= max_spur_len {
                let mut nxt = None;
                let mut cnt = 0usize;
                for &(dx, dy) in &DIRS {
                    let nx = cx as isize + dx;
                    let ny = cy as isize + dy;
                    if nx >= 0 && ny >= 0 && nx < w as isize && ny < h as isize {
                        let (ux, uy) = (nx as usize, ny as usize);
                        if img[uy * w + ux] != 0 {
                            cnt += 1;
                            if Some((ux, uy)) != prev {
                                nxt = Some((ux, uy));
                            }
                        }
                    }
                }
                if cnt >= 3 && path.len() > 1 {
                    hit_junction = true;
                    break;
                }
                let Some((ux, uy)) = nxt else { break };
                prev = Some((cx, cy));
                cx = ux;
                cy = uy;
                path.push((cx, cy));
                let deg = degree_at(img, w, h, cx, cy);
                if deg >= 3 {
                    hit_junction = true;
                    break;
                }
                if deg == 1 {
                    break;
                }
            }
            if hit_junction && path.len() - 1 <= max_spur_len {
                for &(px, py) in &path[..path.len() - 1] {
                    img[py * w + px] = 0;
                }
                removed = true;
            }
        }
        if !removed {
            break;
        }
    }
}

fn clean_l_corners(img: &mut [u8], w: usize, h: usize) {
    let parities = [(0usize, 0usize), (1, 1), (0, 1)];
    for _ in 0..2 {
        for &(py, px) in &parities {
            let mut clear = Vec::new();
            for y in 1..(h - 1) {
                if y % 2 != py {
                    continue;
                }
                for x in 1..(w - 1) {
                    if x % 2 != px || img[y * w + x] == 0 {
                        continue;
                    }
                    let p2 = img[(y - 1) * w + x];
                    let p3 = img[(y - 1) * w + x + 1];
                    let p4 = img[y * w + x + 1];
                    let p5 = img[(y + 1) * w + x + 1];
                    let p6 = img[(y + 1) * w + x];
                    let p7 = img[(y + 1) * w + x - 1];
                    let p8 = img[y * w + x - 1];
                    let p9 = img[(y - 1) * w + x - 1];
                    let is_l = (p2 == 1 && p4 == 1 && p7 == 0 && p3 == 0)
                        || (p2 == 1 && p8 == 1 && p5 == 0 && p9 == 0)
                        || (p6 == 1 && p4 == 1 && p9 == 0 && p5 == 0)
                        || (p6 == 1 && p8 == 1 && p3 == 0 && p7 == 0);
                    if is_l {
                        clear.push(y * w + x);
                    }
                }
            }
            for idx in clear {
                img[idx] = 0;
            }
        }
    }
}

fn edge_key(a: usize, b: usize) -> (usize, usize) {
    if a < b { (a, b) } else { (b, a) }
}

fn trace_polylines(img: &[u8], w: usize, h: usize) -> Vec<Vec<(usize, usize)>> {
    let mut deg = vec![0u8; w * h];
    let mut endpoints = Vec::new();
    let mut junctions = Vec::new();
    let mut degree2 = Vec::new();

    for y in 0..h {
        for x in 0..w {
            let idx = y * w + x;
            if img[idx] == 0 {
                continue;
            }
            let d = degree_at(img, w, h, x, y);
            deg[idx] = d;
            if d == 1 {
                endpoints.push((x, y));
            } else if d >= 3 {
                junctions.push((x, y));
            } else if d == 2 {
                degree2.push((x, y));
            }
        }
    }

    let mut visited: HashSet<(usize, usize)> = HashSet::new();
    let mut chains = Vec::new();

    let walk = |visited: &mut HashSet<(usize, usize)>,
                start: (usize, usize),
                nxt: (usize, usize)|
     -> Vec<(usize, usize)> {
        let mut pts = vec![start, nxt];
        visited.insert(edge_key(start.1 * w + start.0, nxt.1 * w + nxt.0));
        let mut prev = start;
        let mut cur = nxt;
        loop {
            if deg[cur.1 * w + cur.0] != 2 {
                break;
            }
            let dx_in = cur.0 as isize - prev.0 as isize;
            let dy_in = cur.1 as isize - prev.1 as isize;
            let mut best: Option<(isize, (usize, usize))> = None;
            let cidx = cur.1 * w + cur.0;
            for &(dx, dy) in &DIRS {
                let nx = cur.0 as isize + dx;
                let ny = cur.1 as isize + dy;
                if nx < 0 || ny < 0 || nx >= w as isize || ny >= h as isize {
                    continue;
                }
                let np = (nx as usize, ny as usize);
                let nidx = np.1 * w + np.0;
                if img[nidx] == 0 || np == prev || visited.contains(&edge_key(cidx, nidx)) {
                    continue;
                }
                let score = dx * dx_in + dy * dy_in;
                if best.map_or(true, |(bs, _)| score > bs) {
                    best = Some((score, np));
                }
            }
            let Some((_, step)) = best else { break };
            visited.insert(edge_key(cidx, step.1 * w + step.0));
            pts.push(step);
            prev = cur;
            cur = step;
        }
        pts
    };

    for &(sx, sy) in endpoints.iter().chain(junctions.iter()) {
        let sidx = sy * w + sx;
        for &(dx, dy) in &DIRS {
            let nx = sx as isize + dx;
            let ny = sy as isize + dy;
            if nx < 0 || ny < 0 || nx >= w as isize || ny >= h as isize {
                continue;
            }
            let np = (nx as usize, ny as usize);
            let nidx = np.1 * w + np.0;
            if img[nidx] != 0 && !visited.contains(&edge_key(sidx, nidx)) {
                let ch = walk(&mut visited, (sx, sy), np);
                if ch.len() >= 2 {
                    chains.push(ch);
                }
            }
        }
    }

    for (sx, sy) in degree2 {
        let sidx = sy * w + sx;
        for &(dx, dy) in &DIRS {
            let nx = sx as isize + dx;
            let ny = sy as isize + dy;
            if nx < 0 || ny < 0 || nx >= w as isize || ny >= h as isize {
                continue;
            }
            let np = (nx as usize, ny as usize);
            let nidx = np.1 * w + np.0;
            if img[nidx] != 0 && !visited.contains(&edge_key(sidx, nidx)) {
                let ch = walk(&mut visited, (sx, sy), np);
                if ch.len() >= 2 {
                    chains.push(ch);
                }
            }
        }
    }

    chains
}

fn end_dir(ch: &[(usize, usize)], at_end: bool) -> (f64, f64) {
    let k = 5usize.min(ch.len().saturating_sub(1));
    if k == 0 {
        return (0.0, 0.0);
    }
    let (dx, dy) = if at_end {
        let last = ch.len() - 1;
        (
            ch[last].0 as f64 - ch[last - k].0 as f64,
            ch[last].1 as f64 - ch[last - k].1 as f64,
        )
    } else {
        (ch[0].0 as f64 - ch[k].0 as f64, ch[0].1 as f64 - ch[k].1 as f64)
    };
    let n = (dx * dx + dy * dy).sqrt();
    if n > 1e-6 { (dx / n, dy / n) } else { (0.0, 0.0) }
}

fn merge_collinear_chains(
    chains: Vec<Vec<(usize, usize)>>,
    max_gap: f64,
    min_cos: f64,
) -> Vec<Vec<(usize, usize)>> {
    if chains.len() <= 1 {
        return chains;
    }
    let mut pool: Vec<Vec<(usize, usize)>> = chains.into_iter().filter(|c| c.len() >= 2).collect();
    let mut alive = vec![true; pool.len()];
    let cell = (max_gap.ceil() as usize).max(2) as isize;

    for &(pass_gap, pass_cos) in &[(2.0, 0.55), (max_gap, min_cos)] {
        let max_iter = pool.len().saturating_mul(2);
        for _ in 0..max_iter {
            let mut changed = false;
            let alive_ids: Vec<usize> = alive
                .iter()
                .enumerate()
                .filter_map(|(i, &a)| if a { Some(i) } else { None })
                .collect();
            let mut grid: HashMap<(isize, isize), Vec<(usize, bool)>> = HashMap::new();
            for &idx in &alive_ids {
                let ch = &pool[idx];
                for (is_end, pt) in [(false, ch[0]), (true, *ch.last().unwrap())] {
                    grid.entry((pt.0 as isize / cell, pt.1 as isize / cell))
                        .or_default()
                        .push((idx, is_end));
                }
            }
            for &i in &alive_ids {
                if !alive[i] {
                    continue;
                }
                let mut best: Option<(usize, bool, bool, f64, f64)> = None;
                let (p_start, p_end) = (pool[i][0], *pool[i].last().unwrap());
                let len_i = pool[i].len();
                for (end_i, p1) in [(false, p_start), (true, p_end)] {
                    let d1 = end_dir(&pool[i], end_i);
                    if d1 == (0.0, 0.0) {
                        continue;
                    }
                    let gx = p1.0 as isize / cell;
                    let gy = p1.1 as isize / cell;
                    for ox in -1..=1 {
                        for oy in -1..=1 {
                            let Some(bucket) = grid.get(&(gx + ox, gy + oy)) else { continue };
                            for &(j, end_j) in bucket {
                                if j == i || !alive[j] {
                                    continue;
                                }
                                let p2 = if end_j { *pool[j].last().unwrap() } else { pool[j][0] };
                                let dx = p1.0 as f64 - p2.0 as f64;
                                let dy = p1.1 as f64 - p2.1 as f64;
                                let dist = (dx * dx + dy * dy).sqrt();
                                if dist > pass_gap {
                                    continue;
                                }
                                let cosv = if len_i <= 3 || pool[j].len() <= 3 {
                                    0.85
                                } else {
                                    let d2 = end_dir(&pool[j], end_j);
                                    -(d1.0 * d2.0 + d1.1 * d2.1)
                                };
                                if cosv >= pass_cos {
                                    let score = cosv - dist * 0.06;
                                    if best.map_or(true, |b| score > b.4) {
                                        best = Some((j, !end_i, end_j, dist, score));
                                    }
                                }
                            }
                        }
                    }
                }
                if let Some((j, rev_i, rev_j, dist, _)) = best {
                    let mut a_ch = std::mem::take(&mut pool[i]);
                    let mut b_ch = std::mem::take(&mut pool[j]);
                    if rev_i {
                        a_ch.reverse();
                    }
                    if rev_j {
                        b_ch.reverse();
                    }
                    if dist < 1.5 && !b_ch.is_empty() {
                        a_ch.extend(b_ch.into_iter().skip(1));
                    } else {
                        a_ch.extend(b_ch);
                    }
                    pool[i] = a_ch;
                    alive[j] = false;
                    changed = true;
                }
            }
            if !changed {
                break;
            }
        }
    }

    pool.into_iter()
        .zip(alive)
        .filter_map(|(ch, a)| if a { Some(ch) } else { None })
        .collect()
}

fn smooth_chain(pts: &[(usize, usize)], iters: usize) -> Vec<(f64, f64)> {
    let mut cur: Vec<(f64, f64)> = pts.iter().map(|&(x, y)| (x as f64, y as f64)).collect();
    if cur.len() <= 3 {
        return cur;
    }
    let last = cur.len() - 1;
    let closed = ((cur[0].0 - cur[last].0).powi(2) + (cur[0].1 - cur[last].1).powi(2)).sqrt() <= 2.0;
    for _ in 0..iters {
        let mut nxt = cur.clone();
        for i in 1..last {
            nxt[i] = (
                0.25 * cur[i - 1].0 + 0.5 * cur[i].0 + 0.25 * cur[i + 1].0,
                0.25 * cur[i - 1].1 + 0.5 * cur[i].1 + 0.25 * cur[i + 1].1,
            );
        }
        if closed {
            let avg = (
                0.25 * cur[last - 1].0 + 0.5 * cur[0].0 + 0.25 * cur[1].0,
                0.25 * cur[last - 1].1 + 0.5 * cur[0].1 + 0.25 * cur[1].1,
            );
            nxt[0] = avg;
            nxt[last] = avg;
        }
        cur = nxt;
    }
    cur
}

fn chain_arc_len(pts: &[(f64, f64)]) -> f64 {
    pts.windows(2)
        .map(|w| ((w[1].0 - w[0].0).powi(2) + (w[1].1 - w[0].1).powi(2)).sqrt())
        .sum()
}

fn build_exterior_band(bin: &[u8], w: usize, h: usize, band_px: usize) -> Vec<u8> {
    let mut ext = vec![0u8; w * h];
    let mut q = VecDeque::new();
    for x in 0..w {
        if bin[x] == 0 {
            ext[x] = 1;
            q.push_back((x, 0usize));
        }
        let b = (h - 1) * w + x;
        if bin[b] == 0 {
            ext[b] = 1;
            q.push_back((x, h - 1));
        }
    }
    for y in 0..h {
        let l = y * w;
        if bin[l] == 0 && ext[l] == 0 {
            ext[l] = 1;
            q.push_back((0usize, y));
        }
        let r = y * w + (w - 1);
        if bin[r] == 0 && ext[r] == 0 {
            ext[r] = 1;
            q.push_back((w - 1, y));
        }
    }
    while let Some((cx, cy)) = q.pop_front() {
        for &(dx, dy) in &[(1isize, 0isize), (-1, 0), (0, 1), (0, -1)] {
            let nx = cx as isize + dx;
            let ny = cy as isize + dy;
            if nx >= 0 && ny >= 0 && nx < w as isize && ny < h as isize {
                let (ux, uy) = (nx as usize, ny as usize);
                let nidx = uy * w + ux;
                if bin[nidx] == 0 && ext[nidx] == 0 {
                    ext[nidx] = 1;
                    q.push_back((ux, uy));
                }
            }
        }
    }
    // Expand exterior background inward by `band_px` via multi-source BFS.
    let mut dist = vec![usize::MAX; w * h];
    let mut dq = VecDeque::new();
    for y in 0..h {
        for x in 0..w {
            let idx = y * w + x;
            if ext[idx] != 0 {
                dist[idx] = 0;
                dq.push_back((x, y));
            }
        }
    }
    while let Some((cx, cy)) = dq.pop_front() {
        let d = dist[cy * w + cx];
        if d >= band_px {
            continue;
        }
        for &(dx, dy) in &[(1isize, 0isize), (-1, 0), (0, 1), (0, -1)] {
            let nx = cx as isize + dx;
            let ny = cy as isize + dy;
            if nx >= 0 && ny >= 0 && nx < w as isize && ny < h as isize {
                let (ux, uy) = (nx as usize, ny as usize);
                let nidx = uy * w + ux;
                if dist[nidx] == usize::MAX {
                    dist[nidx] = d + 1;
                    ext[nidx] = 1;
                    dq.push_back((ux, uy));
                }
            }
        }
    }
    ext
}

fn perp_dist(p: (f64, f64), a: (f64, f64), b: (f64, f64)) -> f64 {
    let dx = b.0 - a.0;
    let dy = b.1 - a.1;
    let len_sq = dx * dx + dy * dy;
    if len_sq < 1e-9 {
        return ((p.0 - a.0).powi(2) + (p.1 - a.1).powi(2)).sqrt();
    }
    (dy * p.0 - dx * p.1 + b.0 * a.1 - b.1 * a.0).abs() / len_sq.sqrt()
}

fn rdp_simplify(pts: &[(f64, f64)], eps: f64) -> Vec<(f64, f64)> {
    if pts.len() <= 2 {
        return pts.to_vec();
    }
    let mut keep = vec![false; pts.len()];
    keep[0] = true;
    keep[pts.len() - 1] = true;
    let mut stack = vec![(0usize, pts.len() - 1)];
    while let Some((lo, hi)) = stack.pop() {
        if hi <= lo + 1 {
            continue;
        }
        let a = pts[lo];
        let b = pts[hi];
        let mut max_d = -1.0f64;
        let mut idx = lo;
        for (i, &p) in pts.iter().enumerate().take(hi).skip(lo + 1) {
            let d = perp_dist(p, a, b);
            if d > max_d {
                max_d = d;
                idx = i;
            }
        }
        if max_d > eps {
            keep[idx] = true;
            stack.push((lo, idx));
            stack.push((idx, hi));
        }
    }
    pts.iter()
        .zip(keep)
        .filter_map(|(&p, k)| if k { Some(p) } else { None })
        .collect()
}

fn chains_to_ordered_segs(
    chains: &[&[(f64, f64)]],
    eps: f64,
    canvas: usize,
    min_seg_coord: f64,
) -> Vec<Segment> {
    let scale = COORD_MAX as f64 / (canvas - 1) as f64;
    let mut polylines: Vec<Vec<(u16, u16)>> = Vec::new();
    for &ch in chains {
        let simp = rdp_simplify(ch, eps);
        let pts: Vec<(u16, u16)> = simp
            .into_iter()
            .map(|(x, y)| {
                (
                    (x * scale).round().clamp(0.0, COORD_MAX as f64) as u16,
                    (y * scale).round().clamp(0.0, COORD_MAX as f64) as u16,
                )
            })
            .collect();
        if pts.len() < 2 {
            continue;
        }
        let mut clean = vec![pts[0]];
        for &p in &pts[1..pts.len() - 1] {
            let last = *clean.last().unwrap();
            let dist = ((p.0 as f64 - last.0 as f64).powi(2) + (p.1 as f64 - last.1 as f64).powi(2)).sqrt();
            if dist >= min_seg_coord {
                clean.push(p);
            }
        }
        let tail = *pts.last().unwrap();
        let last = *clean.last().unwrap();
        let tdist = ((tail.0 as f64 - last.0 as f64).powi(2) + (tail.1 as f64 - last.1 as f64).powi(2)).sqrt();
        if tdist >= min_seg_coord * 0.6 {
            clean.push(tail);
        }
        if clean.len() >= 2 {
            polylines.push(clean);
        }
    }
    if polylines.is_empty() {
        return Vec::new();
    }

    // Greedy nearest-neighbor stroke ordering for smooth dash continuity.
    let mut ordered = vec![polylines.remove(0)];
    while !polylines.is_empty() {
        let cur_end = *ordered.last().unwrap().last().unwrap();
        let mut best_i = 0usize;
        let mut best_rev = false;
        let mut best_d = u64::MAX;
        for (idx, pl) in polylines.iter().enumerate() {
            let p0 = pl[0];
            let d0 = (p0.0 as i64 - cur_end.0 as i64).pow(2) as u64
                + (p0.1 as i64 - cur_end.1 as i64).pow(2) as u64;
            if d0 < best_d {
                best_d = d0;
                best_i = idx;
                best_rev = false;
            }
            let p1 = *pl.last().unwrap();
            let d1 = (p1.0 as i64 - cur_end.0 as i64).pow(2) as u64
                + (p1.1 as i64 - cur_end.1 as i64).pow(2) as u64;
            if d1 < best_d {
                best_d = d1;
                best_i = idx;
                best_rev = true;
            }
        }
        let mut pick = polylines.remove(best_i);
        if best_rev {
            pick.reverse();
        }
        ordered.push(pick);
    }

    let mut segs = Vec::new();
    for pl in ordered {
        for w in pl.windows(2) {
            if w[0] != w[1] {
                segs.push(Segment {
                    x0: w[0].0,
                    y0: w[0].1,
                    x1: w[1].0,
                    y1: w[1].1,
                });
            }
        }
    }
    segs
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn extracts_continuous_ring_without_dropping_curves() {
        let (w, h) = (160usize, 160usize);
        let mut gray = vec![255u8; w * h];
        // Draw a bold dark circle outline (tests L-corner lossless tracing & normalization).
        let (cx, cy, r) = (80.0f64, 80.0f64, 52.0f64);
        for y in 0..h {
            for x in 0..w {
                let d = ((x as f64 - cx).powi(2) + (y as f64 - cy).powi(2)).sqrt();
                if (d - r).abs() <= 2.2 {
                    gray[y * w + x] = 20;
                }
            }
        }
        let segs = extract_segments_from_gray(&gray, w, h, 204, true, 120);
        assert!(segs.len() >= 10 && segs.len() <= 120, "unexpected seg count: {}", segs.len());
        let total_len: f64 = segs
            .iter()
            .map(|s| ((s.x1 as f64 - s.x0 as f64).powi(2) + (s.y1 as f64 - s.y0 as f64).powi(2)).sqrt())
            .sum();
        assert!(total_len > 2200.0, "ring contour should stay intact, got len={total_len}");
        for s in segs {
            assert!(s.x0 <= COORD_MAX && s.y0 <= COORD_MAX && s.x1 <= COORD_MAX && s.y1 <= COORD_MAX);
        }
    }

    #[test]
    fn returns_empty_for_blank_canvas() {
        let gray = vec![255u8; 64 * 64];
        assert!(extract_segments_from_gray(&gray, 64, 64, 204, true, 200).is_empty());
    }
}
