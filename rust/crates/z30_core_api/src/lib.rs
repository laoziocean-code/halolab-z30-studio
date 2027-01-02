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

/// Extracts the first `Exif\0\0` APP1 payload from a JPEG byte stream.
fn extract_jpeg_exif_app1(data: &[u8]) -> Option<Vec<u8>> {
    if data.len() < 4 || data[0] != 0xFF || data[1] != 0xD8 {
        return None;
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
            break;
        }
        let len = u16::from_be_bytes([data[i + 2], data[i + 3]]) as usize;
        if len < 2 || i + 2 + len > data.len() {
            break;
        }
        if marker == 0xE1 {
            let seg = &data[i + 4..i + 2 + len];
            if seg.starts_with(b"Exif\x00\x00") {
                return Some(seg.to_vec());
            }
        }
        i += 2 + len;
    }
    None
}

/// Resets IFD0 Orientation (0x0112) to 1 in-place inside an `Exif\0\0`-prefixed APP1 payload
/// so already-rotated pixels are never double-rotated by viewers.
fn reset_exif_orientation_to_one(exif: &mut [u8]) {
    if !exif.starts_with(b"Exif\x00\x00") || exif.len() < 14 {
        return;
    }
    let tiff = &mut exif[6..];
    let little = match &tiff[0..2] {
        b"II" => true,
        b"MM" => false,
        _ => return,
    };
    let r_u16 = |buf: &[u8], off: usize| -> Option<u16> {
        let s = buf.get(off..off + 2)?;
        Some(if little { u16::from_le_bytes([s[0], s[1]]) } else { u16::from_be_bytes([s[0], s[1]]) })
    };
    let r_u32 = |buf: &[u8], off: usize| -> Option<u32> {
        let s = buf.get(off..off + 4)?;
        Some(if little {
            u32::from_le_bytes([s[0], s[1], s[2], s[3]])
        } else {
            u32::from_be_bytes([s[0], s[1], s[2], s[3]])
        })
    };
    let Some(ifd0) = r_u32(tiff, 4).map(|v| v as usize) else { return };
    let Some(count) = r_u16(tiff, ifd0) else { return };
    let mut off = ifd0 + 2;
    for _ in 0..count {
        let Some(tag) = r_u16(tiff, off) else { return };
        if tag == 0x0112 {
            if off + 10 <= tiff.len() {
                let one = if little { 1u16.to_le_bytes() } else { 1u16.to_be_bytes() };
                tiff[off + 8..off + 10].copy_from_slice(&one);
            }
            return;
        }
        off += 12;
    }
}

fn read_source_exif_app1(src_path: &str) -> Option<Vec<u8>> {
    let bytes = std::fs::read(src_path).ok()?;
    let mut app1 = if bytes.starts_with(b"\xFF\xD8") {
        extract_jpeg_exif_app1(&bytes)
    } else {
        extract_embedded_jpeg(&bytes).and_then(extract_jpeg_exif_app1)
    }?;
    reset_exif_orientation_to_one(&mut app1);
    if app1.len() + 2 <= u16::MAX as usize {
        Some(app1)
    } else {
        None
    }
}

