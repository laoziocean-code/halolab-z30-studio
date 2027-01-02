import 'dart:math' as math;
import 'dart:typed_data';

/// 专业常用 Lightroom 风格色彩预设（全真实有效参数，套用后所有滑块可继续微调）。
class LrColorPreset {
  const LrColorPreset({
    required this.id,
    required this.name,
    required this.category,
    required this.tagline,
    required this.swatches,
    this.exposure = 0.0,
    this.contrast = 0.0,
    this.highlights = 0.0,
    this.shadows = 0.0,
    this.whites = 0.0,
    this.blacks = 0.0,
    this.temperature = 0.0,
    this.tint = 0.0,
    this.saturation = 0.0,
    this.clarity = 0.0,
    this.dehaze = 0.0,
    this.sharpen = 0.0,
    this.vignette = 0.0,
    this.hslHue = const [0, 0, 0, 0, 0, 0, 0, 0],
    this.hslSat = const [0, 0, 0, 0, 0, 0, 0, 0],
    this.hslLum = const [0, 0, 0, 0, 0, 0, 0, 0],
    this.gradingHue = const [0, 0, 0],
    this.gradingSat = const [0, 0, 0],
    this.gradingLum = const [0, 0, 0],
    this.gradingBalance = 0.0,
    this.grainLevel = 0.0,
  });

  final String id;
  final String name;
  final String category;
  final String tagline;
  final List<int> swatches; // 3 ARGB preview hexes
  final double exposure;
  final double contrast;
  final double highlights;
  final double shadows;
  final double whites;
  final double blacks;
  final double temperature;
  final double tint;
  final double saturation;
  final double clarity; // -1..1
  final double dehaze; // -1..1
  final double sharpen; // 0..1
  final double vignette; // -1..1
  final List<double> hslHue;
  final List<double> hslSat;
  final List<double> hslLum;
  final List<double> gradingHue;
  final List<double> gradingSat;
  final List<double> gradingLum;
  final double gradingBalance;
  final double grainLevel;
}

