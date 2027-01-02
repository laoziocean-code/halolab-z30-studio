import 'dart:io';
import 'dart:typed_data';

import '../../core/ai_color_service.dart';
import 'portrait_models.dart';

/// 单套 AI 人像精修方案（严格专注人像主体：肤质/眼唇/立体光影/发衣/塑形，
/// 彻底锁死全局色调 `tone`、补光色温与背景亮度不动）。
class PortraitAiPlan {
  const PortraitAiPlan({
    required this.id,
    required this.name,
    required this.tagline,
    required this.reason,
    required this.isBest,
    required this.params,
  });

  final String id;
  final String name;
  final String tagline;
  final String reason;
  final bool isBest;
  final Map<String, dynamic> params;

  Map<String, dynamic> _sec(String key) {
    final raw = params[key];
    return raw is Map ? Map<String, dynamic>.from(raw) : const <String, dynamic>{};
  }

  static double _numIn(Map<String, dynamic> m, String key, double def, double lo, double hi) {
    final v = m[key];
    if (v is num && v.isFinite) return v.toDouble().clamp(lo, hi);
    return def;
  }

  /// 将 AI 方案安全钳制后套用到当前编辑状态：
  /// 1. 严格保留用户当前的全局色调 `base.tone`（曝光/对比/高光/阴影/色温/饱和度完全不动）；
  /// 2. 补光色温 `relight.warmth` 与背景亮度 `backdrop.brightness` 强锁为 0；
  /// 3. 所有瘦脸/下颌/小头/对称/大眼/瘦鼻/微笑/美体参数强制非负（绝不把人脸变大、眼睛变小）。
  PortraitEditState applyTo(
    PortraitEditState base, {
    required bool hasPortrait,
    required bool includeShape,
  }) {
    if (!hasPortrait) {
      return base.copyWith(
        tone: base.tone,
        skin: const PortraitSkinParams(),
        eyes: const PortraitEyesParams(),
        mouth: const PortraitMouthParams(),
        backdrop: const PortraitBackdropParams(),
        dodgeBurn: const PortraitDodgeBurnParams(),
        shape: const PortraitShapeParams(),
        hair: const PortraitHairParams(),
        relight: const PortraitRelightParams(),
        clothes: const PortraitClothesParams(),
      );
    }

    final sk = _sec('skin');
    final skin = PortraitSkinParams(
      smooth: _numIn(sk, 'smooth', 0.0, 0.0, 0.72),
      faceSmooth: _numIn(sk, 'faceSmooth', 0.0, 0.0, 0.72),
      neckSmooth: _numIn(sk, 'neckSmooth', 0.0, 0.0, 0.60),
      bodySmooth: _numIn(sk, 'bodySmooth', 0.0, 0.0, 0.50),
      evenTone: _numIn(sk, 'evenTone', 0.0, 0.0, 0.68),
      blemish: _numIn(sk, 'blemish', 0.0, 0.0, 0.78),
      oilControl: _numIn(sk, 'oilControl', 0.0, 0.0, 0.75),
      texturePreserve: _numIn(sk, 'texturePreserve', 0.76, 0.55, 1.0),
      protectMoles: sk['protectMoles'] != false,
      moleThreshold: _numIn(sk, 'moleThreshold', 12.0, 4.0, 30.0),
    );

    final ey = _sec('eyes');
    final eyes = PortraitEyesParams(
      amount: _numIn(ey, 'amount', 0.0, 0.0, 0.65),
      darkCircle: _numIn(ey, 'darkCircle', 0.0, 0.0, 0.75),
      eyeBag: _numIn(ey, 'eyeBag', 0.0, 0.0, 0.65),
      eyeWhite: _numIn(ey, 'eyeWhite', 0.0, 0.0, 0.50),
      redness: _numIn(ey, 'redness', 0.0, 0.0, 0.65),
    );

    final mo = _sec('mouth');
    final mouth = PortraitMouthParams(
      amount: _numIn(mo, 'amount', 0.0, 0.0, 0.60),
      teethWhiten: _numIn(mo, 'teethWhiten', 0.0, 0.0, 0.65),
      lipColor: _numIn(mo, 'lipColor', 0.0, 0.0, 0.45),
      lipHue: _numIn(mo, 'lipHue', 0.0, -0.15, 0.15),
      lipSaturation: _numIn(mo, 'lipSaturation', 0.0, 0.0, 0.35),
    );

    // 仅允许背景平滑去杂，禁止改背景亮度
    final bd = _sec('backdrop');
    final backdrop = PortraitBackdropParams(
      amount: _numIn(bd, 'amount', 0.0, 0.0, 0.55),
      brightness: 0.0,
      uniformity: _numIn(bd, 'uniformity', 0.0, 0.0, 0.55),
      spotSuppress: _numIn(bd, 'spotSuppress', 0.0, 0.0, 0.55),
    );

    final db = _sec('dodgeBurn');
    final dodgeBurn = PortraitDodgeBurnParams(
      amount: _numIn(db, 'amount', 0.0, 0.0, 0.45),
      dodge: _numIn(db, 'dodge', 0.0, 0.0, 0.42),
      burn: _numIn(db, 'burn', 0.0, 0.0, 0.42),
    );

    final hr = _sec('hair');
    final hair = PortraitHairParams(
      exposure: _numIn(hr, 'exposure', 0.0, -0.15, 0.20),
      highlight: _numIn(hr, 'highlight', 0.0, 0.0, 0.35),
      smooth: _numIn(hr, 'smooth', 0.0, 0.0, 0.50),
    );

    final cl = _sec('clothes');
    final clothes = PortraitClothesParams(
      smooth: _numIn(cl, 'smooth', 0.0, 0.0, 0.50),
      brightness: 0.0,
    );

    // 仅允许轻度纯亮度面部补光，彻底锁死 warmth = 0.0 不改色温
    final rl = _sec('relight');
    final relight = PortraitRelightParams(
      exposureEv: _numIn(rl, 'exposureEv', 0.0, 0.0, 0.38),
      warmth: 0.0,
      offsetX: _numIn(rl, 'offsetX', 0.0, -0.35, 0.35),
      offsetY: _numIn(rl, 'offsetY', -0.05, -0.35, 0.25),
      radius: _numIn(rl, 'radius', 1.10, 0.70, 1.55),
      feather: _numIn(rl, 'feather', 0.75, 0.45, 1.0),
    );

    // 塑形硬护栏：收缩类/大眼/微笑项全部强制 >= 0，绝对不会把人脸变大、眼睛变小
    final sh = _sec('shape');
    final shape = includeShape
        ? PortraitShapeParams(
            slimFace: _numIn(sh, 'slimFace', 0.0, 0.0, 32.0),
            jawline: _numIn(sh, 'jawline', 0.0, 0.0, 28.0),
            headSize: _numIn(sh, 'headSize', 0.0, 0.0, 18.0),
            faceSymmetry: _numIn(sh, 'faceSymmetry', 0.0, 0.0, 35.0),
            eyeEnlarge: _numIn(sh, 'eyeEnlarge', 0.0, 0.0, 22.0),
            eyeHeight: _numIn(sh, 'eyeHeight', 0.0, 0.0, 16.0),
            eyeTilt: _numIn(sh, 'eyeTilt', 0.0, -6.0, 12.0),
            noseSlim: _numIn(sh, 'noseSlim', 0.0, 0.0, 20.0),
            noseBridge: _numIn(sh, 'noseBridge', 0.0, 0.0, 18.0),
            noseLength: _numIn(sh, 'noseLength', 0.0, -8.0, 10.0),
            mouthSmile: _numIn(sh, 'mouthSmile', 0.0, 0.0, 18.0),
            mouthWidth: _numIn(sh, 'mouthWidth', 0.0, -6.0, 14.0),
            mouthThickness: _numIn(sh, 'mouthThickness', 0.0, -6.0, 12.0),
            waistSlim: _numIn(sh, 'waistSlim', 0.0, 0.0, 25.0),
            shoulderSlim: _numIn(sh, 'shoulderSlim', 0.0, 0.0, 20.0),
            legLength: _numIn(sh, 'legLength', 0.0, 0.0, 20.0),
          )
        : const PortraitShapeParams();

    return base.copyWith(
      tone: base.tone,
      skin: skin,
      eyes: eyes,
      mouth: mouth,
      backdrop: backdrop,
      dodgeBurn: dodgeBurn,
      hair: hair,
      clothes: clothes,
      relight: relight,
      shape: shape,
      disabled: const <String>{},
    );
  }

