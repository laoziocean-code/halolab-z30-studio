import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'ai_color_service.dart';
import 'android_platform.dart';
import 'cull_models.dart';

/// Vision LLM 8-dimension photography scoring service reusing [AiColorService] config.
/// Supports both OpenAI-compatible `/chat/completions` and native Anthropic `/v1/messages`.
class CullAiService {
  static const String _systemPrompt = '''
你是一位资深专业摄影师与图片编辑。请分析这张照片，并以严格的 JSON 给出评判。

要求：
1. 只输出一个 JSON 对象，不要包含任何额外说明或 Markdown 代码块标记。
2. scores 中每个维度为 0-100 的整数，8 个维度必填。
3. lr_advice、publish 为对象；portrait 仅当 category 为「人像」时填写对象，否则填 null。

JSON 结构如下：
{
  "scores": {
    "composition": 0,
    "lighting": 0,
    "color": 0,
    "sharpness": 0,
    "subject": 0,
    "emotion": 0,
    "story": 0,
    "publish_value": 0
  },
  "review": "摄影师点评（中文，2-3 句，指出亮点与可改进点）",
  "lr_advice": {
    "style": "推荐修图风格（中文短语，如『胶片清新』『暗调电影感』）",
    "exposure": 0,
    "highlights": 0,
    "shadows": 0,
    "temperature": 0,
    "hsl": "简要 HSL/色调分离建议（中文）",
    "explanation": "为什么这样调整（中文）"
  },
  "category": "人像|风景|建筑|星空|美食|旅行|其他",
  "publish": {
    "best_platform": "朋友圈|小红书|作品集",
    "title": "推荐标题",
    "description": "推荐简介（中文，1-2 句）",
    "tags": ["标签1", "标签2", "标签3"]
  },
  "portrait": null
}

当 category 为「人像」时，portrait 结构为：
{ "expression":"表情神态", "eyes":"眼神状态", "pose":"姿势引导", "background":"背景干净度", "skin":"肤色与质感" }

维度定义：
- composition 构图：三分法/引导线/留白/平衡。
- lighting 光影：光质、方向、反差、层次。
- color 色彩：色温统一、配色和谐、饱和度。
- sharpness 清晰度：对焦准确、细节保留、噪点控制。
- subject 主体突出度：主体明确、干扰少。
- emotion 情绪感染力：能否引发共鸣。
- story 故事感：画面是否传达叙事或氛围。
- publish_value 发布价值：综合传播/收藏价值。
''';

  static Future<CullAiAnalysis> scorePhoto({
    required AiColorConfig config,
    required Uint8List imageBytes,
    required CullEntry entry,
  }) async {
    if (!config.enabled) {
      throw StateError('全局 AI 总控开关已关闭，请在左下角「AI 中心」开启后再使用 AI 精评');
    }
    if (!config.isConfigured) {
      throw StateError('请先在左下角「AI 中心」填写 API Key 与模型名');
    }
    final b64 = await AiColorService.encodeCompactPngBase64(imageBytes, maxEdge: 512);
    final ctxLines = <String>[
      '文件名：${entry.name}',
      if (entry.exif?.compactLine.isNotEmpty == true) '拍摄参数：${entry.exif!.compactLine}',
      if (entry.exif?.hasAfPoint == true) '相机对焦点已识别（局部锐度 ${entry.afSharpness.round()}）',
      if (entry.faceCount > 0) '本地人脸检测：${entry.faceCount} 张脸，最低睁眼概率 ${(entry.minOpenProb * 100).round()}%',
      if (entry.nimaMean10 != null) '本地 NIMA 客观审美初评：${entry.nimaMean10!.toStringAsFixed(2)}/10',
      '请结合图像视觉与上述客观信息，严格输出 JSON 评分对象。',
    ];
    final userPrompt = ctxLines.join('\n');

    final isAnthropic = config.providerId == 'anthropic' ||
        config.baseUrl.toLowerCase().contains('api.anthropic.com');

    if (isAnthropic) {
      return _callAnthropic(config, b64, userPrompt);
    }
    return _callOpenAiCompatible(config, b64, userPrompt);
  }

  static Future<CullAiAnalysis> _callOpenAiCompatible(
    AiColorConfig config,
    String pngBase64,
    String userPrompt,
  ) async {
    final endpoint = _normalizeOpenAiUrl(config.baseUrl);
    final modelName = config.model.trim();
    final lower = modelName.toLowerCase();
    final payload = <String, dynamic>{
      'model': modelName,
      'temperature': 0.25,
      'max_tokens': 1200,
      'messages': [
        {'role': 'system', 'content': _systemPrompt},
        {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': userPrompt},
            {
              'type': 'image_url',
              'image_url': {'url': 'data:image/png;base64,$pngBase64'},
            },
          ],
        },
      ],
    };
    if (lower.contains('glm-4.6') || lower.contains('glm-4.5')) {
      payload['thinking'] = {'type': 'disabled'};
    }

