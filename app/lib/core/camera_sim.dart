import 'dart:convert';
import 'dart:typed_data';

/// Bit-exact Dart port of HaloLab / Wonder Lantern Z30 `WL-CAMS.CFG` v2 (548 B, schema v5)
/// and `CAM_NAMES.TXT` (64 simulated cameras: C01..C32 Cloud + F01..F32 Film, 4 groups x 8).
///
/// Mirrors `wonder-lantern-z30/src/z30_extensions/host/camera_profiles.py`
/// and `modules/camera_profile/camera_profile.c`.
class CameraSimConstants {
  static const int camsCfgMagic = 0x4D434C57; // 'WLCM'
  static const int camsCfgVersionV1 = 1;
  static const int camsCfgBytesV1 = 364;
  static const int camsCfgVersion = 2;
  static const int camsCfgBytes = 548;
  static const int camsCfgWords = 137;
  static const int cloudCount = 32;
  static const int filmStart = 32;
  static const int filmCount = 32;
  static const int groupCount = 4;
  static const int groupSize = 8;
  static const int totalProfiles = 64;
  static const int profileNone = 0xFF;
  static const int customNameMaxLen = 16;

  static const List<String> cloudGroupLabels = ['胶片质感', '日系清新', '电影氛围', '街拍复古'];
  static const List<String> filmGroupLabels = ['人像美颜', '经典胶片', '风光街拍', '电影氛围'];

  /// Curated Chinese short scene tag + full scene description for all 64 simulated cameras (id 0..63).
  static const List<(String tag, String desc)> sceneGuides = [
    // 0..7 Cloud Group 1: 胶片质感
    ('万能胶片', '柔和暖灰与自然肤色，日常随手拍、咖啡馆和旅行记录都不容易出错'),
    ('室内人像', '高感暖调与细腻颗粒，适合室内窗光、微光街景与温柔情绪人像'),
    ('晴日暖阳', '标志性金黄暖色与轻暗角，适合下午阳光、海边和复古日常抓拍'),
    ('高饱和风光', '通透鲜明的高反差胶片色，适合晴天建筑、花卉与色彩丰富的旅行风景'),
    ('人文街拍', '经典低饱和高反差 4:3 画幅，突出层次与故事感，适合扫街与纪实'),
    ('复古负片', '标志性青红复古撞色，阴影微绿高光偏暖，适合老街、阴天与生活感大片'),
    ('怀旧暖调', '高光琥珀暖色加轻柔白柔，适合秋日午后、旧物与温暖回忆感人像'),
    ('自然标准', '忠实通透的正片色彩与均衡反差，适合全天候通用直出与风光人像'),
    // 8..15 Cloud Group 2: 日系清新
    ('和风日常', '清淡低反差日系色调，空气感足，适合校园、樱花与清新生活记录'),
    ('逆光少女', '明亮通透带轻度白柔与美肤，适合晴天逆光、海边日系少女写真'),
    ('森系清新', '干净的空气蓝绿与浅草绿调，适合公园草坪、森林与夏日户外人像'),
    ('淡雅奶油', '粉嫩柔和低对比奶油色，自带柔焦感，适合甜品探店与室内温柔人像'),
    ('活力明快', '通透明亮的鲜活色彩，适合晴天出游、宠物、美食与青春感抓拍'),
    ('温柔人像', '富士经典柔和人像色调配中度美肤，肤色红润通透，适合近景特写'),
    ('清透冷白', '提亮肤色、去黄留清透感，适合室内补光、阴天与韩系/日系清纯人像'),
    ('京都森绿', '沉静深邃的日系松柏绿与木质暖调，适合古建、寺庙、雨天与林间漫步'),
    // 16..23 Cloud Group 3: 电影氛围
    ('胶片电影', '经典 2383 影院印片曲线配 2.35:1 宽幅黑柔，适合强光影叙事与城市夜景'),
    ('好莱坞青橙', '标准 2.39:1 宽银幕青橙分离，暗部深青高光暖橙，适合都市夜景与车流'),
    ('胶片绿橙', '王家卫式复古电影绿橙氛围，适合夜市、灯牌、走廊与情绪人像'),
    ('霓虹夜红', '浓郁红调高光柔化配黑柔，适合酒吧、霓虹招牌与暗调氛围感夜景'),
    ('清冷负片', '低饱和青调负片带细腻颗粒，适合阴雨天、海边与孤独文艺感创作'),
    ('暗红情绪', '2.35:1 电影画幅带暖红暗部，适合夕阳剪影、复古室内与故事感人像'),
    ('蓝调黄昏', '日落后半小时的静谧深蓝时刻，适合海面、城市天际线与路灯微光'),
    ('落日余晖', '温暖橘金高光搭配柔和光晕，专为日出日落逆光剪影与海边晚霞调校'),
    // 24..31 Cloud Group 4: 街拍复古
    ('复古港风', '浓烈暖黄高光与微青暗部配黑柔，适合香港街头、霓虹老楼与港风人像'),
    ('闪光派对', '4:3 复古卡片机高反差闪光质感，适合夜间直闪、聚会与胶片感抓拍'),
    ('暖调探店', '焦糖咖啡棕与温柔暗角，适合咖啡馆、书店、甜品与室内慢生活'),
    ('高级金棕', '沉稳大气的金棕质感，不挑肤色，适合商务人像、皮具穿搭与复古建筑'),
    ('徕卡德味', '5:4 经典画幅配深沉油润高反差与暗角，金属质感强，适合人文扫街'),
    ('冷感褪色', '淡蓝褪色胶片感带轻颗粒，适合海滨、阴天街头与极简情绪摄影'),
    ('XPAN黑白', '65:24 哈苏超宽幅高质感银盐黑白，适合宏大建筑、街道光影与极简构图'),
    ('秋日暖枫', '4:3 温暖焦糖与枫叶红橘，适合秋天银杏、公园落叶与暖阳散步'),
    // 32..39 LUT Group 1: 人像美颜
    ('日系清透', '自然通透的日系美肤人像，白柔柔化高光，适合日常约拍与窗光人像'),
    ('韩系冷白', '去黄提亮冷白皮质感，画面干净清爽，适合室内探店、阴天与韩系写真'),
    ('奶油美肌', '细腻奶油肌肤色还原配轻柔颗粒，适合婚纱、情侣、逆光温柔人像'),
    ('杂志大片', '微光晕与立体光影反差，质感高级不假白，适合时尚穿搭与棚拍人像'),
    ('逆光温柔', '青蓝高光与柔美肤色，配合轻光晕白柔，专为逆光发丝与清新外景打造'),
    ('高级质感', '4:3 高级杂志反差与精致立体感，适合复古礼服、室内光影与质感肖像'),
    ('清甜暖阳', '柔和暖甜少女色调配中度美肤，适合公园晴天、花海与甜美系约拍'),
    ('暗光直闪', '强光晕高感胶片味，暗部通透有氛围，适合夜晚闪光灯人像与派对'),
    // 40..47 LUT Group 2: 经典胶片
    ('万能胶片王', '柯达经典 Portra 400 均衡暖调与肤色，人像风景通吃，闭眼直出首选'),
    ('暖阳复古', '浓郁暖金阳光感配暖晕漏光与拍立得框，适合晴天出游与温暖夏日'),
    ('富士正片', '4:3 经典正片沉稳蓝绿与扎实暗部，适合街头人文、城市建筑与旅拍'),
    ('日系胶卷', '富士 C200 淡淡青绿与自然颗粒，带轻漏光，适合日常碎片与清新街拍'),
    ('街头负片', '复古绿色暗部与高反差胶片框，氛围拉满，适合阴天老街与复古穿搭'),
    ('传奇正片', '柯达克罗姆 64 浓郁复古红蓝与厚重暗部，适合纪实人文与怀旧风景'),
    ('复古暖红', '爱克发招牌明快暖红与随机漏光，活力怀旧，适合市井烟火与晴天街拍'),
    ('一次成像', '5:4 宝丽来柔和褪色与复古拍立得白框，自带仪式感，适合聚会与纪念'),
    // 48..55 LUT Group 3: 风光街拍
    ('鲜艳风光', '高饱和通透红蓝色彩，细节锐利明快，适合晴空海岛、晚霞与鲜花风光'),
    ('山海大片', '富士 Velvia 浓烈翠绿与深蓝反差，适合雪山、湖泊、草原等自然大风光'),
    ('通透旅拍', '忠实清澈的标准旅行正片，色彩干净耐看，适合全天候风景与城市打卡'),
    ('晴空海岛', '通透湛蓝天空与清澈海水表现，适合海边度假、蓝天白云与夏日游记'),
    ('城市漫步', '4:3 干净清新的现代都市感，自然克制，适合街角咖啡、建筑与日常扫街'),
    ('德味扫街', '5:4 高对比油润深沉色调配暗角，光影雕塑感强，适合黑白灰建筑与扫街'),
    ('秋日琥珀', '温暖琥珀金黄配黑柔强光晕，落日氛围极浓，适合黄昏、秋叶与暖灯'),
    ('理光夜街', '4:3 高感颗粒与强烈氛围暗角，专为夜间扫街、便利店与雨夜路灯打造'),
    // 56..63 LUT Group 4: 电影氛围
    ('日光电影', '2.35:1 柯达 250D 电影胶片感配黑柔光晕，白天外景直接拍出电影剧照'),
    ('钨丝夜景', '2.39:1 柯达 500T 经典冷青夜景配强烈红光晕，夜晚路灯车流极具电影感'),
    ('哈苏宽幅', '65:24 超宽电影画幅与沉稳冷暖对比，适合海平线、公路与宏大叙事场景'),
    ('赛博霓虹', '2.39:1 蓝紫青红霓虹碰撞配黑柔强光晕，专为商业区霓虹与雨夜大片设计'),
    ('文艺褪色', '2:1 宽幅柔和褪色胶片与漏光，安静克制，适合文艺情绪片与旅途随拍'),
    ('大银幕感', '2.39:1 好莱坞高动态青金电影色调配黑柔，适合强光影对比与大场景'),
    ('精选宽黑白', '65:24 哈苏 XPAN 超宽幅精细黑白，高对比与细腻银盐颗粒，极简艺术感'),
    ('精选纪实黑白', '4:3 富士 Acros 柔和丰富灰阶与扎实黑位，适合街头纪实与深邃肖像'),
  ];

