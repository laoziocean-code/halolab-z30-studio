import 'dart:convert';
import 'dart:math' as math;

/// A single control point on a normalized tone curve (`x, y ∈ [0, 1]`).
class CurveNode {
  const CurveNode(this.x, this.y);
  final double x;
  final double y;

  Map<String, dynamic> toJson() => {'x': _round4(x), 'y': _round4(y)};

  factory CurveNode.fromJson(Map<String, dynamic> j) => CurveNode(
        ((j['x'] as num?)?.toDouble() ?? 0).clamp(0.0, 1.0),
        ((j['y'] as num?)?.toDouble() ?? 0).clamp(0.0, 1.0),
      );
}

double _round4(double v) => (v * 10000).round() / 10000.0;

List<CurveNode> identityCurveNodes() => const [
      CurveNode(0.0, 0.0),
      CurveNode(0.25, 0.25),
      CurveNode(0.5, 0.5),
      CurveNode(0.75, 0.75),
      CurveNode(1.0, 1.0),
    ];

/// Fritsch–Carlson monotone cubic spline interpolation sampled to `n` equal-spaced points.
List<double> sampleMonotonicCurve(List<CurveNode> rawNodes, {int samples = 17}) {
  if (rawNodes.isEmpty) {
    return List<double>.generate(samples, (i) => i / (samples - 1));
  }
  final sorted = [...rawNodes]..sort((a, b) => a.x.compareTo(b.x));
  final pts = <CurveNode>[];
  for (final p in sorted) {
    if (pts.isEmpty || (p.x - pts.last.x).abs() > 1e-4) {
      pts.add(CurveNode(p.x.clamp(0.0, 1.0), p.y.clamp(0.0, 1.0)));
    }
  }
  if (pts.first.x > 0.0) pts.insert(0, CurveNode(0.0, pts.first.y));
  if (pts.last.x < 1.0) pts.add(CurveNode(1.0, pts.last.y));

  // Enforce non-decreasing Y so camera curve never inverts.
  for (var i = 1; i < pts.length; i++) {
    if (pts[i].y < pts[i - 1].y) {
      pts[i] = CurveNode(pts[i].x, pts[i - 1].y);
    }
  }

  final n = pts.length;
  if (n == 1) return List<double>.filled(samples, pts.first.y);

  final h = List<double>.generate(n - 1, (i) => pts[i + 1].x - pts[i].x);
  final delta = List<double>.generate(n - 1, (i) => h[i] > 1e-6 ? (pts[i + 1].y - pts[i].y) / h[i] : 0.0);
  final m = List<double>.filled(n, 0.0);
  m[0] = delta[0];
  m[n - 1] = delta[n - 2];
  for (var i = 1; i < n - 1; i++) {
    if (delta[i - 1] * delta[i] <= 0) {
      m[i] = 0.0;
    } else {
      m[i] = 0.5 * (delta[i - 1] + delta[i]);
    }
  }
  for (var i = 0; i < n - 1; i++) {
    if (delta[i].abs() < 1e-6) {
      m[i] = 0.0;
      m[i + 1] = 0.0;
    } else {
      final a = m[i] / delta[i];
      final b = m[i + 1] / delta[i];
      final s = a * a + b * b;
      if (s > 9.0) {
        final t = 3.0 / math.sqrt(s);
        m[i] = t * a * delta[i];
        m[i + 1] = t * b * delta[i];
      }
    }
  }

  double evalAt(double x) {
    final xc = x.clamp(0.0, 1.0);
    var idx = n - 2;
    for (var i = 0; i < n - 1; i++) {
      if (xc <= pts[i + 1].x) {
        idx = i;
        break;
      }
    }
    final segH = h[idx];
    if (segH <= 1e-6) return pts[idx].y;
    final t = ((xc - pts[idx].x) / segH).clamp(0.0, 1.0);
    final t2 = t * t;
    final t3 = t2 * t;
    final h00 = 2 * t3 - 3 * t2 + 1;
    final h10 = t3 - 2 * t2 + t;
    final h01 = -2 * t3 + 3 * t2;
    final h11 = t3 - t2;
    return (h00 * pts[idx].y + h10 * segH * m[idx] + h01 * pts[idx + 1].y + h11 * segH * m[idx + 1])
        .clamp(0.0, 1.0);
  }

  final out = <double>[];
  var prev = 0.0;
  for (var i = 0; i < samples; i++) {
    final v = math.max(prev, evalAt(i / (samples - 1)));
    out.add(v);
    prev = v;
  }
  return out;
}

