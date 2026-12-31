import 'dart:math' as math;
import 'dart:typed_data';

class HalfPressPresetSpec {
  const HalfPressPresetSpec({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.tag,
  });

  final int id;
  final String title;
  final String subtitle;
  final String tag;
}

/// Pure-Dart 48 kHz mono 16-bit canonical WAV synthesizer for 6 classic camera
/// half-press AF confirmation cues (zero native dependency, camera-ready 44B WAV).
class HalfPressSynth {
  static const List<HalfPressPresetSpec> presets = [
    HalfPressPresetSpec(
      id: 0,
      title: '富士 X100 脆双音',
      subtitle: '3.6kHz 清脆双鸣 · 经典富士合焦感',
      tag: '热门',
    ),
    HalfPressPresetSpec(
      id: 1,
      title: '理光 GR 街拍轻滴',
      subtitle: '2.4kHz 克制柔和短音 · 扫街不打扰',
      tag: '街拍',
    ),
    HalfPressPresetSpec(
      id: 2,
      title: '尼康 D700/Zf 复古',
      subtitle: '2.9kHz 干净双音 · 经典单反合焦',
      tag: '经典',
    ),
    HalfPressPresetSpec(
      id: 3,
      title: '徕卡 Q 极简乐音',
      subtitle: '1.76kHz 温润和弦轻鸣 · 高级质感',
      tag: '优雅',
    ),
    HalfPressPresetSpec(
      id: 4,
      title: '佳能 EOS 清亮上扬',
      subtitle: '3.2→3.5kHz 干脆确认双频',
      tag: '利落',
    ),
    HalfPressPresetSpec(
      id: 5,
      title: '机械预行程轻哒',
      subtitle: '无电子哔声 · 模拟金属触点轻响',
      tag: '机械',
    ),
  ];

  static Uint8List synthesizeWav(int presetId, {int sampleRate = 48000}) {
    final sr = (sampleRate == 8000 || sampleRate == 16000 || sampleRate == 24000 || sampleRate == 48000)
        ? sampleRate
        : 48000;
    final samples = switch (presetId) {
      0 => _synthDualTone(sr, f1: 3650, d1Ms: 32, gapMs: 24, f2: 3650, d2Ms: 38, harm: 0.14, gain: 0.72),
      1 => _synthSingleSoft(sr, freq: 2450, durMs: 38, gain: 0.56),
      2 => _synthDualTone(sr, f1: 2920, d1Ms: 34, gapMs: 28, f2: 2920, d2Ms: 42, harm: 0.10, gain: 0.70),
      3 => _synthLeicaChime(sr),
      4 => _synthDualTone(sr, f1: 3180, d1Ms: 28, gapMs: 20, f2: 3520, d2Ms: 38, harm: 0.12, gain: 0.70),
      5 => _synthMechanicalPreClick(sr),
      _ => _synthDualTone(sr, f1: 3650, d1Ms: 32, gapMs: 24, f2: 3650, d2Ms: 38, harm: 0.14, gain: 0.72),
    };
    return _wrapCanonicalWav(samples, sr);
  }

  static Int16List _synthDualTone(
    int sr, {
    required double f1,
    required int d1Ms,
    required int gapMs,
    required double f2,
    required int d2Ms,
    required double harm,
    required double gain,
  }) {
    final n1 = (sr * d1Ms / 1000).round();
    final ng = (sr * gapMs / 1000).round();
    final n2 = (sr * d2Ms / 1000).round();
    final tail = (sr * 0.012).round();
    final out = Int16List(n1 + ng + n2 + tail);
    _addTone(out, 0, n1, sr, f1, harm: harm, gain: gain);
    _addTone(out, n1 + ng, n2, sr, f2, harm: harm, gain: gain * 0.96);
    return out;
  }

  static Int16List _synthSingleSoft(int sr, {required double freq, required int durMs, required double gain}) {
    final n = (sr * durMs / 1000).round();
    final tail = (sr * 0.012).round();
    final out = Int16List(n + tail);
    _addTone(out, 0, n, sr, freq, harm: 0.06, gain: gain, attackMs: 4.5, releaseMs: 14.0);
    return out;
  }