/// Decodes a standard image file (especially 8/16-bit compressed or uncompressed `.tif`/`.tiff`)
/// into tightly packed RGBA8, downscaling so longest edge <= `max_dim` (`0` = full resolution).
/// If `out_rgba` is null or `out_cap` is smaller than required, writes `out_w`/`out_h` and returns `-3`
/// so callers can allocate the exact buffer size and retry. Returns written bytes on success, or `<0` on error.
#[no_mangle]
pub extern "C" fn z30_decode_image_file_rgba(
    src_path_ptr: *const u8,
    src_path_len: usize,
    max_dim: u32,
    out_rgba: *mut u8,
    out_cap: usize,
    out_w: *mut u32,
    out_h: *mut u32,
) -> i32 {
    if src_path_ptr.is_null() || src_path_len == 0 || out_w.is_null() || out_h.is_null() {
        return -1;
    }
    let src_bytes = unsafe { slice::from_raw_parts(src_path_ptr, src_path_len) };
    let Ok(src_str) = std::str::from_utf8(src_bytes) else {
        return -1;
    };
    let mut img = match image::open(src_str) {
        Ok(i) => i,
        Err(_) => return -2,
    };
    let (sw, sh) = (img.width(), img.height());
    let long_edge = sw.max(sh);
    if max_dim > 0 && long_edge > max_dim {
        let scale = max_dim as f32 / long_edge as f32;
        let dw = ((sw as f32 * scale).round() as u32).max(1);
        let dh = ((sh as f32 * scale).round() as u32).max(1);
        img = img.resize_exact(dw, dh, image::imageops::FilterType::Triangle);
    }
    let rgba = img.to_rgba8();
    let (w, h) = rgba.dimensions();
    unsafe {
        *out_w = w;
        *out_h = h;
    }
    let raw = rgba.as_raw();
    if out_rgba.is_null() || raw.len() > out_cap {
        return -3;
    }
    let dst = unsafe { slice::from_raw_parts_mut(out_rgba, raw.len()) };
    dst.copy_from_slice(raw);
    raw.len() as i32
}

/// Encodes an RGBA8 pixel buffer as a true baseline JPEG file on disk with quality `1..=100`,
/// optionally preserving EXIF APP1 metadata from `src_path` (with Orientation reset to 1).
/// Returns `1` on success, `-1` on invalid arguments, `-2` on encoding/IO error.
#[no_mangle]
pub extern "C" fn z30_encode_rgba_jpeg_with_exif_file(
    rgba_ptr: *const u8,
    w: u32,
    h: u32,
    quality: u8,
    src_path_ptr: *const u8,
    src_path_len: usize,
    dst_path_ptr: *const u8,
    dst_path_len: usize,
) -> i32 {
    if rgba_ptr.is_null() || dst_path_ptr.is_null() || dst_path_len == 0 || w == 0 || h == 0 {
        return -1;
    }
    let Some(px_count) = (w as usize).checked_mul(h as usize) else { return -1; };
    let Some(rgba_len) = px_count.checked_mul(4) else { return -1; };
    let rgba = unsafe { slice::from_raw_parts(rgba_ptr, rgba_len) };
    let dst_bytes = unsafe { slice::from_raw_parts(dst_path_ptr, dst_path_len) };
    let Ok(dst_str) = std::str::from_utf8(dst_bytes) else { return -1; };

    let mut rgb = Vec::with_capacity(px_count.saturating_mul(3));
    for px in rgba.chunks_exact(4) {
        rgb.push(px[0]);
        rgb.push(px[1]);
        rgb.push(px[2]);
    }
    let mut encoded = Vec::with_capacity(px_count);
    let mut encoder = image::codecs::jpeg::JpegEncoder::new_with_quality(&mut encoded, quality.clamp(1, 100));
    if encoder.encode(&rgb, w, h, image::ExtendedColorType::Rgb8).is_err() {
        return -2;
    }
    if encoded.len() < 2 || encoded[0] != 0xFF || encoded[1] != 0xD8 {
        return -2;
    }

    let app1 = if !src_path_ptr.is_null() && src_path_len > 0 {
        let src_bytes = unsafe { slice::from_raw_parts(src_path_ptr, src_path_len) };
        std::str::from_utf8(src_bytes).ok().and_then(read_source_exif_app1)
    } else {
        None
    };

    use std::io::Write;
    let mut file = match std::fs::File::create(dst_str) {
        Ok(f) => std::io::BufWriter::new(f),
        Err(_) => return -2,
    };
    if let Some(exif) = app1 {
        let seg_len = (exif.len() + 2) as u16;
        if file.write_all(&[0xFF, 0xD8, 0xFF, 0xE1]).is_err()
            || file.write_all(&seg_len.to_be_bytes()).is_err()
            || file.write_all(&exif).is_err()
            || file.write_all(&encoded[2..]).is_err()
        {
            return -2;
        }
    } else if file.write_all(&encoded).is_err() {
        return -2;
    }
    if file.flush().is_err() {
        return -2;
    }
    1
}