/// Converts a 17-point sampled curve back to 5 editable control points.
List<CurveNode> nodesFromSampled17(List<double> y17) {
  if (y17.length < 17) return identityCurveNodes();
  return [
    CurveNode(0.0, y17[0]),
    CurveNode(0.25, y17[4]),
    CurveNode(0.5, y17[8]),
    CurveNode(0.75, y17[12]),
    CurveNode(1.0, y17[16]),
  ];
}

/// 8 HSL bands matching `z30_np3` Color Blender centers (`R, O, Y, G, C, B, P, M`).
const List<String> hslBandLabels = ['红', '橙', '黄', '绿', '青', '蓝', '紫', '品'];
const List<String> gradingZoneLabels = ['阴影', '中间调', '高光'];

/// Direct-ISP-aligned structured color grading recipe persisted as JSON in "My Recipes".
class AiColorRecipe {
  AiColorRecipe({
    required this.id,
    required this.name,
    this.source = '本地仿色',
    this.analysis = '',
    List<String>? recommendedScenes,
    this.shootingTips = '',
    this.exposure = 0,
    this.contrast = 0,
    this.saturation = 0,
    this.temperature = 0,
    this.tint = 0,
    List<CurveNode>? curveMaster,
    List<CurveNode>? curveR,
    List<CurveNode>? curveG,
    List<CurveNode>? curveB,
    List<double>? hslHue,
    List<double>? hslSat,
    List<double>? hslLum,
    List<double>? gradingHue,
    List<double>? gradingSat,
    List<double>? gradingLum,
    this.gradingBalance = 0,
    int? updatedAtMs,
  })  : recommendedScenes = recommendedScenes ?? const [],
        curveMaster = curveMaster ?? List<CurveNode>.of(identityCurveNodes()),
        curveR = curveR ?? List<CurveNode>.of(identityCurveNodes()),
        curveG = curveG ?? List<CurveNode>.of(identityCurveNodes()),
        curveB = curveB ?? List<CurveNode>.of(identityCurveNodes()),
        hslHue = hslHue ?? List<double>.filled(8, 0),
        hslSat = hslSat ?? List<double>.filled(8, 0),
        hslLum = hslLum ?? List<double>.filled(8, 0),
        gradingHue = gradingHue ?? List<double>.filled(3, 0),
        gradingSat = gradingSat ?? List<double>.filled(3, 0),
        gradingLum = gradingLum ?? List<double>.filled(3, 0),
        updatedAtMs = updatedAtMs ?? DateTime.now().millisecondsSinceEpoch;

  String id;
  String name;
  String source;
  String analysis;
  List<String> recommendedScenes;
  String shootingTips;
  double exposure;
  double contrast;
  double saturation;
  double temperature;
  double tint;
  List<CurveNode> curveMaster;
  List<CurveNode> curveR;
  List<CurveNode> curveG;
  List<CurveNode> curveB;
  List<double> hslHue;
  List<double> hslSat;
  List<double> hslLum;
  List<double> gradingHue;
  List<double> gradingSat;
  List<double> gradingLum;
  double gradingBalance;
  int updatedAtMs;

