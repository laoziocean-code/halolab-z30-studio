import 'dart:convert';
import 'dart:io';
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
    this.toneStyle = '',
    this.lightTip = '',
    this.scenes = const [],
    this.isCustom = false,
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
  final String toneStyle;
  final String lightTip;
  final List<String> scenes;
  final bool isCustom;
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

  /// Scales preset strength in `[0.0, 1.5]` while keeping hue angles intact.
  LrColorPreset scaled(double strength) {
    final s = strength.clamp(0.0, 1.5);
    double c1(double v) => (v * s).clamp(-1.0, 1.0);
    double c01(double v) => (v * s).clamp(0.0, 1.0);
    return LrColorPreset(
      id: id,
      name: name,
      category: category,
      tagline: tagline,
      swatches: swatches,
      toneStyle: toneStyle,
      lightTip: lightTip,
      scenes: scenes,
      isCustom: isCustom,
      exposure: c1(exposure),
      contrast: c1(contrast),
      highlights: c1(highlights),
      shadows: c1(shadows),
      whites: c1(whites),
      blacks: c1(blacks),
      temperature: c1(temperature),
      tint: c1(tint),
      saturation: c1(saturation),
      clarity: c1(clarity),
      dehaze: c1(dehaze),
      sharpen: c01(sharpen),
      vignette: c1(vignette),
      hslHue: hslHue.map(c1).toList(),
      hslSat: hslSat.map(c1).toList(),
      hslLum: hslLum.map(c1).toList(),
      gradingHue: List<double>.from(gradingHue),
      gradingSat: gradingSat.map(c01).toList(),
      gradingLum: gradingLum.map(c1).toList(),
      gradingBalance: c1(gradingBalance),
      grainLevel: c01(grainLevel),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'category': category,
        'tagline': tagline,
        'swatches': swatches,
        'toneStyle': toneStyle,
        'lightTip': lightTip,
        'scenes': scenes,
        'isCustom': isCustom,
        'exposure': exposure,
        'contrast': contrast,
        'highlights': highlights,
        'shadows': shadows,
        'whites': whites,
        'blacks': blacks,
        'temperature': temperature,
        'tint': tint,
        'saturation': saturation,
        'clarity': clarity,
        'dehaze': dehaze,
        'sharpen': sharpen,
        'vignette': vignette,
        'hslHue': hslHue,
        'hslSat': hslSat,
        'hslLum': hslLum,
        'gradingHue': gradingHue,
        'gradingSat': gradingSat,
        'gradingLum': gradingLum,
        'gradingBalance': gradingBalance,
        'grainLevel': grainLevel,
      };

  static List<double> _dList(Object? raw, int len) {
    if (raw is List) {
      return List<double>.generate(
        len,
        (i) => i < raw.length && raw[i] is num ? (raw[i] as num).toDouble() : 0.0,
      );
    }
    return List<double>.filled(len, 0.0);
  }

  factory LrColorPreset.fromJson(Map<String, dynamic> j) {
    double d(String k) => j[k] is num ? (j[k] as num).toDouble() : 0.0;
    final sw = (j['swatches'] is List)
        ? (j['swatches'] as List).whereType<num>().map((e) => e.toInt()).toList()
        : const <int>[];
    return LrColorPreset(
      id: j['id']?.toString() ?? 'custom_${DateTime.now().millisecondsSinceEpoch}',
      name: j['name']?.toString() ?? '自定义预设',
      category: j['category']?.toString() ?? '我的预设',
      tagline: j['tagline']?.toString() ?? '用户保存的自定义调色配方',
      swatches: sw.length == 3 ? sw : const [0xFF28D6C8, 0xFF6B8A99, 0xFFE6ECEF],
      toneStyle: j['toneStyle']?.toString() ?? '保存自色彩管理工作台的完整基础、HSL、分级与质感参数',
      lightTip: j['lightTip']?.toString() ?? '建议配合强度滑块（0%~150%）适配不同曝光场景',
      scenes: (j['scenes'] is List)
          ? (j['scenes'] as List).map((e) => e.toString()).toList()
          : const ['自定义', '个人风格'],
      isCustom: j['isCustom'] == true,
      exposure: d('exposure'),
      contrast: d('contrast'),
      highlights: d('highlights'),
      shadows: d('shadows'),
      whites: d('whites'),
      blacks: d('blacks'),
      temperature: d('temperature'),
      tint: d('tint'),
      saturation: d('saturation'),
      clarity: d('clarity'),
      dehaze: d('dehaze'),
      sharpen: d('sharpen'),
      vignette: d('vignette'),
      hslHue: _dList(j['hslHue'], 8),
      hslSat: _dList(j['hslSat'], 8),
      hslLum: _dList(j['hslLum'], 8),
      gradingHue: _dList(j['gradingHue'], 3),
      gradingSat: _dList(j['gradingSat'], 3),
      gradingLum: _dList(j['gradingLum'], 3),
      gradingBalance: d('gradingBalance'),
      grainLevel: d('grainLevel'),
    );
  }
}

/// 预设分类显示顺序
const List<String> kLrPresetCategories = [
  '全部',
  '收藏',
  '人像',
  '日系',
  '富士',
  '莫兰迪',
  '电影',
  '风光',
  '街拍',
  '夜景',
  '室内',
  '黑白',
];

/// 本地持久化自定义 LR 预设与收藏星标（同时记录 LR 与胶片 LUT ID）。
class LrPresetStore {
  static String get _storageDir {
    final appData = Platform.environment['APPDATA'] ?? Platform.environment['HOME'] ?? '.';
    return '$appData${Platform.pathSeparator}HaloLabZ30Studio';
  }

  static File get _file => File('$_storageDir${Platform.pathSeparator}lr_presets_prefs.json');