  /// 生成卡片直接展示的精修参数摘要胶囊，让用户一眼核对 AI 改了哪几项且未动色调。
  List<String> parameterBadges({
    required bool includeShape,
    required bool hasPortrait,
  }) {
    if (!hasPortrait) return const ['未检出人像 · 保持原图'];
    final preview = applyTo(
      const PortraitEditState(),
      hasPortrait: true,
      includeShape: includeShape,
    );
    final tags = <String>['不动色调'];
    final sk = preview.skin;
    final smoothPct = (sk.smooth * 100).round();
    if (smoothPct > 0) tags.add('净肤 $smoothPct%');
    final blemishPct = (sk.blemish * 100).round();
    if (blemishPct >= 10) tags.add('祛瑕疵 $blemishPct%');
    final dcPct = (preview.eyes.darkCircle * 100).round();
    if (dcPct >= 10) tags.add('黑眼圈 $dcPct%');
    if (preview.relight.exposureEv >= 0.05) {
      tags.add('面补光 +${preview.relight.exposureEv.toStringAsFixed(2)}');
    }
    if (preview.dodgeBurn.amount >= 0.08) {
      tags.add('立体光影 ${(preview.dodgeBurn.amount * 100).round()}%');
    }
    final sh = preview.shape;
    var hasShapeTag = false;
    if (sh.slimFace >= 2) {
      tags.add('瘦脸 +${sh.slimFace.round()}');
      hasShapeTag = true;
    }
    if (sh.jawline >= 2) {
      tags.add('下颌线 +${sh.jawline.round()}');
      hasShapeTag = true;
    }
    if (sh.eyeEnlarge >= 2) {
      tags.add('大眼 +${sh.eyeEnlarge.round()}');
      hasShapeTag = true;
    }
    if (sh.faceSymmetry >= 5) {
      tags.add('对称 +${sh.faceSymmetry.round()}');
      hasShapeTag = true;
    }
    if (sh.mouthSmile >= 2) {
      tags.add('微笑 +${sh.mouthSmile.round()}');
      hasShapeTag = true;
    }
    if (!hasShapeTag) {
      tags.add('0 液化');
    }
    return tags.take(7).toList();
  }
}