  static Int16List _synthLeicaChime(int sr) {
    final n = (sr * 0.068).round();
    final out = Int16List(n);
    final attack = (sr * 0.005).round().clamp(1, n);
    for (var i = 0; i < n; i++) {
      final t = i / sr;
      final env = (i < attack ? i / attack : 1.0) * math.exp(-t * 48.0);
      final sig = 0.65 * math.sin(2 * math.pi * 1760 * t) +
          0.30 * math.sin(2 * math.pi * 2640 * t) +
          0.10 * math.sin(2 * math.pi * 3520 * t);
      out[i] = (sig * env * 0.68 * 32767).round().clamp(-32767, 32767);
    }
    return out;
  }

  static Int16List _synthMechanicalPreClick(int sr) {
    final n = (sr * 0.036).round();
    final out = Int16List(n);
    var seed = 0x5A301234;
    double lp = 0;
    for (var i = 0; i < n; i++) {
      final t = i / sr;
      // Deterministic LCG noise for crisp micro-switch transient
      seed = (seed * 1664525 + 1013904223) & 0xFFFFFFFF;
      final noise = ((seed >> 16) / 32768.0) - 1.0;
      lp = lp * 0.55 + noise * 0.45;
      final click1 = math.exp(-t * 360.0) *
          (0.55 * lp + 0.45 * math.sin(2 * math.pi * 1850 * t));
      final t2 = t - 0.0075;
      final click2 = t2 > 0
          ? math.exp(-t2 * 260.0) *
              (0.42 * math.sin(2 * math.pi * 2950 * t2) + 0.28 * lp)
          : 0.0;
      final v = (click1 + 0.72 * click2) * 0.85;
      out[i] = (v * 32767).round().clamp(-32767, 32767);
    }
    return out;
  }

  static void _addTone(
    Int16List dst,
    int start,
    int len,
    int sr,
    double freq, {
    double harm = 0.12,
    double gain = 0.7,
    double attackMs = 2.5,
    double releaseMs = 8.0,
  }) {
    final att = (sr * attackMs / 1000).round().clamp(1, len);
    final rel = (sr * releaseMs / 1000).round().clamp(1, len);
    for (var i = 0; i < len; i++) {
      var env = 1.0;
      if (i < att) {
        env = i / att;
      } else if (i > len - rel) {
        env = (len - i) / rel;
      }
      final t = i / sr;
      final sig = math.sin(2 * math.pi * freq * t) +
          harm * math.sin(2 * math.pi * (freq * 2.0) * t);
      final idx = start + i;
      if (idx < dst.length) {
        final v = (dst[idx] + (sig * env * gain * 32767).round()).clamp(-32767, 32767);
        dst[idx] = v;
      }
    }
  }

  static Uint8List _wrapCanonicalWav(Int16List pcm, int sampleRate) {
    final dataBytes = pcm.length * 2;
    final out = Uint8List(44 + dataBytes);
    final bd = ByteData.sublistView(out);
    // "RIFF"
    out.setRange(0, 4, const [0x52, 0x49, 0x46, 0x46]);
    bd.setUint32(4, 36 + dataBytes, Endian.little);
    // "WAVEfmt "
    out.setRange(8, 16, const [0x57, 0x41, 0x56, 0x45, 0x66, 0x6D, 0x74, 0x20]);
    bd.setUint32(16, 16, Endian.little);
    bd.setUint16(20, 1, Endian.little); // PCM
    bd.setUint16(22, 1, Endian.little); // mono
    bd.setUint32(24, sampleRate, Endian.little);
    bd.setUint32(28, sampleRate * 2, Endian.little);
    bd.setUint16(32, 2, Endian.little);
    bd.setUint16(34, 16, Endian.little);
    // "data"
    out.setRange(36, 40, const [0x64, 0x61, 0x74, 0x61]);
    bd.setUint32(40, dataBytes, Endian.little);
    for (var i = 0; i < pcm.length; i++) {
      bd.setInt16(44 + i * 2, pcm[i], Endian.little);
    }
    return out;
  }
}