    const backoffMs = [2500, 5000, 9000];
    for (var attempt = 0; attempt <= backoffMs.length; attempt++) {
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
      if ((resp.statusCode == 429 || resp.statusCode >= 500) && attempt < backoffMs.length) {
        await Future<void>.delayed(Duration(milliseconds: backoffMs[attempt]));
        continue;
      }
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        final snippet = resp.body.length > 200 ? '${resp.body.substring(0, 200)}…' : resp.body;
        throw StateError('HTTP ${resp.statusCode}：$snippet');
      }
      final root = jsonDecode(resp.body) as Map<String, dynamic>;
      final choices = root['choices'];
      if (choices is! List || choices.isEmpty) {
        throw StateError('模型未返回有效 choices');
      }
      final msg = choices.first['message'];
      final content = msg is Map ? msg['content'] : null;
      final text = content is String ? content : jsonEncode(content ?? '');
      if (text.trim().isEmpty) {
        if (attempt < backoffMs.length) {
          await Future<void>.delayed(Duration(milliseconds: backoffMs[attempt]));
          continue;
        }
        throw StateError('模型返回内容为空（可能触发限流或 token 截断）');
      }
      final usage = root['usage'];
      final totalTokens = usage is Map ? ((usage['total_tokens'] as num?)?.toInt() ?? 0) : 0;
      return parseAnalysis(text, modelLabel: modelName, tokensUsed: totalTokens);
    }
    throw StateError('AI 接口重试多次后仍失败（HTTP 429 限流）');
  }

  static Future<CullAiAnalysis> _callAnthropic(
    AiColorConfig config,
    String pngBase64,
    String userPrompt,
  ) async {
    var base = config.baseUrl.trim();
    while (base.endsWith('/')) {
      base = base.substring(0, base.length - 1);
    }
    final endpoint = base.endsWith('/messages') ? base : '$base/messages';
    final modelName = config.model.trim();
    final payload = <String, dynamic>{
      'model': modelName,
      'max_tokens': 1024,
      'system': _systemPrompt,
      'messages': [
        {
          'role': 'user',
          'content': [
            {
              'type': 'image',
              'source': {
                'type': 'base64',
                'media_type': 'image/png',
                'data': pngBase64,
              },
            },
            {'type': 'text', 'text': userPrompt},
          ],
        },
      ],
    };

    final resp = await AndroidPlatformBridge.smartExternalHttp(
      url: endpoint,
      method: 'POST',
      headers: {
        HttpHeaders.contentTypeHeader: 'application/json; charset=utf-8',
        'x-api-key': config.apiKey.trim(),
        'anthropic-version': '2023-06-01',
      },
      body: jsonEncode(payload),
      connectTimeout: const Duration(seconds: 20),
      readTimeout: const Duration(seconds: 60),
    );
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      final snippet = resp.body.length > 200 ? '${resp.body.substring(0, 200)}…' : resp.body;
      throw StateError('Anthropic HTTP ${resp.statusCode}：$snippet');
    }
    final root = jsonDecode(resp.body) as Map<String, dynamic>;
    final content = root['content'];
    var text = '';
    if (content is List) {
      for (final block in content) {
        if (block is Map && block['type'] == 'text') {
          text += (block['text'] ?? '').toString();
        }
      }
    }
    final usage = root['usage'];
    final tokens = usage is Map
        ? (((usage['input_tokens'] as num?)?.toInt() ?? 0) + ((usage['output_tokens'] as num?)?.toInt() ?? 0))
        : 0;
    return parseAnalysis(text, modelLabel: modelName, tokensUsed: tokens);
  }

  /// Resilient JSON parser aligned with ai-photo-manager `response_parser.py`.
  static CullAiAnalysis parseAnalysis(
    String rawText, {
    String modelLabel = '',
    int tokensUsed = 0,
  }) {
    final map = _extractJsonObject(rawText);
    const validCategories = {'人像', '风景', '建筑', '星空', '美食', '旅行', '其他'};
    final rawScores = map['scores'] is Map ? map['scores'] as Map : const {};
    final scores = <String, double>{};
    for (final d in kCullScoreDims) {
      final v = rawScores[d.key];
      final numVal = v is num ? v.toDouble() : double.tryParse(v?.toString() ?? '') ?? 0.0;
      scores[d.key] = numVal.isFinite ? numVal.clamp(0.0, 100.0) : 0.0;
    }
    final catRaw = (map['category'] ?? '其他').toString().trim();
    final category = validCategories.contains(catRaw) ? catRaw : '其他';
    final lrRaw = map['lr_advice'] is Map ? Map<String, dynamic>.from(map['lr_advice'] as Map) : <String, dynamic>{};
    final pubRaw = map['publish'] is Map ? Map<String, dynamic>.from(map['publish'] as Map) : <String, dynamic>{};
    CullPortraitAdvice? portrait;
    if (category == '人像' && map['portrait'] is Map) {
      portrait = CullPortraitAdvice.fromJson(Map<String, dynamic>.from(map['portrait'] as Map));
    }
    return CullAiAnalysis(
      scores: scores,
      review: (map['review'] ?? '').toString().trim(),
      lrAdvice: CullLrAdvice.fromJson(lrRaw),
      category: category,
      publish: CullPublishAdvice.fromJson(pubRaw),
      portrait: portrait,
      modelLabel: modelLabel,
      tokensUsed: tokensUsed,
    );
  }

  static Map<String, dynamic> _extractJsonObject(String raw) {
    var t = raw.trim();
    if (t.isEmpty) return {};
    final fenced = RegExp(r'```(?:json)?\s*(\{[\s\S]*?\})\s*```').firstMatch(t);
    if (fenced != null) {
      t = fenced.group(1)!;
    } else {
      final start = t.indexOf('{');
      final end = t.lastIndexOf('}');
      if (start >= 0 && end > start) {
        t = t.substring(start, end + 1);
      }
    }
    try {
      final obj = jsonDecode(t);
      return obj is Map<String, dynamic> ? obj : {};
    } catch (_) {
      return {};
    }
  }

  static String _normalizeOpenAiUrl(String raw) {
    var s = raw.trim();
    while (s.endsWith('/')) {
      s = s.substring(0, s.length - 1);
    }
    if (s.endsWith('/chat/completions')) return s;
    return '$s/chat/completions';
  }
}