  static const List<int> lutStrengthPcts = [100, 90, 80, 70, 60, 50, 40, 30, 20, 10];
  static const List<String> halationLabels = ['关闭', '轻度', '中度', '浓郁'];
  static const List<String> softStyleLabels = ['关闭', '白柔', '黑柔'];
  static const List<String> softLevelLabels = ['低', '中', '高'];
  static const List<String> grainStyleLabels = ['关闭', 'FUJI400', 'HP5', 'TRIX400', 'CINE500'];
  // Matches firmware STRENGTH_ORDER = (3, 4, 5, 6, 1, 2)
  static const List<int> grainStrengthOrder = [3, 4, 5, 6, 1, 2];
  static const List<String> skinLabels = ['关闭', '轻度', '中度', '强效'];
  static const List<String> aspectLabels = ['3:2', '4:3', '5:4', '2:1', '2.35:1', '2.39:1', '65:24'];
  static const List<double> aspectRatios = [3 / 2, 4 / 3, 5 / 4, 2 / 1, 2.35, 2.39, 65 / 24];
  static const List<String> vignetteLabels = ['关闭', '轻度', '中度', '浓郁'];
  static const List<String> leakLabels = ['关闭', '柔光暖晕', '炽红焦边', '双角漏光', '随机胶片'];
  static const List<String> frameLabels = ['关闭', '白底栏', '黑底栏', '拍立得', '模拟胶片框'];

  static const List<String> wmLabels = [
    '关闭',
    'Nikon',
    'Cloud',
    'Leica',
    'Hassy',
    'Fuji',
    'Kodak',
    'Ilford',
    'Ricoh',
    'ARRI',
    'HaloLab',
    'Kodak红',
  ];

  static const List<String> wmLogoSlugs = [
    '',
    '01_nikon',
    '02_cloud',
    '03_leica',
    '04_hasselblad',
    '05_fujifilm',
    '06_kodak',
    '07_ilford',
    '08_ricoh',
    '09_arri',
    '10_halolab',
    '11_kodak_red',
  ];

  static String? wmLogoAsset(int wmStyle, {required bool forDark}) {
    if (wmStyle <= 0 || wmStyle >= wmLogoSlugs.length) return null;
    final slug = wmLogoSlugs[wmStyle];
    return 'assets/brand_logos/${slug}_${forDark ? "dark" : "light"}.png';
  }

  static const List<String> wmSubtitles = [
    '',
    'Z SERIES',
    'IMAGING CLOUD',
    'M-SYSTEM',
    'MEDIUM FORMAT',
    'FILM SIMULATION',
    'COLOR FILM',
    'SILVER GELATIN',
    'STREET SNAP',
    'CINEMA LOOK',
    'HALOLAB',
    'COLOR FILM',
  ];

  static const List<String> stampModeLabels = [
    '关闭',
    "'YY MM DD",
    "'YY MM DD HH:MM",
    "MM DD 'YY",
    "DD MM 'YY",
    'DD HH:MM',
  ];

  static const List<String> stampColorLabels = ['经典橙', '胶片红', '琥珀黄', '纯净白'];
  static const List<int> shutterVolumes = [100, 150, 200, 25, 50, 75];
  static const List<String> halfSoundLabels = ['跟随全局', '强制关闭', '经典半按音', '跟随快门槽'];

  static int grainCodeForLevel(int level1To6) {
    final idx = grainStrengthOrder.indexOf(level1To6);
    return idx >= 0 ? idx : 0;
  }

