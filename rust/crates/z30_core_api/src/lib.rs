//! Shared Rust core facade + lightweight C ABI for direct `dart:ffi` calls.

use std::slice;

pub use z30_audio::{
    analyze_audio, decode_to_mono_f32, encode_wav_pcm16_mono, render_shutter_wav,
    synthesize_preset, AudioAnalysis, AudioError, DecodedAudio, DEFAULT_SAMPLE_RATE,
    LEGACY_SAMPLE_RATE, MAX_DURATION_MS_8K, PRESET_COUNT,
};
pub use z30_checksum::{crc32, sha256, Crc32};
pub use z30_lut_yf4::{
    apply_any_yf4_to_rgba, apply_cube_to_rgba, apply_direct_isp_1kb_to_rgba,
    compile_direct_isp_1kb, compile_dltp_v5_yf4, compile_linear_v1_yf4, parse_cube_text,
    parse_yf4_header, CubeLut3D, LutError, Yf4Header, DLTP_RGB65_FILE_BYTES,
    LINEAR_RGB65_FILE_BYTES,
};
pub use z30_np3::{
    ai_recipe_to_cube_lut, compile_ai_recipe_to_direct_isp_1kb, compile_np3_to_direct_isp_1kb,
    cube_lut_to_text, detect_recipe_format, eval_ai_recipe_rgb, fit_recipe_from_rgba,
    np3_to_cube_lut, parse_np3, AiColorRecipe, Np3Error, Np3Recipe, RecipeFormat, RecipeSummary,
    AI_CURVE_POINTS, AI_RECIPE_FLOAT_COUNT, HSL_BAND_CENTERS,
};
pub use z30_pose::extract::extract_segments_from_gray;
pub use z30_pose::{encode_pose_table, parse_pose_table, PoseError, PoseTable, Segment};
pub use z30_raw_cull::{
    analyze_quality_rgba, apply_ev_temp_rgba, apply_film_burn_rgba, apply_film_grain_rgba,
    compute_dhash_rgba, compute_histogram_rgba, compute_phash_rgba, decode_nef_to_rgba,
    decode_nef_to_tiff16, decode_nef_to_tiff16_file, extract_embedded_jpeg, hamming_distance,
    md5_digest, md5_hex, parse_exif_metadata, region_sharpness_rgba, CullDecision, ExifMetadata,
    ImageQualityMetrics, PickFlag,
};

pub fn studio_core_version() -> &'static str {
    env!("CARGO_PKG_VERSION")
}

#[no_mangle]
pub extern "C" fn z30_crc32(ptr: *const u8, len: usize) -> u32 {
    if ptr.is_null() || len == 0 {
        return 0;
    }
    let bytes = unsafe { slice::from_raw_parts(ptr, len) };
    crc32(bytes)
}

/// Validates a `0x5047` `POSE.BIN` buffer. Returns number of poses (>0) or negative error code.
#[no_mangle]
pub extern "C" fn z30_validate_pose_bin(ptr: *const u8, len: usize) -> i32 {
    if ptr.is_null() {
        return -1;
    }
    let bytes = unsafe { slice::from_raw_parts(ptr, len) };
    match parse_pose_table(bytes) {
        Ok(tbl) => tbl.poses.len() as i32,
        Err(_) => -2,
    }
}

/// Finds the largest embedded JPEG preview inside a Nikon `.NEF`/TIFF buffer.
/// Writes `(offset, length)` to `out_off`/`out_len` and returns `1` on success, `0` otherwise.
#[no_mangle]
pub extern "C" fn z30_find_nef_jpeg(
    ptr: *const u8,
    len: usize,
    out_off: *mut usize,
    out_len: *mut usize,
) -> i32 {
    if ptr.is_null() || out_off.is_null() || out_len.is_null() {
        return 0;
    }
    let bytes = unsafe { slice::from_raw_parts(ptr, len) };
    let Some(jpg) = extract_embedded_jpeg(bytes) else {
        return 0;
    };
    let offset = (jpg.as_ptr() as usize) - (bytes.as_ptr() as usize);
    unsafe {
        *out_off = offset;
        *out_len = jpg.len();
    }
    1
}

