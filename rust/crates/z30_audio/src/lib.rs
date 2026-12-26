//! Pure-Rust zero-ffmpeg shutter sound engine for Nikon Z30 HaloLab / Wonder Lantern.
//!
//! Features:
//! - Decodes WAV / MP3 / FLAC / OGG / M4A(AAC) via `symphonia` (MPL-2.0) to mono `f32`.
//! - Computes waveform envelope peaks + automatic silence-trim window.
//! - Anti-aliased downsampling to `8000 Hz` (current firmware spec, <= 1.08 s) or `48000 Hz` (legacy v4).
//! - Peak normalization (-1.0 dBFS), configurable fade-out, and strict 44-byte RIFF PCM WAV output.
//! - 6 original MIT physically-modeled mechanical camera shutter presets (zero third-party samples).

use std::f32::consts::PI;
use std::io::Cursor;

use symphonia::core::audio::SampleBuffer;
use symphonia::core::codecs::DecoderOptions;
use symphonia::core::errors::Error as SymphoniaError;
use symphonia::core::formats::FormatOptions;
use symphonia::core::io::MediaSourceStream;
use symphonia::core::meta::MetadataOptions;
use symphonia::core::probe::Hint;

/// Current Wonder Lantern / HaloLab firmware maximum shutter duration (1.08 s @ 8000 Hz = 8640 frames).
pub const MAX_DURATION_MS_8K: u32 = 1080;
pub const DEFAULT_SAMPLE_RATE: u32 = 8000;
pub const LEGACY_SAMPLE_RATE: u32 = 48000;
pub const PRESET_COUNT: usize = 6;

#[derive(Debug, Clone)]
pub struct DecodedAudio {
    pub sample_rate: u32,
    pub samples: Vec<f32>,
}

impl DecodedAudio {
    pub fn duration_ms(&self) -> u32 {
        if self.sample_rate == 0 {
            return 0;
        }
        ((self.samples.len() as u64 * 1000) / self.sample_rate as u64) as u32
    }
}

