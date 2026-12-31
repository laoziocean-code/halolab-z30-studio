import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// 支持送入 Spektra 引擎进行胶片模拟的常见 RAW 与栅格格式扩展名（小写、无点号）。
const Set<String> kSpektraRawExtensions = {
  'nef',
  'nrw',
  'arw',
  'cr2',
  'cr3',
  'dng',
  'raf',
  'orf',
  'rw2',
  'pef',
  'srw',
};

const Set<String> kSpektraRasterExtensions = {
  'jpg',
  'jpeg',
  'tif',
  'tiff',
  'png',
};

const Set<String> kSpektraSupportedExtensions = {
  ...kSpektraRawExtensions,
  ...kSpektraRasterExtensions,
};

String spektraFileExt(String path) {
  final dot = path.lastIndexOf('.');
  if (dot < 0 || dot == path.length - 1) return '';
  return path.substring(dot + 1).toLowerCase();
}

bool isSpektraRawPath(String path) => kSpektraRawExtensions.contains(spektraFileExt(path));

bool isSpektraSupportedPath(String path) =>
    kSpektraSupportedExtensions.contains(spektraFileExt(path));

String spektraBaseName(String path) {
  final sep = path.replaceAll('\\', '/').lastIndexOf('/');
  return sep < 0 ? path : path.substring(sep + 1);
}

String spektraStem(String path) {
  final name = spektraBaseName(path);
  final dot = name.lastIndexOf('.');
  return dot <= 0 ? name : name.substring(0, dot);
}

String spektraDirName(String path) {
  final normalized = path.replaceAll('/', Platform.pathSeparator);
  final sep = normalized.lastIndexOf(Platform.pathSeparator);
  return sep <= 0 ? normalized : normalized.substring(0, sep);
}

/// 清理 Windows / 跨平台文件名中的非法字符。
String spektraSanitizeFileName(String raw) {
  final cleaned = raw
      .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]'), '_')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim()
      .replaceAll(RegExp(r'[. ]+$'), '');
  return cleaned.isEmpty ? 'preset' : cleaned;
}

/// 按胶片型号返回默认颗粒倍率（与光学颗粒强度对齐）。
double spektraOwnGrainMultiplier(String filmStock) {
  switch (filmStock) {
    case 'kodak_tri_x_400':
      return 1.7;
    case 'ilford_hp5_plus_400':
      return 1.49;
    case 'kodak_tmax_100':
      return 0.74;
    case 'fujifilm_neopan_acros_100_ii':
      return 0.64;
    default:
      return 1.0;
  }
}

/// 极简颗粒强度档位。
enum SpektraGrainLevel {
  off('关', false, 0.0),
  light('轻', true, 0.55),
  medium('中', true, 1.0),
  heavy('重', true, 1.6);

  const SpektraGrainLevel(this.label, this.active, this.amount);
  final String label;
  final bool active;
  final double amount;

  static SpektraGrainLevel fromName(String? name) {
    for (final v in values) {
      if (v.name == name) return v;
    }
    return SpektraGrainLevel.medium;
  }
}

/// 极简 4 项用户调节参数（拒绝复杂暗房面板）。
class SpektraSimpleAdjust {
  const SpektraSimpleAdjust({
    this.exposureEv = 0.0,
    this.warmth = 0.0,
    this.grainLevel = SpektraGrainLevel.medium,
    this.halationEnabled = true,
  });

  final double exposureEv;
  final double warmth; // -50（冷） ~ +50（暖）
  final SpektraGrainLevel grainLevel;
  final bool halationEnabled;

  bool get isDefault =>
      exposureEv.abs() < 0.01 &&
      warmth.abs() < 0.5 &&
      grainLevel == SpektraGrainLevel.medium &&
      halationEnabled;

  SpektraSimpleAdjust copyWith({
    double? exposureEv,
    double? warmth,
    SpektraGrainLevel? grainLevel,
    bool? halationEnabled,
  }) =>
      SpektraSimpleAdjust(
        exposureEv: (exposureEv ?? this.exposureEv).clamp(-2.0, 2.0),
        warmth: (warmth ?? this.warmth).clamp(-50.0, 50.0),
        grainLevel: grainLevel ?? this.grainLevel,
        halationEnabled: halationEnabled ?? this.halationEnabled,
      );

  /// 生成传给 spektralab-host 的 adjustments 字段（对 RAW 和 JPG 均生效且无需重解 RAW）。
  Map<String, dynamic> toHostAdjustments({Map<String, dynamic>? presetOverrides}) {
    final baseTemp = (presetOverrides?['temperature'] as num?)?.toDouble() ?? 0.0;
    final out = <String, dynamic>{
      if (presetOverrides != null) ...presetOverrides,
      'enabled': true,
      'temperature': (baseTemp + warmth).clamp(-100.0, 100.0),
    };
    return out;
  }