/// 完整的人像暗房 AI 深度诊断与 4 档纯人像精修方案结果。
class PortraitAiAdvice {
  const PortraitAiAdvice({
    required this.hasPortrait,
    required this.summary,
    required this.subjectProfile,
    required this.poseAndFraming,
    required this.lightingAndColor,
    required this.skinAndDetail,
    required this.backgroundNote,
    required this.plans,
    required this.providerTag,
  });

  final bool hasPortrait;
  final String summary;
  final String subjectProfile;
  final String poseAndFraming;
  final String lightingAndColor;
  final String skinAndDetail;
  final String backgroundNote;
  final List<PortraitAiPlan> plans;
  final String providerTag;
}

class PortraitAiService {
  static const String _systemPrompt = '''
你是顶级商业人像修图总监。你将拿到一张照片及本地引擎检测摘要，请专注「人像主体精修」完成诊断，并输出 4 档不同精修强度的方案 JSON。

【必须遵守的铁律】
1. 只输出一个合法 JSON 对象，禁止 markdown 代码块与任何多余文字。
2. 【绝对禁止改动整体色调】：不要输出 `tone`（曝光/对比度/高光/阴影/色温/饱和度）！整体调色由色彩管理页负责。你只负责精修人物的皮肤、眼部、唇齿、立体中性灰、发衣柔化、背景平滑、纯亮度面部补光（`relight.warmth` 必须为 0）、以及自然面部/美体液化。
3. 先诚实判断 `hasPortrait`（画面中是否存在明确人物主体）。若无人物，设 `hasPortrait: false`，所有方案 `params` 置空 `{}`。
4. 若有人物，必须按人物性别、年龄感（儿童/青年/熟龄/长者需要截然不同的纹理保留策略，男性/长者严禁过度磨皮与过度大眼瘦脸）、脸型骨相与皮肤瑕疵做精准精修，绝不蜡像假脸。
5. 【液化防变大铁律】：`slimFace`、`jawline`、`headSize`、`faceSymmetry`、`eyeEnlarge`、`eyeHeight`、`noseSlim`、`noseBridge`、`mouthSmile`、`waistSlim`、`shoulderSlim`、`legLength` 全部只能填 >= 0 的非负数（0 = 不动，正数 = 变瘦/紧致/大眼/挺鼻/微笑），**严禁填负数导致把人脸变大或眼睛变小**！
6. 必须严格输出正好 4 套按「精修强度梯度」区分的方案（`plans` 数组长度 = 4）：
   - 第 1 套（`isBest: true`）：`AI 最佳专属` —— 最贴合当前人物年龄/性别/场景的黄金精修方案；
   - 第 2 套（`isBest: false`）：`原生轻修` —— 0 液化（shape 全部为 0），仅温和祛瑕疵、去油光与轻微淡化黑眼圈，最大限度保留皮肤原生肌理；
   - 第 3 套（`isBest: false`）：`日常精致` —— 均匀肤色 + 明显淡化黑眼圈眼袋 + 轻度纯亮度面部补光 + 克制自然的瘦脸/大眼；
   - 第 4 套（`isBest: false`）：`商业上镜` —— 高净度精修 + 立体中性灰修容 + 背景平滑 + 清晰但自然的瘦脸/下颌线/微对称/亮眼微笑。
7. 数值范围（追求“高级耐看、真实微纹理、绝不变形”）：
   - skin: smooth/faceSmooth/neckSmooth/bodySmooth [0.0, 0.65], evenTone [0.0, 0.60], blemish/oilControl [0.0, 0.72], texturePreserve [0.60, 0.95], protectMoles (bool)
   - eyes: amount/darkCircle/eyeBag [0.0, 0.70], eyeWhite [0.0, 0.45], redness [0.0, 0.60]
   - mouth: amount/teethWhiten [0.0, 0.60], lipColor [0.0, 0.40], lipSaturation [0.0, 0.30]
   - dodgeBurn: amount [0.0, 0.42], dodge/burn [0.0, 0.38]
   - relight: exposureEv [0.0, 0.35], warmth 必须为 0.0, radius [0.85, 1.40], feather [0.60, 0.90]
   - backdrop: amount/uniformity/spotSuppress [0.0, 0.50], brightness 必须为 0.0
   - hair: highlight [0.0, 0.30], smooth [0.0, 0.45]
   - clothes: smooth [0.0, 0.45]
   - shape（全部非负 0..32，自然克制）: slimFace, jawline, headSize, faceSymmetry, eyeEnlarge, eyeHeight, noseSlim, noseBridge, mouthSmile

【输出 JSON 结构】
{
  "hasPortrait": true,
  "analysis": {
    "summary": "2-3句专业人像精修总评（聚焦肤质、眼唇、轮廓与光影，不改全局色调）",
    "subjectProfile": "人物年龄感/气质/脸型特征",
    "poseAndFraming": "姿势仪态与角度评估（是否微侧脸）",
    "lightingAndColor": "面部受光情况与是否需要纯亮度补光",
    "skinAndDetail": "肤质/细纹/油光/黑眼圈/眼袋/唇齿诊断",
    "backgroundNote": "背景平滑去杂建议"
  },
  "plans": [
    {
      "id": "best",
      "name": "AI 最佳专属",
      "tagline": "贴合人物气质的黄金平衡",
      "reason": "为什么最适合当前人物",
      "isBest": true,
      "params": {
        "skin": {"smooth": 0.28, "evenTone": 0.22, "blemish": 0.30, "oilControl": 0.20, "texturePreserve": 0.80, "protectMoles": true},
        "eyes": {"amount": 0.20, "darkCircle": 0.32, "eyeBag": 0.22, "eyeWhite": 0.14, "redness": 0.12},
        "mouth": {"amount": 0.12, "teethWhiten": 0.15, "lipColor": 0.12, "lipSaturation": 0.08},
        "dodgeBurn": {"amount": 0.14, "dodge": 0.10, "burn": 0.10},
        "relight": {"exposureEv": 0.14, "warmth": 0.0, "radius": 1.15, "feather": 0.78},
        "backdrop": {"amount": 0.15, "brightness": 0.0, "uniformity": 0.15, "spotSuppress": 0.12},
        "hair": {"highlight": 0.10, "smooth": 0.12},
        "clothes": {"smooth": 0.12},
        "shape": {"slimFace": 10, "jawline": 8, "faceSymmetry": 12, "eyeEnlarge": 6, "mouthSmile": 4}
      }
    },
    {"id": "natural_light", "name": "原生轻修", "tagline": "保留真实肌理 · 0 液化", "reason": "只去瑕疵油光与轻淡黑眼圈", "isBest": false, "params": {"skin": {}, "eyes": {}, "mouth": {}, "shape": {}}},
    {"id": "daily_refined", "name": "日常精致", "tagline": "匀肤明眸 · 自然微塑形", "reason": "清爽耐看日常出片", "isBest": false, "params": {"skin": {}, "eyes": {}, "mouth": {}, "dodgeBurn": {}, "relight": {}, "shape": {}}},
    {"id": "commercial_glam", "name": "商业上镜", "tagline": "高净度精修 · 立体轮廓", "reason": "更上镜的商业人像质感", "isBest": false, "params": {"skin": {}, "eyes": {}, "mouth": {}, "dodgeBurn": {}, "relight": {}, "backdrop": {}, "shape": {}}}
  ]
}
⚠️ 务必在 plans 数组中严格输出 4 个完整的方案对象，绝不要输出 `tone`，绝不要输出负的 `slimFace`/`jawline`/`headSize`/`eyeEnlarge`！
''';