  static int grainLevelForCode(int code) {
    if (code < 0 || code >= grainStrengthOrder.length) return 3;
    return grainStrengthOrder[code];
  }

  /// Firmware `Z30/CAM_NAMES.TXT` only accepts printable ASCII (0x20..0x7E, max 16 chars).
  static String sanitizeAsciiName(String raw) {
    final buf = StringBuffer();
    for (final cu in raw.codeUnits) {
      if (cu >= 0x20 && cu <= 0x7E && cu != 0x3D /* '=' */) {
        buf.writeCharCode(cu);
      }
    }
    final cleaned = buf.toString().trim();
    if (cleaned.length <= customNameMaxLen) return cleaned;
    return cleaned.substring(0, customNameMaxLen).trimRight();
  }

  static bool hasNonAscii(String raw) {
    for (final cu in raw.codeUnits) {
      if (cu < 0x20 || cu > 0x7E) return true;
    }
    return false;
  }

  /// Derives a safe <=16-char ASCII camera slot name from a preset title.
  /// Returns null when no usable ASCII characters remain (e.g. pure CJK imports)
  /// so callers can keep the existing simulated camera name instead of clearing it.
  static String? suggestPresetName(String raw) {
    final buf = StringBuffer();
    for (final cu in raw.codeUnits) {
      if (cu >= 0x20 && cu <= 0x7E && cu != 0x3D /* '=' */) {
        buf.writeCharCode(cu);
      }
    }
    final cleaned = buf.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
    if (cleaned.isEmpty) return null;
    if (cleaned.length <= customNameMaxLen) return cleaned;

    if (cleaned.contains('_')) {
      final parts = cleaned
          .split('_')
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList();
      for (var k = parts.length - 1; k >= 1; k--) {
        final candidate = parts.take(k).join('_').trim();
        if (candidate.length >= 4 && candidate.length <= customNameMaxLen) {
          return candidate;
        }
      }
    }

    return cleaned
        .substring(0, customNameMaxLen)
        .replaceAll(RegExp(r'[\s_\-]+$'), '')
        .trim();
  }
}

class CameraSimProfile {
  CameraSimProfile({
    required this.id,
    required this.name,
    required this.zhTitle,
    this.lutSlot = 0,
    this.lutStrength = 0,
    this.np3Slot = 0,
    this.skinLevel = 0,
    this.aspectIdx = 0,
    this.halation = 0,
    this.grainStyle = 0,
    this.grainStrengthCode = 0,
    this.grainNef = 0,
    this.softStyle = 0,
    this.softLevel = 0,
    this.vignette = 0,
    this.leakMode = 0,
    this.frameMode = 0,
    this.wmStyle = 0,
    this.wmSplitSet = true,
    this.wmExifOn = false,
    this.wmDateOn = false,
    this.defaultWmStyle = 1,
    this.stampMode = 0,
    this.stampStyle = 4, // orange + glow
    this.shutterEn = 0,
    this.shutterIdx = 0,
    this.shutterVolume = 0,
    this.halfSoundMode = 0,
  });

  final int id; // 0..31 Cloud (C01..C32), 32..63 Film (F01..F32)
  String name; // Printable ASCII <= 16 chars (written to Z30/CAM_NAMES.TXT)
  final String zhTitle;
  int lutSlot; // 0..32
  int lutStrength; // 0..9 -> 100%..10%
  int np3Slot; // 0..32
  int skinLevel; // 0..3
  int aspectIdx; // 0..6
  int halation; // 0..3
  int grainStyle; // 0..4 (OFF, FUJI400, HP5, TRIX400, CINE500)
  int grainStrengthCode; // 0..5
  int grainNef; // 0..1
  int softStyle; // 0..2
  int softLevel; // 0..2
  int vignette; // 0..3
  int leakMode; // 0..4
  int frameMode; // 0..4
  int wmStyle; // 0..11 (left brand badge)
  bool wmSplitSet; // true -> exif/date controlled independently from badge
  bool wmExifOn; // right line 1 (EXIF)
  bool wmDateOn; // right line 2 (date & time)
  final int defaultWmStyle;
  int stampMode; // 0..5
  int stampStyle; // 0..7 (low 2 bits = color, bit 2 = glow)
  int shutterEn; // 0..1
  int shutterIdx; // 0..4
  int shutterVolume; // 0..5
  int halfSoundMode; // 0=follow global, 1=OFF, 2=HALF.WAV, 3=follow shutterIdx

  bool get isCloud => id < CameraSimConstants.cloudCount;
  int get slotNumber => isCloud ? (id + 1) : (id - CameraSimConstants.filmStart + 1);
  int get groupIndex => ((slotNumber - 1) ~/ CameraSimConstants.groupSize).clamp(0, 3);
  String get groupLabel => isCloud
      ? CameraSimConstants.cloudGroupLabels[groupIndex]
      : CameraSimConstants.filmGroupLabels[groupIndex];
  String get codeLabel => isCloud
      ? 'C${slotNumber.toString().padLeft(2, '0')}'
      : 'F${slotNumber.toString().padLeft(2, '0')}';
  String get colorFileLabel => isCloud
      ? 'B${slotNumber.toString().padLeft(2, '0')}.YF4'
      : 'LUT${slotNumber.toString().padLeft(2, '0')}.YF4';
  String get sceneTag => (id >= 0 && id < CameraSimConstants.sceneGuides.length)
      ? CameraSimConstants.sceneGuides[id].$1
      : groupLabel;
  String get sceneDesc => (id >= 0 && id < CameraSimConstants.sceneGuides.length)
      ? CameraSimConstants.sceneGuides[id].$2
      : '$zhTitle · 适合$groupLabel场景直出';

  int get stampColor => stampStyle & 0x3;
  bool get stampGlow => (stampStyle & 0x4) != 0;

  bool get effectiveExifOn => wmExifOn;
  bool get effectiveDateOn => wmDateOn;
  bool get hasAnyWatermark => wmStyle > 0 || effectiveExifOn || effectiveDateOn;

  void setWatermarkSplit({int? badge, bool? exifOn, bool? dateOn}) {
    final prevExif = effectiveExifOn;
    final prevDate = effectiveDateOn;
    wmSplitSet = true;
    if (badge != null) wmStyle = badge.clamp(0, 11);
    wmExifOn = exifOn ?? prevExif;
    wmDateOn = dateOn ?? prevDate;
  }

  CameraSimProfile copy() => CameraSimProfile(
        id: id,
        name: name,
        zhTitle: zhTitle,
        lutSlot: lutSlot,
        lutStrength: lutStrength,
        np3Slot: np3Slot,
        skinLevel: skinLevel,
        aspectIdx: aspectIdx,
        halation: halation,
        grainStyle: grainStyle,
        grainStrengthCode: grainStrengthCode,
        grainNef: grainNef,
        softStyle: softStyle,
        softLevel: softLevel,
        vignette: vignette,
        leakMode: leakMode,
        frameMode: frameMode,
        wmStyle: wmStyle,
        wmSplitSet: wmSplitSet,
        wmExifOn: wmExifOn,
        wmDateOn: wmDateOn,
        defaultWmStyle: defaultWmStyle,
        stampMode: stampMode,
        stampStyle: stampStyle,
        shutterEn: shutterEn,
        shutterIdx: shutterIdx,
        shutterVolume: shutterVolume,
        halfSoundMode: halfSoundMode,
      );