/// Writes an RGBA8 buffer as a standard uncompressed 16-bit RGB TIFF file (`BitsPerSample = [16,16,16]`)
/// for lossless handoff to the Portrait Darkroom engine (zero external crate dependency).
/// Returns `1` on success, `-1` on invalid arguments, `-2` on IO error.
#[no_mangle]
pub extern "C" fn z30_encode_rgba_tiff16_file(
    rgba_ptr: *const u8,
    w: u32,
    h: u32,
    dst_path_ptr: *const u8,
    dst_path_len: usize,
) -> i32 {
    if rgba_ptr.is_null() || dst_path_ptr.is_null() || dst_path_len == 0 || w == 0 || h == 0 {
        return -1;
    }
    let Some(px_count) = (w as usize).checked_mul(h as usize) else { return -1; };
    let Some(rgba_len) = px_count.checked_mul(4) else { return -1; };
    let rgba = unsafe { slice::from_raw_parts(rgba_ptr, rgba_len) };
    let dst_bytes = unsafe { slice::from_raw_parts(dst_path_ptr, dst_path_len) };
    let Ok(dst_str) = std::str::from_utf8(dst_bytes) else { return -1; };

    let Some(strip_bytes) = px_count.checked_mul(6) else { return -1; };
    if strip_bytes > u32::MAX as usize - 256 {
        return -1;
    }

    use std::io::Write;
    let mut f = match std::fs::File::create(dst_str) {
        Ok(file) => std::io::BufWriter::new(file),
        Err(_) => return -2,
    };

    // Layout: Header (8) + IFD0 (2 + 10*12 + 4 = 126) + BitsPerSample[3] (6) + Strip pixel data
    const IFD_OFF: u32 = 8;
    const NUM_ENTRIES: u16 = 10;
    const BPS_OFF: u32 = IFD_OFF + 2 + (NUM_ENTRIES as u32) * 12 + 4;
    const DATA_OFF: u32 = BPS_OFF + 6;

    let mut hdr = Vec::with_capacity(DATA_OFF as usize);
    hdr.extend_from_slice(b"II");
    hdr.extend_from_slice(&42u16.to_le_bytes());
    hdr.extend_from_slice(&IFD_OFF.to_le_bytes());
    hdr.extend_from_slice(&NUM_ENTRIES.to_le_bytes());

    let push_entry = |buf: &mut Vec<u8>, tag: u16, typ: u16, count: u32, val: u32| {
        buf.extend_from_slice(&tag.to_le_bytes());
        buf.extend_from_slice(&typ.to_le_bytes());
        buf.extend_from_slice(&count.to_le_bytes());
        buf.extend_from_slice(&val.to_le_bytes());
    };
    push_entry(&mut hdr, 256, 4, 1, w); // ImageWidth (LONG)
    push_entry(&mut hdr, 257, 4, 1, h); // ImageLength (LONG)
    push_entry(&mut hdr, 258, 3, 3, BPS_OFF); // BitsPerSample (3x SHORT)
    push_entry(&mut hdr, 259, 3, 1, 1); // Compression = None
    push_entry(&mut hdr, 262, 3, 1, 2); // PhotometricInterpretation = RGB
    push_entry(&mut hdr, 273, 4, 1, DATA_OFF); // StripOffsets
    push_entry(&mut hdr, 274, 3, 1, 1); // Orientation = TopLeft
    push_entry(&mut hdr, 277, 3, 1, 3); // SamplesPerPixel = 3
    push_entry(&mut hdr, 278, 4, 1, h); // RowsPerStrip = h
    push_entry(&mut hdr, 279, 4, 1, strip_bytes as u32); // StripByteCounts
    hdr.extend_from_slice(&0u32.to_le_bytes()); // NextIFD = 0
    hdr.extend_from_slice(&16u16.to_le_bytes());
    hdr.extend_from_slice(&16u16.to_le_bytes());
    hdr.extend_from_slice(&16u16.to_le_bytes());

    if f.write_all(&hdr).is_err() {
        return -2;
    }
    let mut row_buf = vec![0u8; (w as usize) * 6];
    for y in 0..h as usize {
        let base = y * (w as usize) * 4;
        for x in 0..w as usize {
            let s = base + x * 4;
            let d = x * 6;
            // Expand 8-bit sRGB accurately across full 16-bit range (v * 257)
            let r16 = (rgba[s] as u16) * 257;
            let g16 = (rgba[s + 1] as u16) * 257;
            let b16 = (rgba[s + 2] as u16) * 257;
            row_buf[d..d + 2].copy_from_slice(&r16.to_le_bytes());
            row_buf[d + 2..d + 4].copy_from_slice(&g16.to_le_bytes());
            row_buf[d + 4..d + 6].copy_from_slice(&b16.to_le_bytes());
        }
        if f.write_all(&row_buf).is_err() {
            return -2;
        }
    }
    if f.flush().is_err() {
        return -2;
    }
    1
}