/// Compiles UTF-8 `.cube` text into a calibrated 1,024-byte Direct-ISP `.YF4` written into `out_buf`.
/// Returns `1024` on success or negative error code.
#[no_mangle]
pub extern "C" fn z30_cube_to_direct_isp_yf4(
    cube_ptr: *const u8,
    cube_len: usize,
    label_ptr: *const u8,
    label_len: usize,
    out_buf: *mut u8,
    out_cap: usize,
) -> i32 {
    if cube_ptr.is_null() || out_buf.is_null() || out_cap < 1024 {
        return -1;
    }
    let raw = unsafe { slice::from_raw_parts(cube_ptr, cube_len) };
    let Ok(text) = std::str::from_utf8(raw) else {
        return -2;
    };
    let label = if !label_ptr.is_null() && label_len > 0 {
        std::str::from_utf8(unsafe { slice::from_raw_parts(label_ptr, label_len) }).ok()
    } else {
        None
    };
    let Ok(lut) = parse_cube_text(text) else {
        return -3;
    };
    let yf4 = compile_direct_isp_1kb(&lut, label);
    let dst = unsafe { slice::from_raw_parts_mut(out_buf, yf4.len()) };
    dst.copy_from_slice(&yf4);
    yf4.len() as i32
}

/// Compiles UTF-8 `.cube` text into a `17,306,112`-byte `DLTP v5` `.YF4` written into `out_buf`.
/// Returns byte count (`17306112`) on success or negative error code.
#[no_mangle]
pub extern "C" fn z30_cube_to_dltp_v5_yf4(
    cube_ptr: *const u8,
    cube_len: usize,
    label_ptr: *const u8,
    label_len: usize,
    out_buf: *mut u8,
    out_cap: usize,
) -> i32 {
    if cube_ptr.is_null() || out_buf.is_null() || out_cap < DLTP_RGB65_FILE_BYTES {
        return -1;
    }
    let raw = unsafe { slice::from_raw_parts(cube_ptr, cube_len) };
    let Ok(text) = std::str::from_utf8(raw) else {
        return -2;
    };
    let label = if !label_ptr.is_null() && label_len > 0 {
        std::str::from_utf8(unsafe { slice::from_raw_parts(label_ptr, label_len) }).ok()
    } else {
        None
    };
    let Ok(lut) = parse_cube_text(text) else {
        return -3;
    };
    let Ok(yf4) = compile_dltp_v5_yf4(&lut, label) else {
        return -4;
    };
    let dst = unsafe { slice::from_raw_parts_mut(out_buf, yf4.len()) };
    dst.copy_from_slice(&yf4);
    yf4.len() as i32
}

/// Compiles UTF-8 `.cube` text into a `67,109,888`-byte Linear v1 `.YF4` written into `out_buf`.
/// Returns byte count (`67109888`) on success or negative error code.
#[no_mangle]
pub extern "C" fn z30_cube_to_linear_v1_yf4(
    cube_ptr: *const u8,
    cube_len: usize,
    label_ptr: *const u8,
    label_len: usize,
    out_buf: *mut u8,
    out_cap: usize,
) -> i32 {
    if cube_ptr.is_null() || out_buf.is_null() || out_cap < LINEAR_RGB65_FILE_BYTES {
        return -1;
    }
    let raw = unsafe { slice::from_raw_parts(cube_ptr, cube_len) };
    let Ok(text) = std::str::from_utf8(raw) else {
        return -2;
    };
    let label = if !label_ptr.is_null() && label_len > 0 {
        std::str::from_utf8(unsafe { slice::from_raw_parts(label_ptr, label_len) }).ok()
    } else {
        None
    };
    let Ok(lut) = parse_cube_text(text) else {
        return -3;
    };
    let yf4 = compile_linear_v1_yf4(&lut, label);
    let dst = unsafe { slice::from_raw_parts_mut(out_buf, yf4.len()) };
    dst.copy_from_slice(&yf4);
    yf4.len() as i32
}

/// Compiles raw Nikon `.NP3` / `.NCP` bytes into a calibrated 1,024-byte Direct-ISP `.YF4`.
/// Returns `1024` on success or negative error code.
#[no_mangle]
pub extern "C" fn z30_np3_to_direct_isp_yf4(
    np3_ptr: *const u8,
    np3_len: usize,
    out_buf: *mut u8,
    out_cap: usize,
) -> i32 {
    if np3_ptr.is_null() || out_buf.is_null() || out_cap < 1024 {
        return -1;
    }
    let raw = unsafe { slice::from_raw_parts(np3_ptr, np3_len) };
    let Ok((_, yf4)) = compile_np3_to_direct_isp_1kb(raw) else {
        return -2;
    };
    let dst = unsafe { slice::from_raw_parts_mut(out_buf, yf4.len()) };
    dst.copy_from_slice(&yf4);
    yf4.len() as i32
}