  (int w1, int w2) packWords() {
    final gs = grainStyle.clamp(0, 4);
    final ls = lutSlot.clamp(0, 32);
    final ns = np3Slot.clamp(0, 32);
    final lstr = lutStrength.clamp(0, 9);
    final lk = leakMode.clamp(0, 4);
    final fr = frameMode.clamp(0, 4);
    final hm = halfSoundMode.clamp(0, 3);
    final w1 = (ls & 0x1F) |
        ((lstr & 0x3) << 5) |
        ((halation & 0x3) << 7) |
        ((gs & 0x3) << 9) |
        ((grainStrengthCode & 0x7) << 11) |
        ((grainNef & 0x1) << 14) |
        ((softStyle & 0x3) << 15) |
        ((softLevel & 0x3) << 17) |
        ((ns & 0x1F) << 19) |
        ((skinLevel & 0x3) << 24) |
        ((aspectIdx & 0x7) << 26) |
        ((vignette & 0x3) << 29) |
        ((hm & 0x1) << 31);

    final w2 = (stampMode & 0x7) |
        ((stampStyle & 0x7) << 3) |
        ((shutterEn & 0x1) << 6) |
        ((shutterIdx & 0x7) << 7) |
        ((shutterVolume & 0x7) << 10) |
        ((lk & 0x3) << 13) |
        ((fr & 0x3) << 15) |
        ((wmStyle & 0xF) << 17) |
        (((gs >> 2) & 0x1) << 21) |
        ((wmExifOn ? 1 : 0) << 22) |
        ((wmDateOn ? 1 : 0) << 23) |
        ((wmSplitSet ? 1 : 0) << 24) |
        (((fr >> 2) & 0x1) << 25) |
        (((ls >> 5) & 0x1) << 26) |
        (((ns >> 5) & 0x1) << 27) |
        (((lk >> 2) & 0x1) << 28) |
        (((lstr >> 2) & 0x3) << 29) |
        (((hm >> 1) & 0x1) << 31);
    return (w1 & 0xFFFFFFFF, w2 & 0xFFFFFFFF);
  }

  void applyWords(int w1, int w2) {
    var ls = (w1 & 0x1F) | (((w2 >> 26) & 0x1) << 5);
    var ns = ((w1 >> 19) & 0x1F) | (((w2 >> 27) & 0x1) << 5);
    if (ls > 32) ls = 0;
    if (ns > 32) ns = 0;
    if (ls > 0 && ns > 0) ns = 0;
    lutSlot = ls;
    np3Slot = ns;
    final lstr = ((w1 >> 5) & 0x3) | (((w2 >> 29) & 0x3) << 2);
    lutStrength = lstr <= 9 ? lstr : 0;
    halation = ((w1 >> 7) & 0x3).clamp(0, 3);
    final gsRaw = ((w1 >> 9) & 0x3) | (((w2 >> 21) & 0x1) << 2);
    grainStyle = gsRaw <= 4 ? gsRaw : 0;
    grainStrengthCode = ((w1 >> 11) & 0x7).clamp(0, 5);
    grainNef = (w1 >> 14) & 0x1;
    softStyle = ((w1 >> 15) & 0x3).clamp(0, 2);
    softLevel = ((w1 >> 17) & 0x3).clamp(0, 2);
    skinLevel = ((w1 >> 24) & 0x3).clamp(0, 3);
    aspectIdx = ((w1 >> 26) & 0x7).clamp(0, 6);
    vignette = ((w1 >> 29) & 0x3).clamp(0, 3);

    stampMode = (w2 & 0x7).clamp(0, 5);
    stampStyle = (w2 >> 3) & 0x7;
    shutterEn = (w2 >> 6) & 0x1;
    shutterIdx = ((w2 >> 7) & 0x7).clamp(0, 4);
    shutterVolume = ((w2 >> 10) & 0x7).clamp(0, 5);
    halfSoundMode = ((w1 >> 31) & 0x1) | (((w2 >> 31) & 0x1) << 1);
    final lkRaw = ((w2 >> 13) & 0x3) | (((w2 >> 28) & 0x1) << 2);
    leakMode = lkRaw <= 4 ? lkRaw : 0;
    frameMode = (((w2 >> 15) & 0x3) | (((w2 >> 25) & 0x1) << 2)).clamp(0, 4);
    final wm = (w2 >> 17) & 0xF;
    wmStyle = wm <= 11 ? wm : 0;
    wmExifOn = ((w2 >> 22) & 0x1) != 0;
    wmDateOn = ((w2 >> 23) & 0x1) != 0;
    wmSplitSet = ((w2 >> 24) & 0x1) != 0;
  }

  Map<String, dynamic> toJson() {
    final (w1, w2) = packWords();
    return {'id': id, 'name': name, 'w1': w1, 'w2': w2};
  }
}