/// 10 套摄影师高频常用的专业 Lightroom 风格预设（真实调色配方，涵盖人像/日系/商业/德味/日落/夜景/室内/森系/黑白/街头）。
const List<LrColorPreset> kBuiltInLrPresets = [
  LrColorPreset(
    id: 'lr_clean_portrait',
    name: '通透人像',
    category: '人像',
    tagline: '肤色白净红润 · 阴影柔和通透',
    swatches: [0xFFF3D7C8, 0xFFE6A58A, 0xFF8DB7C9],
    exposure: 0.08,
    contrast: -0.06,
    highlights: -0.20,
    shadows: 0.24,
    whites: 0.10,
    blacks: 0.04,
    temperature: 0.05,
    tint: 0.04,
    saturation: -0.04,
    clarity: -0.10,
    sharpen: 0.18,
    hslHue: [0.04, 0.03, -0.08, 0.0, 0.0, 0.0, 0.0, 0.0],
    hslSat: [0.06, -0.08, -0.16, -0.10, 0.0, 0.04, 0.0, 0.0],
    hslLum: [0.06, 0.18, 0.08, 0.0, 0.0, -0.04, 0.0, 0.0],
    gradingHue: [215, 35, 38],
    gradingSat: [0.06, 0.04, 0.07],
    gradingLum: [0.03, 0.0, 0.02],
  ),
  LrColorPreset(
    id: 'lr_jp_airy',
    name: '日系空气感',
    category: '人像',
    tagline: '清冷淡雅 · 低反差青蓝通透',
    swatches: [0xFFDCEBF5, 0xFF8CB4CE, 0xFFF4EFEA],
    exposure: 0.16,
    contrast: -0.20,
    highlights: -0.28,
    shadows: 0.34,
    whites: 0.14,
    blacks: 0.16,
    temperature: -0.14,
    tint: -0.03,
    saturation: -0.14,
    clarity: -0.14,
    dehaze: -0.06,
    hslHue: [0.0, 0.04, 0.08, 0.14, -0.08, -0.10, 0.0, 0.0],
    hslSat: [-0.08, -0.12, -0.24, -0.20, 0.08, 0.06, -0.15, -0.15],
    hslLum: [0.06, 0.20, 0.14, 0.10, 0.12, 0.08, 0.0, 0.0],
    gradingHue: [208, 200, 212],
    gradingSat: [0.14, 0.05, 0.08],
    gradingLum: [0.08, 0.02, 0.04],
  ),
  LrColorPreset(
    id: 'lr_commercial_gray',
    name: '商业高级灰',
    category: '商业',
    tagline: '克制低饱和 · 立体清晰质感',
    swatches: [0xFF3E444C, 0xFF8E96A0, 0xFFD9DCE0],
    exposure: 0.04,
    contrast: 0.16,
    highlights: -0.18,
    shadows: 0.10,
    whites: 0.12,
    blacks: -0.10,
    temperature: -0.05,
    tint: 0.02,
    saturation: -0.18,
    clarity: 0.20,
    dehaze: 0.10,
    sharpen: 0.28,
    vignette: -0.12,
    hslSat: [-0.10, -0.12, -0.25, -0.32, -0.15, -0.18, -0.25, -0.25],
    gradingHue: [215, 0, 42],
    gradingSat: [0.10, 0.0, 0.05],
    gradingLum: [-0.04, 0.0, 0.02],
  ),
  LrColorPreset(
    id: 'lr_leica_rich',
    name: '徕卡德味',
    category: '人文',
    tagline: '深沉厚重暗部 · 浓郁高微反差',
    swatches: [0xFF1F2227, 0xFFA63429, 0xFF2B4C7E],
    exposure: -0.05,
    contrast: 0.24,
    highlights: -0.12,
    shadows: -0.10,
    whites: 0.14,
    blacks: -0.22,
    temperature: 0.04,
    tint: 0.03,
    saturation: 0.06,
    clarity: 0.24,
    dehaze: 0.14,
    sharpen: 0.26,
    vignette: -0.28,
    hslHue: [-0.04, -0.04, -0.06, 0.08, -0.05, -0.06, 0.0, 0.0],
    hslSat: [0.16, 0.04, -0.14, -0.20, 0.08, 0.14, -0.10, -0.08],
    hslLum: [-0.10, 0.04, -0.12, -0.18, -0.12, -0.16, -0.10, -0.08],
    gradingHue: [220, 38, 45],
    gradingSat: [0.12, 0.05, 0.08],
    gradingLum: [-0.06, 0.0, 0.02],
  ),
  LrColorPreset(
    id: 'lr_golden_hour',
    name: '黄金日落',
    category: '风光',
    tagline: '暖金夕阳光晕 · 冷暖层次分明',
    swatches: [0xFFF2A949, 0xFFD96B38, 0xFF2D4359],
    exposure: 0.06,
    contrast: 0.12,
    highlights: -0.24,
    shadows: 0.18,
    whites: 0.10,
    blacks: -0.08,
    temperature: 0.24,
    tint: 0.06,
    saturation: 0.10,
    clarity: 0.12,
    dehaze: 0.12,
    vignette: -0.16,
    hslHue: [0.06, -0.06, -0.16, -0.12, -0.08, -0.06, 0.0, 0.0],
    hslSat: [0.12, 0.16, 0.14, -0.16, 0.06, 0.08, 0.0, 0.0],
    hslLum: [0.0, 0.10, 0.08, -0.08, -0.06, -0.10, 0.0, 0.0],
    gradingHue: [212, 34, 42],
    gradingSat: [0.14, 0.10, 0.22],
    gradingLum: [-0.03, 0.02, 0.05],
  ),
  LrColorPreset(
    id: 'lr_blue_night',
    name: '蓝调夜景',
    category: '夜景',
    tagline: '压制霓虹高光 · 冷青通透暗部',
    swatches: [0xFF0E2A47, 0xFF2A7BA8, 0xFFF29E4C],
    exposure: 0.05,
    contrast: 0.18,
    highlights: -0.38,
    shadows: 0.30,
    whites: 0.16,
    blacks: -0.12,
    temperature: -0.18,
    tint: 0.05,
    saturation: 0.08,
    clarity: 0.18,
    dehaze: 0.20,
    sharpen: 0.25,
    vignette: -0.20,
    hslHue: [0.0, -0.05, -0.10, 0.12, -0.06, -0.08, 0.06, 0.0],
    hslSat: [0.14, 0.12, 0.06, -0.15, 0.22, 0.18, 0.10, 0.08],
    hslLum: [0.04, 0.06, 0.04, -0.06, 0.08, -0.06, 0.0, 0.0],
    gradingHue: [205, 215, 36],
    gradingSat: [0.20, 0.08, 0.14],
    gradingLum: [-0.02, 0.0, 0.0],
  ),
  LrColorPreset(
    id: 'lr_cream_indoor',
    name: '奶油室内',
    category: '室内',
    tagline: '去室内黄气 · 温柔奶白软光',
    swatches: [0xFFF7EFE4, 0xFFD9C7B4, 0xFFA4907C],
    exposure: 0.12,
    contrast: -0.14,
    highlights: -0.22,
    shadows: 0.28,
    whites: 0.16,
    blacks: 0.10,
    temperature: -0.06,
    tint: 0.05,
    saturation: -0.12,
    clarity: -0.12,
    sharpen: 0.12,
    hslHue: [0.02, 0.04, -0.06, 0.08, 0.0, 0.0, 0.0, 0.0],
    hslSat: [-0.04, -0.12, -0.32, -0.22, -0.12, -0.14, -0.18, -0.12],
    hslLum: [0.06, 0.16, 0.18, 0.06, 0.06, 0.04, 0.0, 0.0],
    gradingHue: [35, 36, 42],
    gradingSat: [0.07, 0.05, 0.09],
    gradingLum: [0.06, 0.02, 0.03],
  ),
  LrColorPreset(
    id: 'lr_forest_emerald',
    name: '森系青绿',
    category: '风光',
    tagline: '压黄转深青绿 · 电影森林质感',
    swatches: [0xFF1A4338, 0xFF3A7D6C, 0xFFC5A880],
    exposure: -0.04,
    contrast: 0.14,
    highlights: -0.20,
    shadows: 0.12,
    whites: 0.04,
    blacks: -0.12,
    temperature: -0.06,
    tint: -0.05,
    saturation: -0.06,
    clarity: 0.16,
    dehaze: 0.12,
    vignette: -0.20,
    hslHue: [0.0, -0.04, 0.24, 0.28, -0.08, -0.08, 0.0, 0.0],
    hslSat: [0.04, -0.06, -0.22, -0.16, 0.10, -0.10, -0.18, -0.18],
    hslLum: [0.0, 0.08, -0.12, -0.24, -0.10, -0.12, 0.0, 0.0],
    gradingHue: [178, 168, 42],
    gradingSat: [0.16, 0.06, 0.08],
    gradingLum: [-0.05, 0.0, 0.02],
  ),
  LrColorPreset(
    id: 'lr_cinema_bw',
    name: '高反差黑白',
    category: '黑白',
    tagline: '银盐明暗层次 · 强烈电影情绪',
    swatches: [0xFF121316, 0xFF6B7078, 0xFFECEEF2],
    exposure: 0.02,
    contrast: 0.34,
    highlights: -0.10,
    shadows: -0.08,
    whites: 0.20,
    blacks: -0.24,
    temperature: 0.0,
    tint: 0.0,
    saturation: -1.0,
    clarity: 0.28,
    dehaze: 0.14,
    sharpen: 0.24,
    vignette: -0.26,
    grainLevel: 0.18,
  ),
  LrColorPreset(
    id: 'lr_street_doc',
    name: '纪实街头',
    category: '人文',
    tagline: '微褪黑场 · 硬朗街头故事感',
    swatches: [0xFF2C353D, 0xFF7B858C, 0xFFD0A97E],
    exposure: -0.02,
    contrast: 0.16,
    highlights: -0.22,
    shadows: 0.16,
    whites: 0.08,
    blacks: 0.14,
    temperature: -0.04,
    tint: 0.02,
    saturation: -0.20,
    clarity: 0.24,
    dehaze: 0.16,
    sharpen: 0.22,
    vignette: -0.18,
    grainLevel: 0.12,
    hslSat: [0.06, -0.08, -0.24, -0.30, -0.10, -0.14, -0.22, -0.20],
    gradingHue: [198, 200, 44],
    gradingSat: [0.14, 0.04, 0.10],
    gradingLum: [0.04, 0.0, 0.0],
  ),
];