/// Applies a raw Nikon `.NP3` / `.NCP` recipe directly in-place on an RGBA8888 preview buffer.
/// Returns `1` on success or negative error code.
#[no_mangle]
pub extern "C" fn z30_apply_np3_rgba(
    np3_ptr: *const u8,
    np3_len: usize,
    rgba_ptr: *mut u8,
    width: usize,
    height: usize,
) -> i32 {
    if np3_ptr.is_null() || rgba_ptr.is_null() || width == 0 || height == 0 {
        return -1;
    }
    let raw = unsafe { slice::from_raw_parts(np3_ptr, np3_len) };
    let Ok(recipe) = parse_np3(raw) else {
        return -2;
    };
    let lut = np3_to_cube_lut(&recipe);
    let px_len = width.saturating_mul(height).saturating_mul(4);
    let rgba = unsafe { slice::from_raw_parts_mut(rgba_ptr, px_len) };
    apply_cube_to_rgba(&lut, rgba);
    1
}

/// Extracts skeletonized line segments (`x0,y0,x1,y1` u16 tuples in `0..=1000`) from grayscale image.
/// Writes up to `max_segs` segments into `out_u16` (length `max_segs * 4`). Returns segment count.
#[no_mangle]
pub extern "C" fn z30_extract_pose_segments(
    gray_ptr: *const u8,
    width: usize,
    height: usize,
    threshold: u8,
    dark_is_stroke: u8,
    out_u16: *mut u16,
    max_segs: usize,
) -> i32 {
    if gray_ptr.is_null() || out_u16.is_null() || max_segs == 0 {
        return -1;
    }
    let gray = unsafe { slice::from_raw_parts(gray_ptr, width.saturating_mul(height)) };
    let segs = extract_segments_from_gray(
        gray,
        width,
        height,
        threshold,
        dark_is_stroke != 0,
        max_segs,
    );
    let out = unsafe { slice::from_raw_parts_mut(out_u16, segs.len() * 4) };
    for (i, s) in segs.iter().enumerate() {
        out[i * 4] = s.x0;
        out[i * 4 + 1] = s.y0;
        out[i * 4 + 2] = s.x1;
        out[i * 4 + 3] = s.y1;
    }
    segs.len() as i32
}

/// Applies a `.cube` 3D LUT in-place on an RGBA8888 pixel buffer. Returns `1` on success.
#[no_mangle]
pub extern "C" fn z30_apply_cube_rgba(
    cube_ptr: *const u8,
    cube_len: usize,
    rgba_ptr: *mut u8,
    width: usize,
    height: usize,
) -> i32 {
    if cube_ptr.is_null() || rgba_ptr.is_null() || width == 0 || height == 0 {
        return -1;
    }
    let raw = unsafe { slice::from_raw_parts(cube_ptr, cube_len) };
    let Ok(text) = std::str::from_utf8(raw) else {
        return -2;
    };
    let Ok(lut) = parse_cube_text(text) else {
        return -3;
    };
    let px_len = width.saturating_mul(height).saturating_mul(4);
    let rgba = unsafe { slice::from_raw_parts_mut(rgba_ptr, px_len) };
    apply_cube_to_rgba(&lut, rgba);
    1
}

/// Applies ANY valid `.YF4` (1 KB Direct-ISP with full `HS01`, 16.5 MiB DLTP v5, or 64 MiB Linear v1)
/// in-place on an RGBA8888 pixel buffer. Returns `1` on success or negative error code.
#[no_mangle]
pub extern "C" fn z30_apply_yf4_1kb_rgba(
    yf4_ptr: *const u8,
    yf4_len: usize,
    rgba_ptr: *mut u8,
    width: usize,
    height: usize,
) -> i32 {
    if yf4_ptr.is_null() || rgba_ptr.is_null() || width == 0 || height == 0 {
        return -1;
    }
    let yf4 = unsafe { slice::from_raw_parts(yf4_ptr, yf4_len) };
    let px_len = width.saturating_mul(height).saturating_mul(4);
    let rgba = unsafe { slice::from_raw_parts_mut(rgba_ptr, px_len) };
    match apply_any_yf4_to_rgba(yf4, rgba) {
        Ok(()) => 1,
        Err(_) => -2,
    }
}