class CameraSimCodec {
  /// Returns the 64 factory-default simulated cameras aligned 1:1 with Z30 firmware v5.
  static List<CameraSimProfile> createFactoryProfiles() {
    final g1 = CameraSimConstants.grainCodeForLevel(1);
    final g2 = CameraSimConstants.grainCodeForLevel(2);
    final g3 = CameraSimConstants.grainCodeForLevel(3);
    return [
      // === 0..31: 32 Cloud Color Simulated Cameras (C01..C32 -> Z30/NP3/B01..B32.YF4) ===
      // Group 1 (0..7): 胶片质感
      CameraSimProfile(id: 0,  name: 'Filmic',         zhTitle: '经典胶片',      np3Slot: 1,  defaultWmStyle: 2,  shutterEn: 1, shutterIdx: 0),
      CameraSimProfile(id: 1,  name: 'Portra 800 C',   zhTitle: '云创 Portra 800', np3Slot: 2,  skinLevel: 1, grainStyle: 1, grainStrengthCode: g1, defaultWmStyle: 6, shutterEn: 1, shutterIdx: 2),
      CameraSimProfile(id: 2,  name: 'Gold 200 C',     zhTitle: '云创金 200',     np3Slot: 3,  vignette: 1, defaultWmStyle: 11, shutterEn: 1, shutterIdx: 1),
      CameraSimProfile(id: 3,  name: 'Ektar 100 C',    zhTitle: '云创 Ektar 100', np3Slot: 4,  defaultWmStyle: 6,  shutterEn: 1, shutterIdx: 2),
      CameraSimProfile(id: 4,  name: 'Classic Chrome', zhTitle: '经典正片 CC',    np3Slot: 5,  aspectIdx: 1, defaultWmStyle: 5, shutterEn: 1, shutterIdx: 3),
      CameraSimProfile(id: 5,  name: 'Classic Neg C',  zhTitle: '云创经典负片',   np3Slot: 6,  grainStyle: 1, grainStrengthCode: g1, defaultWmStyle: 5, shutterEn: 1, shutterIdx: 3),
      CameraSimProfile(id: 6,  name: 'Nostalgic Neg',  zhTitle: '怀旧负片 NN',    np3Slot: 7,  softStyle: 1, softLevel: 0, defaultWmStyle: 5, shutterEn: 1, shutterIdx: 3),
      CameraSimProfile(id: 7,  name: 'Provia 100F C',  zhTitle: '云创 Provia',    np3Slot: 8,  defaultWmStyle: 5,  shutterEn: 1, shutterIdx: 0),

      // Group 2 (8..15): 日系清新
      CameraSimProfile(id: 8,  name: 'Japanesque',     zhTitle: '和风胶片',       np3Slot: 9,  defaultWmStyle: 5,  shutterEn: 1, shutterIdx: 3),
      CameraSimProfile(id: 9,  name: 'Hidamari',       zhTitle: '向阳日系',       np3Slot: 10, skinLevel: 1, softStyle: 1, softLevel: 0, defaultWmStyle: 5, shutterEn: 1, shutterIdx: 3),
      CameraSimProfile(id: 10, name: 'Air Green',      zhTitle: '空气绿',         np3Slot: 11, defaultWmStyle: 5,  shutterEn: 1, shutterIdx: 3),
      CameraSimProfile(id: 11, name: 'Pale Tale',      zhTitle: '淡彩物语',       np3Slot: 12, skinLevel: 1, softStyle: 1, softLevel: 0, defaultWmStyle: 5, shutterEn: 1, shutterIdx: 3),
      CameraSimProfile(id: 12, name: 'Vitality Film',  zhTitle: '活力胶片',       np3Slot: 13, defaultWmStyle: 2,  shutterEn: 1, shutterIdx: 0),
      CameraSimProfile(id: 13, name: 'Astia Soft',     zhTitle: '柔和人像 Astia', np3Slot: 14, skinLevel: 2, softStyle: 1, softLevel: 0, defaultWmStyle: 5, shutterEn: 1, shutterIdx: 3),
      CameraSimProfile(id: 14, name: 'Clear Portrait', zhTitle: '清透日系人像',   np3Slot: 15, skinLevel: 2, defaultWmStyle: 4, shutterEn: 1, shutterIdx: 4),
      CameraSimProfile(id: 15, name: 'Kota Green',     zhTitle: '京都森绿',       np3Slot: 16, defaultWmStyle: 5,  shutterEn: 1, shutterIdx: 3),

      // Group 3 (16..23): 电影氛围
      CameraSimProfile(id: 16, name: 'Vibrant 2383',   zhTitle: '鲜明 2383',      np3Slot: 17, aspectIdx: 4, softStyle: 2, softLevel: 0, defaultWmStyle: 9, shutterEn: 1, shutterIdx: 4),
      CameraSimProfile(id: 17, name: 'Teal&Orange',    zhTitle: '电影青橙',       np3Slot: 18, aspectIdx: 5, defaultWmStyle: 9, shutterEn: 1, shutterIdx: 4),
      CameraSimProfile(id: 18, name: 'Movie GrnOrg',   zhTitle: '电影绿橙',       np3Slot: 19, vignette: 1, defaultWmStyle: 9, shutterEn: 1, shutterIdx: 4),
      CameraSimProfile(id: 19, name: 'Cine NightRed',  zhTitle: '电影夜红',       np3Slot: 20, softStyle: 2, softLevel: 0, defaultWmStyle: 9, shutterEn: 1, shutterIdx: 4),
      CameraSimProfile(id: 20, name: 'Negative Cyan',  zhTitle: '青调负片',       np3Slot: 21, grainStyle: 1, grainStrengthCode: g1, defaultWmStyle: 2, shutterEn: 1, shutterIdx: 0),
      CameraSimProfile(id: 21, name: 'CineBias Red',   zhTitle: '红偏电影',       np3Slot: 22, aspectIdx: 4, defaultWmStyle: 9, shutterEn: 1, shutterIdx: 4),
      CameraSimProfile(id: 22, name: 'Blue Hour',      zhTitle: '蓝调时刻',       np3Slot: 23, vignette: 1, defaultWmStyle: 3, shutterEn: 1, shutterIdx: 1),
      CameraSimProfile(id: 23, name: 'Golden Dusk',    zhTitle: '落日余晖',       np3Slot: 24, halation: 1, defaultWmStyle: 4, shutterEn: 1, shutterIdx: 4),

      // Group 4 (24..31): 街拍复古
      CameraSimProfile(id: 24, name: 'Vintage Port',   zhTitle: '复古港风',       np3Slot: 25, softStyle: 2, softLevel: 0, defaultWmStyle: 3, shutterEn: 1, shutterIdx: 1),
      CameraSimProfile(id: 25, name: 'Vintage Flash',  zhTitle: '复古闪光',       np3Slot: 26, aspectIdx: 1, defaultWmStyle: 8, shutterEn: 1, shutterIdx: 3),
      CameraSimProfile(id: 26, name: 'Cafe Cat',       zhTitle: '咖啡馆的猫',     np3Slot: 27, vignette: 1, defaultWmStyle: 3, shutterEn: 1, shutterIdx: 1),
      CameraSimProfile(id: 27, name: 'Golden Brown',   zhTitle: '金棕质感',       np3Slot: 28, defaultWmStyle: 4, shutterEn: 1, shutterIdx: 4),
      CameraSimProfile(id: 28, name: 'Leica Vivid',    zhTitle: '徕卡德味',       np3Slot: 29, aspectIdx: 2, vignette: 1, defaultWmStyle: 3, shutterEn: 1, shutterIdx: 1),
      CameraSimProfile(id: 29, name: 'Faded Blue',     zhTitle: '褪色蓝调',       np3Slot: 30, grainStyle: 1, grainStrengthCode: g1, defaultWmStyle: 1, shutterEn: 1, shutterIdx: 0),
      CameraSimProfile(id: 30, name: 'XPAN Ilford BW', zhTitle: 'XPAN 宽幅黑白',  np3Slot: 31, aspectIdx: 6, grainStyle: 2, grainStrengthCode: g2, defaultWmStyle: 7, shutterEn: 1, shutterIdx: 3),
      CameraSimProfile(id: 31, name: 'Warm Autumn',    zhTitle: '秋日暖枫',       np3Slot: 32, aspectIdx: 1, vignette: 1, defaultWmStyle: 4, shutterEn: 1, shutterIdx: 1),

      // === 32..63: 32 LUT Simulated Cameras (F01..F32 -> Z30/LUT/LUT01..32.YF4) ===
      // Group 1 (32..39): 人像美颜
      CameraSimProfile(id: 32, name: 'Astia Soft',    zhTitle: '日系清透人像',   lutSlot: 1,  lutStrength: 1, skinLevel: 2, softStyle: 1, softLevel: 0, frameMode: 1, wmStyle: 5, wmExifOn: true, wmDateOn: true, defaultWmStyle: 5, shutterEn: 1, shutterIdx: 3),
      CameraSimProfile(id: 33, name: 'ProNeg Std',    zhTitle: '韩系冷白皮',     lutSlot: 2,  lutStrength: 2, skinLevel: 2, softStyle: 1, softLevel: 0, frameMode: 1, wmStyle: 5, wmExifOn: true, wmDateOn: true, defaultWmStyle: 5, shutterEn: 1, shutterIdx: 3),
      CameraSimProfile(id: 34, name: 'Portra 160',    zhTitle: '奶油肌人像',     lutSlot: 3,  lutStrength: 1, skinLevel: 2, softStyle: 1, softLevel: 0, grainStyle: 1, grainStrengthCode: g1, frameMode: 1, wmStyle: 4, wmExifOn: true, wmDateOn: true, defaultWmStyle: 4, shutterEn: 1, shutterIdx: 4),
      CameraSimProfile(id: 35, name: 'Slay Portrait', zhTitle: '杂志氛围人像',   lutSlot: 4,  lutStrength: 1, skinLevel: 1, halation: 1, vignette: 1, frameMode: 1, wmStyle: 3, wmExifOn: true, wmDateOn: true, defaultWmStyle: 3, shutterEn: 1, shutterIdx: 1),
      CameraSimProfile(id: 36, name: 'Pro 400H',      zhTitle: '逆光温柔人像',   lutSlot: 5,  lutStrength: 1, skinLevel: 1, softStyle: 1, softLevel: 0, halation: 1, grainStyle: 1, grainStrengthCode: g1, frameMode: 1, wmStyle: 5, wmExifOn: true, wmDateOn: true, defaultWmStyle: 5, shutterEn: 1, shutterIdx: 3),
      CameraSimProfile(id: 37, name: 'ProNeg Hi',     zhTitle: '质感高级人像',   lutSlot: 6,  lutStrength: 1, skinLevel: 1, aspectIdx: 1, vignette: 1, frameMode: 2, wmStyle: 4, wmExifOn: true, wmDateOn: true, defaultWmStyle: 4, shutterEn: 1, shutterIdx: 4),
      CameraSimProfile(id: 38, name: 'Portra 400NC',  zhTitle: '清甜少女暖阳',   lutSlot: 7,  lutStrength: 2, skinLevel: 2, softStyle: 1, softLevel: 0, halation: 1, frameMode: 1, wmStyle: 6, wmExifOn: true, wmDateOn: true, defaultWmStyle: 6, shutterEn: 1, shutterIdx: 2),
      CameraSimProfile(id: 39, name: 'Portra 800',    zhTitle: '暗光闪光人像',   lutSlot: 8,  lutStrength: 0, skinLevel: 1, softStyle: 1, softLevel: 0, halation: 2, grainStyle: 1, grainStrengthCode: g2, vignette: 1, frameMode: 2, wmStyle: 6, wmExifOn: true, wmDateOn: true, defaultWmStyle: 6, shutterEn: 1, shutterIdx: 2),

      // Group 2 (40..47): 经典胶片
      CameraSimProfile(id: 40, name: 'Portra 400',     zhTitle: '柯达经典 400',   lutSlot: 9,  lutStrength: 1, skinLevel: 1, halation: 1, grainStyle: 1, grainStrengthCode: g2, frameMode: 1, wmStyle: 6,  wmExifOn: true, wmDateOn: true, defaultWmStyle: 6,  shutterEn: 1, shutterIdx: 2),
      CameraSimProfile(id: 41, name: 'Gold 200',       zhTitle: '柯达暖阳金 200', lutSlot: 10, lutStrength: 0, halation: 2, grainStyle: 1, grainStrengthCode: g1, vignette: 1, leakMode: 1, frameMode: 3, wmStyle: 11, wmExifOn: true, wmDateOn: true, defaultWmStyle: 11, shutterEn: 1, shutterIdx: 1),
      CameraSimProfile(id: 42, name: 'Classic Chrome', zhTitle: '富士经典正片',   lutSlot: 11, lutStrength: 0, aspectIdx: 1, grainStyle: 1, grainStrengthCode: g2, vignette: 1, frameMode: 1, wmStyle: 5,  wmExifOn: true, wmDateOn: true, defaultWmStyle: 5,  shutterEn: 1, shutterIdx: 3),
      CameraSimProfile(id: 43, name: 'Fuji C200',      zhTitle: '富士日系 C200',  lutSlot: 12, lutStrength: 0, aspectIdx: 1, halation: 1, grainStyle: 1, grainStrengthCode: g2, leakMode: 1, frameMode: 3, wmStyle: 5,  wmExifOn: true, wmDateOn: true, defaultWmStyle: 5,  shutterEn: 1, shutterIdx: 3),
      CameraSimProfile(id: 44, name: 'Superia 400',    zhTitle: '富士街头负片',   lutSlot: 13, lutStrength: 1, halation: 1, grainStyle: 1, grainStrengthCode: g2, leakMode: 3, frameMode: 4, wmStyle: 5,  wmExifOn: true, wmDateOn: true, defaultWmStyle: 5,  shutterEn: 1, shutterIdx: 3),
      CameraSimProfile(id: 45, name: 'Kodachrome 64',  zhTitle: '柯达克罗姆 64',  lutSlot: 14, lutStrength: 1, halation: 1, grainStyle: 1, grainStrengthCode: g2, vignette: 1, leakMode: 1, frameMode: 2, wmStyle: 11, wmExifOn: true, wmDateOn: true, defaultWmStyle: 11, shutterEn: 1, shutterIdx: 1),
      CameraSimProfile(id: 46, name: 'Agfa Vista 200', zhTitle: '爱克发复古红',   lutSlot: 15, lutStrength: 1, halation: 1, grainStyle: 1, grainStrengthCode: g2, leakMode: 4, frameMode: 3, wmStyle: 11, wmExifOn: true, wmDateOn: true, defaultWmStyle: 11, shutterEn: 1, shutterIdx: 3),
      CameraSimProfile(id: 47, name: 'Polaroid 680',   zhTitle: '宝丽来一次成像', lutSlot: 16, lutStrength: 1, aspectIdx: 2, halation: 1, grainStyle: 1, grainStrengthCode: g2, leakMode: 1, frameMode: 3, wmStyle: 10, wmExifOn: true, wmDateOn: true, defaultWmStyle: 10, shutterEn: 1, shutterIdx: 3),

      // Group 3 (48..55): 风光街拍
      CameraSimProfile(id: 48, name: 'Ektar 100',     zhTitle: '鲜艳风光 Ektar', lutSlot: 17, lutStrength: 0, vignette: 1, frameMode: 4, wmStyle: 6, wmExifOn: true, wmDateOn: true, defaultWmStyle: 6, shutterEn: 1, shutterIdx: 2),
      CameraSimProfile(id: 49, name: 'Velvia 100',    zhTitle: '浓郁山海正片',   lutSlot: 18, lutStrength: 0, frameMode: 2, wmStyle: 5, wmExifOn: true, wmDateOn: true, defaultWmStyle: 5, shutterEn: 1, shutterIdx: 0),
      CameraSimProfile(id: 50, name: 'Provia 100F',   zhTitle: '通透旅行标准',   lutSlot: 19, lutStrength: 0, vignette: 1, frameMode: 4, wmStyle: 5, wmExifOn: true, wmDateOn: true, defaultWmStyle: 5, shutterEn: 1, shutterIdx: 0),
      CameraSimProfile(id: 51, name: 'Ektachrome VS', zhTitle: '湛蓝晴空海岛',   lutSlot: 20, lutStrength: 1, vignette: 1, frameMode: 1, wmStyle: 6, wmExifOn: true, wmDateOn: true, defaultWmStyle: 6, shutterEn: 1, shutterIdx: 2),
      CameraSimProfile(id: 52, name: 'Superia Reala', zhTitle: '清新城市漫步',   lutSlot: 21, lutStrength: 1, aspectIdx: 1, frameMode: 1, wmStyle: 5, wmExifOn: true, wmDateOn: true, defaultWmStyle: 5, shutterEn: 1, shutterIdx: 3),
      CameraSimProfile(id: 53, name: 'Slay Film',     zhTitle: '德味街拍扫街',   lutSlot: 22, lutStrength: 1, aspectIdx: 2, vignette: 1, grainStyle: 1, grainStrengthCode: g1, frameMode: 2, wmStyle: 3, wmExifOn: true, wmDateOn: true, defaultWmStyle: 3, shutterEn: 1, shutterIdx: 1),
      CameraSimProfile(id: 54, name: 'Cinema Amber',  zhTitle: '秋日金黄琥珀',   lutSlot: 23, lutStrength: 1, softStyle: 2, softLevel: 0, halation: 2, leakMode: 1, frameMode: 2, wmStyle: 4, wmExifOn: true, wmDateOn: true, defaultWmStyle: 4, shutterEn: 1, shutterIdx: 4),
      CameraSimProfile(id: 55, name: 'Superia 1600',  zhTitle: '理光夜街快拍',   lutSlot: 24, lutStrength: 1, aspectIdx: 1, halation: 2, grainStyle: 1, grainStrengthCode: g3, leakMode: 4, frameMode: 4, wmStyle: 8, wmExifOn: true, wmDateOn: true, defaultWmStyle: 8, shutterEn: 1, shutterIdx: 3),

      // Group 4 (56..63): 电影氛围（6 电影 + 2 精选黑白）
      CameraSimProfile(id: 56, name: 'Vision3 250D',  zhTitle: '日光电影 250D',  lutSlot: 25, lutStrength: 0, aspectIdx: 4, softStyle: 2, softLevel: 0, halation: 2, grainStyle: 4, grainStrengthCode: g2, vignette: 1, frameMode: 2, wmStyle: 9,  wmExifOn: true, wmDateOn: true, defaultWmStyle: 9,  shutterEn: 1, shutterIdx: 4),
      CameraSimProfile(id: 57, name: 'Vision3 500T',  zhTitle: '钨丝夜景 500T',  lutSlot: 26, lutStrength: 0, aspectIdx: 5, softStyle: 2, softLevel: 0, halation: 3, grainStyle: 4, grainStrengthCode: g3, vignette: 1, leakMode: 2, frameMode: 4, wmStyle: 11, wmExifOn: true, wmDateOn: true, defaultWmStyle: 11, shutterEn: 1, shutterIdx: 4),
      CameraSimProfile(id: 58, name: 'XPAN Cinema',   zhTitle: '哈苏宽幅电影',   lutSlot: 27, lutStrength: 1, aspectIdx: 6, halation: 2, grainStyle: 4, grainStrengthCode: g2, vignette: 1, frameMode: 2, wmStyle: 4,  wmExifOn: true, wmDateOn: true, defaultWmStyle: 4,  shutterEn: 1, shutterIdx: 4),
      CameraSimProfile(id: 59, name: 'Neon Night',    zhTitle: '赛博霓虹暗夜',   lutSlot: 28, lutStrength: 1, aspectIdx: 5, softStyle: 2, softLevel: 1, halation: 3, vignette: 1, frameMode: 2, wmStyle: 9,  wmExifOn: true, wmDateOn: true, defaultWmStyle: 9,  shutterEn: 1, shutterIdx: 4),
      CameraSimProfile(id: 60, name: 'Vintage Fade',  zhTitle: '文艺褪色电影',   lutSlot: 29, lutStrength: 2, aspectIdx: 3, grainStyle: 1, grainStrengthCode: g2, leakMode: 3, frameMode: 4, wmStyle: 3,  wmExifOn: true, wmDateOn: true, defaultWmStyle: 3,  shutterEn: 1, shutterIdx: 1),
      CameraSimProfile(id: 61, name: 'Cinema GTG',    zhTitle: '好莱坞大银幕',   lutSlot: 30, lutStrength: 1, aspectIdx: 5, softStyle: 2, softLevel: 0, halation: 2, vignette: 1, frameMode: 2, wmStyle: 9,  wmExifOn: true, wmDateOn: true, defaultWmStyle: 9,  shutterEn: 1, shutterIdx: 4),
      CameraSimProfile(id: 62, name: 'XPAN Acros BW', zhTitle: '精选黑白·XPAN',  lutSlot: 31, lutStrength: 0, aspectIdx: 6, grainStyle: 2, grainStrengthCode: g2, vignette: 2, frameMode: 2, wmStyle: 4,  wmExifOn: true, wmDateOn: true, defaultWmStyle: 4,  shutterEn: 1, shutterIdx: 4),
      CameraSimProfile(id: 63, name: 'Acros 100 BW',  zhTitle: '精选黑白·纪实',  lutSlot: 32, lutStrength: 0, aspectIdx: 1, grainStyle: 2, grainStrengthCode: g2, vignette: 1, frameMode: 2, wmStyle: 5,  wmExifOn: true, wmDateOn: true, defaultWmStyle: 5,  shutterEn: 1, shutterIdx: 3),
    ];
  }

