import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'ai_color_recipe.dart';
import 'android_platform.dart';
import 'native_core.dart';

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
    this.freeQuotaNote = '',
    this.keyFormatHint = '粘贴完整 API Key',
    this.guideSteps = const [],
  });

  final String id;
  final String label;
  final String badge;
  final String baseUrl;
  final String defaultModel;
  final String signupUrl;
  final bool supportsVision;
  final String note;
  final String freeQuotaNote;
  final String keyFormatHint;
  final List<String> guideSteps;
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
    freeQuotaNote: '国内直连免代理；glm-4.6v-flash 为官方免费多模态视觉模型，适合人像诊断、姿势提线与色彩逆向。',
    keyFormatHint: '形如 1234abcd.xxxxxxxx（含中间小数点）',
    guideSteps: [
      '点击下方按钮打开智谱开放平台（open.bigmodel.cn），使用手机号注册并登录。',
      '进入控制台完成个人实名认证（实名后即可解锁免费视觉模型调用额度）。',
      '在左侧或右上角打开「API Keys」，点击「添加新的 API Key」，备注如 HaloLab。',
      '复制完整 Key（包含中间小数点的整串字符）粘贴到左侧「API Key」框。',
      '模型保持默认 glm-4.6v-flash，点「一键测试连通性」，通过后保存即可全局生效。',
    ],
    note: 'glm-4.6v-flash 支持快速关闭思维链输出严格 JSON，速度与准确度均衡。',
  ),
  AiProviderPreset(
    id: 'siliconflow',
    label: '硅基流动 SiliconFlow',
    badge: '国内直连',
    baseUrl: 'https://api.siliconflow.cn/v1',
    defaultModel: 'Qwen/Qwen2.5-VL-7B-Instruct',
    signupUrl: 'https://cloud.siliconflow.cn/',
    supportsVision: true,
    freeQuotaNote: '国内直连稳定；新用户通常赠送免费代金券，支持 Qwen2.5-VL 7B/32B/72B 全系列视觉模型。',
    keyFormatHint: '以 sk- 开头的完整密钥',
    guideSteps: [
      '打开硅基流动控制台（cloud.siliconflow.cn），手机号登录并按提示完成实名认证。',
      '在左侧导航栏点击「API 密钥」，点击「新建 API 密钥」，填写描述后确认。',
      '复制以 sk- 开头的密钥，粘贴到左侧「API Key」输入框。',
      '推荐模型 Qwen/Qwen2.5-VL-7B-Instruct（性价比高）或 Qwen/Qwen2.5-VL-72B-Instruct（高精专业）。',
      '点击「一键测试连通性」验证通过后保存。',
    ],
    note: '标准 OpenAI 兼容协议，支持全部工作台的视觉识图能力。',
  ),
  AiProviderPreset(
    id: 'mimo',
    label: '小米 MiMo',
    badge: '兼容 OpenAI',
    baseUrl: 'https://api.xiaomimimo.com/v1',
    defaultModel: 'mimo-vl-7b-rl',
    signupUrl: 'https://platform.xiaomimimo.com',
    supportsVision: true,
    freeQuotaNote: '国内直连，兼容 OpenAI 协议，活动期间有大额免费 Token 额度。',
    keyFormatHint: '粘贴平台生成的 API Key',
    guideSteps: [
      '打开小米 MiMo 开放平台（platform.xiaomimimo.com），用小米账号登录。',
      '进入控制台「API Key 管理」，创建新的密钥并复制。',
      '粘贴到左侧「API Key」框，模型使用 mimo-vl-7b-rl。',
      '点击「一键测试连通性」确认返回成功即可保存。',
    ],
    note: '可关注官方活动页领取开发者免费额度。',
  ),
  AiProviderPreset(
    id: 'openai',
    label: 'OpenAI GPT',
    badge: '旗舰视觉',
    baseUrl: 'https://api.openai.com/v1',
    defaultModel: 'gpt-4o-mini',
    signupUrl: 'https://platform.openai.com/api-keys',
    supportsVision: true,
    freeQuotaNote: '需绑定海外支付并充值余额；gpt-4o-mini 性价比高，gpt-4o 构图与修图审美极佳。',
    keyFormatHint: '以 sk-proj- 或 sk- 开头的密钥',
    guideSteps: [
      '确保网络可访问 OpenAI API（或使用兼容中转 Base URL）。',
      '打开 platform.openai.com/api-keys，登录并确保 Billing 账户有可用余额。',
      '点击「Create new secret key」，生成后立即复制（关闭弹窗后无法再次查看）。',
      '粘贴到左侧，日常推荐 gpt-4o-mini，极致人像/色彩分析可改填 gpt-4o。',
      '点击「一键测试连通性」验证通过后保存。',
    ],
    note: '若使用中转站，只需把 Base URL 改为中转站提供的 /v1 地址即可。',
  ),
  AiProviderPreset(
    id: 'gemini',
    label: 'Google Gemini',
    badge: '高性价比',
    baseUrl: 'https://generativelanguage.googleapis.com/v1beta/openai',
    defaultModel: 'gemini-2.0-flash',
    signupUrl: 'https://aistudio.google.com/apikey',
    supportsVision: true,
    freeQuotaNote: 'Google AI Studio 提供较高免费每日调用额度，视觉理解与多方案 JSON 输出速度极快。',
    keyFormatHint: '以 AIza 开头的 Google AI Studio Key',
    guideSteps: [
      '在可访问 Google 的网络环境下打开 aistudio.google.com/apikey。',
      '使用 Google 账号登录，点击「Create API key」并选择或新建项目。',
      '复制以 AIza 开头的 Key 粘贴到左侧输入框。',
      '保持 Base URL 为 OpenAI 兼容端点，模型推荐 gemini-2.0-flash 或 gemini-2.5-flash。',
      '点击「一键测试连通性」确认连通后保存。',
    ],
    note: '通过 Google 官方 OpenAI 兼容端点直连，所有视觉工作台通用。',
  ),
  AiProviderPreset(
    id: 'anthropic',
    label: 'Anthropic Claude',
    badge: '专业点评',
    baseUrl: 'https://api.anthropic.com/v1',
    defaultModel: 'claude-3-5-sonnet-latest',
    signupUrl: 'https://console.anthropic.com/',
    supportsVision: true,
    freeQuotaNote: '需海外账户充值；摄影点评与人像美学文字极其细腻，现已原生支持全部视觉工作台。',
    keyFormatHint: '以 sk-ant- 开头的密钥',
    guideSteps: [
      '打开 console.anthropic.com 并登录账户，在 Billing 页面充值额度。',
      '进入「API Keys」，点击「Create Key」新建密钥并复制（sk-ant-...）。',
      '粘贴到左侧「API Key」框，模型推荐 claude-3-5-sonnet-latest。',
      '程序会自动走原生 /v1/messages 协议调用，点击「一键测试连通性」验证后保存。',
    ],
    note: '现已全面适配暗房筛图、人像诊断、姿势框提线与色彩逆向。',
  ),
  AiProviderPreset(
    id: 'custom',
    label: '自定义 OpenAI 兼容',
    badge: '本地/中转',
    baseUrl: '',
    defaultModel: '',
    signupUrl: '',
    supportsVision: true,
    freeQuotaNote: '支持任意兼容 /chat/completions 的中转站，或本机 Ollama / LM Studio 完全免费离线多模态模型。',
    keyFormatHint: '中转 Key，本地 Ollama 可任填 ollama',
    guideSteps: [
      '【第三方中转】向中转服务商获取接口地址（通常以 /v1 结尾）、模型 ID 与 sk- 密钥填入左侧。',
      '【本地 Ollama 完全离线】安装 Ollama 后在终端运行：ollama run qwen2.5vl:7b。',
      'Base URL 填 http://127.0.0.1:11434/v1，模型填 qwen2.5vl:7b，API Key 填 ollama。',
      '点击「一键测试连通性」，返回正常即可全离线使用所有 AI 摄影助手。',
    ],
    note: '本地部署不产生任何网络外发与费用，适合极度看重原片隐私的摄影师。',
  ),
];