/// Computes perceptual dHash + DCT pHash + center-weighted Laplacian sharpness + clipping.
/// Writes `[sharpness, highlight_clip_pct, shadow_clip_pct, mean_luma]` into `out_metrics[4]`.
#[no_mangle]
pub extern "C" fn z30_analyze_quality_v2_rgba(
    rgba_ptr: *const u8,
    width: usize,
    height: usize,
    out_dhash: *mut u64,
    out_phash: *mut u64,
    out_metrics: *mut f32,
) -> i32 {
    if rgba_ptr.is_null() || out_dhash.is_null() || out_phash.is_null() || out_metrics.is_null() {
        return -1;
    }
    let px_len = width.saturating_mul(height).saturating_mul(4);
    let rgba = unsafe { slice::from_raw_parts(rgba_ptr, px_len) };
    let m = analyze_quality_rgba(rgba, width, height);
    unsafe {
        *out_dhash = m.dhash;
        *out_phash = m.phash;
        let out = slice::from_raw_parts_mut(out_metrics, 4);
        out[0] = m.sharpness;
        out[1] = m.highlight_clip_pct;
        out[2] = m.shadow_clip_pct;
        out[3] = m.mean_luma;
    }
    1
}

/// Computes Laplacian variance sharpness around normalized `(cx, cy)` with half-size `(hw, hh)`.
#[no_mangle]
pub extern "C" fn z30_region_sharpness_rgba(
    rgba_ptr: *const u8,
    width: usize,
    height: usize,
    cx: f32,
    cy: f32,
    hw: f32,
    hh: f32,
) -> f32 {
    if rgba_ptr.is_null() || width < 5 || height < 5 {
        return 0.0;
    }
    let px_len = width.saturating_mul(height).saturating_mul(4);
    let rgba = unsafe { slice::from_raw_parts(rgba_ptr, px_len) };
    region_sharpness_rgba(rgba, width, height, cx, cy, hw, hh)
}

/// Parses EXIF metadata from JPEG / TIFF / Nikon NEF bytes into UTF-8 JSON.
/// Returns written bytes or negative error code (`-2` if buffer too small).
#[no_mangle]
pub extern "C" fn z30_extract_exif_json(
    in_ptr: *const u8,
    in_len: usize,
    out_buf: *mut u8,
    out_cap: usize,
) -> i32 {
    if in_ptr.is_null() || out_buf.is_null() || out_cap == 0 {
        return -1;
    }
    let bytes = unsafe { slice::from_raw_parts(in_ptr, in_len) };
    let json = parse_exif_metadata(bytes).to_json();
    let src = json.as_bytes();
    if src.len() > out_cap {
        return -2;
    }
    let dst = unsafe { slice::from_raw_parts_mut(out_buf, src.len()) };
    dst.copy_from_slice(src);
    src.len() as i32
}

/// Computes lowercase hex MD5 (32 bytes) for exact duplicate detection.
#[no_mangle]
pub extern "C" fn z30_md5_hex(
    in_ptr: *const u8,
    in_len: usize,
    out_buf: *mut u8,
    out_cap: usize,
) -> i32 {
    if in_ptr.is_null() || out_buf.is_null() || out_cap < 32 {
        return -1;
    }
    let bytes = unsafe { slice::from_raw_parts(in_ptr, in_len) };
    let hex = md5_hex(bytes);
    let dst = unsafe { slice::from_raw_parts_mut(out_buf, 32) };
    dst.copy_from_slice(hex.as_bytes());
    32
}

