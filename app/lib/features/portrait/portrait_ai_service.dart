import 'dart:io';
import 'dart:typed_data';

import '../../core/ai_color_service.dart';
import 'portrait_models.dart';

/// 单套 AI 人像修图方案（对应完整 `PortraitEditState` 参数子集）。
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

  /// 将 AI 方案安全钳制后套用到当前编辑状态（保留 repairLayers / masks / subjectMatting）。
  PortraitEditState applyTo(
    PortraitEditState base, {
    required bool hasPortrait,
    required bool includeShape,
  }) {
    Map<String, dynamic> sec(String key) {
      final raw = params[key];
      return raw is Map ? Map<String, dynamic>.from(raw) : const <String, dynamic>{};
    }

    double numIn(Map<String, dynamic> m, String key, double def, double lo, double hi) {
      final v = m[key];
      if (v is num && v.isFinite) return v.toDouble().clamp(lo, hi);
      return def;
    }

    final t = sec('tone');
    final tone = PortraitToneParams(
      exposureEv: numIn(t, 'exposureEv', 0.0, -1.2, 1.2),
      contrast: numIn(t, 'contrast', 0.0, -0.5, 0.5),
      highlights: numIn(t, 'highlights', 0.0, -0.6, 0.6),
      shadows: numIn(t, 'shadows', 0.0, -0.6, 0.6),
      warmth: numIn(t, 'warmth', 0.0, -0.55, 0.55),
      saturation: numIn(t, 'saturation', 1.0, 0.55, 1.45),
    );

    if (!hasPortrait) {
      return base.copyWith(
        tone: tone,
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

    final sk = sec('skin');
    final skin = PortraitSkinParams(
      smooth: numIn(sk, 'smooth', 0.0, 0.0, 0.78),
      faceSmooth: numIn(sk, 'faceSmooth', 0.0, 0.0, 0.78),
      neckSmooth: numIn(sk, 'neckSmooth', 0.0, 0.0, 0.65),
      bodySmooth: numIn(sk, 'bodySmooth', 0.0, 0.0, 0.55),
      evenTone: numIn(sk, 'evenTone', 0.0, 0.0, 0.75),
      blemish: numIn(sk, 'blemish', 0.0, 0.0, 0.80),
      oilControl: numIn(sk, 'oilControl', 0.0, 0.0, 0.75),
      texturePreserve: numIn(sk, 'texturePreserve', 0.72, 0.45, 1.0),
      protectMoles: sk['protectMoles'] != false,
      moleThreshold: numIn(sk, 'moleThreshold', 12.0, 4.0, 30.0),
    );

    final ey = sec('eyes');
    final eyes = PortraitEyesParams(
      amount: numIn(ey, 'amount', 0.0, 0.0, 0.65),
      darkCircle: numIn(ey, 'darkCircle', 0.0, 0.0, 0.75),
      eyeBag: numIn(ey, 'eyeBag', 0.0, 0.0, 0.65),
      eyeWhite: numIn(ey, 'eyeWhite', 0.0, 0.0, 0.55),
      redness: numIn(ey, 'redness', 0.0, 0.0, 0.65),
    );

    final mo = sec('mouth');
    final mouth = PortraitMouthParams(
      amount: numIn(mo, 'amount', 0.0, 0.0, 0.65),
      teethWhiten: numIn(mo, 'teethWhiten', 0.0, 0.0, 0.70),
      lipColor: numIn(mo, 'lipColor', 0.0, -0.35, 0.55),
      lipHue: numIn(mo, 'lipHue', 0.0, -0.30, 0.30),
      lipSaturation: numIn(mo, 'lipSaturation', 0.0, -0.30, 0.45),
    );

    final bd = sec('backdrop');
    final backdrop = PortraitBackdropParams(
      amount: numIn(bd, 'amount', 0.0, 0.0, 0.75),
      brightness: numIn(bd, 'brightness', 0.0, -0.55, 0.55),
      uniformity: numIn(bd, 'uniformity', 0.0, 0.0, 0.70),
      spotSuppress: numIn(bd, 'spotSuppress', 0.0, 0.0, 0.70),
    );

    final db = sec('dodgeBurn');
    final dodgeBurn = PortraitDodgeBurnParams(
      amount: numIn(db, 'amount', 0.0, -0.45, 0.55),
      dodge: numIn(db, 'dodge', 0.0, 0.0, 0.50),
      burn: numIn(db, 'burn', 0.0, 0.0, 0.50),
    );

    final hr = sec('hair');
    final hair = PortraitHairParams(
      exposure: numIn(hr, 'exposure', 0.0, -0.45, 0.45),
      highlight: numIn(hr, 'highlight', 0.0, -0.40, 0.50),
      smooth: numIn(hr, 'smooth', 0.0, 0.0, 0.65),
    );

    final cl = sec('clothes');
    final clothes = PortraitClothesParams(
      smooth: numIn(cl, 'smooth', 0.0, 0.0, 0.65),
      brightness: numIn(cl, 'brightness', 0.0, -0.45, 0.45),
    );

    final rl = sec('relight');
    final relight = PortraitRelightParams(
      exposureEv: numIn(rl, 'exposureEv', 0.0, -0.80, 1.00),
      warmth: numIn(rl, 'warmth', 0.0, -0.45, 0.45),
      offsetX: numIn(rl, 'offsetX', 0.0, -0.60, 0.60),
      offsetY: numIn(rl, 'offsetY', 0.0, -0.60, 0.60),
      radius: numIn(rl, 'radius', 1.0, 0.55, 1.80),
      feather: numIn(rl, 'feather', 0.70, 0.25, 1.0),
    );

    final sh = sec('shape');
    final shape = includeShape
        ? PortraitShapeParams(
            slimFace: numIn(sh, 'slimFace', 0.0, -25.0, 35.0),
            jawline: numIn(sh, 'jawline', 0.0, -20.0, 35.0),
            headSize: numIn(sh, 'headSize', 0.0, -15.0, 25.0),
            faceSymmetry: numIn(sh, 'faceSymmetry', 0.0, 0.0, 55.0),
            eyeEnlarge: numIn(sh, 'eyeEnlarge', 0.0, -15.0, 25.0),
            eyeHeight: numIn(sh, 'eyeHeight', 0.0, -15.0, 20.0),
            eyeTilt: numIn(sh, 'eyeTilt', 0.0, -15.0, 15.0),
            noseSlim: numIn(sh, 'noseSlim', 0.0, -20.0, 25.0),
            noseBridge: numIn(sh, 'noseBridge', 0.0, -15.0, 25.0),
            noseLength: numIn(sh, 'noseLength', 0.0, -15.0, 15.0),
            mouthSmile: numIn(sh, 'mouthSmile', 0.0, -15.0, 20.0),
            mouthWidth: numIn(sh, 'mouthWidth', 0.0, -15.0, 15.0),
            mouthThickness: numIn(sh, 'mouthThickness', 0.0, -15.0, 15.0),
            waistSlim: numIn(sh, 'waistSlim', 0.0, -15.0, 30.0),
            shoulderSlim: numIn(sh, 'shoulderSlim', 0.0, -15.0, 25.0),
            legLength: numIn(sh, 'legLength', 0.0, 0.0, 25.0),
          )
        : const PortraitShapeParams();

    return base.copyWith(
      tone: tone,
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
}

/// 完整的人像暗房 AI 深度诊断与 4 套修图方案结果。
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
你是顶级商业人像摄影精修总监与色彩管理专家。你将拿到一张照片及本地引擎检测摘要，请从专业审美与物理光学视角完成全维度分析，并输出 4 套可直接驱动 HaloLab 人像暗房引擎的精修方案 JSON。

【必须遵守的硬规则】
1. 只输出一个合法 JSON 对象，禁止 markdown 代码块与任何多余文字。
2. 先诚实判断 `hasPortrait`（画面中是否存在明确人物主体）。若无人物，将 `hasPortrait` 设为 `false`，所有方案只调整 `tone`（光影/色温/饱和度），不要盲目开启磨皮和五官液化！
3. 若有人物，分析必须综合考虑：人物性别气质、年龄感（如儿童/青年/熟龄/长者需要截然不同的纹理保留策略，男性与长者严禁过度磨皮与大眼瘦脸！）、面相骨相特点、姿势仪态与构图、服装材质与发型、光线方向与反差、背景杂乱度与环境氛围。
4. 必须输出正好 4 套方案（`plans` 数组长度=4）：
   - 第 1 套：`isBest: true`，为最贴合当前照片人物气质与场景的「AI 最佳专属方案」；
   - 第 2~4 套：`isBest: false`，为 3 套风格拉开区分度、日常极高频常用的方案（例如：自然原生质感 / 杂志高级精修 / 电影胶片氛围 / 日系清透空气感 等，结合人物气质动态命名）。
5. 所有数值严格遵守以下范围，追求“高级耐看、保留真实皮肤微纹理、绝不蜡像假脸、绝不鬼畜液化”：
   - tone: exposureEv [-1.0, 1.0], contrast [-0.35, 0.40], highlights [-0.45, 0.45], shadows [-0.45, 0.45], warmth [-0.40, 0.40], saturation [0.70, 1.35]
   - skin: smooth/faceSmooth/neckSmooth/bodySmooth/evenTone/blemish/oilControl [0.0, 0.70], texturePreserve [0.55, 0.95], protectMoles (bool)
   - eyes: amount/darkCircle/eyeBag/eyeWhite/redness [0.0, 0.65]
   - mouth: amount/teethWhiten [0.0, 0.60], lipColor/lipHue/lipSaturation [-0.25, 0.45]
   - backdrop: amount/uniformity/spotSuppress [0.0, 0.65], brightness [-0.45, 0.45]
   - dodgeBurn: amount [-0.35, 0.45], dodge/burn [0.0, 0.40]
   - hair: exposure [-0.35, 0.35], highlight [-0.30, 0.40], smooth [0.0, 0.55]
   - clothes: smooth [0.0, 0.55], brightness [-0.35, 0.35]
   - relight: exposureEv [-0.60, 0.85], warmth [-0.35, 0.35], offsetX/offsetY [-0.40, 0.40], radius [0.70, 1.60], feather [0.45, 0.95]
   - shape（范围 -100..100，自然克制建议 -15..30；男性/儿童/长者请保持 0 或极微调）: slimFace, eyeEnlarge, eyeHeight, eyeTilt, noseSlim, noseBridge, noseLength, mouthSmile, mouthWidth, mouthThickness

【输出 JSON 结构】
{
  "hasPortrait": true,
  "analysis": {
    "summary": "2-3句专业精修总评",
    "subjectProfile": "人物风格/性别气质/年龄感/面相特征",
    "poseAndFraming": "姿势仪态与构图评价",
    "lightingAndColor": "光线方向/影调反差/色温问题",
    "skinAndDetail": "肤质/瑕疵/黑眼圈/唇齿/发衣细节",
    "backgroundNote": "背景环境与干扰处理思路"
  },
  "plans": [
    {
      "id": "best",
      "name": "最佳方案名",
      "tagline": "一句话风格定位",
      "reason": "为什么最适合当前照片",
      "isBest": true,
      "params": {
        "tone": {"exposureEv": 0.0, "contrast": 0.0, "highlights": 0.0, "shadows": 0.0, "warmth": 0.0, "saturation": 1.0},
        "skin": {"smooth": 0.28, "evenTone": 0.20, "blemish": 0.22, "oilControl": 0.15, "texturePreserve": 0.78, "protectMoles": true},
        "eyes": {"amount": 0.18, "darkCircle": 0.25, "eyeBag": 0.15, "eyeWhite": 0.12, "redness": 0.10},
        "mouth": {"amount": 0.10, "teethWhiten": 0.15, "lipColor": 0.12, "lipHue": 0.0, "lipSaturation": 0.10},
        "backdrop": {"amount": 0.15, "brightness": 0.0, "uniformity": 0.15, "spotSuppress": 0.10},
        "dodgeBurn": {"amount": 0.12, "dodge": 0.08, "burn": 0.08},
        "hair": {"exposure": 0.0, "highlight": 0.10, "smooth": 0.15},
        "clothes": {"smooth": 0.15, "brightness": 0.0},
        "relight": {"exposureEv": 0.18, "warmth": 0.08, "offsetX": 0.0, "offsetY": -0.05, "radius": 1.1, "feather": 0.75},
        "shape": {"slimFace": 8, "jawline": 6, "faceSymmetry": 18, "eyeEnlarge": 5, "mouthSmile": 4}
      }
    },
    {"id": "variant_1", "name": "清透空气", "tagline": "微冷白通透光感", "reason": "轻盈通透", "isBest": false, "params": {"tone": {}, "skin": {}, "eyes": {}, "mouth": {}, "relight": {}, "shape": {}}},
    {"id": "variant_2", "name": "杂志精修", "tagline": "高级立体光影", "reason": "商业质感", "isBest": false, "params": {"tone": {}, "skin": {}, "eyes": {}, "mouth": {}, "dodgeBurn": {}, "relight": {}, "shape": {}}},
    {"id": "variant_3", "name": "暖调电影", "tagline": "柔暖氛围质感", "reason": "温润胶片感", "isBest": false, "params": {"tone": {}, "skin": {}, "eyes": {}, "mouth": {}, "backdrop": {}, "relight": {}, "shape": {}}}
  ]
}
⚠️ 务必在 plans 数组中严格输出 4 个完整的方案对象（每套都有真实完整的 params 数值），禁止只输出 1 套！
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
      ..writeln(toneSummary.toPromptLine('原图客观影调'))
      ..writeln('请结合图像画面视觉内容（判断性别气质/年龄感/面相/姿势/穿搭/光影/背景）给出深度诊断与 4 套高审美精修方案（第 1 套 isBest=true，其余 3 套常用进阶变体）。');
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
      temperature: 0.30,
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
      final p = m['params'] is Map ? Map<String, dynamic>.from(m['params'] as Map) : const <String, dynamic>{};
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
    // 强制保障永远输出严格 4 套差异化方案（防止部分视觉模型只输出 1~2 套）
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
      summary: (an['summary'] ?? '已完成画面综合光影与人物细节诊断。').toString(),
      subjectProfile: (an['subjectProfile'] ?? (hasPortrait ? '人像主体' : '非人像画面')).toString(),
      poseAndFraming: (an['poseAndFraming'] ?? '').toString(),
      lightingAndColor: (an['lightingAndColor'] ?? '').toString(),
      skinAndDetail: (an['skinAndDetail'] ?? '').toString(),
      backgroundNote: (an['backgroundNote'] ?? '').toString(),
      plans: normalizedPlans,
      providerTag: res.providerTag,
    );
  }

  /// 当视觉模型偷懒只返回 1~3 套方案时，基于第 1 套最佳诊断参数进行专业光学衍生，
  /// 严格保障界面始终呈现 4 套有清晰区分度且真实可用的精修方案。
  static List<PortraitAiPlan> ensureFourDistinctPlans(
    List<PortraitAiPlan> raw, {
    required bool hasPortrait,
  }) {
    final out = List<PortraitAiPlan>.from(raw);
    if (out.length >= 4) return out.sublist(0, 4);
    final base = out.first.params;

    Map<String, dynamic> cloneSec(String key) {
      final v = base[key];
      return v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};
    }

    double addVal(Map<String, dynamic> m, String key, double def, double delta, double lo, double hi) {
      final cur = (m[key] is num) ? (m[key] as num).toDouble() : def;
      return (cur + delta).clamp(lo, hi);
    }

    Map<String, dynamic> derive({
      double evDelta = 0,
      double contrastDelta = 0,
      double warmthDelta = 0,
      double satDelta = 0,
      double shadowDelta = 0,
      double highlightDelta = 0,
      double smoothDelta = 0,
      double dbDelta = 0,
      double relightEvDelta = 0,
      double backdropDelta = 0,
      double symDelta = 0,
    }) {
      final tone = cloneSec('tone');
      tone['exposureEv'] = addVal(tone, 'exposureEv', 0.0, evDelta, -0.9, 0.9);
      tone['contrast'] = addVal(tone, 'contrast', 0.0, contrastDelta, -0.35, 0.40);
      tone['warmth'] = addVal(tone, 'warmth', 0.0, warmthDelta, -0.38, 0.38);
      tone['saturation'] = addVal(tone, 'saturation', 1.0, satDelta, 0.72, 1.32);
      tone['shadows'] = addVal(tone, 'shadows', 0.0, shadowDelta, -0.40, 0.45);
      tone['highlights'] = addVal(tone, 'highlights', 0.0, highlightDelta, -0.45, 0.40);
      if (!hasPortrait) return {'tone': tone};

      final skin = cloneSec('skin');
      skin['smooth'] = addVal(skin, 'smooth', 0.22, smoothDelta, 0.0, 0.65);
      skin['texturePreserve'] = addVal(skin, 'texturePreserve', 0.78, -smoothDelta * 0.25, 0.55, 0.95);
      final eyes = cloneSec('eyes');
      final mouth = cloneSec('mouth');
      final db = cloneSec('dodgeBurn');
      db['amount'] = addVal(db, 'amount', 0.10, dbDelta, -0.25, 0.42);
      final relight = cloneSec('relight');
      relight['exposureEv'] = addVal(relight, 'exposureEv', 0.12, relightEvDelta, -0.4, 0.75);
      final backdrop = cloneSec('backdrop');
      backdrop['amount'] = addVal(backdrop, 'amount', 0.12, backdropDelta, 0.0, 0.60);
      final shape = cloneSec('shape');
      if (symDelta > 0) {
        shape['faceSymmetry'] = addVal(shape, 'faceSymmetry', 0.0, symDelta, 0.0, 40.0);
      }
      return {
        'tone': tone,
        'skin': skin,
        'eyes': eyes,
        'mouth': mouth,
        'dodgeBurn': db,
        'relight': relight,
        'backdrop': backdrop,
        'hair': cloneSec('hair'),
        'clothes': cloneSec('clothes'),
        'shape': shape,
      };
    }

    final fallbacks = hasPortrait
        ? <PortraitAiPlan>[
            PortraitAiPlan(
              id: 'derived_airy',
              name: '清透空气感',
              tagline: '微提亮·淡冷调·保留通透肤质',
              reason: '柔和提亮暗部与面部补光，微降温去黄气，适合日常清爽人像。',
              isBest: false,
              params: derive(evDelta: 0.22, contrastDelta: -0.10, warmthDelta: -0.12, satDelta: -0.06, shadowDelta: 0.20, relightEvDelta: 0.18),
            ),
            PortraitAiPlan(
              id: 'derived_editorial',
              name: '杂志高级精修',
              tagline: '立体光影·净肤去杂·轮廓微整',
              reason: '强化中性灰立体塑形与背景净化，兼顾皮肤细腻与商业通透感。',
              isBest: false,
              params: derive(evDelta: 0.08, contrastDelta: 0.14, satDelta: -0.04, smoothDelta: 0.14, dbDelta: 0.16, backdropDelta: 0.22, symDelta: 15),
            ),
            PortraitAiPlan(
              id: 'derived_warm_film',
              name: '温润电影感',
              tagline: '暖调氛围·柔和高光·克制耐看',
              reason: '轻压高光并注入微暖胶片色调，突出居家/环境人文故事氛围。',
              isBest: false,
              params: derive(evDelta: -0.05, contrastDelta: 0.08, warmthDelta: 0.16, satDelta: 0.06, highlightDelta: -0.22, shadowDelta: 0.10),
            ),
          ]
        : <PortraitAiPlan>[
            PortraitAiPlan(
              id: 'derived_bright',
              name: '通透明亮',
              tagline: '提亮暗部·清爽层次',
              reason: '拉开暗部细节并增强整体通透感。',
              isBest: false,
              params: derive(evDelta: 0.25, shadowDelta: 0.22, highlightDelta: -0.12),
            ),
            PortraitAiPlan(
              id: 'derived_contrast',
              name: '高级电影反差',
              tagline: '深沉影调·克制饱和',
              reason: '强化明暗反差与冷峻色调。',
              isBest: false,
              params: derive(contrastDelta: 0.20, warmthDelta: -0.10, satDelta: -0.08),
            ),
            PortraitAiPlan(
              id: 'derived_warm',
              name: '暖阳胶片',
              tagline: '温暖柔和·怀旧氛围',
              reason: '增添温润暖调与柔和过渡。',
              isBest: false,
              params: derive(warmthDelta: 0.18, satDelta: 0.08, highlightDelta: -0.18),
            ),
          ];

    final existingNames = out.map((e) => e.name).toSet();
    for (final fb in fallbacks) {
      if (out.length >= 4) break;
      if (!existingNames.contains(fb.name)) {
        out.add(fb);
        existingNames.add(fb.name);
      }
    }
    return out;
  }
}
