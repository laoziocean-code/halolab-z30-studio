import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'ai_color_recipe.dart';
import 'android_platform.dart';

/// Built-in OpenAI-compatible Vision LLM provider presets (with verified free-tier signup links).
class AiProviderPreset {
  const AiProviderPreset({
    required this.id,
    required this.label,
    required this.badge,
    required this.baseUrl,
    required this.defaultModel,
    required this.signupUrl,
    required this.supportsVision,
    required this.note,
  });

  final String id;
  final String label;
  final String badge;
  final String baseUrl;
  final String defaultModel;
  final String signupUrl;
  final bool supportsVision;
  final String note;
}

const List<AiProviderPreset> kAiProviderPresets = [
  AiProviderPreset(
    id: 'zhipu',
    label: '智谱开放平台',
    badge: '首推 · 免费识图',
    baseUrl: 'https://open.bigmodel.cn/api/paas/v4',
    defaultModel: 'glm-4.6v-flash',
    signupUrl: 'https://open.bigmodel.cn',
    supportsVision: true,
    note: '注册并完成个人实名认证后，在控制台「API Keys」新建 Key；glm-4.6v-flash 为智谱新一代免费视觉理解模型。',
  ),
  AiProviderPreset(
    id: 'siliconflow',
    label: '硅基流动 SiliconFlow',
    badge: '国内直连',
    baseUrl: 'https://api.siliconflow.cn/v1',
    defaultModel: 'Qwen/Qwen2.5-VL-7B-Instruct',
    signupUrl: 'https://cloud.siliconflow.cn/',
    supportsVision: true,
    note: '登录后左侧「API 密钥」新建 sk- Key，支持 Qwen2.5-VL 系列视觉模型（OpenAI 兼容）。',
  ),
  AiProviderPreset(
    id: 'mimo',
    label: '小米 MiMo',
    badge: '兼容 OpenAI',
    baseUrl: 'https://api.xiaomimimo.com/v1',
    defaultModel: 'mimo-vl-7b-rl',
    signupUrl: 'https://platform.xiaomimimo.com',
    supportsVision: true,
    note: '注册后可在控制台申请 API Key（活动期间可关注 100t.xiaomimimo.com 免费额度）。',
  ),
  AiProviderPreset(
    id: 'openai',
    label: 'OpenAI GPT',
    badge: '旗舰视觉',
    baseUrl: 'https://api.openai.com/v1',
    defaultModel: 'gpt-4o-mini',
    signupUrl: 'https://platform.openai.com/api-keys',
    supportsVision: true,
    note: '支持 gpt-4o / gpt-4o-mini，需海外网络或兼容代理端点。',
  ),
  AiProviderPreset(
    id: 'gemini',
    label: 'Google Gemini',
    badge: '高性价比',
    baseUrl: 'https://generativelanguage.googleapis.com/v1beta/openai',
    defaultModel: 'gemini-2.0-flash',
    signupUrl: 'https://aistudio.google.com/apikey',
    supportsVision: true,
    note: '使用 Google AI Studio OpenAI 兼容端点，支持视觉识图与快速 JSON 输出。',
  ),
  AiProviderPreset(
    id: 'anthropic',
    label: 'Anthropic Claude',
    badge: '专业点评',
    baseUrl: 'https://api.anthropic.com/v1',
    defaultModel: 'claude-3-5-sonnet-latest',
    signupUrl: 'https://console.anthropic.com/',
    supportsVision: true,
    note: '暗房筛图原生兼容 /v1/messages 协议；仿色功能建议选 OpenAI 兼容厂商。',
  ),
  AiProviderPreset(
    id: 'custom',
    label: '自定义 OpenAI 兼容',
    badge: '本地/中转',
    baseUrl: '',
    defaultModel: '',
    signupUrl: '',
    supportsVision: true,
    note: '可填任意兼容 /chat/completions 的端点（含 Ollama / LM Studio 本地多模态模型）。',
  ),
];

/// Local persisted AI LLM configuration (API keys stay strictly on this device).
class AiColorConfig {
  AiColorConfig({
    this.providerId = 'zhipu',
    this.baseUrl = 'https://open.bigmodel.cn/api/paas/v4',
    this.model = 'glm-4.6v-flash',
    this.apiKey = '',
    this.supportsVision = true,
  });

  String providerId;
  String baseUrl;
  String model;
  String apiKey;
  bool supportsVision;