/// Computes perceptual dHash + center-weighted Laplacian sharpness + highlight/shadow clipping.
/// Writes `[sharpness, highlight_clip_pct, shadow_clip_pct, mean_luma]` into `out_metrics[4]`.
#[no_mangle]
pub extern "C" fn z30_analyze_quality_rgba(
    rgba_ptr: *const u8,
    width: usize,
    height: usize,
    out_dhash: *mut u64,
    out_metrics: *mut f32,
) -> i32 {
    if rgba_ptr.is_null() || out_dhash.is_null() || out_metrics.is_null() {
        return -1;
    }
    let px_len = width.saturating_mul(height).saturating_mul(4);
    let rgba = unsafe { slice::from_raw_parts(rgba_ptr, px_len) };
    let m = analyze_quality_rgba(rgba, width, height);
    unsafe {
        *out_dhash = m.dhash;
        let out = slice::from_raw_parts_mut(out_metrics, 4);
        out[0] = m.sharpness;
        out[1] = m.highlight_clip_pct;
        out[2] = m.shadow_clip_pct;
        out[3] = m.mean_luma;
    }
    1
}

/// Decodes arbitrary WAV/MP3/FLAC/OGG/M4A bytes, computes waveform peaks (`peak_bins` floats),
/// and writes `[sample_rate, duration_ms, auto_start_ms, auto_end_ms]` into `out_info[4]`.
/// Returns `1` on success or negative error code.
#[no_mangle]
pub extern "C" fn z30_audio_analyze(
    in_ptr: *const u8,
    in_len: usize,
    out_info: *mut u32,
    out_peaks: *mut f32,
    peak_bins: usize,
) -> i32 {
    if in_ptr.is_null() || out_info.is_null() || out_peaks.is_null() || peak_bins == 0 {
        return -1;
    }
    let raw = unsafe { slice::from_raw_parts(in_ptr, in_len) };
    let Ok(decoded) = decode_to_mono_f32(raw) else {
        return -2;
    };
    let analysis = analyze_audio(&decoded, peak_bins);
    unsafe {
        let info = slice::from_raw_parts_mut(out_info, 4);
        info[0] = analysis.sample_rate;
        info[1] = analysis.duration_ms;
        info[2] = analysis.auto_start_ms;
        info[3] = analysis.auto_end_ms;
        let peaks = slice::from_raw_parts_mut(out_peaks, peak_bins);
        peaks.copy_from_slice(&analysis.peaks);
    }
    1
}

/// Trims, resamples, normalizes, fades out, and encodes input audio into a strict 44-byte header
/// mono 16-bit PCM WAV for Z30 shutter slots. Returns written bytes or negative error code.
#[no_mangle]
pub extern "C" fn z30_audio_render_wav(
    in_ptr: *const u8,
    in_len: usize,
    start_ms: u32,
    end_ms: u32,
    target_sr: u32,
    normalize: u8,
    fade_out_ms: u32,
    out_buf: *mut u8,
    out_cap: usize,
) -> i32 {
    if in_ptr.is_null() || out_buf.is_null() || out_cap < 44 {
        return -1;
    }
    let raw = unsafe { slice::from_raw_parts(in_ptr, in_len) };
    let Ok(decoded) = decode_to_mono_f32(raw) else {
        return -2;
    };
    let sr = if target_sr == 0 {
        DEFAULT_SAMPLE_RATE
    } else {
        target_sr
    };
    let Ok(wav) = render_shutter_wav(&decoded, start_ms, end_ms, sr, normalize != 0, fade_out_ms)
    else {
        return -3;
    };
    if wav.len() > out_cap {
        return -4;
    }
    let dst = unsafe { slice::from_raw_parts_mut(out_buf, wav.len()) };
    dst.copy_from_slice(&wav);
    wav.len() as i32
}

/// Synthesizes one of the 6 built-in original MIT mechanical shutter presets (`preset_id = 0..5`)
/// into a strict 44-byte header mono 16-bit PCM WAV. Returns written bytes or negative error code.
#[no_mangle]
pub extern "C" fn z30_audio_preset_wav(
    preset_id: u32,
    target_sr: u32,
    out_buf: *mut u8,
    out_cap: usize,
) -> i32 {
    if out_buf.is_null() || out_cap < 44 || (preset_id as usize) >= PRESET_COUNT {
        return -1;
    }
    let sr = if target_sr == 0 {
        DEFAULT_SAMPLE_RATE
    } else {
        target_sr
    };
    let master = synthesize_preset(preset_id as usize);
    let Ok(wav) = render_shutter_wav(&master, 0, 0, sr, true, 10) else {
        return -2;
    };
    if wav.len() > out_cap {
        return -3;
    }
    let dst = unsafe { slice::from_raw_parts_mut(out_buf, wav.len()) };
    dst.copy_from_slice(&wav);
    wav.len() as i32
}