/// Estimates automatic white balance `(temperature, tint)` in `[-0.5, 0.5]` using
/// trimmed gray-world statistics over the middle luminance range.
({double temperature, double tint}) estimateAutoWhiteBalance(Uint8List rgba, int w, int h) {
  if (rgba.length < w * h * 4 || w <= 0 || h <= 0) {
    return (temperature: 0.0, tint: 0.0);
  }
  final stride = math.max(1, (w * h) ~/ 12000);
  double sr = 0, sg = 0, sb = 0;
  var count = 0;
  for (var i = 0; i < w * h; i += stride) {
    final o = i * 4;
    final r = rgba[o];
    final g = rgba[o + 1];
    final b = rgba[o + 2];
    final y = (77 * r + 150 * g + 29 * b) >> 8;
    if (y < 28 || y > 235) continue;
    sr += r;
    sg += g;
    sb += b;
    count++;
  }
  if (count < 20) return (temperature: 0.0, tint: 0.0);
  final mr = sr / count;
  final mg = sg / count;
  final mb = sb / count;
  final gray = (mr + mg + mb) / 3.0;
  if (gray < 1.0) return (temperature: 0.0, tint: 0.0);
  // Warmth corrects R/B imbalance; tint corrects G vs (R+B)/2 imbalance.
  final temp = (((mb - mr) / gray) * 0.85).clamp(-0.55, 0.55);
  final tint = (((mg - (mr + mb) * 0.5) / gray) * 0.90).clamp(-0.45, 0.45);
  return (temperature: temp, tint: tint);
}