  AiProviderPreset get preset =>
      kAiProviderPresets.firstWhere((p) => p.id == providerId, orElse: () => kAiProviderPresets.first);

  bool get isConfigured => baseUrl.trim().isNotEmpty && model.trim().isNotEmpty && apiKey.trim().isNotEmpty;

  Map<String, dynamic> toJson() => {
        'providerId': providerId,
        'baseUrl': baseUrl.trim(),
        'model': model.trim(),
        'apiKey': apiKey.trim(),
        'supportsVision': supportsVision,
      };

  factory AiColorConfig.fromJson(Map<String, dynamic> j) {
    final pid = (j['providerId'] as String?) ?? 'zhipu';
    var model = (j['model'] as String?)?.trim() ?? 'glm-4.6v-flash';
    // Auto-migrate legacy free-tier Zhipu default to glm-4.6v-flash.
    if (pid == 'zhipu' && (model.isEmpty || model == 'glm-4v-flash')) {
      model = 'glm-4.6v-flash';
    }
    return AiColorConfig(
      providerId: pid,
      baseUrl: (j['baseUrl'] as String?) ?? 'https://open.bigmodel.cn/api/paas/v4',
      model: model,
      apiKey: (j['apiKey'] as String?) ?? '',
      supportsVision: (j['supportsVision'] as bool?) ?? true,
    );
  }
}

/// Compact objective tonal summary sent alongside reference thumbnail (reduces LLM hallucination).
class ImageToneSummary {
  const ImageToneSummary({
    required this.blackPoint,
    required this.highlightPoint,
    required this.midGray,
    required this.spread,
    required this.meanSat,
    required this.warmBias,
    required this.tintBias,
    required this.shadowRgb,
    required this.highlightRgb,
    required this.hist16,
  });

  final int blackPoint;
  final int highlightPoint;
  final int midGray;
  final double spread;
  final double meanSat;
  final double warmBias;
  final double tintBias;
  final String shadowRgb;
  final String highlightRgb;
  final List<int> hist16;

  String toPromptLine(String label) =>
      '[$label] black=$blackPoint high=$highlightPoint mid=$midGray '
      'spread=${spread.toStringAsFixed(2)} sat=${meanSat.toStringAsFixed(2)} '
      'warm=${warmBias.toStringAsFixed(2)} tint=${tintBias.toStringAsFixed(2)} '
      'shAvg=$shadowRgb hiAvg=$highlightRgb hist=${hist16.join(",")}';

  static ImageToneSummary fromRgba(Uint8List rgba, int w, int h) {
    final totalPx = w * h;
    if (totalPx == 0 || rgba.length < totalPx * 4) {
      return const ImageToneSummary(
        blackPoint: 0,
        highlightPoint: 255,
        midGray: 128,
        spread: 1,
        meanSat: 0,
        warmBias: 0,
        tintBias: 0,
        shadowRgb: '0,0,0',
        highlightRgb: '255,255,255',
        hist16: [6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6],
      );
    }
    final step = math.max(1, math.sqrt(totalPx / 20000.0).ceil());
    final hist = List<int>.filled(256, 0);
    var total = 0;
    var sumSat = 0.0;
    var sumR = 0.0, sumG = 0.0, sumB = 0.0;
    var shR = 0.0, shG = 0.0, shB = 0.0, shN = 0;
    var hiR = 0.0, hiG = 0.0, hiB = 0.0, hiN = 0;

    for (var y = 0; y < h; y += step) {
      final row = y * w * 4;
      for (var x = 0; x < w; x += step) {
        final i = row + x * 4;
        final r = rgba[i];
        final g = rgba[i + 1];
        final b = rgba[i + 2];
        final luma = (0.2126 * r + 0.7152 * g + 0.0722 * b).round().clamp(0, 255);
        hist[luma]++;
        total++;
        sumR += r;
        sumG += g;
        sumB += b;
        final mx = math.max(r, math.max(g, b));
        final mn = math.min(r, math.min(g, b));
        sumSat += mx == 0 ? 0.0 : (mx - mn) / mx;
        if (luma < 76) {
          shR += r;
          shG += g;
          shB += b;
          shN++;
        } else if (luma > 184) {
          hiR += r;
          hiG += g;
          hiB += b;
          hiN++;
        }
      }
    }

    int pct(double p) {
      final target = (total * p).round();
      var acc = 0;
      for (var i = 0; i < 256; i++) {
        acc += hist[i];
        if (acc >= target) return i;
      }
      return 255;
    }

    final mr = sumR / total;
    final mg = sumG / total;
    final mb = sumB / total;
    final buckets = List<int>.filled(16, 0);
    for (var i = 0; i < 256; i++) {
      buckets[i ~/ 16] += hist[i];
    }
    final maxB = buckets.reduce(math.max).clamp(1, 1 << 30);

    String fmtAvg(double r, double g, double b, int n) {
      if (n == 0) return '0,0,0';
      return '${(r / n).round()},${(g / n).round()},${(b / n).round()}';
    }

    return ImageToneSummary(
      blackPoint: pct(0.01),
      highlightPoint: pct(0.99),
      midGray: pct(0.50),
      spread: ((pct(0.95) - pct(0.05)) / 255.0).clamp(0.0, 1.0),
      meanSat: (sumSat / total).clamp(0.0, 1.0),
      warmBias: ((mr - mb) / 255.0).clamp(-1.0, 1.0),
      tintBias: ((0.5 * (mr + mb) - mg) / 255.0).clamp(-1.0, 1.0),
      shadowRgb: fmtAvg(shR, shG, shB, shN),
      highlightRgb: fmtAvg(hiR, hiG, hiB, hiN),
      hist16: [for (final b in buckets) (b * 100 / maxB).round()],
    );
  }
}