/// Fits a 107-float [`AiColorRecipe`] from a reference RGBA8888 image (and optional source preview RGBA8888).
/// Returns `107` on success or negative error code.
#[no_mangle]
pub extern "C" fn z30_fit_color_recipe_rgba(
    ref_ptr: *const u8,
    ref_w: usize,
    ref_h: usize,
    src_ptr: *const u8,
    src_w: usize,
    src_h: usize,
    out_floats: *mut f32,
    out_len: usize,
) -> i32 {
    if ref_ptr.is_null() || out_floats.is_null() || out_len < AI_RECIPE_FLOAT_COUNT || ref_w == 0 || ref_h == 0 {
        return -1;
    }
    let ref_bytes = unsafe { slice::from_raw_parts(ref_ptr, ref_w.saturating_mul(ref_h).saturating_mul(4)) };
    let src_opt = if !src_ptr.is_null() && src_w > 0 && src_h > 0 {
        let src_bytes = unsafe { slice::from_raw_parts(src_ptr, src_w.saturating_mul(src_h).saturating_mul(4)) };
        Some((src_bytes, src_w, src_h))
    } else {
        None
    };
    let recipe = fit_recipe_from_rgba(ref_bytes, ref_w, ref_h, src_opt);
    let dst = unsafe { slice::from_raw_parts_mut(out_floats, AI_RECIPE_FLOAT_COUNT) };
    if recipe.to_floats(dst) {
        AI_RECIPE_FLOAT_COUNT as i32
    } else {
        -2
    }
}

/// Applies a 107-float [`AiColorRecipe`] in-place on an RGBA8888 buffer (via `17^3` LUT for real-time speed).
/// Returns `1` on success or negative error code.
#[no_mangle]
pub extern "C" fn z30_apply_color_recipe_rgba(
    floats_ptr: *const f32,
    floats_len: usize,
    rgba_ptr: *mut u8,
    width: usize,
    height: usize,
) -> i32 {
    if floats_ptr.is_null() || rgba_ptr.is_null() || floats_len < AI_RECIPE_FLOAT_COUNT || width == 0 || height == 0 {
        return -1;
    }
    let vals = unsafe { slice::from_raw_parts(floats_ptr, floats_len) };
    let Some(recipe) = AiColorRecipe::from_floats(vals) else {
        return -2;
    };
    let lut = ai_recipe_to_cube_lut(&recipe, 17, "AI_Preview");
    let px_len = width.saturating_mul(height).saturating_mul(4);
    let rgba = unsafe { slice::from_raw_parts_mut(rgba_ptr, px_len) };
    apply_cube_to_rgba(&lut, rgba);
    1
}

/// Compiles a 107-float [`AiColorRecipe`] into a 1,024-byte Z30 Direct-ISP `.YF4`.
/// Returns `1024` on success or negative error code.
#[no_mangle]
pub extern "C" fn z30_color_recipe_to_direct_isp_yf4(
    floats_ptr: *const f32,
    floats_len: usize,
    label_ptr: *const u8,
    label_len: usize,
    out_buf: *mut u8,
    out_cap: usize,
) -> i32 {
    if floats_ptr.is_null() || out_buf.is_null() || floats_len < AI_RECIPE_FLOAT_COUNT || out_cap < 1024 {
        return -1;
    }
    let vals = unsafe { slice::from_raw_parts(floats_ptr, floats_len) };
    let Some(recipe) = AiColorRecipe::from_floats(vals) else {
        return -2;
    };
    let label = if !label_ptr.is_null() && label_len > 0 {
        std::str::from_utf8(unsafe { slice::from_raw_parts(label_ptr, label_len) }).ok()
    } else {
        None
    };
    let yf4 = compile_ai_recipe_to_direct_isp_1kb(&recipe, label);
    let dst = unsafe { slice::from_raw_parts_mut(out_buf, yf4.len()) };
    dst.copy_from_slice(&yf4);
    yf4.len() as i32
}