  String get cacheSignature =>
      '${exposureEv.toStringAsFixed(2)}_${warmth.round()}_${grainLevel.name}_${halationEnabled ? 1 : 0}';
}

/// 导出规格预设。
enum SpektraExportPreset {
  jpegOriginal('原尺寸 JPEG', 'sRGB · 95%', 'jpeg', 'srgb', 95, 0, 'jpg'),
  jpegShare('2560px 分享', 'sRGB · 92%', 'jpeg', 'srgb', 92, 2560, 'jpg'),
  tiff16('16-bit TIFF', 'sRGB · 原尺寸', 'tiff16', 'srgb', 100, 0, 'tif');

  const SpektraExportPreset(
    this.label,
    this.detail,
    this.hostFormat,
    this.colorSpace,
    this.quality,
    this.longEdge,
    this.extension,
  );
  final String label;
  final String detail;
  final String hostFormat;
  final String colorSpace;
  final int quality;
  final int longEdge;
  final String extension;
}

/// 批量导出目录组织方式。
enum SpektraOutputLayout {
  flat('平铺'),
  byPreset('按胶片'),
  byPhoto('按原片');

  const SpektraOutputLayout(this.label);
  final String label;
}

/// 批量导出配置。
class SpektraExportConfig {
  const SpektraExportConfig({
    this.preset = SpektraExportPreset.jpegOriginal,
    this.layout = SpektraOutputLayout.flat,
    this.subfolder = '胶片冲印',
    this.skipExisting = true,
  });

  final SpektraExportPreset preset;
  final SpektraOutputLayout layout;
  final String subfolder;
  final bool skipExisting;

  SpektraExportConfig copyWith({
    SpektraExportPreset? preset,
    SpektraOutputLayout? layout,
    String? subfolder,
    bool? skipExisting,
  }) =>
      SpektraExportConfig(
        preset: preset ?? this.preset,
        layout: layout ?? this.layout,
        subfolder: subfolder ?? this.subfolder,
        skipExisting: skipExisting ?? this.skipExisting,
      );

  /// 根据源照片路径与预设名称计算目标输出文件路径（绝不覆盖原文件）。
  String resolveOutputPath(String sourcePath, String presetTitle) {
    final rootDir = '${spektraDirName(sourcePath)}${Platform.pathSeparator}$subfolder';
    final stem = spektraStem(sourcePath);
    final safePreset = spektraSanitizeFileName(presetTitle);
    final sep = Platform.pathSeparator;
    final folder = switch (layout) {
      SpektraOutputLayout.flat => rootDir,
      SpektraOutputLayout.byPreset => '$rootDir$sep$safePreset',
      SpektraOutputLayout.byPhoto => '$rootDir$sep${spektraSanitizeFileName(stem)}',
    };
    final fileName = '${spektraSanitizeFileName(stem)}_$safePreset.${preset.extension}';
    return '$folder$sep$fileName';
  }
}

/// Spektra 材料档案条目（来自 StockCatalog.json）。
class SpektraStock {
  const SpektraStock({
    required this.id,
    required this.name,
    required this.stage,
    required this.type,
    this.targetPrint,
    this.monochrome = false,
    this.noAntihalationLayer = false,
    this.research = false,
  });

  final String id;
  final String name;
  final String stage; // filming | printing
  final String type; // negative | positive
  final String? targetPrint;
  final bool monochrome;
  final bool noAntihalationLayer;
  final bool research;

  bool get isFilm => stage == 'filming';
  bool get isPaper => stage == 'printing';
  bool get isPositive => type == 'positive';

  factory SpektraStock.fromJson(Map<String, dynamic> j) => SpektraStock(
        id: (j['id'] as String?) ?? '',
        name: (j['name'] as String?) ?? (j['id'] as String? ?? ''),
        stage: (j['stage'] as String?) ?? 'filming',
        type: (j['type'] as String?) ?? 'negative',
        targetPrint: (j['targetPrint'] as String?)?.isNotEmpty == true
            ? j['targetPrint'] as String
            : null,
        monochrome: j['monochrome'] == true,
        noAntihalationLayer: j['noAntihalationLayer'] == true,
        research: j['research'] == true,
      );
}

/// 胶片冲印预设（内置 10 套 / Spektra 收藏同步 / 用户自选星标组合）。
class SpektraPreset {
  const SpektraPreset({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.filmStock,
    required this.printStock,
    this.isPositive = false,
    this.isMonochrome = false,
    this.noAntihalationLayer = false,
    this.source = '内置',
    this.paramsOverride,
    this.adjustmentsOverride,
  });