/// Applies Lightroom-style Clarity, Dehaze, Sharpen, and Vignette in-place on RGBA8.
void applyLrPresenceAndEffects({
  required Uint8List rgba,
  required int w,
  required int h,
  double clarity = 0.0,
  double dehaze = 0.0,
  double sharpen = 0.0,
  double vignette = 0.0,
}) {
  final n = w * h;
  if (n <= 0 || rgba.length < n * 4) return;

  // 1. Dehaze (dark-channel-inspired black-floor lift/stretch + subtle saturation compensation)
  if (dehaze.abs() > 1e-3) {
    final d = dehaze.clamp(-1.0, 1.0);
    final blackFloor = (d * 24.0).clamp(-20.0, 28.0);
    final gain = 1.0 + d * 0.24;
    final satBoost = 1.0 + d * 0.16;
    for (var i = 0; i < n; i++) {
      final o = i * 4;
      var r = (rgba[o] - blackFloor) * gain;
      var g = (rgba[o + 1] - blackFloor) * gain;
      var b = (rgba[o + 2] - blackFloor) * gain;
      final l = 0.299 * r + 0.587 * g + 0.114 * b;
      r = l + (r - l) * satBoost;
      g = l + (g - l) * satBoost;
      b = l + (b - l) * satBoost;
      rgba[o] = r.round().clamp(0, 255);
      rgba[o + 1] = g.round().clamp(0, 255);
      rgba[o + 2] = b.round().clamp(0, 255);
    }
  }

  // 2. Clarity (midtone local contrast via fast O(WH) separable box blur on luminance)
  if (clarity.abs() > 1e-3 && w >= 8 && h >= 8) {
    final rad = (math.min(w, h) * 0.015).round().clamp(3, 18);
    final luma = Float32List(n);
    for (var i = 0; i < n; i++) {
      final o = i * 4;
      luma[i] = 0.299 * rgba[o] + 0.587 * rgba[o + 1] + 0.114 * rgba[o + 2];
    }
    final blur = _boxBlur1D(luma, w, h, rad);
    final amt = clarity.clamp(-1.0, 1.0) * 0.72;
    for (var i = 0; i < n; i++) {
      final y = luma[i];
      // Protect deep blacks and specular highlights (classic Lightroom midtone bell)
      final yn = y / 255.0;
      final midW = 1.0 - (2.0 * yn - 1.0) * (2.0 * yn - 1.0);
      final delta = (y - blur[i]) * amt * midW.clamp(0.0, 1.0);
      if (delta.abs() < 0.05) continue;
      final o = i * 4;
      rgba[o] = (rgba[o] + delta).round().clamp(0, 255);
      rgba[o + 1] = (rgba[o + 1] + delta).round().clamp(0, 255);
      rgba[o + 2] = (rgba[o + 2] + delta).round().clamp(0, 255);
    }
  }

  // 3. Sharpen (crisp 3x3 unsharp mask on luminance with edge threshold to avoid amplifying flat noise)
  if (sharpen > 1e-3 && w >= 4 && h >= 4) {
    final copy = Uint8List.fromList(rgba);
    final amt = sharpen.clamp(0.0, 1.0) * 1.15;
    for (var y = 1; y < h - 1; y++) {
      final row = y * w;
      for (var x = 1; x < w - 1; x++) {
        final i = row + x;
        final o = i * 4;
        for (var c = 0; c < 3; c++) {
          final center = copy[o + c];
          final avg = (copy[((row - w + x) * 4) + c] +
                  copy[((row + w + x) * 4) + c] +
                  copy[((row + x - 1) * 4) + c] +
                  copy[((row + x + 1) * 4) + c]) *
              0.25;
          final diff = center - avg;
          if (diff.abs() > 2.5) {
            rgba[o + c] = (center + diff * amt).round().clamp(0, 255);
          }
        }
      }
    }
  }

  // 4. Vignette (smooth radial optical darkening/brightening)
  if (vignette.abs() > 1e-3) {
    final v = vignette.clamp(-1.0, 1.0);
    final invW = 2.0 / math.max(1, w);
    final invH = 2.0 / math.max(1, h);
    for (var y = 0; y < h; y++) {
      final ny = y * invH - 1.0;
      final ny2 = ny * ny;
      final row = y * w;
      for (var x = 0; x < w; x++) {
        final nx = x * invW - 1.0;
        final r2 = (nx * nx + ny2) * 0.5; // 0 at center, 1 at corners
        final falloff = (r2 * r2).clamp(0.0, 1.0);
        final gain = (1.0 + v * 0.72 * falloff).clamp(0.15, 1.65);
        final o = (row + x) * 4;
        rgba[o] = (rgba[o] * gain).round().clamp(0, 255);
        rgba[o + 1] = (rgba[o + 1] * gain).round().clamp(0, 255);
        rgba[o + 2] = (rgba[o + 2] * gain).round().clamp(0, 255);
      }
    }
  }
}