/// Exports a 107-float [`AiColorRecipe`] into standard UTF-8 Adobe `.cube` text.
/// Returns bytes written on success, or negative error code (`-3` if buffer too small).
#[no_mangle]
pub extern "C" fn z30_color_recipe_to_cube(
    floats_ptr: *const f32,
    floats_len: usize,
    lut_size: u32,
    title_ptr: *const u8,
    title_len: usize,
    out_buf: *mut u8,
    out_cap: usize,
) -> i32 {
    if floats_ptr.is_null() || out_buf.is_null() || floats_len < AI_RECIPE_FLOAT_COUNT {
        return -1;
    }
    let vals = unsafe { slice::from_raw_parts(floats_ptr, floats_len) };
    let Some(recipe) = AiColorRecipe::from_floats(vals) else {
        return -2;
    };
    let title = if !title_ptr.is_null() && title_len > 0 {
        std::str::from_utf8(unsafe { slice::from_raw_parts(title_ptr, title_len) }).unwrap_or("HaloLab AI Recipe")
    } else {
        "HaloLab AI Recipe"
    };
    let lut = ai_recipe_to_cube_lut(&recipe, lut_size as usize, title);
    let txt = cube_lut_to_text(&lut);
    let bytes = txt.as_bytes();
    if bytes.len() > out_cap {
        return -3;
    }
    let dst = unsafe { slice::from_raw_parts_mut(out_buf, bytes.len()) };
    dst.copy_from_slice(bytes);
    bytes.len() as i32
}

/// Decodes raw NEF Bayer sensor data to sRGB RGBA (bypassing in-camera JPEG LUT),
/// downscaled so longest edge <= `max_dim` (`0` = full size).
/// Returns written bytes (`out_w * out_h * 4`) or negative error code (`-2` = unsupported/corrupt).
#[no_mangle]
pub extern "C" fn z30_decode_nef_rgba(
    nef_ptr: *const u8,
    nef_len: usize,
    max_dim: u32,
    out_rgba: *mut u8,
    out_cap: usize,
    out_w: *mut u32,
    out_h: *mut u32,
) -> i32 {
    if nef_ptr.is_null() || out_rgba.is_null() || out_w.is_null() || out_h.is_null() {
        return -1;
    }
    let nef = unsafe { slice::from_raw_parts(nef_ptr, nef_len) };
    let Ok((rgba, w, h)) = decode_nef_to_rgba(nef, max_dim) else {
        return -2;
    };
    unsafe {
        *out_w = w;
        *out_h = h;
    }
    if rgba.len() > out_cap {
        return -3;
    }
    let dst = unsafe { slice::from_raw_parts_mut(out_rgba, rgba.len()) };
    dst.copy_from_slice(&rgba);
    rgba.len() as i32
}

/// Decodes a raw `.NEF`/RAW file on disk via `rawler` full Bayer demosaicing directly
/// into an uncompressed 16-bit sRGB TIFF file at `dst_path`, returning 1 on success or <0 on error.
#[no_mangle]
pub extern "C" fn z30_decode_nef_to_tiff16_file(
    src_path_ptr: *const u8,
    src_path_len: usize,
    dst_path_ptr: *const u8,
    dst_path_len: usize,
    out_w: *mut u32,
    out_h: *mut u32,
) -> i32 {
    if src_path_ptr.is_null() || dst_path_ptr.is_null() || src_path_len == 0 || dst_path_len == 0 {
        return -1;
    }
    let src_bytes = unsafe { slice::from_raw_parts(src_path_ptr, src_path_len) };
    let dst_bytes = unsafe { slice::from_raw_parts(dst_path_ptr, dst_path_len) };
    let (Ok(src_str), Ok(dst_str)) = (std::str::from_utf8(src_bytes), std::str::from_utf8(dst_bytes)) else {
        return -1;
    };
    match decode_nef_to_tiff16_file(std::path::Path::new(src_str), std::path::Path::new(dst_str)) {
        Ok((w, h)) => {
            if !out_w.is_null() { unsafe { *out_w = w; } }
            if !out_h.is_null() { unsafe { *out_h = h; } }
            1
        }
        Err(code) => code,
    }
}

/// Computes 256-bin RGBA histogram: `out_bins` must hold 1024 `u32`s (`R[256], G[256], B[256], Luma[256]`).
#[no_mangle]
pub extern "C" fn z30_compute_histogram_rgba(
    rgba_ptr: *const u8,
    w: u32,
    h: u32,
    out_bins: *mut u32,
) -> i32 {
    if rgba_ptr.is_null() || out_bins.is_null() || w == 0 || h == 0 {
        return -1;
    }
    let px_len = (w as usize).saturating_mul(h as usize).saturating_mul(4);
    let rgba = unsafe { slice::from_raw_parts(rgba_ptr, px_len) };
    let bins = compute_histogram_rgba(rgba, w, h);
    let dst = unsafe { slice::from_raw_parts_mut(out_bins, 1024) };
    dst.copy_from_slice(&bins);
    1
}