  AiColorRecipe clone({String? newId, String? newName}) => AiColorRecipe(
        id: newId ?? id,
        name: newName ?? name,
        source: source,
        analysis: analysis,
        recommendedScenes: List<String>.of(recommendedScenes),
        shootingTips: shootingTips,
        exposure: exposure,
        contrast: contrast,
        saturation: saturation,
        temperature: temperature,
        tint: tint,
        curveMaster: List<CurveNode>.of(curveMaster),
        curveR: List<CurveNode>.of(curveR),
        curveG: List<CurveNode>.of(curveG),
        curveB: List<CurveNode>.of(curveB),
        hslHue: List<double>.of(hslHue),
        hslSat: List<double>.of(hslSat),
        hslLum: List<double>.of(hslLum),
        gradingHue: List<double>.of(gradingHue),
        gradingSat: List<double>.of(gradingSat),
        gradingLum: List<double>.of(gradingLum),
        gradingBalance: gradingBalance,
        updatedAtMs: DateTime.now().millisecondsSinceEpoch,
      );

  /// Packs into the fixed 107-float ABI layout consumed by `z30_core_api`.
  List<double> toFloatList() => [
        exposure.clamp(-1.0, 1.0),
        contrast.clamp(-1.0, 1.0),
        saturation.clamp(-1.0, 1.0),
        temperature.clamp(-1.0, 1.0),
        tint.clamp(-1.0, 1.0),
        ...sampleMonotonicCurve(curveMaster, samples: 17),
        ...sampleMonotonicCurve(curveR, samples: 17),
        ...sampleMonotonicCurve(curveG, samples: 17),
        ...sampleMonotonicCurve(curveB, samples: 17),
        for (var i = 0; i < 8; i++) hslHue[i].clamp(-1.0, 1.0),
        for (var i = 0; i < 8; i++) hslSat[i].clamp(-1.0, 1.0),
        for (var i = 0; i < 8; i++) hslLum[i].clamp(-1.0, 1.0),
        for (var i = 0; i < 3; i++) gradingHue[i] % 360.0,
        for (var i = 0; i < 3; i++) gradingSat[i].clamp(0.0, 1.0),
        for (var i = 0; i < 3; i++) gradingLum[i].clamp(-1.0, 1.0),
        gradingBalance.clamp(-1.0, 1.0),
      ];