  static Future<PortraitAiAdvice> analyzePortrait({
    required AiColorConfig config,
    required String imagePath,
    Uint8List? predecodedImageBytes,
    required int faceCount,
    int? imageWidth,
    int? imageHeight,
    String userIntent = '',
  }) async {
    late final Uint8List bytes;
    if (predecodedImageBytes != null && predecodedImageBytes.isNotEmpty) {
      bytes = predecodedImageBytes;
    } else {
      final file = File(imagePath);
      if (!await file.exists()) {
        throw StateError('无法读取照片文件：$imagePath');
      }
      bytes = await file.readAsBytes();
    }
    final toneSummary = await AiColorService.extractToneSummary(bytes);

    final buf = StringBuffer()
      ..writeln('照片信息：${imageWidth ?? 0}×${imageHeight ?? 0}，本地 YuNet 检出人脸数：$faceCount')
      ..writeln(toneSummary.toPromptLine('原图亮度参考（仅供判断面部是否需要纯亮度补光，严禁调 tone 色调）'))
      ..writeln('请专注人像主体精修（皮肤、眼唇、中性灰、纯亮度面补光、自然非负瘦脸/大眼/下颌线），严禁改动全局色调 tone，严格输出 4 档精修梯度方案（AI 最佳专属 / 原生轻修 0 液化 / 日常精致 / 商业上镜）。');
    if (userIntent.trim().isNotEmpty) {
      buf.writeln('摄影师特别要求：${userIntent.trim()}');
    }

    final res = await AiColorService.callVisionJson(
      config: config,
      systemPrompt: _systemPrompt,
      userText: buf.toString(),
      imageBytesList: [bytes],
      maxImageEdge: 512,
      maxTokens: 4096,
      temperature: 0.25,
      readTimeout: const Duration(seconds: 95),
    );

    final root = res.json;
    final hasPortrait = root['hasPortrait'] is bool ? root['hasPortrait'] as bool : faceCount > 0;
    final an = root['analysis'] is Map
        ? Map<String, dynamic>.from(root['analysis'] as Map)
        : const <String, dynamic>{};

    final plansRaw = root['plans'] is List ? root['plans'] as List : const [];
    final plans = <PortraitAiPlan>[];
    for (var i = 0; i < plansRaw.length && plans.length < 4; i++) {
      final item = plansRaw[i];
      if (item is! Map) continue;
      final m = Map<String, dynamic>.from(item);
      final p = m['params'] is Map ? Map<String, dynamic>.from(m['params'] as Map) : <String, dynamic>{};
      // 硬剥离全局 tone 字段，确保任何模型返回都不会误触整体色调
      p.remove('tone');
      plans.add(PortraitAiPlan(
        id: (m['id'] ?? 'plan_$i').toString(),
        name: (m['name'] ?? (i == 0 ? 'AI 最佳专属' : '进阶方案 $i')).toString(),
        tagline: (m['tagline'] ?? '').toString(),
        reason: (m['reason'] ?? '').toString(),
        isBest: i == 0 || m['isBest'] == true,
        params: p,
      ));
    }
    if (plans.isEmpty) {
      throw StateError('AI 未返回有效修图方案，请重试或更换视觉模型');
    }
    final completedPlans = ensureFourDistinctPlans(plans, hasPortrait: hasPortrait);
    final normalizedPlans = [
      for (var i = 0; i < completedPlans.length; i++)
        PortraitAiPlan(
          id: completedPlans[i].id,
          name: completedPlans[i].name,
          tagline: completedPlans[i].tagline,
          reason: completedPlans[i].reason,
          isBest: i == 0,
          params: completedPlans[i].params,
        ),
    ];

    return PortraitAiAdvice(
      hasPortrait: hasPortrait,
      summary: (an['summary'] ?? '已完成人物肤质、五官与局部光影诊断（保持原图整体色调不变）。').toString(),
      subjectProfile: (an['subjectProfile'] ?? (hasPortrait ? '人像主体' : '未检出人像')).toString(),
      poseAndFraming: (an['poseAndFraming'] ?? '').toString(),
      lightingAndColor: (an['lightingAndColor'] ?? '').toString(),
      skinAndDetail: (an['skinAndDetail'] ?? '').toString(),
      backgroundNote: (an['backgroundNote'] ?? '').toString(),
      plans: normalizedPlans,
      providerTag: res.providerTag,
    );
  }