/// Mobile fast film darkroom (in-place RGBA):
/// EV (-2..+2) -> WB temp (-1..+1) -> .cube 3D LUT blended by strength (0..1) -> grain (0..1) -> 35mm organic burn (0..4).
#[no_mangle]
pub extern "C" fn z30_develop_film_rgba(
    rgba_ptr: *mut u8,
    w: u32,
    h: u32,
    cube_ptr: *const u8,
    cube_len: usize,
    strength: f32,
    exposure_ev: f32,
    temp_shift: f32,
    grain_level: f32,
    burn_mode: u32,
    seed: u32,
) -> i32 {
    if rgba_ptr.is_null() || w == 0 || h == 0 {
        return -1;
    }
    let px_len = (w as usize).saturating_mul(h as usize).saturating_mul(4);
    let rgba = unsafe { slice::from_raw_parts_mut(rgba_ptr, px_len) };

    apply_ev_temp_rgba(rgba, w, h, exposure_ev, temp_shift);

    let s = strength.clamp(0.0, 1.0);
    if !cube_ptr.is_null() && cube_len > 0 && s > 0.001 {
        let raw_cube = unsafe { slice::from_raw_parts(cube_ptr, cube_len) };
        let Ok(text) = std::str::from_utf8(raw_cube) else {
            return -2;
        };
        let Ok(lut) = parse_cube_text(text) else {
            return -3;
        };
        if s >= 0.999 {
            apply_cube_to_rgba(&lut, rgba);
        } else {
            let mut graded = rgba.to_vec();
            apply_cube_to_rgba(&lut, &mut graded);
            for (dst, src) in rgba.chunks_exact_mut(4).zip(graded.chunks_exact(4)) {
                dst[0] = (dst[0] as f32 + (src[0] as f32 - dst[0] as f32) * s).clamp(0.0, 255.0) as u8;
                dst[1] = (dst[1] as f32 + (src[1] as f32 - dst[1] as f32) * s).clamp(0.0, 255.0) as u8;
                dst[2] = (dst[2] as f32 + (src[2] as f32 - dst[2] as f32) * s).clamp(0.0, 255.0) as u8;
            }
        }
    }

    if grain_level > 0.001 {
        apply_film_grain_rgba(rgba, w, h, grain_level, seed);
    }
    if burn_mode >= 1 && burn_mode <= 4 {
        apply_film_burn_rgba(rgba, w, h, burn_mode, seed);
    }
    1
}

#[cfg(test)]
mod film_v2_tests {
    use super::*;

    #[test]
    fn histogram_counts_pixels_accurately() {
        let mut rgba = vec![0u8; 4 * 4 * 4];
        for px in rgba.chunks_exact_mut(4) {
            px[0] = 100;
            px[1] = 150;
            px[2] = 200;
            px[3] = 255;
        }
        let bins = compute_histogram_rgba(&rgba, 4, 4);
        assert_eq!(bins[100], 16);
        assert_eq!(bins[256 + 150], 16);
        assert_eq!(bins[512 + 200], 16);
        let sum_luma: u32 = bins[768..1024].iter().sum();
        assert_eq!(sum_luma, 16);
    }

    #[test]
    fn film_burn_modifies_edge_warmer_than_center() {
        let w = 64u32;
        let h = 48u32;
        let mut rgba = vec![40u8; (w * h * 4) as usize];
        for px in rgba.chunks_exact_mut(4) {
            px[3] = 255;
        }
        let ret = z30_develop_film_rgba(
            rgba.as_mut_ptr(),
            w,
            h,
            std::ptr::null(),
            0,
            0.0,
            0.0,
            0.0,
            0.0,
            2,
            12345,
        );
        assert_eq!(ret, 1);
        let right_edge_r = rgba[((h / 2) * w + (w - 1)) as usize * 4];
        let center_r = rgba[((h / 2) * w + (w / 2)) as usize * 4];
        assert!(right_edge_r > center_r + 40, "edge={right_edge_r}, center={center_r}");
    }
}