#[derive(Debug, Clone)]
pub struct AudioAnalysis {
    pub sample_rate: u32,
    pub duration_ms: u32,
    pub auto_start_ms: u32,
    pub auto_end_ms: u32,
    pub peaks: Vec<f32>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum AudioError {
    EmptyInput,
    UnsupportedFormat,
    DecodeFailed,
    InvalidRange,
}

/// Decodes arbitrary WAV / MP3 / FLAC / OGG / M4A bytes into mono `f32` PCM (`[-1.0, 1.0]`).
pub fn decode_to_mono_f32(bytes: &[u8]) -> Result<DecodedAudio, AudioError> {
    if bytes.len() < 12 {
        return Err(AudioError::EmptyInput);
    }
    let cursor = Cursor::new(bytes.to_vec());
    let mss = MediaSourceStream::new(Box::new(cursor), Default::default());

    let mut hint = Hint::new();
    if bytes.starts_with(b"RIFF") {
        hint.with_extension("wav");
    } else if bytes.starts_with(b"fLaC") {
        hint.with_extension("flac");
    } else if bytes.starts_with(b"OggS") {
        hint.with_extension("ogg");
    } else if bytes.len() >= 8 && &bytes[4..8] == b"ftyp" {
        hint.with_extension("m4a");
    } else if bytes.starts_with(b"ID3") || (bytes[0] == 0xFF && (bytes[1] & 0xE0) == 0xE0) {
        hint.with_extension("mp3");
    }

    let probed = symphonia::default::get_probe()
        .format(&hint, mss, &FormatOptions::default(), &MetadataOptions::default())
        .map_err(|_| AudioError::UnsupportedFormat)?;

    let mut format = probed.format;
    let track = format
        .default_track()
        .ok_or(AudioError::UnsupportedFormat)?;
    let track_id = track.id;
    let sample_rate = track.codec_params.sample_rate.unwrap_or(44100);
    let mut decoder = symphonia::default::get_codecs()
        .make(&track.codec_params, &DecoderOptions::default())
        .map_err(|_| AudioError::UnsupportedFormat)?;

    let mut mono = Vec::new();
    let max_decode_samples = (sample_rate as usize).saturating_mul(30); // Cap at 30 seconds for safety.

    loop {
        let packet = match format.next_packet() {
            Ok(p) => p,
            Err(SymphoniaError::IoError(_)) => break,
            Err(SymphoniaError::ResetRequired) => {
                decoder.reset();
                continue;
            }
            Err(_) => break,
        };
        if packet.track_id() != track_id {
            continue;
        }
        let decoded = match decoder.decode(&packet) {
            Ok(d) => d,
            Err(SymphoniaError::DecodeError(_)) => continue,
            Err(_) => break,
        };
        let spec = *decoded.spec();
        let ch = spec.channels.count().max(1);
        let frames = decoded.frames();
        if frames == 0 {
            continue;
        }
        let mut sbuf = SampleBuffer::<f32>::new(decoded.capacity() as u64, spec);
        sbuf.copy_interleaved_ref(decoded);
        let interleaved = sbuf.samples();
        mono.reserve(frames);
        for f in 0..frames {
            let mut sum = 0.0f32;
            for c in 0..ch {
                sum += interleaved[f * ch + c];
            }
            mono.push(sum / ch as f32);
        }
        if mono.len() >= max_decode_samples {
            mono.truncate(max_decode_samples);
            break;
        }
    }

    if mono.is_empty() {
        return Err(AudioError::DecodeFailed);
    }
    Ok(DecodedAudio {
        sample_rate,
        samples: mono,
    })
}

/// Computes peak envelope (`bins` bars in `[0, 1]`) and suggested auto-trim `[start_ms, end_ms]`.
pub fn analyze_audio(audio: &DecodedAudio, bins: usize) -> AudioAnalysis {
    let bins = bins.max(1);
    let n = audio.samples.len();
    let mut peaks = vec![0.0f32; bins];
    let mut global_max = 0.0f32;
    for &s in &audio.samples {
        let a = s.abs();
        if a > global_max {
            global_max = a;
        }
    }
    let norm = if global_max > 1e-6 { 1.0 / global_max } else { 1.0 };

    for b in 0..bins {
        let lo = (b * n) / bins;
        let hi = (((b + 1) * n) / bins).max(lo + 1).min(n);
        let mut pk = 0.0f32;
        for &s in &audio.samples[lo..hi] {
            let a = s.abs();
            if a > pk {
                pk = a;
            }
        }
        peaks[b] = (pk * norm).clamp(0.0, 1.0);
    }

    // Silence threshold = 2.5% of peak (-32 dB relative to peak).
    let thresh = (global_max * 0.025).max(1e-4);
    let first = audio
        .samples
        .iter()
        .position(|&s| s.abs() >= thresh)
        .unwrap_or(0);
    let last = audio
        .samples
        .iter()
        .rposition(|&s| s.abs() >= thresh)
        .unwrap_or(n.saturating_sub(1));

    let pad = (audio.sample_rate as usize * 8) / 1000; // 8 ms pre/post safety margin
    let start_idx = first.saturating_sub(pad);
    let end_idx = (last + pad).min(n);

    let sr = audio.sample_rate.max(1) as u64;
    let auto_start_ms = ((start_idx as u64 * 1000) / sr) as u32;
    let mut auto_end_ms = ((end_idx as u64 * 1000) / sr) as u32;
    if auto_end_ms <= auto_start_ms + 20 {
        auto_end_ms = audio.duration_ms().max(auto_start_ms + 20);
    }
    if auto_end_ms - auto_start_ms > MAX_DURATION_MS_8K {
        auto_end_ms = auto_start_ms + MAX_DURATION_MS_8K;
    }

    AudioAnalysis {
        sample_rate: audio.sample_rate,
        duration_ms: audio.duration_ms(),
        auto_start_ms,
        auto_end_ms,
        peaks,
    }
}

/// Anti-aliased windowed-sinc / box-prefiltered resampler from `src_sr` to `dst_sr`.
fn resample_mono(input: &[f32], src_sr: u32, dst_sr: u32) -> Vec<f32> {
    if input.is_empty() || src_sr == 0 || dst_sr == 0 {
        return Vec::new();
    }
    if src_sr == dst_sr {
        return input.to_vec();
    }
    let ratio = dst_sr as f64 / src_sr as f64;
    let out_len = ((input.len() as f64) * ratio).round().max(1.0) as usize;
    let mut out = Vec::with_capacity(out_len);

    // Simple windowed-sinc kernel (taps scaled when downsampling to prevent aliasing).
    let cutoff = ratio.min(1.0) * 0.92;
    let half_width = if ratio < 1.0 {
        ((6.0 / ratio).ceil() as isize).clamp(6, 48)
    } else {
        6isize
    };

    for i in 0..out_len {
        let center = (i as f64) / ratio;
        let c_idx = center.floor() as isize;
        let mut acc = 0.0f64;
        let mut w_sum = 0.0f64;
        let lo = (c_idx - half_width).max(0);
        let hi = (c_idx + half_width).min(input.len() as isize - 1);
        for j in lo..=hi {
            let x = j as f64 - center;
            let win = 0.54 + 0.46 * (std::f64::consts::PI * x / (half_width as f64 + 1.0)).cos();
            let sinc = if x.abs() < 1e-9 {
                1.0
            } else {
                let px = std::f64::consts::PI * x * cutoff;
                px.sin() / px
            };
            let w = win * sinc;
            acc += input[j as usize] as f64 * w;
            w_sum += w;
        }
        out.push(if w_sum.abs() > 1e-9 {
            (acc / w_sum) as f32
        } else {
            0.0
        });
    }
    out
}

/// Encodes mono `f32` PCM (`[-1.0, 1.0]`) into a strict 44-byte header RIFF 16-bit LE PCM WAV.
pub fn encode_wav_pcm16_mono(samples: &[f32], sample_rate: u32) -> Vec<u8> {
    let data_bytes = (samples.len() * 2) as u32;
    let riff_size = 36 + data_bytes;
    let byte_rate = sample_rate * 2;
    let mut out = Vec::with_capacity(44 + data_bytes as usize);

    out.extend_from_slice(b"RIFF");
    out.extend_from_slice(&riff_size.to_le_bytes());
    out.extend_from_slice(b"WAVE");
    out.extend_from_slice(b"fmt ");
    out.extend_from_slice(&16u32.to_le_bytes()); // PCM fmt chunk size
    out.extend_from_slice(&1u16.to_le_bytes()); // PCM format = 1
    out.extend_from_slice(&1u16.to_le_bytes()); // Mono
    out.extend_from_slice(&sample_rate.to_le_bytes());
    out.extend_from_slice(&byte_rate.to_le_bytes());
    out.extend_from_slice(&2u16.to_le_bytes()); // BlockAlign = 2
    out.extend_from_slice(&16u16.to_le_bytes()); // BitsPerSample = 16
    out.extend_from_slice(b"data");
    out.extend_from_slice(&data_bytes.to_le_bytes());

    for &s in samples {
        let q = (s.clamp(-1.0, 1.0) * 32767.0).round() as i16;
        out.extend_from_slice(&q.to_le_bytes());
    }
    out
}

/// Trims `[start_ms, end_ms]`, resamples to `target_sr`, applies optional normalization & fade-out,
/// enforces the 1.08 s firmware limit for 8 kHz, and emits a strict 44-byte RIFF PCM WAV.
pub fn render_shutter_wav(
    audio: &DecodedAudio,
    start_ms: u32,
    end_ms: u32,
    target_sr: u32,
    normalize: bool,
    fade_out_ms: u32,
) -> Result<Vec<u8>, AudioError> {
    if audio.samples.is_empty() || audio.sample_rate == 0 {
        return Err(AudioError::EmptyInput);
    }
    let sr = audio.sample_rate as u64;
    let s_idx = ((start_ms as u64 * sr) / 1000) as usize;
    let e_idx = if end_ms == 0 {
        audio.samples.len()
    } else {
        ((end_ms as u64 * sr) / 1000) as usize
    }
    .min(audio.samples.len());
    if s_idx >= e_idx {
        return Err(AudioError::InvalidRange);
    }

    let mut trimmed = resample_mono(&audio.samples[s_idx..e_idx], audio.sample_rate, target_sr);
    if trimmed.is_empty() {
        return Err(AudioError::InvalidRange);
    }

    // Remove DC offset so clicks never happen at boundaries.
    let mean: f32 = trimmed.iter().sum::<f32>() / trimmed.len() as f32;
    for s in &mut trimmed {
        *s -= mean;
    }

    // Cap to firmware maximum duration (1.08 s at 8 kHz; 1.50 s at 48 kHz legacy).
    let max_frames = if target_sr <= 8000 {
        ((target_sr as u64 * MAX_DURATION_MS_8K as u64) / 1000) as usize
    } else {
        ((target_sr as u64 * 1500) / 1000) as usize
    };
    if trimmed.len() > max_frames {
        trimmed.truncate(max_frames);
    }

    // Subtle 2 ms fade-in to prevent leading DC pop.
    let fi_frames = ((target_sr as usize * 2) / 1000).min(trimmed.len() / 4);
    for i in 0..fi_frames {
        trimmed[i] *= i as f32 / fi_frames.max(1) as f32;
    }

    // Configurable smooth cosine fade-out.
    if fade_out_ms > 0 {
        let fo_frames = ((target_sr as usize * fade_out_ms as usize) / 1000).min(trimmed.len());
        let start_fo = trimmed.len() - fo_frames;
        for i in 0..fo_frames {
            let t = i as f32 / fo_frames.max(1) as f32;
            let env = 0.5 * (1.0 + (PI * t).cos());
            trimmed[start_fo + i] *= env;
        }
    }

    if normalize {
        let pk = trimmed.iter().fold(0.0f32, |m, &s| m.max(s.abs()));
        if pk > 1e-6 {
            let gain = 0.89 / pk; // -1.0 dBFS headroom
            for s in &mut trimmed {
                *s = (*s * gain).clamp(-0.98, 0.98);
            }
        }
    }

    Ok(encode_wav_pcm16_mono(&trimmed, target_sr))
}

/// Deterministic PRNG (xorshift32) for physically-modeled metallic/curtain transients.
struct XorShift32(u32);
impl XorShift32 {
    fn next_f32(&mut self) -> f32 {
        let mut x = self.0;
        x ^= x << 13;
        x ^= x >> 17;
        x ^= x << 5;
        self.0 = x;
        ((x as f32) / (u32::MAX as f32)) * 2.0 - 1.0
    }
}

fn add_burst(
    buf: &mut [f32],
    sr: f32,
    t0_s: f32,
    decay_s: f32,
    amp: f32,
    tone_hz: f32,
    noise_mix: f32,
    rng: &mut XorShift32,
) {
    let start = (t0_s * sr) as usize;
    let len = ((decay_s * 6.0) * sr) as usize;
    let end = (start + len).min(buf.len());
    let mut lp = 0.0f32;
    for i in start..end {
        let dt = (i - start) as f32 / sr;
        let atk = (dt / 0.0008).min(1.0);
        let env = atk * (-dt / decay_s).exp();
        let n = rng.next_f32();
        lp = lp * 0.65 + n * 0.35;
        let tone = (2.0 * PI * tone_hz * dt).sin() + 0.45 * (2.0 * PI * tone_hz * 1.73 * dt).sin();
        buf[i] += amp * env * (tone * (1.0 - noise_mix) + lp * noise_mix);
    }
}

/// Synthesizes one of 6 original MIT physically-modeled mechanical camera shutter presets at 48 kHz.
/// - `0`: Rangefinder M (55 ms crisp cloth/metal click)
/// - `1`: Classic SLR (145 ms mirror slap + curtain return)
/// - `2`: Leaf Shutter (75 ms warm medium-format thud)
/// - `3`: Film Advance (360 ms shutter + mechanical wind ratchet)
/// - `4`: Minimal Tick (38 ms ultra-subtle cafe shutter)
/// - `5`: Crisp Dual (110 ms double-stage focal-plane snap)
pub fn synthesize_preset(preset_id: usize) -> DecodedAudio {
    let sr = 48000.0f32;
    let mut rng = XorShift32(0x5A30_1201u32.wrapping_add((preset_id as u32).wrapping_mul(0x9E37_79B9)));

    let dur_ms: usize = match preset_id {
        0 => 65,
        1 => 155,
        2 => 85,
        3 => 370,
        4 => 45,
        _ => 115,
    };
    let mut buf = vec![0.0f32; (dur_ms * 48).max(480)];

    match preset_id {
        0 => {
            // Rangefinder M: crisp metallic click + delicate second curtain
            add_burst(&mut buf, sr, 0.002, 0.006, 0.90, 2400.0, 0.55, &mut rng);
            add_burst(&mut buf, sr, 0.004, 0.011, 0.55, 860.0, 0.35, &mut rng);
            add_burst(&mut buf, sr, 0.022, 0.008, 0.65, 1950.0, 0.60, &mut rng);
        }
        1 => {
            // Classic SLR: mirror up thump + curtain snap + mirror return clack
            add_burst(&mut buf, sr, 0.002, 0.014, 0.95, 340.0, 0.45, &mut rng);
            add_burst(&mut buf, sr, 0.008, 0.009, 0.85, 1850.0, 0.65, &mut rng);
            add_burst(&mut buf, sr, 0.058, 0.018, 0.90, 420.0, 0.40, &mut rng);
            add_burst(&mut buf, sr, 0.065, 0.011, 0.72, 2200.0, 0.55, &mut rng);
        }
        2 => {
            // Medium-format leaf shutter: warm low-mid body + soft blade close
            add_burst(&mut buf, sr, 0.002, 0.012, 0.85, 520.0, 0.30, &mut rng);
            add_burst(&mut buf, sr, 0.005, 0.006, 0.45, 1400.0, 0.45, &mut rng);
            add_burst(&mut buf, sr, 0.028, 0.014, 0.60, 460.0, 0.35, &mut rng);
        }
        3 => {
            // Vintage SLR + mechanical film advance ratchet
            add_burst(&mut buf, sr, 0.002, 0.012, 0.95, 380.0, 0.45, &mut rng);
            add_burst(&mut buf, sr, 0.010, 0.009, 0.80, 1900.0, 0.60, &mut rng);
            add_burst(&mut buf, sr, 0.052, 0.014, 0.75, 480.0, 0.40, &mut rng);
            // Ratchet clicks
            for k in 0..7 {
                let t = 0.115 + k as f32 * 0.026;
                let amp = 0.38 + (k as f32 * 0.03);
                add_burst(&mut buf, sr, t, 0.0045, amp, 1650.0 + k as f32 * 90.0, 0.72, &mut rng);
            }
            add_burst(&mut buf, sr, 0.310, 0.008, 0.52, 1150.0, 0.50, &mut rng);
        }
        4 => {
            // Minimal subtle tick (quiet street / cafe)
            add_burst(&mut buf, sr, 0.002, 0.0045, 0.70, 1550.0, 0.35, &mut rng);
            add_burst(&mut buf, sr, 0.012, 0.005, 0.45, 1180.0, 0.30, &mut rng);
        }
        _ => {
            // Crisp dual-curtain snap
            add_burst(&mut buf, sr, 0.002, 0.007, 0.95, 2100.0, 0.58, &mut rng);
            add_burst(&mut buf, sr, 0.004, 0.010, 0.60, 620.0, 0.35, &mut rng);
            add_burst(&mut buf, sr, 0.038, 0.008, 0.88, 2550.0, 0.55, &mut rng);
            add_burst(&mut buf, sr, 0.041, 0.011, 0.50, 740.0, 0.30, &mut rng);
        }
    }

    // Normalize preset master to -1.0 dBFS.
    let pk = buf.iter().fold(0.0f32, |m, &s| m.max(s.abs()));
    if pk > 1e-6 {
        let g = 0.89 / pk;
        for s in &mut buf {
            *s = (*s * g).clamp(-0.98, 0.98);
        }
    }

    DecodedAudio {
        sample_rate: 48000,
        samples: buf,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn synthesizes_all_presets_and_renders_valid_8khz_wav() {
        for id in 0..PRESET_COUNT {
            let master = synthesize_preset(id);
            assert!(master.duration_ms() >= 40 && master.duration_ms() <= 400);
            let wav = render_shutter_wav(&master, 0, 0, DEFAULT_SAMPLE_RATE, true, 12)
                .expect("render preset wav");
            assert!(wav.len() > 44);
            assert_eq!(&wav[0..4], b"RIFF");
            assert_eq!(&wav[8..12], b"WAVE");
            assert_eq!(&wav[36..40], b"data");
            let sr = u32::from_le_bytes(wav[24..28].try_into().unwrap());
            let ch = u16::from_le_bytes(wav[22..24].try_into().unwrap());
            let bps = u16::from_le_bytes(wav[34..36].try_into().unwrap());
            assert_eq!((sr, ch, bps), (8000, 1, 16));
            // Decode our own WAV back through symphonia to verify full roundtrip.
            let round = decode_to_mono_f32(&wav).expect("symphonia decodes rendered wav");
            assert_eq!(round.sample_rate, 8000);
            let analysis = analyze_audio(&round, 64);
            assert_eq!(analysis.peaks.len(), 64);
            assert!(analysis.auto_end_ms > analysis.auto_start_ms);
        }
    }
}