  /// 严格保障界面始终呈现 4 档纯人像精修梯度方案（AI 最佳专属 / 原生轻修 0 液化 / 日常精致 / 商业上镜），
  /// 全程绝不写入 `tone`，且所有塑形参数严格非负。
  static List<PortraitAiPlan> ensureFourDistinctPlans(
    List<PortraitAiPlan> raw, {
    required bool hasPortrait,
  }) {
    final cleaned = <PortraitAiPlan>[
      for (final p in raw)
        PortraitAiPlan(
          id: p.id,
          name: p.name,
          tagline: p.tagline,
          reason: p.reason,
          isBest: p.isBest,
          params: Map<String, dynamic>.from(p.params)..remove('tone'),
        ),
    ];
    if (cleaned.length >= 4) return cleaned.sublist(0, 4);
    final base = cleaned.first.params;

    Map<String, dynamic> cloneSec(String key) {
      final v = base[key];
      return v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};
    }

    double scaleVal(Map<String, dynamic> m, String key, double def, double mul, double add, double lo, double hi) {
      final cur = (m[key] is num) ? (m[key] as num).toDouble() : def;
      return (cur * mul + add).clamp(lo, hi);
    }

    Map<String, dynamic> buildTier({
      required double skinMul,
      required double skinAdd,
      required double texMin,
      required double eyeMul,
      required double eyeAdd,
      required double mouthMul,
      required double dbVal,
      required double relightEv,
      required double backdropAmt,
      required bool zeroShape,
      required double shapeMul,
      required double slimFloor,
      required double jawFloor,
      required double eyeFloor,
      required double symFloor,
      required double smileFloor,
    }) {
      if (!hasPortrait) return const <String, dynamic>{};
      final sk = cloneSec('skin');
      sk['smooth'] = scaleVal(sk, 'smooth', 0.24, skinMul, skinAdd, 0.0, 0.65);
      sk['evenTone'] = scaleVal(sk, 'evenTone', 0.18, skinMul, skinAdd * 0.7, 0.0, 0.60);
      sk['blemish'] = scaleVal(sk, 'blemish', 0.26, skinMul, skinAdd * 0.8, 0.0, 0.72);
      sk['oilControl'] = scaleVal(sk, 'oilControl', 0.18, skinMul, skinAdd * 0.5, 0.0, 0.70);
      sk['texturePreserve'] = scaleVal(sk, 'texturePreserve', 0.80, 1.0, 0.0, texMin, 0.95);
      sk['protectMoles'] = true;

      final ey = cloneSec('eyes');
      ey['amount'] = scaleVal(ey, 'amount', 0.16, eyeMul, eyeAdd * 0.5, 0.0, 0.60);
      ey['darkCircle'] = scaleVal(ey, 'darkCircle', 0.28, eyeMul, eyeAdd, 0.0, 0.70);
      ey['eyeBag'] = scaleVal(ey, 'eyeBag', 0.18, eyeMul, eyeAdd * 0.8, 0.0, 0.62);
      ey['eyeWhite'] = scaleVal(ey, 'eyeWhite', 0.12, eyeMul, eyeAdd * 0.4, 0.0, 0.45);
      ey['redness'] = scaleVal(ey, 'redness', 0.12, eyeMul, eyeAdd * 0.4, 0.0, 0.55);

      final mo = cloneSec('mouth');
      mo['amount'] = scaleVal(mo, 'amount', 0.10, mouthMul, 0.0, 0.0, 0.50);
      mo['teethWhiten'] = scaleVal(mo, 'teethWhiten', 0.14, mouthMul, 0.0, 0.0, 0.55);
      mo['lipColor'] = scaleVal(mo, 'lipColor', 0.10, mouthMul, 0.0, 0.0, 0.38);
      mo['lipSaturation'] = scaleVal(mo, 'lipSaturation', 0.08, mouthMul, 0.0, 0.0, 0.28);

      final db = <String, dynamic>{
        'amount': dbVal,
        'dodge': (dbVal * 0.75).clamp(0.0, 0.35),
        'burn': (dbVal * 0.75).clamp(0.0, 0.35),
      };
      final rl = <String, dynamic>{
        'exposureEv': relightEv,
        'warmth': 0.0,
        'offsetX': 0.0,
        'offsetY': -0.05,
        'radius': 1.15,
        'feather': 0.78,
      };
      final bd = <String, dynamic>{
        'amount': backdropAmt,
        'brightness': 0.0,
        'uniformity': backdropAmt,
        'spotSuppress': (backdropAmt * 0.8).clamp(0.0, 0.45),
      };

      final sh = <String, dynamic>{};
      if (!zeroShape) {
        final baseSh = cloneSec('shape');
        double shPos(String key, double floorVal, double maxVal) {
          final v = (baseSh[key] is num) ? (baseSh[key] as num).toDouble() : 0.0;
          final scaled = v > 0 ? v * shapeMul : 0.0;
          return (scaled > floorVal ? scaled : floorVal).clamp(0.0, maxVal);
        }
        sh['slimFace'] = shPos('slimFace', slimFloor, 30.0);
        sh['jawline'] = shPos('jawline', jawFloor, 26.0);
        sh['faceSymmetry'] = shPos('faceSymmetry', symFloor, 30.0);
        sh['eyeEnlarge'] = shPos('eyeEnlarge', eyeFloor, 20.0);
        sh['eyeHeight'] = shPos('eyeHeight', eyeFloor * 0.5, 14.0);
        sh['noseSlim'] = shPos('noseSlim', slimFloor * 0.45, 16.0);
        sh['mouthSmile'] = shPos('mouthSmile', smileFloor, 15.0);
      }

      return {
        'skin': sk,
        'eyes': ey,
        'mouth': mo,
        'dodgeBurn': db,
        'relight': rl,
        'backdrop': bd,
        'hair': cloneSec('hair'),
        'clothes': cloneSec('clothes'),
        'shape': sh,
      };
    }