  final String id;
  final String title;
  final String subtitle;
  final String filmStock;
  final String printStock;
  final bool isPositive;
  final bool isMonochrome;
  final bool noAntihalationLayer;
  final String source; // 内置 | Spektra | 自定义
  final Map<String, dynamic>? paramsOverride;
  final Map<String, dynamic>? adjustmentsOverride;

  String get categoryLabel {
    if (isMonochrome) return '黑白';
    if (isPositive) return '正片';
    if (filmStock.contains('cinestill') || filmStock.contains('vision')) return '电影';
    return '彩负';
  }

  /// 生成传给 spektralab-host 的物理冲印参数 Map。
  Map<String, dynamic> toWireParams(SpektraSimpleAdjust adj) {
    final grainAmt =
        adj.grainLevel.active ? adj.grainLevel.amount * spektraOwnGrainMultiplier(filmStock) : 0.0;
    final out = <String, dynamic>{
      if (paramsOverride != null) ...paramsOverride!,
      'film_stock': filmStock,
      if (!isPositive && printStock.isNotEmpty) 'print_stock': printStock,
      'scan_film': isPositive,
      'auto_exposure': true,
      'exposure_compensation_ev': adj.exposureEv,
      'grain_active': adj.grainLevel.active,
      'grain_amount': grainAmt,
      'halation_active': adj.halationEnabled || noAntihalationLayer,
      'halation_amount': adj.halationEnabled ? 1.0 : (noAntihalationLayer ? 1.0 : 0.0),
    };
    return out;
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'subtitle': subtitle,
        'filmStock': filmStock,
        'printStock': printStock,
        'isPositive': isPositive,
        'isMonochrome': isMonochrome,
        'noAntihalationLayer': noAntihalationLayer,
        'source': source,
        if (paramsOverride != null) 'paramsOverride': paramsOverride,
        if (adjustmentsOverride != null) 'adjustmentsOverride': adjustmentsOverride,
      };

  factory SpektraPreset.fromJson(Map<String, dynamic> j) => SpektraPreset(
        id: (j['id'] as String?) ?? '',
        title: (j['title'] as String?) ?? '',
        subtitle: (j['subtitle'] as String?) ?? '',
        filmStock: (j['filmStock'] as String?) ?? 'kodak_portra_400',
        printStock: (j['printStock'] as String?) ?? '',
        isPositive: j['isPositive'] == true,
        isMonochrome: j['isMonochrome'] == true,
        noAntihalationLayer: j['noAntihalationLayer'] == true,
        source: (j['source'] as String?) ?? '自定义',
        paramsOverride: j['paramsOverride'] is Map<String, dynamic>
            ? j['paramsOverride'] as Map<String, dynamic>
            : null,
        adjustmentsOverride: j['adjustmentsOverride'] is Map<String, dynamic>
            ? j['adjustmentsOverride'] as Map<String, dynamic>
            : null,
      );
}

/// 开箱即用的 10 套均衡经典胶片预设（ID 均已核对 D:\Spektra-Studio\agents\StockCatalog.json）。
const List<SpektraPreset> kDefaultSpektraPresets = [
  SpektraPreset(
    id: 'builtin_portra_400',
    title: 'Portra 400',
    subtitle: '柔润肤色 · 日常人像主力',
    filmStock: 'kodak_portra_400',
    printStock: 'kodak_portra_endura',
  ),
  SpektraPreset(
    id: 'builtin_portra_800',
    title: 'Portra 800',
    subtitle: '暗光温暖 · 细腻颗粒感',
    filmStock: 'kodak_portra_800',
    printStock: 'kodak_portra_endura',
  ),
  SpektraPreset(
    id: 'builtin_gold_200',
    title: 'Gold 200',
    subtitle: '怀旧暖金 · 晴日街拍',
    filmStock: 'kodak_gold_200',
    printStock: 'kodak_portra_endura',
  ),
  SpektraPreset(
    id: 'builtin_ektar_100',
    title: 'Ektar 100',
    subtitle: '高饱和细腻 · 风光建筑',
    filmStock: 'kodak_ektar_100',
    printStock: 'kodak_portra_endura',
  ),
  SpektraPreset(
    id: 'builtin_fuji_pro_400h',
    title: 'Fuji Pro 400H',
    subtitle: '日系清透 · 柔和青绿高光',
    filmStock: 'fujifilm_pro_400h',
    printStock: 'fujifilm_crystal_archive_typeii',
  ),
  SpektraPreset(
    id: 'builtin_fuji_c200',
    title: 'Fuji C200',
    subtitle: '清爽日常 · 自然空气感',
    filmStock: 'fujifilm_c200',
    printStock: 'fujifilm_crystal_archive_typeii',
  ),
  SpektraPreset(
    id: 'builtin_cinestill_800t',
    title: 'CineStill 800T',
    subtitle: '钨丝电影感 · 夜景红卤晕',
    filmStock: 'cinestill_800t',
    printStock: 'kodak_2383',
    noAntihalationLayer: true,
  ),
  SpektraPreset(
    id: 'builtin_provia_100f',
    title: 'Provia 100F',
    subtitle: '反转正片 · 通透真实色彩',
    filmStock: 'fujifilm_provia_100f',
    printStock: '',
    isPositive: true,
  ),
  SpektraPreset(
    id: 'builtin_velvia_50',
    title: 'Velvia 50',
    subtitle: '反转正片 · 浓郁风光传奇',
    filmStock: 'fujifilm_velvia_50',
    printStock: '',
    isPositive: true,
  ),
  SpektraPreset(
    id: 'builtin_ilford_hp5',
    title: 'HP5 Plus 400',
    subtitle: '经典黑白 · 纪实宽容灰阶',
    filmStock: 'ilford_hp5_plus_400',
    printStock: 'ilford_multigrade_iv_rc',
    isMonochrome: true,
  ),
];