Float32List _boxBlur1D(Float32List src, int w, int h, int rad) {
  final tmp = Float32List(w * h);
  final out = Float32List(w * h);
  final win = (2 * rad + 1).toDouble();
  // Horizontal pass
  for (var y = 0; y < h; y++) {
    final row = y * w;
    double acc = 0;
    for (var k = -rad; k <= rad; k++) {
      acc += src[row + k.clamp(0, w - 1)];
    }
    tmp[row] = acc / win;
    for (var x = 1; x < w; x++) {
      final addX = (x + rad).clamp(0, w - 1);
      final remX = (x - rad - 1).clamp(0, w - 1);
      acc += src[row + addX] - src[row + remX];
      tmp[row + x] = acc / win;
    }
  }
  // Vertical pass
  for (var x = 0; x < w; x++) {
    double acc = 0;
    for (var k = -rad; k <= rad; k++) {
      acc += tmp[k.clamp(0, h - 1) * w + x];
    }
    out[x] = acc / win;
    for (var y = 1; y < h; y++) {
      final addY = (y + rad).clamp(0, h - 1);
      final remY = (y - rad - 1).clamp(0, h - 1);
      acc += tmp[addY * w + x] - tmp[remY * w + x];
      out[y * w + x] = acc / win;
    }
  }
  return out;
}