/// Local persisted AI LLM configuration (API keys stay strictly on this device).
class AiColorConfig {
  AiColorConfig({
    this.enabled = true,
    this.providerId = 'zhipu',
    this.baseUrl = 'https://open.bigmodel.cn/api/paas/v4',
    this.model = 'glm-4.6v-flash',
    this.apiKey = '',
    this.supportsVision = true,
  });

  bool enabled;
  String providerId;
  String baseUrl;
  String model;
  String apiKey;
  bool supportsVision;

  AiProviderPreset get preset =>
      kAiProviderPresets.firstWhere((p) => p.id == providerId, orElse: () => kAiProviderPresets.first);

  bool get isConfigured => baseUrl.trim().isNotEmpty && model.trim().isNotEmpty && apiKey.trim().isNotEmpty;

  /// True only when both master kill-switch is ON and credentials are filled.
  bool get isActive => enabled && isConfigured;

  String get statusLabel {
    if (!enabled) return 'AI 已关闭';
    if (!isConfigured) return '待配置 Key';
    return 'AI · ${preset.label}';
  }

  AiColorConfig copyWith({
    bool? enabled,
    String? providerId,
    String? baseUrl,
    String? model,
    String? apiKey,
    bool? supportsVision,
  }) =>
      AiColorConfig(
        enabled: enabled ?? this.enabled,
        providerId: providerId ?? this.providerId,
        baseUrl: baseUrl ?? this.baseUrl,
        model: model ?? this.model,
        apiKey: apiKey ?? this.apiKey,
        supportsVision: supportsVision ?? this.supportsVision,
      );

