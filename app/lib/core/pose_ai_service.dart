import 'dart:math' as math;
import 'dart:typed_data';

import 'ai_color_service.dart';
import 'pose_codec.dart';

/// AI 参考图智能提线 + 专业导演拍摄卡片结果。
class AiPoseExtraction {
  const AiPoseExtraction({
    required this.name,
    required this.category,
    required this.segments,
    required this.coachingTip,
    required this.focalLength,
    required this.cameraAngle,
    required this.lighting,
    required this.composition,
    required this.providerTag,
  });

  final String name;
  final String category;
  final List<PoseSegment> segments;
  final String coachingTip;
  final String focalLength;
  final String cameraAngle;
  final String lighting;
  final String composition;
  final String providerTag;

  /// 将口播话术与机位/焦段/光位编码为单行兼容 tip 字符串，供 30 槽持久化与导演台解析。
  String toStructuredTip() {
    final meta = <String>[
      if (focalLength.isNotEmpty) '焦段:$focalLength',
      if (cameraAngle.isNotEmpty) '机位:$cameraAngle',
      if (lighting.isNotEmpty) '光位:$lighting',
      if (composition.isNotEmpty) '构图:$composition',
    ];
    if (meta.isEmpty) return coachingTip;
    return '$coachingTip || ${meta.join(' · ')}';
  }
}

/// 解析 `PoseDirectorSheet` 用的结构化提词（向后兼容纯文本）。
class ParsedDirectorTip {
  const ParsedDirectorTip({
    required this.spokenTip,
    this.focalLength = '',
    this.cameraAngle = '',
    this.lighting = '',
    this.composition = '',
  });

  final String spokenTip;
  final String focalLength;
  final String cameraAngle;
  final String lighting;
  final String composition;

  bool get hasProMeta =>
      focalLength.isNotEmpty || cameraAngle.isNotEmpty || lighting.isNotEmpty || composition.isNotEmpty;

  static ParsedDirectorTip parse(String raw) {
    final trimmed = raw.trim();
    if (!trimmed.contains('||')) {
      return ParsedDirectorTip(spokenTip: trimmed);
    }
    final parts = trimmed.split('||');
    final spoken = parts.first.trim();
    final metaPart = parts.sublist(1).join('||').trim();
    var focal = '';
    var angle = '';
    var light = '';
    var comp = '';
    for (final token in metaPart.split('·')) {
      final t = token.trim();
      if (t.startsWith('焦段:')) {
        focal = t.substring(3).trim();
      } else if (t.startsWith('机位:')) {
        angle = t.substring(3).trim();
      } else if (t.startsWith('光位:')) {
        light = t.substring(3).trim();
      } else if (t.startsWith('构图:')) {
        comp = t.substring(3).trim();
      }
    }
    return ParsedDirectorTip(
      spokenTip: spoken,
      focalLength: focal,
      cameraAngle: angle,
      lighting: light,
      composition: comp,
    );
  }
}

class PoseAiService {
  static const String _systemPrompt = '''
你是顶级商业人像摄影师与矢量构图线框设计师。你将看到一张人像参考照片，任务是提取出干净、优雅、一眼可跟随摆拍的「相机取景器矢量姿势引导线框」（用于 Nikon Z30 机内取景器叠加显示），并给出专业导演拍摄参数。

【坐标与线框要求（极重要）】
1. 画布坐标系固定为整数 x ∈ [0, 1000], y ∈ [0, 1000]（左上角 0,0，右下角 1000,1000）。
2. 用 `polylines`（多条连续折线）描绘人物主体外轮廓与关键动作线：
   - 头部椭圆/脸颊轮廓（1 条闭合折线，约 8~12 个点，圆润自然）
   - 颈部与双肩线（1~2 条流畅折线）
   - 左右手臂与手势走向（2 条折线，准确体现托腮/举手/插兜/捧花等动作）
   - 躯干腰臀轮廓与裙摆/腿部线条（2~4 条折线）
   - 如画面有重要道具（帽子/咖啡杯/花束/栏杆），可用 1 条极简轮廓线示意。
3. 严禁画任何背景杂物、五官细碎线条或密集涂鸦！总线段数控制在 28~75 段之间，线条简洁连续，确保叠加在相机取景器上清晰不遮挡对焦。
4. 只输出一个合法 JSON 对象，禁止 markdown 代码块与多余文字。

【输出 JSON 结构】
{
  "name": "4-6字中文姿势名（如：侧颜单手托腮）",
  "category": "怼脸甜妹|氛围侧颜|显腿站姿|探店坐姿|街拍动态|海边旅拍",
  "coachingTip": "一句自然亲切、能直接念给模特听的口播动作引导语（<=36字）",
  "focalLength": "建议等效焦段（如 50mm / 85mm / 35mm）",
  "cameraAngle": "机位高低与角度（如 眼平微侧15° / 低机位仰拍显高）",
  "lighting": "推荐光位方向（如 45°侧逆光勾勒发丝）",
  "composition": "构图策略（如 右侧三分线 + 头顶留白15%）",
  "polylines": [
    [[480,180],[525,188],[552,225],[548,278],[515,316],[470,316],[438,278],[435,225],[480,180]],
    [[465,320],[420,355],[360,395],[335,510],[380,585]]
  ]
}
''';