class AiColorService {
  static String get _storageDir {
    if (Platform.isAndroid) {
      return AndroidPlatformBridge.cachedAppFilesDir ?? Directory.systemTemp.path;
    }
    final appData = Platform.environment['APPDATA'] ?? Platform.environment['HOME'] ?? '.';
    return '$appData${Platform.pathSeparator}HaloLabZ30Studio';
  }

  static File get _configFile => File('$_storageDir${Platform.pathSeparator}ai_color_config.json');
  static File get _recipesFile => File('$_storageDir${Platform.pathSeparator}ai_my_recipes.json');

  static AiColorConfig loadConfig() {
    try {
      final f = _configFile;
      if (!f.existsSync()) return AiColorConfig();
      return AiColorConfig.fromJson(jsonDecode(f.readAsStringSync()) as Map<String, dynamic>);
    } catch (_) {
      return AiColorConfig();
    }
  }

  static void saveConfig(AiColorConfig cfg) {
    try {
      final f = _configFile;
      f.parent.createSync(recursive: true);
      f.writeAsStringSync(jsonEncode(cfg.toJson()));
    } catch (_) {}
  }

  static List<AiColorRecipe> loadMyRecipes() {
    try {
      final f = _recipesFile;
      if (!f.existsSync()) return [];
      final raw = jsonDecode(f.readAsStringSync()) as List<dynamic>;
      return raw
          .whereType<Map<String, dynamic>>()
          .map(AiColorRecipe.fromJson)
          .toList()
        ..sort((a, b) => b.updatedAtMs.compareTo(a.updatedAtMs));
    } catch (_) {
      return [];
    }
  }

  static void saveMyRecipes(List<AiColorRecipe> list) {
    try {
      final f = _recipesFile;
      f.parent.createSync(recursive: true);
      f.writeAsStringSync(jsonEncode(list.map((r) => r.toJson()).toList()));
    } catch (_) {}
  }

  /// Downscales encoded image bytes into a compact base64 PNG (`maxEdge=320`) for Vision LLM APIs.
  static Future<String> encodeCompactPngBase64(Uint8List encodedBytes, {int maxEdge = 320}) async {
    final probe = await ui.instantiateImageCodec(encodedBytes);
    final first = await probe.getNextFrame();
    final w = first.image.width;
    final h = first.image.height;
    first.image.dispose();

    final longEdge = math.max(w, h);
    ui.Codec codec;
    if (longEdge > maxEdge) {
      if (w >= h) {
        codec = await ui.instantiateImageCodec(encodedBytes, targetWidth: maxEdge);
      } else {
        codec = await ui.instantiateImageCodec(encodedBytes, targetHeight: maxEdge);
      }
    } else {
      codec = await ui.instantiateImageCodec(encodedBytes);
    }
    final frame = await codec.getNextFrame();
    final bd = await frame.image.toByteData(format: ui.ImageByteFormat.png);
    frame.image.dispose();
    if (bd == null) throw StateError('参考图编码失败');
    return base64Encode(bd.buffer.asUint8List());
  }