  /// Packs all 64 simulated cameras into the exact 548-byte v2 `Z30/WL-CAMS.CFG` format.
  static Uint8List packCamsCfg(
    List<CameraSimProfile> profiles, {
    int activeId = CameraSimConstants.profileNone,
    int lastCloudId = 0,
    int lastFilmId = CameraSimConstants.filmStart,
  }) {
    if (profiles.length != CameraSimConstants.totalProfiles) {
      throw ArgumentError('Expected ${CameraSimConstants.totalProfiles} profiles, got ${profiles.length}');
    }
    final out = Uint8List(CameraSimConstants.camsCfgBytes);
    final bd = ByteData.sublistView(out);
    final words = Uint32List(CameraSimConstants.camsCfgWords);

    words[0] = CameraSimConstants.camsCfgMagic;
    words[1] = CameraSimConstants.camsCfgVersion;
    words[2] = activeId & 0xFF;
    words[3] = (lastCloudId & 0xFF) | ((lastFilmId & 0xFF) << 8);
    // Pause snapshot (4 words) = idle
    words[4] = 0;
    words[5] = 0;
    words[6] = CameraSimConstants.profileNone;
    words[7] = 0;

    for (var i = 0; i < CameraSimConstants.totalProfiles; i++) {
      final (w1, w2) = profiles[i].packWords();
      words[8 + i * 2] = w1;
      words[8 + i * 2 + 1] = w2;
    }
    var xor = 0;
    for (var i = 0; i < CameraSimConstants.camsCfgWords - 1; i++) {
      xor = (xor ^ words[i]) & 0xFFFFFFFF;
    }
    words[CameraSimConstants.camsCfgWords - 1] = (~xor) & 0xFFFFFFFF;

    for (var i = 0; i < CameraSimConstants.camsCfgWords; i++) {
      bd.setUint32(i * 4, words[i], Endian.little);
    }
    return out;
  }