/// Studio 侧的胶片冲印偏好持久化（不污染 Spektra 目录）。
class SpektraPrefs {
  SpektraPrefs({
    this.installDir,
    List<String>? favoriteIds,
    List<SpektraPreset>? customPresets,
    this.preferCpu = false,
  })  : favoriteIds = favoriteIds ?? kDefaultSpektraPresets.map((e) => e.id).toList(),
        customPresets = customPresets ?? [];

  String? installDir;
  List<String> favoriteIds;
  List<SpektraPreset> customPresets;
  bool preferCpu;

  Map<String, dynamic> toJson() => {
        'installDir': installDir,
        'favoriteIds': favoriteIds,
        'customPresets': customPresets.map((p) => p.toJson()).toList(),
        'preferCpu': preferCpu,
      };

  static File prefsFile() {
    final appData = Platform.environment['APPDATA'] ?? Platform.environment['HOME'] ?? '.';
    return File(
      '$appData${Platform.pathSeparator}HaloLabZ30Studio${Platform.pathSeparator}spektra_prefs.json',
    );
  }

  static SpektraPrefs load() {
    try {
      final f = prefsFile();
      if (!f.existsSync()) return SpektraPrefs();
      final j = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
      final favs = (j['favoriteIds'] as List?)
              ?.whereType<String>()
              .where((s) => s.isNotEmpty)
              .toList() ??
          kDefaultSpektraPresets.map((e) => e.id).toList();
      final customs = (j['customPresets'] as List?)
              ?.whereType<Map<String, dynamic>>()
              .map(SpektraPreset.fromJson)
              .where((p) => p.id.isNotEmpty && p.title.isNotEmpty)
              .toList() ??
          <SpektraPreset>[];
      return SpektraPrefs(
        installDir: (j['installDir'] as String?)?.trim().isNotEmpty == true
            ? (j['installDir'] as String).trim()
            : null,
        favoriteIds: favs.isEmpty ? kDefaultSpektraPresets.map((e) => e.id).toList() : favs,
        customPresets: customs,
        preferCpu: j['preferCpu'] == true,
      );
    } catch (_) {
      return SpektraPrefs();
    }
  }

  void save() {
    try {
      final f = prefsFile();
      f.parent.createSync(recursive: true);
      f.writeAsStringSync(const JsonEncoder.withIndent('  ').convert(toJson()));
    } catch (_) {}
  }
}

/// 外部引擎当前状态。
class SpektraHostStatus {
  const SpektraHostStatus({
    this.available = false,
    this.installDir,
    this.gpuName,
    this.renderCore,
    this.isCpu = false,
    this.fallbackNote,
    this.error,
  });

  final bool available;
  final String? installDir;
  final String? gpuName;
  final String? renderCore;
  final bool isCpu;
  final String? fallbackNote;
  final String? error;

  String get badgeText {
    if (!available) return '未连接引擎';
    if (isCpu) return 'CPU FP64';
    final gpu = gpuName?.trim();
    if (gpu != null && gpu.isNotEmpty) {
      final shortGpu = gpu.replaceAll('NVIDIA GeForce ', '').replaceAll('AMD Radeon ', '');
      return '$shortGpu · Vulkan';
    }
    return 'Vulkan 就绪';
  }
}

/// 由 spektralab-host 返回的 RGBA8 预览帧。
class SpektraRgbaFrame {
  const SpektraRgbaFrame({
    required this.rgba,
    required this.width,
    required this.height,
  });

  final Uint8List rgba;
  final int width;
  final int height;
}

/// 单次导出结果。
class SpektraExportOutcome {
  const SpektraExportOutcome({
    required this.path,
    this.skipped = false,
    this.width = 0,
    this.height = 0,
    this.fallbackNote,
  });

  final String path;
  final bool skipped;
  final int width;
  final int height;
  final String? fallbackNote;
}