  /// Opens a URL in the host OS default browser (zero plugin dependency).
  static Future<bool> openExternalUrl(String url) async {
    if (url.trim().isEmpty) return false;
    try {
      if (Platform.isAndroid) {
        return await AndroidPlatformBridge.openUrl(url);
      }
      if (Platform.isWindows) {
        await Process.start('cmd', ['/c', 'start', '', url], runInShell: false);
        return true;
      }
      if (Platform.isMacOS) {
        await Process.start('open', [url]);
        return true;
      }
      if (Platform.isLinux) {
        await Process.start('xdg-open', [url]);
        return true;
      }
      return false;
    } catch (_) {
      return false;
    }
  }

  static const String systemPrompt = '''
你是尼康 Z30（HaloLab Direct-ISP 扩展固件）的资深电影调色与色彩逆向工程师。
你的任务：分析参考图（及可选的 Z30 原图），输出一套能直接编译为 Z30 Direct-ISP（MP01 + HS01 32扇区HSL + RG01 3x65 RGB曲线）的结构化调色配方 JSON。

【输出要求】
只输出一个合法 JSON 对象，不要 markdown 代码块，不要任何多余文字：
{
  "preset_name": "2个英文词描绘画面影调(仅ASCII,<=16字符,如Sunset Beach/Teal Night/Soft Film,严禁中文,严禁AI/zhipu/GLM/recipe等词)",
  "style_analysis": "一句话中文影调分析(<=45字)",
  "recommended_scenes": ["最适合场景1(<=6字)", "场景2", "场景3"],
  "shooting_tips": "一句话拍摄建议/曝光提示(<=32字)",
  "exposure": 0.0,
  "contrast": 0.0,
  "saturation": 0.0,
  "temperature": 0.0,
  "tint": 0.0,
  "curves": {
    "master": [{"x":0,"y":0.06},{"x":0.25,"y":0.22},{"x":0.5,"y":0.50},{"x":0.75,"y":0.78},{"x":1,"y":0.95}],
    "r": [{"x":0,"y":0},{"x":0.5,"y":0.5},{"x":1,"y":1}],
    "g": [{"x":0,"y":0},{"x":0.5,"y":0.5},{"x":1,"y":1}],
    "b": [{"x":0,"y":0},{"x":0.5,"y":0.5},{"x":1,"y":1}]
  },
  "hsl": {
    "hue": [0,0,0,0,0,0,0,0],
    "sat": [0,0,0,0,0,0,0,0],
    "lum": [0,0,0,0,0,0,0,0]
  },
  "grading": {
    "shadows": {"hue": 205, "sat": 0.25, "lum": -0.05},
    "midtones": {"hue": 0, "sat": 0.0, "lum": 0.0},
    "highlights": {"hue": 38, "sat": 0.20, "lum": 0.02},
    "balance": 0.0
  }
}

【数值边界，严格遵守】
- exposure 范围 [-0.50, 0.50]（日常建议 [-0.30, 0.30]，避免过曝发白）；contrast / saturation / temperature / tint 范围 [-0.65, 0.65]。
- 每条曲线至少 3 个点，x 严格递增 [0..1]，y 单调不减 [0..1]（严禁使用 0..100 或 0..255）。
- master 主曲线黑点 y(0) 必须在 [0.0, 0.10]（禁止抬高黑位起大雾），白点 y(1) 必须在 [0.90, 1.0]，各点偏离 y=x 不超过 ±0.18。
- r/g/b 曲线仅作轻微色偏，若无明显通道偏移请保持恒等 [{"x":0,"y":0},{"x":0.5,"y":0.5},{"x":1,"y":1}]；黑点 y(0) ≤ 0.06，白点 y(1) ≥ 0.92，偏离 y=x 不超过 ±0.10。
- hsl 数组顺序固定 8 色相：[红, 橙, 黄, 绿, 青, 蓝, 紫, 品]，范围 [-1.0, 1.0]（常用 [-0.45, 0.45]）。
- grading.shadows/midtones/highlights 的 hue 为 0~360 度（如青蓝 195~215、暖金 30~48、胶片绿 120~150），sat 为 [0..1]，lum 为 [-1..1]。
''';