  /// Parses an existing 548-byte v2 (or legacy 364-byte v1) `Z30/WL-CAMS.CFG` into `profiles`.
  static bool unpackCamsCfgInto(Uint8List raw, List<CameraSimProfile> profiles) {
    if (profiles.length != CameraSimConstants.totalProfiles) return false;
    final bd = ByteData.sublistView(raw);
    if (raw.length == CameraSimConstants.camsCfgBytes) {
      if (bd.getUint32(0, Endian.little) != CameraSimConstants.camsCfgMagic) return false;
      if (bd.getUint32(4, Endian.little) != CameraSimConstants.camsCfgVersion) return false;
      var xor = 0;
      for (var i = 0; i < CameraSimConstants.camsCfgWords - 1; i++) {
        xor = (xor ^ bd.getUint32(i * 4, Endian.little)) & 0xFFFFFFFF;
      }
      if (((~xor) & 0xFFFFFFFF) != bd.getUint32((CameraSimConstants.camsCfgWords - 1) * 4, Endian.little)) {
        return false;
      }
      for (var i = 0; i < CameraSimConstants.totalProfiles; i++) {
        final w1 = bd.getUint32((8 + i * 2) * 4, Endian.little);
        final w2 = bd.getUint32((8 + i * 2 + 1) * 4, Endian.little);
        profiles[i].applyWords(w1, w2);
      }
      return true;
    }
    if (raw.length == CameraSimConstants.camsCfgBytesV1) {
      if (bd.getUint32(0, Endian.little) != CameraSimConstants.camsCfgMagic) return false;
      if (bd.getUint32(4, Endian.little) != CameraSimConstants.camsCfgVersionV1) return false;
      var xor = 0;
      for (var i = 0; i < 90; i++) {
        xor = (xor ^ bd.getUint32(i * 4, Endian.little)) & 0xFFFFFFFF;
      }
      if (((~xor) & 0xFFFFFFFF) != bd.getUint32(90 * 4, Endian.little)) return false;
      for (var i = 0; i < 16; i++) {
        final cw1 = bd.getUint32((8 + i * 2) * 4, Endian.little);
        final cw2 = bd.getUint32((8 + i * 2 + 1) * 4, Endian.little);
        profiles[i].applyWords(cw1, cw2);
        final fw1 = bd.getUint32((8 + (16 + i) * 2) * 4, Endian.little);
        final fw2 = bd.getUint32((8 + (16 + i) * 2 + 1) * 4, Endian.little);
        profiles[CameraSimConstants.filmStart + i].applyWords(fw1, fw2);
      }
      return true;
    }
    return false;
  }