/// Encodes an RGBA8 pixel buffer as a true baseline JPEG file on disk with quality `1..=100`.
/// Returns `1` on success, `-1` on invalid arguments, `-2` on encoding/IO error.
#[no_mangle]
pub extern "C" fn z30_encode_rgba_jpeg_file(
    rgba_ptr: *const u8,
    w: u32,
    h: u32,
    quality: u8,
    dst_path_ptr: *const u8,
    dst_path_len: usize,
) -> i32 {
    if rgba_ptr.is_null() || dst_path_ptr.is_null() || dst_path_len == 0 || w == 0 || h == 0 {
        return -1;
    }
    let Some(px_count) = (w as usize).checked_mul(h as usize) else {
        return -1;
    };
    let Some(rgba_len) = px_count.checked_mul(4) else {
        return -1;
    };
    let rgba = unsafe { slice::from_raw_parts(rgba_ptr, rgba_len) };
    let dst_bytes = unsafe { slice::from_raw_parts(dst_path_ptr, dst_path_len) };
    let Ok(dst_str) = std::str::from_utf8(dst_bytes) else {
        return -1;
    };

    let mut rgb = Vec::with_capacity(px_count.saturating_mul(3));
    for px in rgba.chunks_exact(4) {
        rgb.push(px[0]);
        rgb.push(px[1]);
        rgb.push(px[2]);
    }
    let q = quality.clamp(1, 100);
    let mut file = match std::fs::File::create(dst_str) {
        Ok(f) => std::io::BufWriter::new(f),
        Err(_) => return -2,
    };
    let mut encoder = image::codecs::jpeg::JpegEncoder::new_with_quality(&mut file, q);
    if encoder.encode(&rgb, w, h, image::ExtendedColorType::Rgb8).is_err() {
        return -2;
    }
    use std::io::Write;
    if file.flush().is_err() {
        return -2;
    }
    1
}

#[cfg(test)]
mod film_v2_tests {
    use super::*;