  static Future<AiPoseExtraction> extractPoseFromReference({
    required AiColorConfig config,
    required Uint8List imageBytes,
    required bool verticalFraming,
    String userNote = '',
  }) async {
    final buf = StringBuffer()
      ..writeln('目标相机取景画幅：${verticalFraming ? '竖拍 2:3' : '横拍 3:2'}。')
      ..writeln('请从这张参考图中精准提取人物主体构图与动作的极简矢量姿势线框（polylines 坐标 0..1000），并给出专业导演提词、焦段、机位、光位与构图要点。');
    if (userNote.trim().isNotEmpty) {
      buf.writeln('用户补充说明：${userNote.trim()}');
    }

    final res = await AiColorService.callVisionJson(
      config: config,
      systemPrompt: _systemPrompt,
      userText: buf.toString(),
      imageBytesList: [imageBytes],
      maxImageEdge: 512,
      maxTokens: 2400,
      temperature: 0.20,
      readTimeout: const Duration(seconds: 75),
    );

    final root = res.json;
    final rawSegs = <PoseSegment>[];
    final polylines = root['polylines'];
    if (polylines is List) {
      for (final poly in polylines) {
        if (poly is! List || poly.length < 2) continue;
        for (var i = 0; i < poly.length - 1; i++) {
          final a = poly[i];
          final b = poly[i + 1];
          if (a is! List || b is! List || a.length < 2 || b.length < 2) continue;
          final x0 = (a[0] is num ? (a[0] as num).round() : 500).clamp(0, 1000);
          final y0 = (a[1] is num ? (a[1] as num).round() : 500).clamp(0, 1000);
          final x1 = (b[0] is num ? (b[0] as num).round() : 500).clamp(0, 1000);
          final y1 = (b[1] is num ? (b[1] as num).round() : 500).clamp(0, 1000);
          if ((x1 - x0).abs() + (y1 - y0).abs() < 4) continue;
          rawSegs.add(PoseSegment(x0, y0, x1, y1));
        }
      }
    }
    // 兼容模型直接返回 segments: [[x0,y0,x1,y1], ...]
    if (rawSegs.isEmpty && root['segments'] is List) {
      for (final s in (root['segments'] as List)) {
        if (s is! List || s.length < 4) continue;
        final x0 = (s[0] as num).round().clamp(0, 1000);
        final y0 = (s[1] as num).round().clamp(0, 1000);
        final x1 = (s[2] as num).round().clamp(0, 1000);
        final y1 = (s[3] as num).round().clamp(0, 1000);
        if ((x1 - x0).abs() + (y1 - y0).abs() < 4) continue;
        rawSegs.add(PoseSegment(x0, y0, x1, y1));
      }
    }
    if (rawSegs.length < 4) {
      throw StateError('AI 未能提取出有效人物线框（线段数过少），请换一张主体更清晰的参考图或更换视觉模型');
    }

    final clipped = rawSegs.length > 110 ? rawSegs.sublist(0, 110) : rawSegs;
    return AiPoseExtraction(
      name: ((root['name'] as String?)?.trim().isNotEmpty == true)
          ? (root['name'] as String).trim()
          : 'AI 构图姿势',
      category: ((root['category'] as String?)?.trim().isNotEmpty == true)
          ? (root['category'] as String).trim()
          : '氛围侧颜',
      segments: clipped,
      coachingTip: ((root['coachingTip'] as String?)?.trim().isNotEmpty == true)
          ? (root['coachingTip'] as String).trim()
          : '放松肩颈，身体微侧 30°，视线自然望向光源方向。',
      focalLength: (root['focalLength'] ?? '').toString().trim(),
      cameraAngle: (root['cameraAngle'] ?? '').toString().trim(),
      lighting: (root['lighting'] ?? '').toString().trim(),
      composition: (root['composition'] ?? '').toString().trim(),
      providerTag: res.providerTag,
    );
  }

  /// 一键居中并等比缩放至 0..1000 安全框（默认保留上下左右 10% 呼吸留白）。
  static List<PoseSegment> centerAndNormalize(List<PoseSegment> segs, {double targetFill = 0.78}) {
    if (segs.isEmpty) return segs;
    var minX = 1000, minY = 1000, maxX = 0, maxY = 0;
    for (final s in segs) {
      minX = math.min(minX, math.min(s.x0, s.x1));
      minY = math.min(minY, math.min(s.y0, s.y1));
      maxX = math.max(maxX, math.max(s.x0, s.x1));
      maxY = math.max(maxY, math.max(s.y0, s.y1));
    }
    final bw = (maxX - minX).clamp(1, 1000);
    final bh = (maxY - minY).clamp(1, 1000);
    final scale = (1000.0 * targetFill) / math.max(bw, bh);
    final cx = (minX + maxX) * 0.5;
    final cy = (minY + maxY) * 0.5;
    int tx(int x) => (500.0 + (x - cx) * scale).round().clamp(0, 1000);
    int ty(int y) => (500.0 + (y - cy) * scale).round().clamp(0, 1000);
    return [for (final s in segs) PoseSegment(tx(s.x0), ty(s.y0), tx(s.x1), ty(s.y1))];
  }

  /// 矢量水平镜像（永久写入线段坐标）。
  static List<PoseSegment> mirrorHorizontal(List<PoseSegment> segs) => [
        for (final s in segs) PoseSegment(1000 - s.x0, s.y0, 1000 - s.x1, s.y1),
      ];

  /// 围绕中心 (500, 500) 缩放矢量线段。
  static List<PoseSegment> scaleAroundCenter(List<PoseSegment> segs, double factor) {
    int tr(int v) => (500.0 + (v - 500.0) * factor).round().clamp(0, 1000);
    return [for (final s in segs) PoseSegment(tr(s.x0), tr(s.y0), tr(s.x1), tr(s.y1))];
  }
}