/// Applies flip, free straighten rotation (`straightenDeg` in `[-15, 15]` with automatic
/// inscribed zoom so corners never show black triangles), and normalized crop rect
/// `[cropLeft, cropTop, cropRight, cropBottom]` to an RGBA8 image.
({Uint8List rgba, int width, int height}) applyGeometryTransformRgba({
  required Uint8List src,
  required int w,
  required int h,
  bool flipH = false,
  bool flipV = false,
  double straightenDeg = 0.0,
  double cropLeft = 0.0,
  double cropTop = 0.0,
  double cropRight = 1.0,
  double cropBottom = 1.0,
  bool applyCrop = true,
}) {
  final cl = applyCrop ? cropLeft.clamp(0.0, 0.92) : 0.0;
  final ct = applyCrop ? cropTop.clamp(0.0, 0.92) : 0.0;
  final cr = applyCrop ? cropRight.clamp(cl + 0.05, 1.0) : 1.0;
  final cb = applyCrop ? cropBottom.clamp(ct + 0.05, 1.0) : 1.0;
  final noCrop = cl <= 1e-4 && ct <= 1e-4 && cr >= 0.9999 && cb >= 0.9999;
  if (!flipH && !flipV && straightenDeg.abs() < 0.05 && noCrop) {
    return (rgba: src, width: w, height: h);
  }

  final outW = ((cr - cl) * w).round().clamp(16, w);
  final outH = ((cb - ct) * h).round().clamp(16, h);
  final out = Uint8List(outW * outH * 4);

  final rad = straightenDeg * math.pi / 180.0;
  final cosA = math.cos(rad);
  final sinA = math.sin(rad);
  final absC = cosA.abs();
  final absS = sinA.abs();
  final aspect = w / math.max(1, h);
  // Inscribed scale factor so rotated image fills 100% of frame without black corners.
  final zoom = absC + absS * math.max(aspect, 1.0 / aspect);
  final invZoom = 1.0 / zoom;
  final cx = (w - 1) * 0.5;
  final cy = (h - 1) * 0.5;

  for (var oy = 0; oy < outH; oy++) {
    final ny = ct + ((oy + 0.5) / outH) * (cb - ct);
    final py = (flipV ? (1.0 - ny) : ny) * (h - 1) - cy;
    final rowOff = oy * outW * 4;
    for (var ox = 0; ox < outW; ox++) {
      final nx = cl + ((ox + 0.5) / outW) * (cr - cl);
      final px = (flipH ? (1.0 - nx) : nx) * (w - 1) - cx;

      final sx = ((px * cosA + py * sinA) * invZoom + cx).clamp(0.0, (w - 1).toDouble());
      final sy = ((-px * sinA + py * cosA) * invZoom + cy).clamp(0.0, (h - 1).toDouble());
      final x0 = sx.floor();
      final y0 = sy.floor();
      final x1 = math.min(x0 + 1, w - 1);
      final y1 = math.min(y0 + 1, h - 1);
      final fx = sx - x0;
      final fy = sy - y0;
      final w00 = (1.0 - fx) * (1.0 - fy);
      final w10 = fx * (1.0 - fy);
      final w01 = (1.0 - fx) * fy;
      final w11 = fx * fy;

      final i00 = (y0 * w + x0) * 4;
      final i10 = (y0 * w + x1) * 4;
      final i01 = (y1 * w + x0) * 4;
      final i11 = (y1 * w + x1) * 4;
      final di = rowOff + ox * 4;
      out[di] = (src[i00] * w00 + src[i10] * w10 + src[i01] * w01 + src[i11] * w11).round().clamp(0, 255);
      out[di + 1] = (src[i00 + 1] * w00 + src[i10 + 1] * w10 + src[i01 + 1] * w01 + src[i11 + 1] * w11).round().clamp(0, 255);
      out[di + 2] = (src[i00 + 2] * w00 + src[i10 + 2] * w10 + src[i01 + 2] * w01 + src[i11 + 2] * w11).round().clamp(0, 255);
      out[di + 3] = 255;
    }
  }
  return (rgba: out, width: outW, height: outH);
}