  static ({List<LrColorPreset> customPresets, Set<String> favorites}) load() {
    try {
      final f = _file;
      if (!f.existsSync()) return (customPresets: <LrColorPreset>[], favorites: <String>{});
      final decoded = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
      final list = (decoded['customPresets'] as List? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(LrColorPreset.fromJson)
          .toList();
      final favs = (decoded['favorites'] as List? ?? const []).map((e) => e.toString()).toSet();
      return (customPresets: list, favorites: favs);
    } catch (_) {
      return (customPresets: <LrColorPreset>[], favorites: <String>{});
    }
  }

  static void save({
    required List<LrColorPreset> customPresets,
    required Set<String> favorites,
  }) {
    try {
      final f = _file;
      f.parent.createSync(recursive: true);
      f.writeAsStringSync(jsonEncode({
        'customPresets': customPresets.map((p) => p.toJson()).toList(),
        'favorites': favorites.toList(),
      }));
    } catch (_) {}
  }
}

/// 40 套摄影师高频常用的专业 Lightroom 风格预设
/// 覆盖：人像(6) / 日系(5) / 富士(5) / 莫兰迪(4) / 电影(5) / 风光(5) / 街拍(4) / 夜景(2) / 室内(2) / 黑白(2)
const List<LrColorPreset> kBuiltInLrPresets = [
  // ==================== 1. 人像 (6) ====================
  LrColorPreset(
    id: 'lr_clean_portrait',
    name: '通透人像',
    category: '人像',
    tagline: '肤色白净红润 · 阴影柔和通透',
    toneStyle: '低反差提亮暗部，轻压橙黄饱和并提高肤色明度，整体干净耐看',
    lightTip: '窗边顺光、阴天户外最佳，正常曝光或 +0.3 EV',
    scenes: ['日常约拍', '室内人像', '清新写真'],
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
    id: 'lr_korean_cold_white',
    name: '韩系冷白皮',
    category: '人像',
    tagline: '精准去黄提亮 · 粉白通透肤质',
    toneStyle: '轻微冷色温配微量品红，明显提亮橙红明度并压低黄饱和，告别蜡黄',
    lightTip: '阴天散射光或白色室内补光最出片，避免强硬顶光',
    scenes: ['韩系写真', '浅色穿搭', '棚拍清纯'],
    swatches: [0xFFF6E8EA, 0xFFE7C5C8, 0xFFC0D4E4],
    exposure: 0.14,
    contrast: -0.12,
    highlights: -0.24,
    shadows: 0.30,
    whites: 0.16,
    blacks: 0.10,
    temperature: -0.10,
    tint: 0.08,
    saturation: -0.10,
    clarity: -0.14,
    sharpen: 0.16,
    hslHue: [0.02, -0.04, -0.06, 0.10, -0.06, -0.04, 0.0, 0.0],
    hslSat: [0.02, -0.14, -0.30, -0.24, -0.08, -0.10, -0.12, -0.06],
    hslLum: [0.10, 0.24, 0.14, 0.06, 0.06, 0.04, 0.0, 0.0],
    gradingHue: [220, 340, 210],
    gradingSat: [0.07, 0.05, 0.06],
    gradingLum: [0.06, 0.02, 0.04],
  ),
  LrColorPreset(
    id: 'lr_creamy_skin',
    name: '奶油肌柔肤',
    category: '人像',
    tagline: '柔滑高光滚降 · 温柔奶杏氛围',
    toneStyle: '低清晰度配合抬高黑位与柔和阴影，呈现温柔奶杏与丝绒皮肤质感',
    lightTip: '逆光发丝、浅色系穿搭、婚纱情侣与甜品店约拍绝配',
    scenes: ['情侣婚纱', '逆光温柔', '奶油探店'],
    swatches: [0xFFF8EDE2, 0xFFE6C8AE, 0xFFBDA08B],
    exposure: 0.12,
    contrast: -0.16,
    highlights: -0.26,
    shadows: 0.32,
    whites: 0.10,
    blacks: 0.16,
    temperature: 0.08,
    tint: 0.05,
    saturation: -0.10,
    clarity: -0.18,
    dehaze: -0.05,
    sharpen: 0.10,
    hslHue: [0.03, 0.04, -0.08, 0.06, 0.0, 0.0, 0.0, 0.0],
    hslSat: [0.04, -0.10, -0.26, -0.24, -0.10, -0.14, -0.12, -0.10],
    hslLum: [0.08, 0.22, 0.14, 0.08, 0.04, 0.02, 0.0, 0.0],
    gradingHue: [34, 38, 42],
    gradingSat: [0.08, 0.05, 0.10],
    gradingLum: [0.06, 0.02, 0.04],
  ),
  LrColorPreset(
    id: 'lr_sunset_portrait',
    name: '落日氛围人像',
    category: '人像',
    tagline: '琥珀暖光发丝 · 肤色红润立体',
    toneStyle: '高光注入暖金、阴影保持微冷青平衡，肤色立体且不发焦发脏',
    lightTip: '日落前 1 小时侧逆光最佳，测光略压 -0.3 EV 保夕阳细节',
    scenes: ['黄昏逆光', '海边夕阳', '草坪情绪'],
    swatches: [0xFFF0B27A, 0xFFD47B48, 0xFF475B73],
    exposure: 0.04,
    contrast: 0.08,
    highlights: -0.26,
    shadows: 0.22,
    whites: 0.08,
    blacks: -0.04,
    temperature: 0.20,
    tint: 0.06,
    saturation: 0.04,
    clarity: -0.04,
    vignette: -0.14,
    hslHue: [0.04, -0.03, -0.14, -0.12, 0.0, 0.0, 0.0, 0.0],
    hslSat: [0.10, 0.06, -0.06, -0.18, 0.04, -0.04, 0.0, 0.0],
    hslLum: [0.04, 0.14, 0.06, -0.06, -0.04, -0.06, 0.0, 0.0],
    gradingHue: [215, 32, 38],
    gradingSat: [0.10, 0.07, 0.18],
    gradingLum: [0.0, 0.02, 0.04],
  ),
  LrColorPreset(
    id: 'lr_editorial_portrait',
    name: '杂志棚拍人像',
    category: '人像',
    tagline: '压低背景杂色 · 高级时尚立体感',
    toneStyle: '强化微反差与肤质锐度，大幅收敛蓝绿紫背景色以凸显主体轮廓',
    lightTip: '单灯侧光、建筑阴影或纯色极简墙面表现极具杂志感',
    scenes: ['时尚穿搭', '棚拍肖像', '高级感特写'],
    swatches: [0xFF3A3D42, 0xFFC59B82, 0xFFE5DFDA],
    exposure: 0.02,
    contrast: 0.18,
    highlights: -0.18,
    shadows: 0.10,
    whites: 0.12,
    blacks: -0.12,
    temperature: 0.02,
    tint: 0.02,
    saturation: -0.16,
    clarity: 0.16,
    dehaze: 0.08,
    sharpen: 0.28,
    vignette: -0.18,
    hslHue: [0.02, 0.02, -0.06, 0.06, 0.0, 0.0, 0.0, 0.0],
    hslSat: [-0.04, -0.06, -0.26, -0.34, -0.24, -0.22, -0.30, -0.26],
    hslLum: [0.02, 0.12, -0.04, -0.12, -0.10, -0.10, -0.08, -0.06],
    gradingHue: [215, 34, 42],
    gradingSat: [0.08, 0.03, 0.06],
    gradingLum: [-0.04, 0.0, 0.02],
  ),
  LrColorPreset(
    id: 'lr_commercial_gray',
    name: '商业高级灰',
    category: '人像',
    tagline: '克制低饱和 · 立体清晰质感',
    toneStyle: '整体低饱和配冷灰暗部，清晰度与锐度克制提升，适合穿搭与商业人像',
    lightTip: '均匀散射光、灰白建筑或极简棚拍环境',
    scenes: ['商业穿搭', '人物访谈', '极简静物'],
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

  // ==================== 2. 日系 (5) ====================
  LrColorPreset(
    id: 'lr_jp_airy',
    name: '日系空气感',
    category: '日系',
    tagline: '清冷淡雅 · 低反差青蓝通透',
    toneStyle: '高光柔化、阴影明显抬高带清淡青蓝，黄绿降饱和透出呼吸感',
    lightTip: '晴天散射光、海边或校园白墙，建议 +0.3~0.7 EV 更清透',
    scenes: ['日系人像', '校园约拍', '日常碎片'],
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
    id: 'lr_jp_seaside_blue',
    name: '滨海青蓝调',
    category: '日系',
    tagline: '镰仓蓝天白浪 · 清爽海风质感',
    toneStyle: '蓝青通道往薄荷蓝微偏并提亮明度，阳光白净不刺眼',
    lightTip: '晴天海边、泳池、天台或蓝色电车站',
    scenes: ['海边旅拍', '夏日青春', '晴空风景'],
    swatches: [0xFF5CA8D6, 0xFF9AD4E8, 0xFFF6F8FA],
    exposure: 0.14,
    contrast: -0.06,
    highlights: -0.22,
    shadows: 0.26,
    whites: 0.16,
    blacks: 0.08,
    temperature: -0.12,
    tint: -0.04,
    saturation: -0.06,
    clarity: -0.06,
    dehaze: 0.06,
    hslHue: [0.0, 0.02, 0.06, 0.16, -0.08, -0.14, 0.0, 0.0],
    hslSat: [-0.04, -0.10, -0.22, -0.14, 0.18, 0.16, -0.10, -0.10],
    hslLum: [0.04, 0.16, 0.10, 0.08, 0.16, 0.12, 0.0, 0.0],
    gradingHue: [202, 196, 205],
    gradingSat: [0.14, 0.06, 0.08],
    gradingLum: [0.06, 0.02, 0.04],
  ),
  LrColorPreset(
    id: 'lr_jp_summer_sun',
    name: '午后阳炎',
    category: '日系',
    tagline: '明亮微过曝 · 暖白夏日记忆',
    toneStyle: '整体偏亮带轻微柔雾，阴影偏微青高光微暖，像日本夏日电影片段',
    lightTip: '午后斜阳、林荫道、白衬衫或便利店门口',
    scenes: ['夏日记忆', '阳光少女', '清甜旅拍'],
    swatches: [0xFFFFF4DA, 0xFFCDE0C9, 0xFF88B4C9],
    exposure: 0.18,
    contrast: -0.18,
    highlights: -0.20,
    shadows: 0.30,
    whites: 0.16,
    blacks: 0.18,
    temperature: 0.08,
    tint: -0.04,
    saturation: -0.08,
    clarity: -0.16,
    dehaze: -0.08,
    grainLevel: 0.08,
    hslHue: [0.0, 0.04, 0.08, 0.16, -0.06, -0.08, 0.0, 0.0],
    hslSat: [-0.04, -0.08, -0.14, -0.12, 0.06, 0.08, -0.12, -0.12],
    hslLum: [0.06, 0.18, 0.16, 0.12, 0.10, 0.08, 0.0, 0.0],
    gradingHue: [195, 55, 45],
    gradingSat: [0.10, 0.04, 0.10],
    gradingLum: [0.08, 0.04, 0.06],
  ),
  LrColorPreset(
    id: 'lr_jp_fresh_green',
    name: '透明感绿植',
    category: '日系',
    tagline: '清爽薄荷嫩绿 · 公园草坪神器',
    toneStyle: '把刺眼的黄绿色往柔和薄荷青绿引导并降饱和，同时提亮肤色分离',
    lightTip: '阴天草坪、树荫斑驳光、日系公园与茶园',
    scenes: ['森系约拍', '公园草坪', '植物小景'],
    swatches: [0xFFA8CFB8, 0xFF6DA68A, 0xFFF2EDE4],
    exposure: 0.12,
    contrast: -0.14,
    highlights: -0.26,
    shadows: 0.28,
    whites: 0.10,
    blacks: 0.12,
    temperature: -0.06,
    tint: -0.06,
    saturation: -0.10,
    clarity: -0.12,
    hslHue: [0.02, 0.03, 0.18, 0.22, -0.06, -0.06, 0.0, 0.0],
    hslSat: [0.04, -0.08, -0.20, -0.18, 0.08, -0.08, -0.16, -0.16],
    hslLum: [0.06, 0.20, 0.10, 0.04, 0.08, 0.06, 0.0, 0.0],
    gradingHue: [185, 160, 48],
    gradingSat: [0.12, 0.06, 0.06],
    gradingLum: [0.06, 0.02, 0.02],
  ),
  LrColorPreset(
    id: 'lr_jp_salt_minimal',
    name: '盐系极简',
    category: '日系',
    tagline: '干净无杂色 · 低对比白灰青',
    toneStyle: '大幅收敛暖黄与鲜艳色，仅保留清冷白灰与微弱青蓝，耐看治愈',
    lightTip: '室内极简空间、阴天街头、穿搭与静物摄影',
    scenes: ['盐系穿搭', '极简静物', '日常建筑'],
    swatches: [0xFFF2F4F5, 0xFFC5CDD4, 0xFF7D8C99],
    exposure: 0.12,
    contrast: -0.16,
    highlights: -0.22,
    shadows: 0.28,
    whites: 0.14,
    blacks: 0.14,
    temperature: -0.12,
    tint: 0.01,
    saturation: -0.26,
    clarity: -0.08,
    sharpen: 0.18,
    hslSat: [-0.14, -0.18, -0.34, -0.30, -0.10, -0.12, -0.28, -0.28],
    hslLum: [0.06, 0.18, 0.14, 0.08, 0.08, 0.06, 0.04, 0.04],
    gradingHue: [212, 210, 210],
    gradingSat: [0.10, 0.04, 0.04],
    gradingLum: [0.06, 0.02, 0.02],
  ),

  // ==================== 3. 富士风格 (5) ====================
  LrColorPreset(
    id: 'lr_fuji_cc',
    name: 'CC 经典正片',
    category: '富士',
    tagline: '致敬 Classic Chrome · 纪实清冷',
    toneStyle: '红绿降饱和、天空转沉稳青灰，暗部扎实克制，随拍即有杂志感',
    lightTip: '晴天强光影街道、阴天城市与建筑几何',
    scenes: ['人文扫街', '城市建筑', '旅拍纪实'],
    swatches: [0xFF3E4E59, 0xFF7A94A1, 0xFFD4B59E],
    exposure: -0.02,
    contrast: 0.14,
    highlights: -0.20,
    shadows: 0.12,
    whites: 0.08,
    blacks: -0.08,
    temperature: -0.04,
    tint: -0.02,
    saturation: -0.18,
    clarity: 0.14,
    dehaze: 0.10,
    sharpen: 0.22,
    grainLevel: 0.12,
    hslHue: [-0.04, -0.02, 0.10, 0.18, -0.12, -0.12, 0.0, 0.0],
    hslSat: [-0.14, -0.10, -0.24, -0.28, 0.06, -0.10, -0.22, -0.18],
    hslLum: [-0.06, 0.04, -0.08, -0.16, -0.06, -0.12, -0.08, -0.06],
    gradingHue: [204, 198, 42],
    gradingSat: [0.12, 0.04, 0.06],
    gradingLum: [-0.02, 0.0, 0.0],
  ),
  LrColorPreset(
    id: 'lr_fuji_nc',
    name: 'NC 复古负片',
    category: '富士',
    tagline: '致敬 Classic Neg · 青绿撞琥珀',
    toneStyle: '鲜明复古青绿阴影配暖橘红高光，反差利落带胶片故事张力',
    lightTip: '老街骑楼、阴雨天街头或午后斜阳最能出味道',
    scenes: ['复古街拍', '港风老城', '阴天大片'],
    swatches: [0xFF2B4A4A, 0xFFD46A4E, 0xFFE8CFB0],
    exposure: 0.0,
    contrast: 0.20,
    highlights: -0.18,
    shadows: 0.06,
    whites: 0.10,
    blacks: -0.04,
    temperature: 0.02,
    tint: -0.04,
    saturation: -0.08,
    clarity: 0.16,
    dehaze: 0.08,
    grainLevel: 0.16,
    hslHue: [-0.06, -0.04, 0.16, 0.26, -0.14, -0.14, 0.0, 0.0],
    hslSat: [0.14, 0.02, -0.18, -0.24, 0.08, -0.14, -0.18, -0.16],
    hslLum: [-0.10, 0.06, -0.06, -0.20, -0.08, -0.14, -0.06, -0.06],
    gradingHue: [176, 170, 38],
    gradingSat: [0.16, 0.06, 0.14],
    gradingLum: [-0.04, 0.0, 0.02],
  ),
  LrColorPreset(
    id: 'lr_fuji_nn',
    name: 'NN 怀旧负片',
    category: '富士',
    tagline: '致敬 Nostalgic Neg · 琥珀怀旧',
    toneStyle: '高光染上标志性温暖琥珀，阴影扎实带复古暖棕，极具七十年代韵味',
    lightTip: '下午斜阳、书店、复古穿搭与秋日街道',
    scenes: ['怀旧人像', '复古街拍', '秋日旅拍'],
    swatches: [0xFF5A4032, 0xFFC98C53, 0xFFF2D4A7],
    exposure: 0.04,
    contrast: 0.10,
    highlights: -0.22,
    shadows: 0.18,
    whites: 0.08,
    blacks: 0.04,
    temperature: 0.18,
    tint: 0.03,
    saturation: -0.06,
    clarity: 0.04,
    grainLevel: 0.14,
    vignette: -0.14,
    hslHue: [0.06, -0.04, -0.12, -0.08, -0.10, -0.08, 0.0, 0.0],
    hslSat: [0.10, 0.04, -0.04, -0.24, 0.04, -0.16, -0.18, -0.16],
    hslLum: [-0.04, 0.10, 0.06, -0.14, -0.08, -0.14, -0.06, -0.04],
    gradingHue: [30, 36, 40],
    gradingSat: [0.10, 0.08, 0.20],
    gradingLum: [0.0, 0.02, 0.04],
  ),
  LrColorPreset(
    id: 'lr_fuji_pro400h',
    name: 'PRO 400H 清透',
    category: '富士',
    tagline: '柔白奶油肤色 · 淡薄荷青绿',
    toneStyle: '模拟停产神卷 PRO 400H 的过曝宽容感，青绿清新、肤色柔和干净',
    lightTip: '逆光户外、草坪与海边，+0.3~0.5 EV 更有胶片奶油味',
    scenes: ['日系婚纱', '清新人像', '春夏旅拍'],
    swatches: [0xFFEAF2EE, 0xFF9AC7BE, 0xFFEAC7B8],
    exposure: 0.14,
    contrast: -0.16,
    highlights: -0.24,
    shadows: 0.30,
    whites: 0.12,
    blacks: 0.14,
    temperature: -0.04,
    tint: -0.05,
    saturation: -0.10,
    clarity: -0.14,
    grainLevel: 0.12,
    hslHue: [0.02, 0.02, 0.14, 0.20, -0.10, -0.10, 0.0, 0.0],
    hslSat: [0.02, -0.10, -0.22, -0.16, 0.10, 0.04, -0.14, -0.12],
    hslLum: [0.06, 0.20, 0.12, 0.06, 0.10, 0.06, 0.0, 0.0],
    gradingHue: [176, 178, 42],
    gradingSat: [0.12, 0.05, 0.06],
    gradingLum: [0.06, 0.02, 0.02],
  ),
  LrColorPreset(
    id: 'lr_fuji_astia',
    name: 'Astia 柔美肤色',
    category: '富士',
    tagline: '忠实微暖 · 讨喜软调反转片',
    toneStyle: '对比柔和但色彩依然明快饱满，肤色粉润自然，是最稳的富士挂机调',
    lightTip: '晴天、阴天、室内窗光全天候通用',
    scenes: ['日常人像', '旅行打卡', '美食探店'],
    swatches: [0xFFF3C6BA, 0xFF7FAEC7, 0xFFEFE4DB],
    exposure: 0.08,
    contrast: -0.04,
    highlights: -0.18,
    shadows: 0.22,
    whites: 0.10,
    blacks: 0.02,
    temperature: 0.04,
    tint: 0.03,
    saturation: 0.04,
    clarity: -0.06,
    sharpen: 0.18,
    hslHue: [0.02, 0.02, -0.04, 0.08, -0.06, -0.06, 0.0, 0.0],
    hslSat: [0.08, -0.02, -0.10, -0.06, 0.08, 0.06, -0.04, 0.0],
    hslLum: [0.04, 0.14, 0.06, 0.0, 0.04, -0.02, 0.0, 0.0],
    gradingHue: [210, 34, 38],
    gradingSat: [0.06, 0.04, 0.06],
    gradingLum: [0.02, 0.0, 0.02],
  ),

  // ==================== 4. 莫兰迪 (4) ====================
  LrColorPreset(
    id: 'lr_morandi_sage',
    name: '莫兰迪灰绿',
    category: '莫兰迪',
    tagline: '柔和雾灰鼠尾草 · 宁静高级感',
    toneStyle: '大幅柔化反差与鲜艳度，黑位微抬呈哑光雾感，绿意转为鼠尾草灰绿',
    lightTip: '室内绿植、花园、阴天穿搭或画廊美术馆',
    scenes: ['小红书穿搭', '家居静物', '文艺写真'],
    swatches: [0xFF8E9B8E, 0xFFC5C9BE, 0xFF4F5A52],
    exposure: 0.06,
    contrast: -0.18,
    highlights: -0.24,
    shadows: 0.24,
    whites: 0.04,
    blacks: 0.20,
    temperature: -0.04,
    tint: -0.04,
    saturation: -0.28,
    clarity: -0.10,
    dehaze: -0.06,
    hslHue: [0.0, 0.02, 0.16, 0.18, -0.06, -0.06, 0.0, 0.0],
    hslSat: [-0.22, -0.18, -0.36, -0.32, -0.24, -0.26, -0.30, -0.30],
    hslLum: [0.04, 0.10, 0.04, -0.04, 0.0, -0.04, 0.0, 0.0],
    gradingHue: [148, 130, 50],
    gradingSat: [0.12, 0.06, 0.06],
    gradingLum: [0.06, 0.02, 0.0],
  ),
  LrColorPreset(
    id: 'lr_morandi_dusty_rose',
    name: '雾霾粉紫',
    category: '莫兰迪',
    tagline: '低饱和干枯玫瑰 · 温柔油画感',
    toneStyle: '哑光黑位搭配微粉紫高光与灰调阴影，营造温柔浪漫的莫兰迪氛围',
    lightTip: '落日微光、花海、复古蕾丝穿搭或室内柔光',
    scenes: ['温柔人像', '花艺静物', '油画氛围'],
    swatches: [0xFFC8A6AA, 0xFF968594, 0xFFF0E4E1],
    exposure: 0.08,
    contrast: -0.20,
    highlights: -0.22,
    shadows: 0.26,
    whites: 0.06,
    blacks: 0.20,
    temperature: -0.02,
    tint: 0.12,
    saturation: -0.24,
    clarity: -0.14,
    dehaze: -0.05,
    hslHue: [-0.04, -0.04, -0.10, 0.08, 0.0, 0.08, -0.06, -0.08],
    hslSat: [-0.14, -0.18, -0.34, -0.38, -0.26, -0.22, -0.12, -0.12],
    hslLum: [0.08, 0.14, 0.08, -0.02, 0.02, 0.0, 0.06, 0.06],
    gradingHue: [275, 330, 345],
    gradingSat: [0.10, 0.06, 0.10],
    gradingLum: [0.06, 0.02, 0.02],
  ),
  LrColorPreset(
    id: 'lr_morandi_oat',
    name: '高级燕麦米',
    category: '莫兰迪',
    tagline: '亚麻奶油暖灰 · 治愈家居风',
    toneStyle: '去刺眼橙黄转为温柔燕麦米棕，整体哑光通透，非常适合极简穿搭',
    lightTip: '咖啡馆、米白家居、亚麻穿搭与木质桌面静物',
    scenes: ['探店打卡', '穿搭笔记', '家居美学'],
    swatches: [0xFFDCD0C0, 0xFFAFA090, 0xFF75685C],
    exposure: 0.08,
    contrast: -0.16,
    highlights: -0.22,
    shadows: 0.24,
    whites: 0.06,
    blacks: 0.18,
    temperature: 0.08,
    tint: 0.04,
    saturation: -0.26,
    clarity: -0.10,
    dehaze: -0.04,
    hslHue: [0.04, 0.04, -0.08, 0.04, 0.0, 0.0, 0.0, 0.0],
    hslSat: [-0.18, -0.18, -0.36, -0.40, -0.30, -0.30, -0.32, -0.28],
    hslLum: [0.06, 0.14, 0.12, 0.02, 0.02, 0.0, 0.02, 0.02],
    gradingHue: [34, 38, 42],
    gradingSat: [0.10, 0.06, 0.08],
    gradingLum: [0.06, 0.02, 0.02],
  ),
  LrColorPreset(
    id: 'lr_morandi_slate_blue',
    name: '静谧灰蓝',
    category: '莫兰迪',
    tagline: '雾感莫兰迪蓝 · 高冷艺术画报',
    toneStyle: '柔和雾感压制高光，主调偏向沉静板岩灰蓝，让杂乱背景瞬间统一',
    lightTip: '阴天海面、现代美术馆、雨后城市与冷系穿搭',
    scenes: ['建筑画报', '海边阴天', '冷系人像'],
    swatches: [0xFF6B7F8E, 0xFFA5B5C0, 0xFF394650],
    exposure: 0.04,
    contrast: -0.14,
    highlights: -0.26,
    shadows: 0.22,
    whites: 0.02,
    blacks: 0.20,
    temperature: -0.14,
    tint: 0.02,
    saturation: -0.30,
    clarity: -0.04,
    dehaze: -0.04,
    hslHue: [0.0, 0.0, 0.06, 0.14, -0.08, -0.08, 0.0, 0.0],
    hslSat: [-0.20, -0.18, -0.40, -0.36, -0.10, -0.08, -0.28, -0.28],
    hslLum: [0.04, 0.12, 0.06, -0.04, 0.04, 0.0, 0.0, 0.0],
    gradingHue: [212, 208, 214],
    gradingSat: [0.14, 0.06, 0.06],
    gradingLum: [0.05, 0.02, 0.0],
  ),

  // ==================== 5. 电影 (5) ====================
  LrColorPreset(
    id: 'lr_cine_teal_orange',
    name: '好莱坞青橙',
    category: '电影',
    tagline: '经典冷青暖橙分离 · 大片剧照感',
    toneStyle: '暗部深度青蓝，高光与橙黄肤色向暖橘聚拢，视觉张力与立体感拉满',
    lightTip: '黄昏城市、车流夜景、海边日落或强光影人像',
    scenes: ['电影剧照', '都市夜景', '大片旅拍'],
    swatches: [0xFF144B57, 0xFFE68A3E, 0xFFF4D0A4],
    exposure: 0.0,
    contrast: 0.22,
    highlights: -0.24,
    shadows: 0.14,
    whites: 0.12,
    blacks: -0.12,
    temperature: 0.02,
    tint: -0.02,
    saturation: 0.04,
    clarity: 0.18,
    dehaze: 0.14,
    vignette: -0.22,
    hslHue: [0.06, -0.04, -0.18, 0.24, -0.12, -0.18, 0.0, 0.0],
    hslSat: [0.08, 0.16, 0.04, -0.24, 0.20, 0.12, -0.20, -0.18],
    hslLum: [-0.04, 0.08, 0.02, -0.18, -0.06, -0.14, -0.10, -0.10],
    gradingHue: [192, 198, 34],
    gradingSat: [0.24, 0.08, 0.22],
    gradingLum: [-0.04, 0.0, 0.03],
  ),
  LrColorPreset(
    id: 'lr_cine_wkw_hk',
    name: '王家卫港风',
    category: '电影',
    tagline: '暖黄霓虹配墨绿暗部 · 迷离情绪',
    toneStyle: '阴影浓郁偏墨绿青，高光染上老式钨丝暖黄，配合轻颗粒更有胶片港味',
    lightTip: '老街骑楼、走廊灯管、茶餐厅暖灯或霓虹夜市',
    scenes: ['港风街拍', '情绪夜景', '复古人像'],
    swatches: [0xFF1F3B33, 0xFFD99B38, 0xFFB83B32],
    exposure: -0.02,
    contrast: 0.16,
    highlights: -0.20,
    shadows: 0.10,
    whites: 0.06,
    blacks: -0.06,
    temperature: 0.12,
    tint: -0.08,
    saturation: 0.06,
    clarity: 0.08,
    dehaze: 0.06,
    grainLevel: 0.20,
    vignette: -0.24,
    hslHue: [-0.04, -0.06, -0.04, 0.14, -0.10, -0.10, 0.0, 0.0],
    hslSat: [0.18, 0.06, 0.04, -0.08, 0.10, -0.12, -0.12, -0.08],
    hslLum: [-0.08, 0.06, 0.04, -0.16, -0.10, -0.16, -0.08, -0.06],
    gradingHue: [148, 136, 46],
    gradingSat: [0.22, 0.08, 0.18],
    gradingLum: [-0.04, 0.0, 0.03],
  ),
  LrColorPreset(
    id: 'lr_cine_2383',
    name: '2383 影院暖调',
    category: '电影',
    tagline: '模拟柯达印片 · 沉稳银幕质感',
    toneStyle: '扎实克制的青灰阴影配合醇厚暖金高光，宽画幅电影叙事感极强',
    lightTip: '白天侧光、窗边光束、人文旅拍与人物特写',
    scenes: ['银幕叙事', '旅拍记录', '情绪人像'],
    swatches: [0xFF21313D, 0xFF8C735B, 0xFFE8C8A0],
    exposure: 0.02,
    contrast: 0.18,
    highlights: -0.22,
    shadows: 0.08,
    whites: 0.08,
    blacks: -0.10,
    temperature: 0.10,
    tint: 0.01,
    saturation: -0.10,
    clarity: 0.12,
    dehaze: 0.08,
    grainLevel: 0.14,
    vignette: -0.18,
    hslHue: [0.02, -0.02, -0.08, 0.14, -0.10, -0.10, 0.0, 0.0],
    hslSat: [0.04, 0.02, -0.14, -0.24, 0.06, -0.10, -0.16, -0.14],
    hslLum: [-0.04, 0.06, 0.02, -0.18, -0.08, -0.14, -0.08, -0.06],
    gradingHue: [200, 190, 38],
    gradingSat: [0.16, 0.05, 0.14],
    gradingLum: [-0.04, 0.0, 0.02],
  ),
  LrColorPreset(
    id: 'lr_cine_bleach',
    name: '漂白绕过冷峻',
    category: '电影',
    tagline: '高反差低饱和 · 硬派银盐金属',
    toneStyle: '模拟电影洗印漂白绕过工艺，强明暗对比叠加低饱和冷峻银灰',
    lightTip: '阴天、工业废土风建筑、机车街头与硬派肖像',
    scenes: ['硬派街拍', '工业建筑', '暗调情绪'],
    swatches: [0xFF1E2429, 0xFF606D75, 0xFFC5CCD0],
    exposure: -0.04,
    contrast: 0.30,
    highlights: -0.16,
    shadows: -0.06,
    whites: 0.16,
    blacks: -0.18,
    temperature: -0.08,
    tint: 0.01,
    saturation: -0.42,
    clarity: 0.28,
    dehaze: 0.18,
    sharpen: 0.24,
    grainLevel: 0.18,
    vignette: -0.24,
    gradingHue: [206, 200, 48],
    gradingSat: [0.12, 0.04, 0.06],
    gradingLum: [-0.06, 0.0, 0.02],
  ),
  LrColorPreset(
    id: 'lr_cine_wes_pastel',
    name: 'Wes 复古粉黄',
    category: '电影',
    tagline: '对称童话配色 · 明快暖黄柔粉',
    toneStyle: '明朗轻盈的反差搭配奶油黄高光与粉青配色，充满对称电影美学趣味',
    lightTip: '晴天色彩鲜明的建筑、游乐园、复古旅店与糖果穿搭',
    scenes: ['建筑美学', '色彩旅拍', '甜酷穿搭'],
    swatches: [0xFFF4D9A0, 0xFFE8A5A8, 0xFF7CB8B5],
    exposure: 0.12,
    contrast: -0.08,
    highlights: -0.20,
    shadows: 0.28,
    whites: 0.12,
    blacks: 0.12,
    temperature: 0.14,
    tint: 0.08,
    saturation: -0.04,
    clarity: -0.08,
    hslHue: [-0.04, 0.04, -0.04, 0.16, -0.10, -0.12, -0.04, 0.0],
    hslSat: [0.10, 0.02, 0.08, -0.10, 0.16, 0.08, 0.0, 0.0],
    hslLum: [0.06, 0.16, 0.14, 0.08, 0.10, 0.08, 0.0, 0.0],
    gradingHue: [188, 42, 46],
    gradingSat: [0.08, 0.06, 0.14],
    gradingLum: [0.06, 0.02, 0.04],
  ),

  // ==================== 6. 风光 (5) ====================
  LrColorPreset(
    id: 'lr_golden_hour',
    name: '黄金日落',
    category: '风光',
    tagline: '暖金夕阳光晕 · 冷暖层次分明',
    toneStyle: '拉高色温并增强橙黄饱和，冷蓝阴影衬托暖金晚霞，层次通透',
    lightTip: '日出日落黄金一小时、海岸线与山野逆光',
    scenes: ['晚霞风光', '海边日落', '秋日山野'],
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
    id: 'lr_forest_emerald',
    name: '森系青绿',
    category: '风光',
    tagline: '压黄转深青绿 · 电影森林质感',
    toneStyle: '压低绿色明度并大幅右移向深青翡翠，阴影微冷、高光略暖',
    lightTip: '阴天森林、峡谷溪流、徒步山野与雨后竹林',
    scenes: ['森林徒步', '山川湖泊', '森系旅拍'],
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
    id: 'lr_alpine_ice',
    name: '雪山冰蓝',
    category: '风光',
    tagline: '清冽剔透冰川 · 纯净高动态',
    toneStyle: '冷白干净高光配合深邃冰川蓝，适度去朦胧提升远山清晰度',
    lightTip: '雪山、高原湖泊、冰川与冬日雾凇风光',
    scenes: ['雪山高原', '冰川湖泊', '冬日风光'],
    swatches: [0xFF1D4F7A, 0xFF7CB9E8, 0xFFF2F7FC],
    exposure: 0.06,
    contrast: 0.14,
    highlights: -0.26,
    shadows: 0.22,
    whites: 0.18,
    blacks: -0.08,
    temperature: -0.20,
    tint: 0.02,
    saturation: 0.02,
    clarity: 0.18,
    dehaze: 0.18,
    sharpen: 0.26,
    hslHue: [0.0, 0.0, 0.0, 0.10, -0.06, -0.08, 0.0, 0.0],
    hslSat: [-0.08, -0.10, -0.24, -0.20, 0.18, 0.20, -0.10, -0.10],
    hslLum: [0.0, 0.04, 0.0, -0.08, 0.04, -0.06, 0.0, 0.0],
    gradingHue: [210, 212, 206],
    gradingSat: [0.16, 0.06, 0.08],
    gradingLum: [-0.02, 0.0, 0.04],
  ),
  LrColorPreset(
    id: 'lr_autumn_amber',
    name: '秋日琥珀',
    category: '风光',
    tagline: '浓郁红枫银杏 · 沉稳焦糖秋意',
    toneStyle: '将绿叶自然过渡为金黄焦糖，红橙饱满但暗部扎实不艳俗',
    lightTip: '秋季银杏、枫叶大道、草原夕阳与山林栈道',
    scenes: ['秋日红叶', '银杏大道', '季节旅拍'],
    swatches: [0xFFB84C27, 0xFFD9963B, 0xFF3E352D],
    exposure: 0.02,
    contrast: 0.14,
    highlights: -0.20,
    shadows: 0.16,
    whites: 0.08,
    blacks: -0.08,
    temperature: 0.18,
    tint: 0.05,
    saturation: 0.06,
    clarity: 0.14,
    dehaze: 0.10,
    vignette: -0.18,
    hslHue: [0.04, -0.06, -0.26, -0.34, -0.06, -0.06, 0.0, 0.0],
    hslSat: [0.14, 0.18, 0.10, -0.26, -0.10, -0.12, -0.18, -0.18],
    hslLum: [-0.04, 0.08, 0.02, -0.14, -0.08, -0.12, -0.06, -0.06],
    gradingHue: [28, 34, 42],
    gradingSat: [0.12, 0.06, 0.16],
    gradingLum: [-0.03, 0.0, 0.03],
  ),
  LrColorPreset(
    id: 'lr_clear_sky',
    name: '通透蓝天',
    category: '风光',
    tagline: '一键去灰通透 · 明亮旅行打卡',
    toneStyle: '适度去朦胧与对比增强，提亮阴影并加深蔚蓝天空，直出干净抓眼',
    lightTip: '晴天多云、海岛度假、城市天际线与轻雾远山',
    scenes: ['海岛度假', '城市打卡', '晴日风景'],
    swatches: [0xFF2874C8, 0xFF6FB1E8, 0xFFEAF3FA],
    exposure: 0.08,
    contrast: 0.14,
    highlights: -0.24,
    shadows: 0.24,
    whites: 0.14,
    blacks: -0.06,
    temperature: -0.04,
    tint: 0.0,
    saturation: 0.08,
    clarity: 0.16,
    dehaze: 0.20,
    sharpen: 0.22,
    hslHue: [0.0, 0.0, 0.04, 0.08, -0.06, -0.06, 0.0, 0.0],
    hslSat: [0.06, 0.04, 0.0, 0.08, 0.16, 0.22, 0.0, 0.0],
    hslLum: [0.0, 0.06, 0.04, -0.02, 0.02, -0.12, 0.0, 0.0],
    gradingHue: [210, 0, 42],
    gradingSat: [0.06, 0.0, 0.04],
    gradingLum: [0.0, 0.0, 0.02],
  ),

  // ==================== 7. 街拍 (4) ====================
  LrColorPreset(
    id: 'lr_leica_rich',
    name: '徕卡德味',
    category: '街拍',
    tagline: '深沉厚重暗部 · 浓郁高微反差',
    toneStyle: '高微反差配深邃暗部与油润红蓝，锐利干脆充满德系旁轴味道',
    lightTip: '晴天强侧光、老城街道、复古招牌与局部光束',
    scenes: ['人文扫街', '光影街头', '复古建筑'],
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
    id: 'lr_street_doc',
    name: '纪实街头',
    category: '街拍',
    tagline: '微褪黑场 · 硬朗街头故事感',
    toneStyle: '轻微褪色黑场配高清晰度，压低杂色突出人物动作与街道线条',
    lightTip: '阴天扫街、地铁车站、市井烟火与人文特写',
    scenes: ['街头人文', '纪实抓拍', '城市漫步'],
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
  LrColorPreset(
    id: 'lr_street_rain_concrete',
    name: '雨后水泥',
    category: '街拍',
    tagline: '冷湿钢灰柏油 · 清冷赛博倒影',
    toneStyle: '强化水泥路面反光与暗部冷蓝青，少量红橙指示灯点缀画面',
    lightTip: '雨天、阴湿夜晚路面、高架桥下与玻璃幕墙倒影',
    scenes: ['雨天扫街', '现代建筑', '冷峻夜景'],
    swatches: [0xFF2D3942, 0xFF607482, 0xFFC96B52],
    exposure: -0.02,
    contrast: 0.20,
    highlights: -0.26,
    shadows: 0.20,
    whites: 0.12,
    blacks: -0.10,
    temperature: -0.16,
    tint: 0.0,
    saturation: -0.18,
    clarity: 0.22,
    dehaze: 0.18,
    sharpen: 0.24,
    vignette: -0.18,
    hslSat: [0.14, 0.06, -0.22, -0.28, 0.14, 0.08, -0.16, -0.16],
    gradingHue: [204, 210, 214],
    gradingSat: [0.18, 0.08, 0.06],
    gradingLum: [-0.04, 0.0, 0.0],
  ),
  LrColorPreset(
    id: 'lr_street_vintage_brown',
    name: '复古暖棕',
    category: '街拍',
    tagline: '理光 GR 风格 · 温暖怀旧胶感',
    toneStyle: '扎实暖棕阴影配轻颗粒，红色与琥珀浓郁，自带街角胶片日记感',
    lightTip: '午后老街、砖墙光影、复古咖啡车与二手书店',
    scenes: ['复古扫街', '城市漫游', '老城日记'],
    swatches: [0xFF47372E, 0xFF9C7254, 0xFFE3C8A8],
    exposure: 0.02,
    contrast: 0.14,
    highlights: -0.18,
    shadows: 0.14,
    whites: 0.08,
    blacks: 0.06,
    temperature: 0.16,
    tint: 0.03,
    saturation: -0.12,
    clarity: 0.14,
    dehaze: 0.08,
    grainLevel: 0.16,
    vignette: -0.20,
    hslHue: [0.02, -0.02, -0.10, -0.14, -0.08, -0.08, 0.0, 0.0],
    hslSat: [0.10, 0.04, -0.08, -0.28, -0.12, -0.18, -0.20, -0.18],
    hslLum: [-0.04, 0.08, 0.02, -0.16, -0.10, -0.14, -0.08, -0.06],
    gradingHue: [28, 34, 40],
    gradingSat: [0.14, 0.08, 0.14],
    gradingLum: [-0.02, 0.02, 0.02],
  ),

  // ==================== 8. 夜景 (2) ====================
  LrColorPreset(
    id: 'lr_blue_night',
    name: '蓝调夜景',
    category: '夜景',
    tagline: '压制霓虹高光 · 冷青通透暗部',
    toneStyle: '强力拉回高光灯牌并提亮暗部，蓝调天空纯净通透、灯火温暖',
    lightTip: '日落后半小时蓝调时刻、城市天际线与桥梁车流',
    scenes: ['蓝调黄昏', '城市夜景', '夜街漫步'],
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
    id: 'lr_neon_cyber',
    name: '霓虹赛博',
    category: '夜景',
    tagline: '青蓝洋红撞色 · 科幻夜雨霓虹',
    toneStyle: '将蓝色拉向电青并强化洋红紫通道，高光压制保留饱满霓虹字色',
    lightTip: '商圈霓虹招牌、雨夜反光街头与夜拍赛博人像',
    scenes: ['赛博夜景', '霓虹招牌', '潮酷夜拍'],
    swatches: [0xFF0E1B3A, 0xFF19C4C8, 0xFFE63E9C],
    exposure: 0.04,
    contrast: 0.22,
    highlights: -0.34,
    shadows: 0.26,
    whites: 0.14,
    blacks: -0.14,
    temperature: -0.20,
    tint: 0.16,
    saturation: 0.14,
    clarity: 0.22,
    dehaze: 0.18,
    sharpen: 0.24,
    vignette: -0.22,
    hslHue: [-0.08, 0.0, 0.0, 0.18, -0.14, -0.16, 0.10, 0.08],
    hslSat: [0.16, 0.08, -0.08, -0.22, 0.28, 0.26, 0.26, 0.28],
    hslLum: [0.06, 0.04, 0.0, -0.10, 0.10, 0.04, 0.10, 0.12],
    gradingHue: [200, 290, 325],
    gradingSat: [0.24, 0.10, 0.20],
    gradingLum: [-0.04, 0.0, 0.02],
  ),

  // ==================== 9. 室内 (2) ====================
  LrColorPreset(
    id: 'lr_cream_indoor',
    name: '奶油室内',
    category: '室内',
    tagline: '去室内黄气 · 温柔奶白软光',
    toneStyle: '精准压低黄橙杂色并抬高阴影，让暗淡白墙瞬间变干净奶油色',
    lightTip: '室内灯光、咖啡店、居家记录与浅色美食',
    scenes: ['室内探店', '奶油家居', '日常美食'],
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
    id: 'lr_cafe_wood',
    name: '咖啡馆木质',
    category: '室内',
    tagline: '温润焦糖暖调 · 美食书店氛围',
    toneStyle: '保留暖黄氛围但压制暗部浑浊，突出咖啡油脂与木质纹理质感',
    lightTip: '木质咖啡店、西餐厅暖光、甜品特写与书店角落',
    scenes: ['咖啡探店', '美食特写', '书店氛围'],
    swatches: [0xFF3E2D24, 0xFF9C6F4D, 0xFFE6CEB5],
    exposure: 0.04,
    contrast: 0.10,
    highlights: -0.22,
    shadows: 0.20,
    whites: 0.08,
    blacks: 0.02,
    temperature: 0.16,
    tint: 0.04,
    saturation: 0.02,
    clarity: 0.14,
    sharpen: 0.22,
    vignette: -0.18,
    hslHue: [0.04, -0.02, -0.10, 0.08, 0.0, 0.0, 0.0, 0.0],
    hslSat: [0.10, 0.12, -0.04, -0.24, -0.16, -0.18, -0.20, -0.18],
    hslLum: [0.02, 0.10, 0.04, -0.10, -0.06, -0.08, -0.04, -0.04],
    gradingHue: [32, 36, 40],
    gradingSat: [0.14, 0.06, 0.12],
    gradingLum: [-0.02, 0.02, 0.02],
  ),

  // ==================== 10. 黑白 (2) ====================
  LrColorPreset(
    id: 'lr_cinema_bw',
    name: '高反差黑白',
    category: '黑白',
    tagline: '银盐明暗层次 · 强烈电影情绪',
    toneStyle: '深邃黑位与清亮高光拉开张力，清晰度与细微颗粒强化雕塑感',
    lightTip: '强侧光建筑、逆光剪影与强烈情绪肖像',
    scenes: ['黑白人文', '光影建筑', '情绪肖像'],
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
    id: 'lr_soft_matte_bw',
    name: '柔和银灰黑白',
    category: '黑白',
    tagline: '绵密中灰阶调 · 温柔胶片哑光',
    toneStyle: '黑位微抬不死黑，保留丰富灰阶过渡与温柔颗粒，极耐看纪实黑白',
    lightTip: '阴天散射光、窗边人物特写、老街与静物记录',
    scenes: ['温柔肖像', '日常纪实', '极简静物'],
    swatches: [0xFF3A3D42, 0xFF8E9299, 0xFFE3E5E8],
    exposure: 0.06,
    contrast: 0.08,
    highlights: -0.20,
    shadows: 0.22,
    whites: 0.10,
    blacks: 0.16,
    temperature: 0.0,
    tint: 0.0,
    saturation: -1.0,
    clarity: 0.08,
    dehaze: 0.0,
    sharpen: 0.16,
    vignette: -0.12,
    grainLevel: 0.14,
  ),
];

final Float32List _srgbToLinLut = () {
  final t = Float32List(256);
  for (var i = 0; i < 256; i++) {
    final s = i / 255.0;
    t[i] = s <= 0.04045 ? s / 12.92 : math.pow((s + 0.055) / 1.055, 2.4).toDouble();
  }
  return t;
}();

double _linToSrgbScalar(double l) {
  if (l <= 0.0) return 0.0;
  if (l >= 1.0) return 1.0;
  return l <= 0.0031308 ? l * 12.92 : 1.055 * math.pow(l, 1.0 / 2.4) - 0.055;
}

double _smoothstep(double e0, double e1, double x) {
  final t = ((x - e0) / (e1 - e0)).clamp(0.0, 1.0);
  return t * t * (3.0 - 2.0 * t);
}

/// Applies Lightroom-grade Linear-Light Exposure, White Balance, Soft Highlight Rolloff,
/// Edge-aware Local Shadows/Highlights recovery, Whites/Blacks anchoring, and Natural S-Curve Contrast.
///
/// Crucially protects deep blacks (e.g. black coats) from turning muddy gray, and preserves
/// local contrast so backlit portraits stay crisp and three-dimensional.
void applyLrBasicToneRgba({
  required Uint8List rgba,
  required int w,
  required int h,
  double exposure = 0.0, // -1..1 (maps cleanly to -2..+2 EV, matching UI)
  double contrast = 0.0, // -1..1
  double highlights = 0.0, // -1..1
  double shadows = 0.0, // -1..1
  double whites = 0.0, // -1..1
  double blacks = 0.0, // -1..1
  double temperature = 0.0, // -1..1
  double tint = 0.0, // -1..1
}) {
  final n = w * h;
  if (n <= 0 || rgba.length < n * 4) return;
  final hasBasic = exposure.abs() > 1e-4 ||
      contrast.abs() > 1e-4 ||
      highlights.abs() > 1e-4 ||
      shadows.abs() > 1e-4 ||
      whites.abs() > 1e-4 ||
      blacks.abs() > 1e-4 ||
      temperature.abs() > 1e-4 ||
      tint.abs() > 1e-4;
  if (!hasBasic) return;

  final ev = exposure.clamp(-1.0, 1.0) * 2.0;
  final expGain = math.pow(2.0, ev).toDouble();

  // Gentle luminance-preserving WB multipliers in linear space
  final tShift = temperature.clamp(-1.0, 1.0) * 0.22;
  final gShift = tint.clamp(-1.0, 1.0) * 0.16;
  var rGain = 1.0 + tShift + gShift * 0.4;
  var gGain = 1.0 - gShift;
  var bGain = 1.0 - tShift + gShift * 0.4;
  final lNorm = 0.2126 * rGain + 0.7152 * gGain + 0.0722 * bGain;
  if (lNorm > 0.05) {
    rGain = (rGain / lNorm) * expGain;
    gGain = (gGain / lNorm) * expGain;
    bGain = (bGain / lNorm) * expGain;
  } else {
    rGain = expGain;
    gGain = expGain;
    bGain = expGain;
  }

  final linR = Float32List(n);
  final linG = Float32List(n);
  final linB = Float32List(n);
  final useLocal = (shadows.abs() > 1e-3 || highlights.abs() > 1e-3) && w >= 8 && h >= 8;
  final dispLuma = useLocal ? Float32List(n) : Float32List(0);

  // Soft shoulder rolloff prevents hard digital clipping above linear 0.72 when lifting exposure
  double softRolloff(double v) {
    if (v <= 0.72) return v < 0.0 ? 0.0 : v;
    final excess = v - 0.72;
    return 0.72 + 0.28 * (excess / (excess + 0.28));
  }

  for (var i = 0; i < n; i++) {
    final o = i * 4;
    var r = _srgbToLinLut[rgba[o]] * rGain;
    var g = _srgbToLinLut[rgba[o + 1]] * gGain;
    var b = _srgbToLinLut[rgba[o + 2]] * bGain;

    if (expGain > 1.01) {
      r = softRolloff(r);
      g = softRolloff(g);
      b = softRolloff(b);
    } else {
      r = r.clamp(0.0, 1.0);
      g = g.clamp(0.0, 1.0);
      b = b.clamp(0.0, 1.0);
    }

    linR[i] = r;
    linG[i] = g;
    linB[i] = b;
    if (useLocal) {
      final y = (0.2126 * r + 0.7152 * g + 0.0722 * b).clamp(0.0, 1.0);
      dispLuma[i] = _linToSrgbScalar(y);
    }
  }

  // Edge-preserving local shadow/highlight illumination field (fast O(WH) separable box blur)
  final shAmt = shadows.clamp(-1.0, 1.0);
  final hiAmt = highlights.clamp(-1.0, 1.0);
  Float32List? localLuma;
  if (useLocal) {
    final rad = (math.min(w, h) * 0.025).round().clamp(4, 22);
    localLuma = _boxBlur1D(dispLuma, w, h, rad);
  }

  final hasWhitesBlacks = whites.abs() > 1e-3 || blacks.abs() > 1e-3;
  final wShift = whites.clamp(-1.0, 1.0) * 0.14;
  final bShift = blacks.clamp(-1.0, 1.0) * 0.10;
  final cAmt = contrast.clamp(-1.0, 1.0);
  // Subtle vibrancy protection when lifting shadows strongly so skin doesn't wash out
  final satProtect = shAmt > 0.1 ? (1.0 + shAmt * 0.10) : 1.0;

  for (var i = 0; i < n; i++) {
    var r = linR[i];
    var g = linG[i];
    var b = linB[i];

    if (useLocal && localLuma != null) {
      final yDisp = dispLuma[i];
      // Blend pixel and local average so textures stay crisp while preventing halos
      final yField = yDisp * 0.45 + localLuma[i] * 0.55;

      double stopDelta = 0.0;
      if (shAmt.abs() > 1e-3) {
        // Protect true deep blacks (<0.05) so black coats stay rich black instead of turning gray
        final blackGuard = _smoothstep(0.03, 0.13, yDisp);
        final shWeight = math.pow((1.0 - yField / 0.62).clamp(0.0, 1.0), 1.6).toDouble() * blackGuard;
        stopDelta += shAmt * 1.45 * shWeight;
      }
      if (hiAmt.abs() > 1e-3) {
        final hiWeight = math.pow(((yField - 0.44) / 0.56).clamp(0.0, 1.0), 1.55).toDouble();
        stopDelta += hiAmt * 1.35 * hiWeight;
      }

      if (stopDelta.abs() > 1e-3) {
        final mul = math.pow(2.0, stopDelta).toDouble();
        r = (r * mul).clamp(0.0, 1.0);
        g = (g * mul).clamp(0.0, 1.0);
        b = (b * mul).clamp(0.0, 1.0);
      }
    }

    // Optional subtle saturation compensation when recovering deep shadows
    if (satProtect > 1.005) {
      final y = 0.2126 * r + 0.7152 * g + 0.0722 * b;
      r = (y + (r - y) * satProtect).clamp(0.0, 1.0);
      g = (y + (g - y) * satProtect).clamp(0.0, 1.0);
      b = (y + (b - y) * satProtect).clamp(0.0, 1.0);
    }

    // Convert linear -> perceptual display space (0..1) for smooth Whites/Blacks & S-curve Contrast
    var sr = _linToSrgbScalar(r);
    var sg = _linToSrgbScalar(g);
    var sb = _linToSrgbScalar(b);

    if (hasWhitesBlacks) {
      double applyWB(double v) {
        // Blacks shift concentrated near toe (0..0.38)
        final bw = math.pow((1.0 - v / 0.42).clamp(0.0, 1.0), 1.5).toDouble();
        // Whites shift concentrated near shoulder (0.58..1.0)
        final ww = math.pow(((v - 0.56) / 0.44).clamp(0.0, 1.0), 1.4).toDouble();
        return (v + bShift * bw + wShift * ww).clamp(0.0, 1.0);
      }

      sr = applyWB(sr);
      sg = applyWB(sg);
      sb = applyWB(sb);
    }

    if (cAmt.abs() > 1e-3) {
      // Smooth S-curve contrast around mid-gray (0.5) using sine lobe so highlights/shadows never clip abruptly
      double applyContrast(double v) {
        final s = math.sin(v * math.pi * 2.0) * (-0.115 * cAmt);
        return (v + s).clamp(0.0, 1.0);
      }

      sr = applyContrast(sr);
      sg = applyContrast(sg);
      sb = applyContrast(sb);
    }

    final o = i * 4;
    rgba[o] = (sr * 255.0).round().clamp(0, 255);
    rgba[o + 1] = (sg * 255.0).round().clamp(0, 255);
    rgba[o + 2] = (sb * 255.0).round().clamp(0, 255);
  }
}

/// Estimates robust automatic white balance `(temperature, tint)` in `[-0.35, 0.35]`.
/// Ignores deep blacks, clipped windows/highlights, and strongly chromatic objects
/// (so dark coats or blue skies do not skew skin tones).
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
    // Ignore deep blacks and near-clipped highlights
    if (y < 38 || y > 228) continue;
    // Ignore heavily saturated objects (neon signs, red dresses, blue sky)
    final maxC = math.max(r, math.max(g, b));
    final minC = math.min(r, math.min(g, b));
    if (maxC > 0 && (maxC - minC) / maxC > 0.45) continue;
    sr += _srgbToLinLut[r];
    sg += _srgbToLinLut[g];
    sb += _srgbToLinLut[b];
    count++;
  }
  if (count < 24) return (temperature: 0.0, tint: 0.0);
  final mr = sr / count;
  final mg = sg / count;
  final mb = sb / count;
  final gray = (mr + mg + mb) / 3.0;
  if (gray < 0.01) return (temperature: 0.0, tint: 0.0);
  final temp = (((mb - mr) / gray) * 0.58).clamp(-0.35, 0.35);
  final tint = (((mg - (mr + mb) * 0.5) / gray) * 0.55).clamp(-0.30, 0.30);
  return (temperature: temp, tint: tint);
}

/// Lightroom-style Auto Tone parameters (balanced & crisp, simulates exposure first before balancing highlights/shadows).
typedef AutoToneResult = ({
  double exposure, // -1..1 (displayed as -2..+2 EV)
  double contrast, // -1..1
  double highlights, // -1..1
  double shadows, // -1..1
  double whites, // -1..1
  double blacks, // -1..1
});

/// Estimates natural, Lightroom-like Auto Tone adjustments from an ungraded RGBA8 image.
///
/// Key improvements over naive histogram stretching:
/// 1. Ignores crushed blacks (e.g. black clothing) and clipped bright windows when measuring subject exposure.
/// 2. Solves `exposure` first in linear light, then **simulates** the exposed histogram before computing
///    `highlights`, `shadows`, `whites`, `blacks`, and `contrast` so parameters never fight each other.
/// 3. Keeps black point rich and contrast crisp (never stacks negative contrast + lifted blacks).
AutoToneResult estimateAutoTone(Uint8List rgba, int w, int h) {
  final n = w * h;
  if (n <= 0 || rgba.length < n * 4) {
    return (exposure: 0.0, contrast: 0.0, highlights: 0.0, shadows: 0.0, whites: 0.0, blacks: 0.0);
  }

  final step = math.max(1, math.sqrt(n / 14000).floor());
  final cx0 = (w * 0.22).round();
  final cx1 = (w * 0.78).round();
  final cy0 = (h * 0.16).round();
  final cy1 = (h * 0.84).round();

  final allLin = <double>[];
  final validAll = <double>[];
  final validCenter = <double>[];

  for (var y = 0; y < h; y += step) {
    final row = y * w;
    final inY = y >= cy0 && y <= cy1;
    for (var x = 0; x < w; x += step) {
      final o = (row + x) * 4;
      final r = _srgbToLinLut[rgba[o]];
      final g = _srgbToLinLut[rgba[o + 1]];
      final b = _srgbToLinLut[rgba[o + 2]];
      final linY = 0.2126 * r + 0.7152 * g + 0.0722 * b;
      allLin.add(linY);
      // Exclude true black garments/borders and blown windows from subject exposure estimate
      if (linY > 0.009 && linY < 0.88) {
        validAll.add(linY);
        if (inY && x >= cx0 && x <= cx1) {
          validCenter.add(linY);
        }
      }
    }
  }

  if (allLin.length < 32) {
    return (exposure: 0.0, contrast: 0.0, highlights: 0.0, shadows: 0.0, whites: 0.0, blacks: 0.0);
  }

  double pct(List<double> sorted, double p) {
    if (sorted.isEmpty) return 0.18;
    final idx = ((sorted.length - 1) * p).round().clamp(0, sorted.length - 1);
    return sorted[idx];
  }

  allLin.sort();
  final measAll = validAll.length >= 24 ? (validAll..sort()) : allLin;
  final measCenter = validCenter.length >= 24 ? (validCenter..sort()) : measAll;

  // Center-weighted midtone in linear light (subject matters more than walls/windows)
  final midAll = pct(measAll, 0.50);
  final midCenter = pct(measCenter, 0.50);
  final measMid = (midAll * 0.40 + midCenter * 0.60).clamp(0.015, 0.85);

  // Count originally blown pixels (>0.92 linear ~ 245 sRGB)
  var origClipHigh = 0;
  for (final v in allLin) {
    if (v >= 0.90) origClipHigh++;
  }
  final origClipFrac = origClipHigh / allLin.length;

  // 1. Solve Exposure toward natural linear mid-gray (~0.21 linear == ~126 sRGB)
  const targetMidLin = 0.21;
  var ev = (math.log(targetMidLin / measMid) / math.ln2) * 0.68;
  // Soft shoulder rolloff + local Highlights handle bright windows well, so only clamp gently on true blown skies/frames
  if (origClipFrac > 0.28 && ev > 0.45) {
    ev = 0.45;
  } else if (origClipFrac > 0.05 && ev > 0.95) {
    ev = 0.95;
  }
  ev = ev.clamp(-1.05, 1.35);
  if (ev.abs() < 0.05) ev = 0.0;
  final exposure = (ev / 2.0).clamp(-0.55, 0.70);

  // 2. Simulate the exact post-exposure + soft-rolloff luminance distribution!
  final gain = math.pow(2.0, exposure * 2.0).toDouble();
  double simDisplay(double lin) {
    var v = lin * gain;
    if (gain > 1.01 && v > 0.72) {
      final ex = v - 0.72;
      v = 0.72 + 0.28 * (ex / (ex + 0.28));
    } else {
      v = v.clamp(0.0, 1.0);
    }
    return _linToSrgbScalar(v);
  }

  final simAll = [for (final v in allLin) simDisplay(v)]..sort();
  final simSubj = [for (final v in measCenter) simDisplay(v)]..sort();

  final simP03 = pct(simAll, 0.03);
  final simP95 = pct(simAll, 0.95);
  final simP98 = pct(simAll, 0.98);
  final simSubjP25 = pct(simSubj, 0.25);
  final simSubjP50 = pct(simSubj, 0.50);

  var simBright = 0;
  for (final v in simAll) {
    if (v >= 0.88) simBright++;
  }
  final simBrightFrac = simBright / simAll.length;

  // 3. Highlights: softly pull back bright windows/skies remaining after exposure
  double highlights = 0.0;
  if (simP95 > 0.78 || simBrightFrac > 0.02) {
    final excess = ((simP95 - 0.74) / 0.26).clamp(0.0, 1.0);
    final clipPen = (simBrightFrac * 2.8).clamp(0.0, 0.26);
    highlights = -(0.10 + excess * 0.34 + clipPen).clamp(0.0, 0.58);
  }

  // 4. Shadows: lift underexposed subject mid-dark tones (local recovery + blackGuard keeps coats deep black)
  double shadows = 0.0;
  final subjDeficit = ((0.48 - simSubjP25) / 0.36).clamp(0.0, 1.0);
  if (subjDeficit > 0.10 || simSubjP50 < 0.50) {
    shadows = (0.16 + subjDeficit * 0.48).clamp(0.0, 0.65);
  }

  // 5. Blacks: anchor crisp deep blacks (never lift normal darks into foggy gray!)
  double blacks = 0.0;
  if (simP03 > 0.09) {
    blacks = -((simP03 - 0.05) * 1.4).clamp(0.0, 0.26);
  } else if (ev > 0.35 && simP03 > 0.04) {
    blacks = -0.08;
  }

  // 6. Whites: add clean sparkle only if top end is still dull after exposure
  double whites = 0.0;
  if (simP98 < 0.88 && simBrightFrac < 0.015) {
    whites = ((0.94 - simP98) * 0.75).clamp(0.0, 0.22);
  }

  // 7. Contrast: crisp natural micro-punch; never combine negative contrast with heavy shadow lift!
  double contrast = 0.0;
  final span = simP95 - simP03;
  if (span < 0.62) {
    contrast = ((0.72 - span) * 0.45).clamp(0.06, 0.22);
  } else if (shadows > 0.22 || ev > 0.25) {
    contrast = 0.08;
  }

  return (
    exposure: exposure,
    contrast: contrast.clamp(0.0, 0.25),
    highlights: highlights,
    shadows: shadows,
    whites: whites,
    blacks: blacks,
  );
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
        final r2 = (nx * nx + ny2) * 0.5;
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