  Map<String, dynamic> toJson() => {
        'enabled': enabled,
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
      enabled: (j['enabled'] as bool?) ?? true,
      providerId: pid,
      baseUrl: (j['baseUrl'] as String?) ?? 'https://open.bigmodel.cn/api/paas/v4',
      model: model,
      apiKey: (j['apiKey'] as String?) ?? '',
      supportsVision: (j['supportsVision'] as bool?) ?? true,
    );
  }
}

/// High-precision objective colorimetry summary sent alongside reference thumbnail
/// (8-band HSL distribution, 3-zone hue cast, skin-tone share, 5-point quantiles & RGB scopes).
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
    this.lumaQuantiles = const [0, 64, 128, 192, 255],
    this.hslBandSat = const [0, 0, 0, 0, 0, 0, 0, 0],
    this.hslBandSharePct = const [0, 0, 0, 0, 0, 0, 0, 0],
    this.shadowHueDeg = 0,
    this.midHueDeg = 0,
    this.highlightHueDeg = 0,
    this.skinSharePct = 0,
    this.skinHueDeg = 24,
    this.skinSat = 0,
    this.rHist32 = const [],
    this.gHist32 = const [],
    this.bHist32 = const [],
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
  final List<int> lumaQuantiles;
  final List<double> hslBandSat;
  final List<double> hslBandSharePct;
  final int shadowHueDeg;
  final int midHueDeg;
  final int highlightHueDeg;
  final double skinSharePct;
  final int skinHueDeg;
  final double skinSat;
  final List<int> rHist32;
  final List<int> gHist32;
  final List<int> bHist32;

  String toPromptLine(String label) {
    const names = ['R', 'O', 'Y', 'G', 'C', 'B', 'P', 'M'];
    final hslStr = [
      for (var i = 0; i < 8; i++)
        '${names[i]}:${(i < hslBandSharePct.length ? hslBandSharePct[i] : 0).toStringAsFixed(0)}%(s=${(i < hslBandSat.length ? hslBandSat[i] : 0).toStringAsFixed(2)})'
    ].join(',');
    return '[$label] black=$blackPoint high=$highlightPoint mid=$midGray '
        'q=[${lumaQuantiles.join(",")}] spread=${spread.toStringAsFixed(2)} '
        'sat=${meanSat.toStringAsFixed(2)} warm=${warmBias.toStringAsFixed(2)} tint=${tintBias.toStringAsFixed(2)} '
        'zoneHue(sh/mid/hi)=${shadowHueDeg}°/${midHueDeg}°/${highlightHueDeg}° '
        'shAvg=$shadowRgb hiAvg=$highlightRgb '
        'skin=${skinSharePct.toStringAsFixed(1)}%(h=${skinHueDeg}°,s=${skinSat.toStringAsFixed(2)}) '
        'hsl8=[$hslStr] hist16=[${hist16.join(",")}]';
  }

  static int _avgHueDeg(double r, double g, double b, int n) {
    if (n <= 0) return 0;
    final rf = (r / n) / 255.0;
    final gf = (g / n) / 255.0;
    final bf = (b / n) / 255.0;
    final mx = math.max(rf, math.max(gf, bf));
    final mn = math.min(rf, math.min(gf, bf));
    final d = mx - mn;
    if (d < 1e-4) return 0;
    double h;
    if (mx == rf) {
      h = 60.0 * (((gf - bf) / d) % 6.0);
    } else if (mx == gf) {
      h = 60.0 * (((bf - rf) / d) + 2.0);
    } else {
      h = 60.0 * (((rf - gf) / d) + 4.0);
    }
    if (h < 0) h += 360.0;
    return h.round() % 360;
  }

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
    final step = math.max(1, math.sqrt(totalPx / 28000.0).ceil());
    final hist = List<int>.filled(256, 0);
    final rH32 = List<int>.filled(32, 0);
    final gH32 = List<int>.filled(32, 0);
    final bH32 = List<int>.filled(32, 0);
    final bandCount = List<int>.filled(8, 0);
    final bandSatSum = List<double>.filled(8, 0.0);
    var total = 0;
    var sumSat = 0.0;
    var sumR = 0.0, sumG = 0.0, sumB = 0.0;
    var shR = 0.0, shG = 0.0, shB = 0.0, shN = 0;
    var mdR = 0.0, mdG = 0.0, mdB = 0.0, mdN = 0;
    var hiR = 0.0, hiG = 0.0, hiB = 0.0, hiN = 0;
    var skinN = 0;
    var skinHueSum = 0.0;
    var skinSatSum = 0.0;

    for (var y = 0; y < h; y += step) {
      final row = y * w * 4;
      for (var x = 0; x < w; x += step) {
        final i = row + x * 4;
        final r = rgba[i];
        final g = rgba[i + 1];
        final b = rgba[i + 2];
        final luma = (0.2126 * r + 0.7152 * g + 0.0722 * b).round().clamp(0, 255);
        hist[luma]++;
        rH32[r >> 3]++;
        gH32[g >> 3]++;
        bH32[b >> 3]++;
        total++;
        sumR += r;
        sumG += g;
        sumB += b;
        final mx = math.max(r, math.max(g, b));
        final mn = math.min(r, math.min(g, b));
        final sat = mx == 0 ? 0.0 : (mx - mn) / mx;
        sumSat += sat;
        if (sat > 0.08 && mx > mn) {
          final d = (mx - mn).toDouble();
          double deg;
          if (mx == r) {
            deg = 60.0 * (((g - b) / d) % 6.0);
          } else if (mx == g) {
            deg = 60.0 * (((b - r) / d) + 2.0);
          } else {
            deg = 60.0 * (((r - g) / d) + 4.0);
          }
          if (deg < 0) deg += 360.0;
          // 8-band centers: R(0), O(30), Y(60), G(120), C(180), B(230), P(275), M(320)
          final int bIdx;
          if (deg < 15 || deg >= 340) {
            bIdx = 0;
          } else if (deg < 45) {
            bIdx = 1;
          } else if (deg < 80) {
            bIdx = 2;
          } else if (deg < 155) {
            bIdx = 3;
          } else if (deg < 205) {
            bIdx = 4;
          } else if (deg < 255) {
            bIdx = 5;
          } else if (deg < 300) {
            bIdx = 6;
          } else {
            bIdx = 7;
          }
          bandCount[bIdx]++;
          bandSatSum[bIdx] += sat;
          if (deg >= 8 && deg <= 46 && sat >= 0.12 && sat <= 0.72 && luma >= 45 && luma <= 235) {
            skinN++;
            skinHueSum += deg;
            skinSatSum += sat;
          }
        }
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
        } else {
          mdR += r;
          mdG += g;
          mdB += b;
          mdN++;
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
      lumaQuantiles: [pct(0.02), pct(0.25), pct(0.50), pct(0.75), pct(0.98)],
      hslBandSat: [for (var i = 0; i < 8; i++) bandCount[i] > 0 ? (bandSatSum[i] / bandCount[i]) : 0.0],
      hslBandSharePct: [for (var i = 0; i < 8; i++) (bandCount[i] * 100.0 / math.max(1, total))],
      shadowHueDeg: _avgHueDeg(shR, shG, shB, shN),
      midHueDeg: _avgHueDeg(mdR, mdG, mdB, mdN),
      highlightHueDeg: _avgHueDeg(hiR, hiG, hiB, hiN),
      skinSharePct: skinN * 100.0 / math.max(1, total),
      skinHueDeg: skinN > 0 ? (skinHueSum / skinN).round() : 24,
      skinSat: skinN > 0 ? (skinSatSum / skinN) : 0.0,
      rHist32: rH32,
      gHist32: gH32,
      bHist32: bH32,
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

  /// Converts an already-decoded [ui.Image] (e.g. from the portrait engine or RAW preview)
  /// into compact PNG bytes (`<= maxEdge`) so Vision LLM calls work on NEF/TIFF16/any format.
  static Future<Uint8List> encodeUiImageToPng(ui.Image src, {int maxEdge = 512}) async {
    final longEdge = math.max(src.width, src.height);
    if (longEdge <= maxEdge) {
      final bd = await src.toByteData(format: ui.ImageByteFormat.png);
      if (bd != null) return bd.buffer.asUint8List();
    }
    final scale = maxEdge / longEdge;
    final outW = (src.width * scale).round().clamp(1, maxEdge);
    final outH = (src.height * scale).round().clamp(1, maxEdge);
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    canvas.drawImageRect(
      src,
      ui.Rect.fromLTWH(0, 0, src.width.toDouble(), src.height.toDouble()),
      ui.Rect.fromLTWH(0, 0, outW.toDouble(), outH.toDouble()),
      ui.Paint()..filterQuality = ui.FilterQuality.medium,
    );
    final pic = recorder.endRecording();
    final scaled = await pic.toImage(outW, outH);
    pic.dispose();
    try {
      final bd = await scaled.toByteData(format: ui.ImageByteFormat.png);
      if (bd == null) throw StateError('预览图编码 PNG 失败');
      return bd.buffer.asUint8List();
    } finally {
      scaled.dispose();
    }
  }

  /// Downscales encoded image bytes into a compact base64 PNG (`maxEdge=320`) for Vision LLM APIs.
  /// Automatically falls back to native RAW/NEF decoding if Flutter codec rejects the container.
  static Future<String> encodeCompactPngBase64(Uint8List encodedBytes, {int maxEdge = 320}) async {
    try {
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
    } catch (_) {
      // Fallback for RAW (.NEF) or containers Flutter's codec cannot decompress directly.
      final rawDecoded = await Z30NativeCore.decodeNefRgbaAsync(encodedBytes, maxDim: maxEdge);
      if (rawDecoded != null) {
        final c = Completer<ui.Image>();
        ui.decodeImageFromPixels(
          rawDecoded.rgba,
          rawDecoded.width,
          rawDecoded.height,
          ui.PixelFormat.rgba8888,
          c.complete,
        );
        final img = await c.future;
        try {
          final png = await encodeUiImageToPng(img, maxEdge: maxEdge);
          return base64Encode(png);
        } finally {
          img.dispose();
        }
      }
      rethrow;
    }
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
    if (!config.enabled) {
      throw StateError('全局 AI 总控开关已关闭，请在左下角「AI 中心」开启后再使用。');
    }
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

  /// Decodes any compressed image file bytes and extracts a high-precision [ImageToneSummary].
  static Future<ImageToneSummary> extractToneSummary(Uint8List encodedBytes) async {
    try {
      final codec = await ui.instantiateImageCodec(encodedBytes, targetWidth: 320);
      final frame = await codec.getNextFrame();
      final img = frame.image;
      final bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
      final w = img.width;
      final h = img.height;
      img.dispose();
      if (bd != null) {
        return ImageToneSummary.fromRgba(bd.buffer.asUint8List(), w, h);
      }
    } catch (_) {}
    return ImageToneSummary.fromRgba(Uint8List(0), 0, 0);
  }

  /// Pro 3-tier AI Color Reverse: returns Faithful / Skin-Safe / Film-Mood variants using
  /// 512px reference imagery + 8-band HSL + 3-zone colorimetry.
  static Future<List<({String tierId, String tierLabel, String tierDesc, AiColorRecipe recipe})>>
      analyzeProMultiVariants({
    required AiColorConfig config,
    required Uint8List refImageBytes,
    required ImageToneSummary refSummary,
    Uint8List? srcImageBytes,
    ImageToneSummary? srcSummary,
    String userHint = '',
  }) async {
    const proPrompt = '''
你是尼康 Z30（HaloLab Direct-ISP 扩展固件）的资深电影调色师与色度学逆向工程师。
根据输入的参考图（及可选的 Z30 底图）和 8 色相 HSL + 阴影/中灰/高光三区色相角 + 肤色统计客观数据，输出 3 档不同取向的专业可编译 Z30 Direct-ISP 配方（JSON 对象）：
1. faithful（忠实还原）：最精准贴合参考图的反差曲线、色相偏移与三区色调分离；
2. skin_safe（肤色友好）：保留参考图氛围，但保护橙/黄肤色区间（hsl索引1,2）不过度偏绿发黄，适合人像直出；
3. film_mood（胶片氛围）：高光柔和肩部滚降、暗部微保留空气感与细腻电影色温层次。

只输出合法 JSON 对象，禁止 markdown 代码块：
{
  "variants": [
    {
      "tierId": "faithful",
      "tierLabel": "忠实还原",
      "tierDesc": "精准贴合参考图色度与曲线（<=18字）",
      "recipe": {
        "preset_name": "2个英文词ASCII(<=16字符,严禁中文与AI/GLM等词)",
        "style_analysis": "一句话中文色度分析(<=48字)",
        "recommended_scenes": ["场景1", "场景2", "场景3"],
        "shooting_tips": "一句话机内曝光/白平衡实拍建议(<=34字)",
        "exposure": 0.0, "contrast": 0.0, "saturation": 0.0, "temperature": 0.0, "tint": 0.0,
        "curves": {
          "master": [{"x":0,"y":0.03},{"x":0.25,"y":0.24},{"x":0.5,"y":0.50},{"x":0.75,"y":0.77},{"x":1,"y":0.97}],
          "r": [{"x":0,"y":0},{"x":0.5,"y":0.5},{"x":1,"y":1}],
          "g": [{"x":0,"y":0},{"x":0.5,"y":0.5},{"x":1,"y":1}],
          "b": [{"x":0,"y":0},{"x":0.5,"y":0.5},{"x":1,"y":1}]
        },
        "hsl": {"hue":[0,0,0,0,0,0,0,0], "sat":[0,0,0,0,0,0,0,0], "lum":[0,0,0,0,0,0,0,0]},
        "grading": {
          "shadows": {"hue": 205, "sat": 0.2, "lum": -0.04},
          "midtones": {"hue": 0, "sat": 0.0, "lum": 0.0},
          "highlights": {"hue": 38, "sat": 0.16, "lum": 0.02},
          "balance": 0.0
        }
      }
    }
  ]
}
严格遵守数值边界：exposure [-0.5,0.5], contrast/sat/temp/tint [-0.65,0.65], master黑点<=0.10白点>=0.90, hsl [-1,1], grading.sat [0,1]。
''';

    final buf = StringBuffer()
      ..writeln('以下是本地色度学引擎提取的客观统计（8色相 HSL + 三区色相角 + 肤色统计 + 5分位曲线）：')
      ..writeln(refSummary.toPromptLine('参考图'));
    if (srcSummary != null) {
      buf
        ..writeln(srcSummary.toPromptLine('Z30底图'))
        ..writeln('任务：请反推将「Z30底图」调成接近「参考图」风格的 3 档增量配方。');
    } else {
      buf.writeln('任务：请根据「参考图」反推 3 档风格配方（忠实还原 / 肤色友好 / 胶片氛围）。');
    }
    if (userHint.trim().isNotEmpty) {
      buf.writeln('摄影师特别要求：${userHint.trim()}');
    }

    final imgs = <Uint8List>[refImageBytes, if (srcImageBytes != null) srcImageBytes];
    final res = await callVisionJson(
      config: config,
      systemPrompt: proPrompt,
      userText: buf.toString(),
      imageBytesList: imgs,
      maxImageEdge: 512,
      maxTokens: 3200,
      temperature: 0.25,
      readTimeout: const Duration(seconds: 90),
    );
    final rawList = res.json['variants'] as List? ?? const [];
    final out = <({String tierId, String tierLabel, String tierDesc, AiColorRecipe recipe})>[];
    const defaults = [
      ('faithful', '忠实还原', '最贴合参考图色度与反差'),
      ('skin_safe', '肤色友好', '保护人像橙黄肤色不偏色'),
      ('film_mood', '胶片氛围', '柔和肩部滚降与电影感'),
    ];
    for (var i = 0; i < rawList.length && out.length < 3; i++) {
      final item = rawList[i];
      if (item is! Map) continue;
      final m = Map<String, dynamic>.from(item);
      final recMap = m['recipe'] is Map ? Map<String, dynamic>.from(m['recipe'] as Map) : m;
      final recipe = AiColorRecipe.fromLlmJson(jsonEncode(recMap), fallbackName: 'AI Look');
      final def = defaults[out.length];
      final tierLabel = ((m['tierLabel'] as String?)?.trim().isNotEmpty == true) ? (m['tierLabel'] as String).trim() : def.$2;
      recipe.source = '${res.providerTag} · $tierLabel';
      out.add((
        tierId: ((m['tierId'] as String?)?.trim().isNotEmpty == true) ? (m['tierId'] as String).trim() : def.$1,
        tierLabel: tierLabel,
        tierDesc: ((m['tierDesc'] as String?)?.trim().isNotEmpty == true) ? (m['tierDesc'] as String).trim() : def.$3,
        recipe: recipe,
      ));
    }
    if (out.isEmpty) {
      final single = AiColorRecipe.fromLlmJson(res.rawText, fallbackName: 'AI Look');
      single.source = res.providerTag;
      out.add((tierId: 'faithful', tierLabel: '忠实还原', tierDesc: '精准贴合参考图', recipe: single));
    }
    return out;
  }

  /// Iterative natural-language refinement on top of an existing [AiColorRecipe].
  static Future<AiColorRecipe> refineRecipeWithInstruction({
    required AiColorConfig config,
    required AiColorRecipe currentRecipe,
    required String instruction,
    ImageToneSummary? refSummary,
  }) async {
    const refinePrompt = '''
你是尼康 Z30 资深调色师。用户已在当前 Z30 配方基础上提出一条自然语言微调指令，请在保留原配方主体风格的前提下做精准增量调整，输出更新后的完整配方 JSON（格式与标准单配方完全一致，不要 markdown 代码块，不要多余文字）。
数值边界：exposure [-0.5,0.5], contrast/sat/temp/tint [-0.65,0.65], master黑点<=0.10白点>=0.90, hsl [-1,1], grading.sat [0,1]。
''';
    final buf = StringBuffer()
      ..writeln('当前配方参数 JSON：')
      ..writeln(jsonEncode(currentRecipe.toJson()));
    if (refSummary != null) {
      buf.writeln(refSummary.toPromptLine('参考图客观统计'));
    }
    buf.writeln('用户微调指令：${instruction.trim()}');

    final res = await callVisionJson(
      config: config,
      systemPrompt: refinePrompt,
      userText: buf.toString(),
      maxTokens: 1600,
      temperature: 0.20,
      readTimeout: const Duration(seconds: 60),
    );
    final updated = AiColorRecipe.fromLlmJson(res.rawText, fallbackName: currentRecipe.name);
    updated.name = currentRecipe.name;
    updated.source = '${res.providerTag} · 微调';
    return updated;
  }

  static String _normalizeChatUrl(String raw) {
    var s = raw.trim();
    while (s.endsWith('/')) {
      s = s.substring(0, s.length - 1);
    }
    if (s.endsWith('/chat/completions')) return s;
    return '$s/chat/completions';
  }

  static String _normalizeAnthropicUrl(String raw) {
    var s = raw.trim();
    while (s.endsWith('/')) {
      s = s.substring(0, s.length - 1);
    }
    if (s.endsWith('/messages')) return s;
    return '$s/messages';
  }

  static bool isAnthropicProvider(AiColorConfig config) =>
      config.providerId == 'anthropic' || config.baseUrl.toLowerCase().contains('api.anthropic.com');

  /// Extracts a JSON object `{...}` from a model reply that may wrap it in ```json fences.
  static Map<String, dynamic> decodeJsonObject(String rawText) {
    var t = rawText.trim();
    if (t.startsWith('```')) {
      t = t.replaceFirst(RegExp(r'^```[a-zA-Z]*\s*'), '');
      final endFence = t.lastIndexOf('```');
      if (endFence >= 0) t = t.substring(0, endFence).trim();
    }
    final s = t.indexOf('{');
    final e = t.lastIndexOf('}');
    if (s >= 0 && e > s) {
      t = t.substring(s, e + 1);
    }
    final decoded = jsonDecode(t);
    if (decoded is Map<String, dynamic>) return decoded;
    if (decoded is Map) return Map<String, dynamic>.from(decoded);
    throw const FormatException('AI 返回内容不是合法 JSON 对象');
  }

  /// Shared Vision/Text JSON completion call honoring the global `config.enabled` master kill-switch.
  /// Supports both OpenAI-compatible `/chat/completions` and Anthropic `/v1/messages`.
  static Future<({Map<String, dynamic> json, String rawText, String providerTag})> callVisionJson({
    required AiColorConfig config,
    required String systemPrompt,
    required String userText,
    List<Uint8List> imageBytesList = const [],
    int maxImageEdge = 512,
    int maxTokens = 2400,
    double temperature = 0.25,
    Duration readTimeout = const Duration(seconds: 75),
  }) async {
    if (!config.enabled) {
      throw StateError('全局 AI 总控开关已关闭，请在左下角「AI 中心」开启。');
    }
    if (!config.isConfigured) {
      throw StateError('请先在左下角「AI 中心」配置 API Key 与模型名。');
    }
    final b64Images = <String>[];
    if (config.supportsVision && imageBytesList.isNotEmpty) {
      for (final bytes in imageBytesList) {
        if (bytes.isEmpty) continue;
        b64Images.add(await encodeCompactPngBase64(bytes, maxEdge: maxImageEdge));
      }
    }

    try {
      if (isAnthropicProvider(config)) {
        final content = <Map<String, dynamic>>[
          for (final b64 in b64Images)
            {
              'type': 'image',
              'source': {'type': 'base64', 'media_type': 'image/png', 'data': b64},
            },
          {'type': 'text', 'text': userText},
        ];
        final resp = await AndroidPlatformBridge.smartExternalHttp(
          url: _normalizeAnthropicUrl(config.baseUrl),
          method: 'POST',
          headers: {
            HttpHeaders.contentTypeHeader: 'application/json; charset=utf-8',
            'x-api-key': config.apiKey.trim(),
            'anthropic-version': '2023-06-01',
          },
          body: jsonEncode({
            'model': config.model.trim(),
            'max_tokens': maxTokens,
            'temperature': temperature,
            'system': systemPrompt,
            'messages': [
              {'role': 'user', 'content': content},
            ],
          }),
          connectTimeout: const Duration(seconds: 20),
          readTimeout: readTimeout,
        );
        if (resp.statusCode < 200 || resp.statusCode >= 300) {
          throw StateError(_formatHttpError(resp.statusCode, resp.body));
        }
        final root = jsonDecode(resp.body) as Map<String, dynamic>;
        final blocks = (root['content'] as List? ?? const []);
        final text = blocks
            .whereType<Map>()
            .where((b) => b['type'] == 'text')
            .map((b) => (b['text'] ?? '').toString())
            .join('\n');
        return (
          json: decodeJsonObject(text),
          rawText: text,
          providerTag: '${config.preset.label} · ${config.model.trim()}',
        );
      }

      final userParts = <Map<String, dynamic>>[
        {'type': 'text', 'text': userText},
        for (final b64 in b64Images)
          {
            'type': 'image_url',
            'image_url': {'url': 'data:image/png;base64,$b64'},
          },
      ];
      final lowerModel = config.model.trim().toLowerCase();
      final payload = <String, dynamic>{
        'model': config.model.trim(),
        'temperature': temperature,
        'max_tokens': maxTokens,
        'messages': [
          {'role': 'system', 'content': systemPrompt},
          {'role': 'user', 'content': b64Images.isNotEmpty ? userParts : userText},
        ],
      };
      if (lowerModel.contains('glm-4.6') || lowerModel.contains('glm-4.5')) {
        payload['thinking'] = {'type': 'disabled'};
      }
      final resp = await AndroidPlatformBridge.smartExternalHttp(
        url: _normalizeChatUrl(config.baseUrl),
        method: 'POST',
        headers: {
          HttpHeaders.contentTypeHeader: 'application/json; charset=utf-8',
          HttpHeaders.authorizationHeader: 'Bearer ${config.apiKey.trim()}',
        },
        body: jsonEncode(payload),
        connectTimeout: const Duration(seconds: 20),
        readTimeout: readTimeout,
      );
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        throw StateError(_formatHttpError(resp.statusCode, resp.body));
      }
      final root = jsonDecode(resp.body) as Map<String, dynamic>;
      final choices = root['choices'];
      if (choices is! List || choices.isEmpty) {
        throw StateError('模型未返回有效结果');
      }
      final msg = choices.first['message'];
      final content = msg is Map ? msg['content'] : null;
      final text = content is String ? content : jsonEncode(content ?? '');
      return (
        json: decodeJsonObject(text),
        rawText: text,
        providerTag: '${config.preset.label} · ${config.model.trim()}',
      );
    } on SocketException catch (e) {
      throw StateError('网络不可达：${e.message}');
    }
  }

  /// Minimal connectivity probe for the Global AI Hub.
  static Future<({bool ok, String message, int elapsedMs})> testConnection(AiColorConfig config) async {
    final sw = Stopwatch()..start();
    try {
      final probe = config.copyWith(enabled: true, supportsVision: false);
      final res = await callVisionJson(
        config: probe,
        systemPrompt: '你是连通性探针，只返回 {"ok":true}',
        userText: '返回 {"ok":true}',
        maxTokens: 32,
        temperature: 0.0,
        readTimeout: const Duration(seconds: 25),
      );
      sw.stop();
      return (
        ok: true,
        message: '连通成功 · ${res.providerTag}',
        elapsedMs: sw.elapsedMilliseconds,
      );
    } catch (e) {
      sw.stop();
      return (
        ok: false,
        message: e.toString().replaceFirst('Bad state: ', ''),
        elapsedMs: sw.elapsedMilliseconds,
      );
    }
  }

  static String _formatHttpError(int status, String body) {
    final snippet = body.length > 180 ? '${body.substring(0, 180)}…' : body;
    return switch (status) {
      401 => 'HTTP 401 未授权：请检查 API Key 是否粘贴完整 ($snippet)',
      403 => 'HTTP 403 拒绝访问：账户未实名或余额不足 ($snippet)',
      404 => 'HTTP 404 未找到模型或路径：请核对 Base URL 与模型名 ($snippet)',
      429 => 'HTTP 429 触发限流：请稍等几秒后重试 ($snippet)',
      _ => 'HTTP $status：$snippet',
    };
  }
}