  /// Calls any OpenAI-compatible `/chat/completions` Vision endpoint and parses an [AiColorRecipe].
  static Future<AiColorRecipe> analyzeWithVisionLlm({
    required AiColorConfig config,
    required Uint8List refImageBytes,
    required ImageToneSummary refSummary,
    Uint8List? srcImageBytes,
    ImageToneSummary? srcSummary,
    String userHint = '',
  }) async {
    if (!config.isConfigured) {
      throw StateError('请先填写 API Key、接口地址和模型名称（或直接使用「纯本地秒出」）。');
    }
    final endpoint = _normalizeChatUrl(config.baseUrl);
    final userParts = <Map<String, dynamic>>[];

    final textBuf = StringBuffer()
      ..writeln('以下是本地算法提取的客观影调统计，可直接采信：')
      ..writeln(refSummary.toPromptLine('参考图'));
    if (srcSummary != null) {
      textBuf
        ..writeln(srcSummary.toPromptLine('当前预览图(Z30底图)'))
        ..writeln('任务：请给出把「当前预览图」调成接近「参考图」影调与色彩氛围的增量配方。');
    } else {
      textBuf.writeln('任务：请根据「参考图」反推一套可直接复刻该风格氛围的配方。');
    }
    if (!config.supportsVision) {
      textBuf.writeln('（当前模型为纯文本模式，请依据上述统计值精准反推。）');
    }
    if (userHint.trim().isNotEmpty) {
      textBuf.writeln('用户补充要求：${userHint.trim()}');
    }
    textBuf.writeln('请严格输出 JSON 对象。');
    userParts.add({'type': 'text', 'text': textBuf.toString()});

    if (config.supportsVision) {
      final refB64 = await encodeCompactPngBase64(refImageBytes, maxEdge: 320);
      userParts.add({
        'type': 'image_url',
        'image_url': {'url': 'data:image/png;base64,$refB64'},
      });
      if (srcImageBytes != null) {
        final srcB64 = await encodeCompactPngBase64(srcImageBytes, maxEdge: 280);
        userParts.add({
          'type': 'image_url',
          'image_url': {'url': 'data:image/png;base64,$srcB64'},
        });
      }
    }

    final modelName = config.model.trim();
    final lowerModel = modelName.toLowerCase();
    final payload = <String, dynamic>{
      'model': modelName,
      'temperature': 0.35,
      'max_tokens': 2048,
      'messages': [
        {'role': 'system', 'content': systemPrompt},
        {'role': 'user', 'content': config.supportsVision ? userParts : textBuf.toString()},
      ],
    };
    // GLM-4.6V / 4.5V support disabling CoT thinking for fast, direct JSON output.
    if (lowerModel.contains('glm-4.6') || lowerModel.contains('glm-4.5')) {
      payload['thinking'] = {'type': 'disabled'};
    }

    try {
      final resp = await AndroidPlatformBridge.smartExternalHttp(
        url: endpoint,
        method: 'POST',
        headers: {
          HttpHeaders.contentTypeHeader: 'application/json; charset=utf-8',
          HttpHeaders.authorizationHeader: 'Bearer ${config.apiKey.trim()}',
        },
        body: jsonEncode(payload),
        connectTimeout: const Duration(seconds: 20),
        readTimeout: const Duration(seconds: 65),
      );
      final body = resp.body;
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        final snippet = body.length > 220 ? '${body.substring(0, 220)}…' : body;
        throw StateError('接口返回 ${resp.statusCode}：$snippet');
      }
      final root = jsonDecode(body) as Map<String, dynamic>;
      final choices = root['choices'];
      if (choices is! List || choices.isEmpty) {
        throw StateError('模型未返回有效结果');
      }
      final msg = choices.first['message'];
      final content = msg is Map ? msg['content'] : null;
      final text = content is String ? content : jsonEncode(content ?? '');
      final recipe = AiColorRecipe.fromLlmJson(text, fallbackName: '');
      final routeTag = resp.via == 'cellular' ? ' · 流量' : '';
      recipe.source = '${config.preset.label} · ${config.model.trim()}$routeTag';
      return recipe;
    } on SocketException catch (e) {
      final hint = Platform.isAndroid ? '（若手机正连着相机 Wi-Fi 热点，请确认已开启移动数据或暂时断开相机 Wi-Fi）' : '';
      throw StateError('网络不可达：${e.message}$hint');
    }
  }

  static String _normalizeChatUrl(String raw) {
    var s = raw.trim();
    while (s.endsWith('/')) {
      s = s.substring(0, s.length - 1);
    }
    if (s.endsWith('/chat/completions')) return s;
    return '$s/chat/completions';
  }
}