    final fallbacks = hasPortrait
        ? <PortraitAiPlan>[
            PortraitAiPlan(
              id: 'natural_light',
              name: '原生轻修',
              tagline: '保留真实肌理 · 0 液化 · 不动色调',
              reason: '仅轻柔淡化瑕疵、油光与黑眼圈，完全不动骨骼脸型与整体色调。',
              isBest: false,
              params: buildTier(
                skinMul: 0.55,
                skinAdd: 0.02,
                texMin: 0.86,
                eyeMul: 0.65,
                eyeAdd: 0.02,
                mouthMul: 0.5,
                dbVal: 0.0,
                relightEv: 0.06,
                backdropAmt: 0.0,
                zeroShape: true,
                shapeMul: 0.0,
                slimFloor: 0,
                jawFloor: 0,
                eyeFloor: 0,
                symFloor: 0,
                smileFloor: 0,
              ),
            ),
            PortraitAiPlan(
              id: 'daily_refined',
              name: '日常精致',
              tagline: '匀肤明眸 · 自然微瘦脸大眼',
              reason: '清爽均匀肤色并减轻黑眼圈眼袋，叠加轻微面补光与克制自然的脸型微调。',
              isBest: false,
              params: buildTier(
                skinMul: 1.0,
                skinAdd: 0.08,
                texMin: 0.76,
                eyeMul: 1.05,
                eyeAdd: 0.08,
                mouthMul: 1.0,
                dbVal: 0.14,
                relightEv: 0.15,
                backdropAmt: 0.14,
                zeroShape: false,
                shapeMul: 1.0,
                slimFloor: 12,
                jawFloor: 10,
                eyeFloor: 8,
                symFloor: 12,
                smileFloor: 5,
              ),
            ),
            PortraitAiPlan(
              id: 'commercial_glam',
              name: '商业上镜',
              tagline: '高净度精修 · 立体光影 · 上镜轮廓',
              reason: '更细腻净肤与立体中性灰修容，辅以清晰但自然的瘦脸、下颌紧致与明眸提神。',
              isBest: false,
              params: buildTier(
                skinMul: 1.30,
                skinAdd: 0.16,
                texMin: 0.66,
                eyeMul: 1.30,
                eyeAdd: 0.15,
                mouthMul: 1.25,
                dbVal: 0.26,
                relightEv: 0.24,
                backdropAmt: 0.26,
                zeroShape: false,
                shapeMul: 1.45,
                slimFloor: 20,
                jawFloor: 16,
                eyeFloor: 14,
                symFloor: 20,
                smileFloor: 10,
              ),
            ),
          ]
        : <PortraitAiPlan>[
            const PortraitAiPlan(
              id: 'no_portrait_1',
              name: '保持原图',
              tagline: '未检出明确人物 · 不改色调',
              reason: '当前画面无明确人像主体，人像暗房保持原图不动。',
              isBest: false,
              params: {},
            ),
            const PortraitAiPlan(
              id: 'no_portrait_2',
              name: '静物原片',
              tagline: '建议前往色彩管理页调色',
              reason: '非人像题材请切换至「色彩管理」使用专业 LR 预设与调色工具。',
              isBest: false,
              params: {},
            ),
            const PortraitAiPlan(
              id: 'no_portrait_3',
              name: '零介入保护',
              tagline: '避免误触发皮肤磨皮与液化',
              reason: '保护风景/静物纹理清晰度不被误平滑。',
              isBest: false,
              params: {},
            ),
          ];

    final existingNames = cleaned.map((e) => e.name).toSet();
    for (final fb in fallbacks) {
      if (cleaned.length >= 4) break;
      if (!existingNames.contains(fb.name)) {
        cleaned.add(fb);
        existingNames.add(fb.name);
      }
    }
    return cleaned;
  }
}