    #[test]
    fn encodes_jpeg_with_preserved_exif_orientation_one() {
        let w = 16u32;
        let h = 16u32;
        let rgba = vec![128u8; (w * h * 4) as usize];
        // Synthetic source JPEG with APP1 Exif header and Orientation=6 (0x0006 little endian)
        let mut exif_payload = b"Exif\x00\x00II*\x00\x08\x00\x00\x00\x01\x00\x12\x01\x03\x00\x01\x00\x00\x00\x06\x00\x00\x00\x00\x00\x00\x00".to_vec();
        let seg_len = (exif_payload.len() + 2) as u16;
        let mut src_jpg = vec![0xFF, 0xD8, 0xFF, 0xE1];
        src_jpg.extend_from_slice(&seg_len.to_be_bytes());
        src_jpg.append(&mut exif_payload);
        src_jpg.extend_from_slice(&[0xFF, 0xDA, 0x00, 0x02, 0xFF, 0xD9]);
        let src_path = std::env::temp_dir().join(format!("z30_exif_src_{}.jpg", std::process::id()));
        let dst_path = std::env::temp_dir().join(format!("z30_exif_dst_{}.jpg", std::process::id()));
        std::fs::write(&src_path, &src_jpg).unwrap();
        let s_str = src_path.to_string_lossy().into_owned();
        let d_str = dst_path.to_string_lossy().into_owned();
        let rc = z30_encode_rgba_jpeg_with_exif_file(
            rgba.as_ptr(),
            w,
            h,
            90,
            s_str.as_ptr(),
            s_str.len(),
            d_str.as_ptr(),
            d_str.len(),
        );
        assert_eq!(rc, 1);
        let out = std::fs::read(&dst_path).unwrap();
        let _ = std::fs::remove_file(&src_path);
        let _ = std::fs::remove_file(&dst_path);
        let app1 = extract_jpeg_exif_app1(&out).expect("APP1 EXIF must be preserved");
        // Orientation tag value at offset 6 + 8 + 2 + 8 = 24 must be reset to 1
        assert_eq!(u16::from_le_bytes([app1[24], app1[25]]), 1);
    }

    #[test]
    fn encodes_valid_tiff16_file_header() {
        let w = 8u32;
        let h = 6u32;
        let rgba = vec![200u8; (w * h * 4) as usize];
        let path = std::env::temp_dir().join(format!("z30_tiff16_test_{}.tif", std::process::id()));
        let p_str = path.to_string_lossy().into_owned();
        let rc = z30_encode_rgba_tiff16_file(rgba.as_ptr(), w, h, p_str.as_ptr(), p_str.len());
        assert_eq!(rc, 1);
        let bytes = std::fs::read(&path).unwrap();
        assert_eq!(&bytes[0..4], &[b'I', b'I', 42, 0]);
        assert_eq!(bytes.len(), 140 + (w as usize) * (h as usize) * 6);

        // Round-trip decode 16-bit TIFF back to RGBA8
        let mut out_rgba = vec![0u8; (w * h * 4) as usize];
        let mut out_w = 0u32;
        let mut out_h = 0u32;
        let dec = z30_decode_image_file_rgba(
            p_str.as_ptr(),
            p_str.len(),
            0,
            out_rgba.as_mut_ptr(),
            out_rgba.len(),
            &mut out_w,
            &mut out_h,
        );
        let _ = std::fs::remove_file(&path);
        assert_eq!(dec, (w * h * 4) as i32);
        assert_eq!((out_w, out_h), (w, h));
        assert_eq!(out_rgba[0], 200);
        assert_eq!(out_rgba[1], 200);
        assert_eq!(out_rgba[2], 200);
        assert_eq!(out_rgba[3], 255);
    }

    #[test]
    fn encodes_valid_jpeg_file_with_soi_marker() {
        let w = 32u32;
        let h = 24u32;
        let mut rgba = vec![0u8; (w * h * 4) as usize];
        for y in 0..h {
            for x in 0..w {
                let o = ((y * w + x) * 4) as usize;
                rgba[o] = (x * 7).min(255) as u8;
                rgba[o + 1] = (y * 9).min(255) as u8;
                rgba[o + 2] = 128;
                rgba[o + 3] = 255;
            }
        }
        let path = std::env::temp_dir().join(format!("z30_jpeg_test_{}.jpg", std::process::id()));
        let path_str = path.to_string_lossy().into_owned();
        let rc = z30_encode_rgba_jpeg_file(
            rgba.as_ptr(),
            w,
            h,
            92,
            path_str.as_ptr(),
            path_str.len(),
        );
        assert_eq!(rc, 1);
        let bytes = std::fs::read(&path).expect("jpeg file should exist");
        let _ = std::fs::remove_file(&path);
        assert!(bytes.len() > 100);
        assert_eq!(&bytes[0..3], &[0xFF, 0xD8, 0xFF]);
    }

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