  /// Generates `Z30/CAM_NAMES.TXT` (ASCII only, max 16 chars per camera, 64 lines).
  static Uint8List buildCamNamesTxt(List<CameraSimProfile> profiles) {
    final sb = StringBuffer()
      ..writeln('# HaloLab Z30 Studio Camera Names (ASCII only, max 16 chars)')
      ..writeln('# C01..C32: Cloud Color Cameras  |  F01..F32: Film Cameras');
    for (var i = 0; i < CameraSimConstants.cloudCount && i < profiles.length; i++) {
      final safe = CameraSimConstants.sanitizeAsciiName(profiles[i].name);
      sb.writeln('C${(i + 1).toString().padLeft(2, '0')}=${safe.isEmpty ? 'Cloud ${i + 1}' : safe}');
    }
    for (var j = 0; j < CameraSimConstants.filmCount && (CameraSimConstants.filmStart + j) < profiles.length; j++) {
      final safe = CameraSimConstants.sanitizeAsciiName(profiles[CameraSimConstants.filmStart + j].name);
      sb.writeln('F${(j + 1).toString().padLeft(2, '0')}=${safe.isEmpty ? 'Film ${j + 1}' : safe}');
    }
    return Uint8List.fromList(ascii.encode(sb.toString()));
  }

  /// Parses `Z30/CAM_NAMES.TXT` into `profiles` in place (supports 1..64, C01..C32, F01..F32).
  static void applyCamNamesTxt(String text, List<CameraSimProfile> profiles) {
    final clean = text.startsWith('\ufeff') ? text.substring(1) : text;
    var seq = 0;
    for (final rawLine in clean.replaceAll('\r\n', '\n').split('\n')) {
      final line = rawLine.trim();
      if (line.isEmpty || line.startsWith('#')) continue;
      int? idx;
      var val = line;
      final sepIdx = line.contains('=') ? line.indexOf('=') : line.indexOf(':');
      if (sepIdx > 0) {
        final left = line.substring(0, sepIdx).trim().toUpperCase();
        final right = line.substring(sepIdx + 1).trim();
        final nOnly = int.tryParse(left);
        if (nOnly != null && nOnly >= 1 && nOnly <= CameraSimConstants.totalProfiles) {
          idx = nOnly - 1;
          val = right;
        } else if (left.length >= 2 && (left.startsWith('C') || left.startsWith('F'))) {
          final n = int.tryParse(left.substring(1));
          if (n != null && n >= 1 && n <= CameraSimConstants.cloudCount) {
            idx = left.startsWith('C') ? (n - 1) : (CameraSimConstants.filmStart + n - 1);
            val = right;
          }
        }
      }
      idx ??= seq < CameraSimConstants.totalProfiles ? seq++ : null;
      if (idx != null && idx < profiles.length) {
        final safe = CameraSimConstants.sanitizeAsciiName(val);
        if (safe.isNotEmpty) profiles[idx].name = safe;
      }
    }
  }
}