  factory AiColorRecipe.fromFloatList(
    List<double> v, {
    required String name,
    String source = '本地仿色',
    String analysis = '基于参考图亮度分布、三区色偏与 8 色相饱和度本地离线拟合',
  }) {
    if (v.length < 107) {
      return AiColorRecipe(id: _genId(), name: name, source: source, analysis: analysis);
    }
    return AiColorRecipe(
      id: _genId(),
      name: name,
      source: source,
      analysis: analysis,
      exposure: v[0].clamp(-1.0, 1.0),
      contrast: v[1].clamp(-1.0, 1.0),
      saturation: v[2].clamp(-1.0, 1.0),
      temperature: v[3].clamp(-1.0, 1.0),
      tint: v[4].clamp(-1.0, 1.0),
      curveMaster: nodesFromSampled17(v.sublist(5, 22)),
      curveR: nodesFromSampled17(v.sublist(22, 39)),
      curveG: nodesFromSampled17(v.sublist(39, 56)),
      curveB: nodesFromSampled17(v.sublist(56, 73)),
      hslHue: [for (var i = 0; i < 8; i++) v[73 + i].clamp(-1.0, 1.0)],
      hslSat: [for (var i = 0; i < 8; i++) v[81 + i].clamp(-1.0, 1.0)],
      hslLum: [for (var i = 0; i < 8; i++) v[89 + i].clamp(-1.0, 1.0)],
      gradingHue: [for (var i = 0; i < 3; i++) v[97 + i] % 360.0],
      gradingSat: [for (var i = 0; i < 3; i++) v[100 + i].clamp(0.0, 1.0)],
      gradingLum: [for (var i = 0; i < 3; i++) v[103 + i].clamp(-1.0, 1.0)],
      gradingBalance: v[106].clamp(-1.0, 1.0),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'source': source,
        'analysis': analysis,
        'recommendedScenes': recommendedScenes,
        'shootingTips': shootingTips,
        'exposure': _round4(exposure),
        'contrast': _round4(contrast),
        'saturation': _round4(saturation),
        'temperature': _round4(temperature),
        'tint': _round4(tint),
        'curveMaster': curveMaster.map((n) => n.toJson()).toList(),
        'curveR': curveR.map((n) => n.toJson()).toList(),
        'curveG': curveG.map((n) => n.toJson()).toList(),
        'curveB': curveB.map((n) => n.toJson()).toList(),
        'hslHue': hslHue.map(_round4).toList(),
        'hslSat': hslSat.map(_round4).toList(),
        'hslLum': hslLum.map(_round4).toList(),
        'gradingHue': gradingHue.map((v) => (v * 10).round() / 10.0).toList(),
        'gradingSat': gradingSat.map(_round4).toList(),
        'gradingLum': gradingLum.map(_round4).toList(),
        'gradingBalance': _round4(gradingBalance),
        'updatedAtMs': updatedAtMs,
      };

  factory AiColorRecipe.fromJson(Map<String, dynamic> j) {
    List<CurveNode> readCurve(String k) {
      final raw = j[k];
      if (raw is List && raw.length >= 2) {
        return raw
            .whereType<Map<String, dynamic>>()
            .map(CurveNode.fromJson)
            .toList();
      }
      return List<CurveNode>.of(identityCurveNodes());
    }

    List<double> readVec(String k, int len, double lo, double hi) {
      final raw = j[k];
      return List<double>.generate(len, (i) {
        if (raw is List && i < raw.length && raw[i] is num) {
          return (raw[i] as num).toDouble().clamp(lo, hi);
        }
        return 0.0;
      });
    }

    return AiColorRecipe(
      id: (j['id'] as String?)?.isNotEmpty == true ? j['id'] as String : _genId(),
      name: (j['name'] as String?)?.isNotEmpty == true ? j['name'] as String : 'AI 仿色配方',
      source: (j['source'] as String?) ?? '自定义',
      analysis: (j['analysis'] as String?) ?? '',
      recommendedScenes: (j['recommendedScenes'] is List)
          ? (j['recommendedScenes'] as List).map((e) => e.toString().trim()).where((e) => e.isNotEmpty).take(4).toList()
          : const [],
      shootingTips: (j['shootingTips'] as String?) ?? '',
      exposure: ((j['exposure'] as num?)?.toDouble() ?? 0).clamp(-1.0, 1.0),
      contrast: ((j['contrast'] as num?)?.toDouble() ?? 0).clamp(-1.0, 1.0),
      saturation: ((j['saturation'] as num?)?.toDouble() ?? 0).clamp(-1.0, 1.0),
      temperature: ((j['temperature'] as num?)?.toDouble() ?? 0).clamp(-1.0, 1.0),
      tint: ((j['tint'] as num?)?.toDouble() ?? 0).clamp(-1.0, 1.0),
      curveMaster: readCurve('curveMaster'),
      curveR: readCurve('curveR'),
      curveG: readCurve('curveG'),
      curveB: readCurve('curveB'),
      hslHue: readVec('hslHue', 8, -1.0, 1.0),
      hslSat: readVec('hslSat', 8, -1.0, 1.0),
      hslLum: readVec('hslLum', 8, -1.0, 1.0),
      gradingHue: readVec('gradingHue', 3, 0.0, 360.0),
      gradingSat: readVec('gradingSat', 3, 0.0, 1.0),
      gradingLum: readVec('gradingLum', 3, -1.0, 1.0),
      gradingBalance: ((j['gradingBalance'] as num?)?.toDouble() ?? 0).clamp(-1.0, 1.0),
      updatedAtMs: (j['updatedAtMs'] as num?)?.toInt(),
    );
  }

  /// Infers suitable shooting scenes from tonal characteristics when not supplied by LLM.
  static List<String> inferRecommendedScenes({
    required double temperature,
    required double saturation,
    required double contrast,
    double shadowHue = 0,
    double shadowSat = 0,
  }) {
    if (saturation <= -0.55) return const ['人文纪实', '建筑光影', '黑白街拍'];
    final coolShadow = shadowSat > 0.15 && shadowHue >= 165 && shadowHue <= 240;
    if (coolShadow && temperature > 0.10) return const ['城市夜景', '逆光人像', '电影感街拍'];
    if (coolShadow) return const ['雨后街道', '蓝调时刻', '清冷人像'];
    if (temperature > 0.22) return const ['日落黄昏', '咖啡探店', '暖调人像'];
    if (temperature < -0.18) return const ['阴天海边', '玻璃建筑', '清透静物'];
    if (contrast < -0.12) return const ['日系空气感', '窗边人像', '绿植生活'];
    if (saturation > 0.20) return const ['晴朗旅拍', '花海草地', '复古扫街'];
    return const ['日常扫街', '室内纪实', '人像特写'];
  }

  /// Infers a concise shooting tip aligned with the recipe's exposure & contrast bias.
  static String inferShootingTips({
    required double temperature,
    required double contrast,
    required double exposure,
  }) {
    if (contrast > 0.15) return '反差偏硬，建议测光偏暗 -0.3EV，保留高光细节与明暗层次。';
    if (contrast < -0.12) return '柔和低反差，适合逆光或窗边漫射光，可适当 +0.3EV 拍出通透感。';
    if (temperature > 0.20) return '暖调氛围浓，傍晚侧逆光或室内暖灯下直出效果最佳。';
    if (temperature < -0.15) return '冷调清爽，推荐阴天、雨后或蓝调时段拍摄。';
    return '影调均衡百搭，白平衡保持自动或晴天档位即可自然直出。';
  }

  /// Generates a tasteful English film-style camera name (<=16 chars) from tonal bias.
  static String suggestEnglishName({
    required double temperature,
    required double saturation,
    required double contrast,
    double shadowHue = 0,
    double shadowSat = 0,
  }) {
    if (saturation <= -0.55) return contrast > 0.15 ? 'Silver Noir' : 'Soft Mono';
    final isCoolShadow = shadowSat > 0.15 && shadowHue >= 165 && shadowHue <= 240;
    if (isCoolShadow && temperature > 0.10) return 'Teal Amber';
    if (isCoolShadow) return contrast > 0.12 ? 'Cyan Night' : 'Cool Film';
    if (temperature > 0.22) return saturation > 0.12 ? 'Golden Hour' : 'Warm Fade';
    if (temperature < -0.18) return 'Ice Blue';
    if (contrast < -0.12) return 'Soft Pastel';
    if (saturation > 0.20) return 'Vivid Film';
    if (contrast > 0.18) return 'Crisp Cine';
    return 'Classic Tone';
  }

  /// Converts any raw LLM or user recipe name to a camera-safe ASCII name (max 16 chars, matching CAM_NAMES.TXT).
  static String sanitizeCameraName(String raw, {String fallback = 'AI Look'}) {
    final buf = StringBuffer();
    for (final cu in raw.codeUnits) {
      if ((cu >= 0x30 && cu <= 0x39) ||
          (cu >= 0x41 && cu <= 0x5A) ||
          (cu >= 0x61 && cu <= 0x7A) ||
          cu == 0x20 ||
          cu == 0x2D ||
          cu == 0x5F ||
          cu == 0x26 ||
          cu == 0x2B ||
          cu == 0x27) {
        buf.writeCharCode(cu);
      }
    }
    var cleaned = buf.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
    if (cleaned.isEmpty) return fallback;
    if (cleaned.length > 16) cleaned = cleaned.substring(0, 16).trimRight();
    return cleaned.isEmpty ? fallback : cleaned;
  }

  /// Parses strict or markdown-wrapped LLM JSON output into an [AiColorRecipe].
  factory AiColorRecipe.fromLlmJson(String rawText, {String fallbackName = 'AI Look'}) {
    final cleaned = _extractJsonObject(rawText);
    final j = jsonDecode(cleaned) as Map<String, dynamic>;

    double d(dynamic v, double lo, double hi) =>
        (v is num && v.isFinite) ? v.toDouble().clamp(lo, hi) : 0.0;

    List<CurveNode> parseCurve(dynamic raw, {required bool isMaster}) {
      if (raw is! List || raw.length < 2) return List<CurveNode>.of(identityCurveNodes());
      final rawPairs = <(double, double)>[];
      var maxCoord = 0.0;
      for (final item in raw) {
        if (item is Map) {
          final x = (item['x'] is num) ? (item['x'] as num).toDouble() : null;
          final y = (item['y'] is num) ? (item['y'] as num).toDouble() : null;
          if (x != null && y != null && x.isFinite && y.isFinite) {
            maxCoord = math.max(maxCoord, math.max(x.abs(), y.abs()));
            rawPairs.add((x, y));
          }
        }
      }
      if (rawPairs.length < 2) return List<CurveNode>.of(identityCurveNodes());
      // Auto-detect coordinate unit: [0..1], [0..100], or [0..255].
      final div = maxCoord > 105.0 ? 255.0 : (maxCoord > 1.5 ? 100.0 : 1.0);
      final pts = rawPairs
          .map((p) => CurveNode((p.$1 / div).clamp(0.0, 1.0), (p.$2 / div).clamp(0.0, 1.0)))
          .toList()
        ..sort((a, b) => a.x.compareTo(b.x));
      final sampled = sampleMonotonicCurve(pts, samples: 17);
      // Hard safety guardrails prevent LLM hallucinations (e.g. lifted black/white points
      // stacked across R/G/B + Master) from washing the photo out into fog or solid white.
      final maxBlack = isMaster ? 0.14 : 0.08;
      final minWhite = isMaster ? 0.84 : 0.90;
      final maxDelta = isMaster ? 0.22 : 0.12;
      final safe = List<double>.filled(17, 0.0);
      var prev = 0.0;
      for (var i = 0; i < 17; i++) {
        final x = i / 16.0;
        var y = sampled[i].clamp(x - maxDelta, x + maxDelta);
        if (i == 0) y = y.clamp(0.0, maxBlack);
        if (i == 16) y = y.clamp(minWhite, 1.0);
        y = math.max(prev, y).clamp(0.0, 1.0);
        safe[i] = y;
        prev = y;
      }
      return nodesFromSampled17(safe);
    }

    List<double> read8(dynamic raw) {
      if (raw is List) {
        return List<double>.generate(8, (i) => i < raw.length ? d(raw[i], -1.0, 1.0) : 0.0);
      }
      return List<double>.filled(8, 0.0);
    }

    final gHue = List<double>.filled(3, 0.0);
    final gSat = List<double>.filled(3, 0.0);
    final gLum = List<double>.filled(3, 0.0);
    final grading = j['grading'];
    if (grading is Map) {
      final keys = ['shadows', 'midtones', 'highlights'];
      for (var i = 0; i < 3; i++) {
        final z = grading[keys[i]];
        if (z is Map) {
          gHue[i] = d(z['hue'], 0.0, 360.0);
          gSat[i] = d(z['sat'], 0.0, 1.0);
          gLum[i] = d(z['lum'], -1.0, 1.0);
        }
      }
    }

    final curves = j['curves'] is Map ? j['curves'] as Map : const {};
    final hsl = j['hsl'] is Map ? j['hsl'] as Map : const {};
    final tempVal = d(j['temperature'], -0.75, 0.75);
    final satVal = d(j['saturation'], -0.75, 0.75);
    final conVal = d(j['contrast'], -0.75, 0.75);
    var expVal = d(j['exposure'], -0.65, 0.65);
    final safeMaster = parseCurve(curves['master'] ?? j['tone_curve_points'], isMaster: true);
    final safeR = parseCurve(curves['r'], isMaster: false);
    final safeG = parseCurve(curves['g'], isMaster: false);
    final safeB = parseCurve(curves['b'], isMaster: false);
    // Avoid stacking strong positive exposure on top of an already-lifted shadow curve.
    final shadowLift = safeMaster.first.y + (safeR.first.y + safeG.first.y + safeB.first.y) / 3.0;
    if (shadowLift > 0.12 && expVal > 0.30) {
      expVal = 0.30;
    }
    final smartFallback = suggestEnglishName(
      temperature: tempVal,
      saturation: satVal,
      contrast: conVal,
      shadowHue: gHue[0],
      shadowSat: gSat[0],
    );
    final rawName = (j['preset_name'] as String?)?.trim() ?? '';
    final cleanedRaw = sanitizeCameraName(rawName, fallback: '');
    final badName = cleanedRaw.isEmpty ||
        RegExp(r'^(ai[\s_-]*(zhipu|glm|siliconflow|mimo|custom|style|look|recipe)?)$', caseSensitive: false)
            .hasMatch(cleanedRaw);
    final safeName = badName ? (fallbackName.isEmpty || fallbackName == 'AI Look' ? smartFallback : sanitizeCameraName(fallbackName, fallback: smartFallback)) : cleanedRaw;

    final scenes = (j['recommended_scenes'] is List)
        ? (j['recommended_scenes'] as List).map((e) => e.toString().trim()).where((e) => e.isNotEmpty).take(4).toList()
        : inferRecommendedScenes(
            temperature: tempVal,
            saturation: satVal,
            contrast: conVal,
            shadowHue: gHue[0],
            shadowSat: gSat[0],
          );
    final tips = ((j['shooting_tips'] as String?)?.trim() ?? '').isNotEmpty
        ? (j['shooting_tips'] as String).trim()
        : inferShootingTips(temperature: tempVal, contrast: conVal, exposure: expVal);

    return AiColorRecipe(
      id: _genId(),
      name: safeName,
      source: 'Vision AI',
      analysis: (j['style_analysis'] as String?)?.trim() ?? '',
      recommendedScenes: scenes,
      shootingTips: tips,
      exposure: expVal,
      contrast: conVal,
      saturation: satVal,
      temperature: tempVal,
      tint: d(j['tint'], -0.75, 0.75),
      curveMaster: safeMaster,
      curveR: safeR,
      curveG: safeG,
      curveB: safeB,
      hslHue: read8(hsl['hue']),
      hslSat: read8(hsl['sat']),
      hslLum: read8(hsl['lum']),
      gradingHue: gHue,
      gradingSat: gSat,
      gradingLum: gLum,
      gradingBalance: d(grading is Map ? grading['balance'] : 0, -1.0, 1.0),
    );
  }

  static String _extractJsonObject(String s) {
    var t = s.trim();
    if (t.startsWith('```')) {
      final firstNl = t.indexOf('\n');
      if (firstNl != -1) t = t.substring(firstNl + 1);
      final endFence = t.lastIndexOf('```');
      if (endFence != -1) t = t.substring(0, endFence);
      t = t.trim();
    }
    final start = t.indexOf('{');
    final end = t.lastIndexOf('}');
    if (start != -1 && end > start) return t.substring(start, end + 1);
    return t;
  }

  static String _genId() => 'ai_${DateTime.now().microsecondsSinceEpoch}';
}
