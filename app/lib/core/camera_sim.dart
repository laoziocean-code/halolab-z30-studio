import 'dart:convert';
import 'dart:typed_data';

/// Bit-exact Dart port of HaloLab / Wonder Lantern Z30 `WL-CAMS.CFG` (364 B, v4)
/// and `CAM_NAMES.TXT` (32 simulated cameras: C01..C16 Cloud + F01..F16 Film).
///
/// Mirrors `wonder-lantern-z30/src/z30_extensions/host/camera_profiles.py`
/// and `modules/camera_profile/camera_profile.c`.
class CameraSimConstants {
  static const int camsCfgMagic = 0x4D434C57; // 'WLCM'
  static const int camsCfgVersion = 1;
  static const int camsCfgBytes = 364;
  static const int camsCfgWords = 91;
  static const int cloudCount = 16;
  static const int filmStart = 16;
  static const int filmCount = 16;
  static const int totalProfiles = 32;
  static const int profileNone = 0xFF;
  static const int customNameMaxLen = 16;

  static const List<int> lutStrengthPcts = [100, 75, 50, 25];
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
  static const List<String> leakLabels = ['关闭', '轻柔双角', '暖橙双边', '随机自然'];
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
  });

  final int id; // 0..15 Cloud (C01..C16), 16..31 Film (F01..F16)
  String name; // Printable ASCII <= 16 chars (written to Z30/CAM_NAMES.TXT)
  final String zhTitle;
  int lutSlot; // 0..16
  int lutStrength; // 0..3 -> 100/75/50/25%
  int np3Slot; // 0..16
  int skinLevel; // 0..3
  int aspectIdx; // 0..6
  int halation; // 0..3
  int grainStyle; // 0..4 (OFF, FUJI400, HP5, TRIX400, CINE500)
  int grainStrengthCode; // 0..5
  int grainNef; // 0..1
  int softStyle; // 0..2
  int softLevel; // 0..2
  int vignette; // 0..3
  int leakMode; // 0..3
  int frameMode; // 0..2
  int wmStyle; // 0..10 (left brand badge)
  bool wmSplitSet; // true -> exif/date controlled independently from badge
  bool wmExifOn; // right line 1 (EXIF)
  bool wmDateOn; // right line 2 (date & time)
  final int defaultWmStyle;
  int stampMode; // 0..5
  int stampStyle; // 0..7 (low 2 bits = color, bit 2 = glow)
  int shutterEn; // 0..1
  int shutterIdx; // 0..4
  int shutterVolume; // 0..5

  bool get isCloud => id < CameraSimConstants.cloudCount;
  int get slotNumber => isCloud ? (id + 1) : (id - CameraSimConstants.filmStart + 1);
  String get codeLabel => isCloud
      ? 'C${slotNumber.toString().padLeft(2, '0')}'
      : 'F${slotNumber.toString().padLeft(2, '0')}';
  String get colorFileLabel => isCloud
      ? 'B${slotNumber.toString().padLeft(2, '0')}.YF4'
      : 'LUT${slotNumber.toString().padLeft(2, '0')}.YF4';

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
      );

  (int w1, int w2) packWords() {
    final gs = grainStyle.clamp(0, 4);
    final w1 = (lutSlot & 0x1F) |
        ((lutStrength & 0x3) << 5) |
        ((halation & 0x3) << 7) |
        ((gs & 0x3) << 9) |
        ((grainStrengthCode & 0x7) << 11) |
        ((grainNef & 0x1) << 14) |
        ((softStyle & 0x3) << 15) |
        ((softLevel & 0x3) << 17) |
        ((np3Slot & 0x1F) << 19) |
        ((skinLevel & 0x3) << 24) |
        ((aspectIdx & 0x7) << 26) |
        ((vignette & 0x3) << 29);

    final w2 = (stampMode & 0x7) |
        ((stampStyle & 0x7) << 3) |
        ((shutterEn & 0x1) << 6) |
        ((shutterIdx & 0x7) << 7) |
        ((shutterVolume & 0x7) << 10) |
        ((leakMode & 0x3) << 13) |
        ((frameMode & 0x3) << 15) |
        ((wmStyle & 0xF) << 17) |
        (((gs >> 2) & 0x1) << 21) |
        ((wmExifOn ? 1 : 0) << 22) |
        ((wmDateOn ? 1 : 0) << 23) |
        ((wmSplitSet ? 1 : 0) << 24) |
        (((frameMode >> 2) & 0x1) << 25);
    return (w1 & 0xFFFFFFFF, w2 & 0xFFFFFFFF);
  }

  void applyWords(int w1, int w2) {
    var ls = w1 & 0x1F;
    var ns = (w1 >> 19) & 0x1F;
    if (ls > 16) ls = 0;
    if (ns > 16) ns = 0;
    if (ls > 0 && ns > 0) ns = 0;
    lutSlot = ls;
    np3Slot = ns;
    lutStrength = (w1 >> 5) & 0x3;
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
    leakMode = ((w2 >> 13) & 0x3).clamp(0, 3);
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
  /// Returns the 32 factory-default simulated cameras aligned 1:1 with Z30 firmware.
  static List<CameraSimProfile> createFactoryProfiles() {
    final g1 = CameraSimConstants.grainCodeForLevel(1);
    final g2 = CameraSimConstants.grainCodeForLevel(2);
    final g3 = CameraSimConstants.grainCodeForLevel(3);
    return [
      // 0..15: 16 Cloud Color Simulated Cameras (C01..C16 -> Z30/NP3/B01..B16.YF4)
      // Default: zero watermark/EXIF/date/frame for 0 ms Direct-ISP speed.
      CameraSimProfile(id: 0, name: 'Filmic', zhTitle: '经典胶片', np3Slot: 1, defaultWmStyle: 2),
      CameraSimProfile(id: 1, name: 'Vitality Film', zhTitle: '活力胶片', np3Slot: 2, defaultWmStyle: 2),
      CameraSimProfile(id: 2, name: 'Japanesque', zhTitle: '和风胶片', np3Slot: 3, defaultWmStyle: 5, shutterEn: 1, shutterIdx: 3),
      CameraSimProfile(id: 3, name: 'Negative Cyan', zhTitle: '青调负片', np3Slot: 4, defaultWmStyle: 2),
      CameraSimProfile(id: 4, name: 'Vibrant 2383', zhTitle: '鲜明 2383', np3Slot: 5, defaultWmStyle: 6),
      CameraSimProfile(id: 5, name: 'Vintage Port', zhTitle: '复古港风', np3Slot: 6, defaultWmStyle: 3, shutterEn: 1, shutterIdx: 1),
      CameraSimProfile(id: 6, name: 'Vintage Flash', zhTitle: '复古闪光', np3Slot: 7, defaultWmStyle: 8, shutterEn: 1, shutterIdx: 3),
      CameraSimProfile(id: 7, name: 'Teal&Orange', zhTitle: '青橙', np3Slot: 8, defaultWmStyle: 9),
      CameraSimProfile(id: 8, name: 'Movie GrnOrg', zhTitle: '电影绿橙', np3Slot: 9, defaultWmStyle: 9),
      CameraSimProfile(id: 9, name: 'Cine NightRed', zhTitle: '电影夜红', np3Slot: 10, defaultWmStyle: 9),
      CameraSimProfile(id: 10, name: 'Hidamari', zhTitle: '向阳日系', np3Slot: 11, defaultWmStyle: 5, shutterEn: 1, shutterIdx: 3),
      CameraSimProfile(id: 11, name: 'Air Green', zhTitle: '空气绿', np3Slot: 12, defaultWmStyle: 5, shutterEn: 1, shutterIdx: 3),
      CameraSimProfile(id: 12, name: 'Pale Tale', zhTitle: '淡彩物语', np3Slot: 13, defaultWmStyle: 5, shutterEn: 1, shutterIdx: 3),
      CameraSimProfile(id: 13, name: 'Cafe Cat', zhTitle: '咖啡馆的猫', np3Slot: 14, defaultWmStyle: 3, shutterEn: 1, shutterIdx: 1),
      CameraSimProfile(id: 14, name: 'Golden Brown', zhTitle: '金棕', np3Slot: 15, defaultWmStyle: 4, shutterEn: 1, shutterIdx: 4),
      CameraSimProfile(id: 15, name: 'Faded Blue', zhTitle: '褪色蓝', np3Slot: 16, defaultWmStyle: 1),

      // 16..31: 16 Virtual Film Cameras (F01..F16 -> Z30/LUT/LUT01..16.YF4)
      // Default: brand badge + model name + EXIF + date ON, with distinct frame styles.
      CameraSimProfile(id: 16, name: 'Portra 400', zhTitle: '柯达 Portra 400', lutSlot: 1, skinLevel: 1, softStyle: 1, softLevel: 0, halation: 1, grainStyle: 1, grainStrengthCode: g2, frameMode: 1, wmStyle: 6, wmExifOn: true, wmDateOn: true, defaultWmStyle: 6, shutterEn: 1, shutterIdx: 2),
      CameraSimProfile(id: 17, name: 'Gold 200', zhTitle: '柯达 Gold 200', lutSlot: 2, halation: 2, grainStyle: 1, grainStrengthCode: g1, vignette: 1, leakMode: 1, frameMode: 3, wmStyle: 11, wmExifOn: true, wmDateOn: true, defaultWmStyle: 11, shutterEn: 1, shutterIdx: 1),
      CameraSimProfile(id: 18, name: 'Pro 400H', zhTitle: '富士 Pro 400H', lutSlot: 3, skinLevel: 1, softStyle: 1, softLevel: 0, halation: 1, grainStyle: 1, grainStrengthCode: g1, frameMode: 1, wmStyle: 5, wmExifOn: true, wmDateOn: true, defaultWmStyle: 5, shutterEn: 1, shutterIdx: 3),
      CameraSimProfile(id: 19, name: 'Vision3 250D', zhTitle: '柯达 Vision3 250D', lutSlot: 4, aspectIdx: 4, softStyle: 2, softLevel: 0, halation: 2, grainStyle: 1, grainStrengthCode: g2, vignette: 1, frameMode: 2, wmStyle: 9, wmExifOn: true, wmDateOn: true, defaultWmStyle: 9, shutterEn: 1, shutterIdx: 4),
      CameraSimProfile(id: 20, name: 'Velvia 100', zhTitle: '富士 Velvia 100', lutSlot: 5, frameMode: 2, wmStyle: 5, wmExifOn: true, wmDateOn: true, defaultWmStyle: 5, shutterEn: 1, shutterIdx: 0),
      CameraSimProfile(id: 21, name: 'Vision3 500T', zhTitle: '柯达 Vision3 500T', lutSlot: 6, aspectIdx: 5, softStyle: 2, softLevel: 0, halation: 3, grainStyle: 1, grainStrengthCode: g3, vignette: 1, leakMode: 2, frameMode: 4, wmStyle: 11, wmExifOn: true, wmDateOn: true, defaultWmStyle: 11, shutterEn: 1, shutterIdx: 4),
      CameraSimProfile(id: 22, name: 'Ektar 100', zhTitle: '柯达 Ektar 100', lutSlot: 7, vignette: 1, frameMode: 4, wmStyle: 6, wmExifOn: true, wmDateOn: true, defaultWmStyle: 6, shutterEn: 1, shutterIdx: 2),
      CameraSimProfile(id: 23, name: 'Portra 800', zhTitle: '柯达 Portra 800', lutSlot: 8, softStyle: 1, softLevel: 0, halation: 2, grainStyle: 1, grainStrengthCode: g3, vignette: 1, frameMode: 2, wmStyle: 6, wmExifOn: true, wmDateOn: true, defaultWmStyle: 6, shutterEn: 1, shutterIdx: 2),
      CameraSimProfile(id: 24, name: 'Fuji C200', zhTitle: '富士 C200', lutSlot: 9, aspectIdx: 1, halation: 1, grainStyle: 1, grainStrengthCode: g2, leakMode: 1, frameMode: 3, wmStyle: 5, wmExifOn: true, wmDateOn: true, defaultWmStyle: 5, shutterEn: 1, shutterIdx: 3),
      CameraSimProfile(id: 25, name: 'Provia 100F', zhTitle: '富士 Provia 100F', lutSlot: 10, vignette: 1, frameMode: 4, wmStyle: 5, wmExifOn: true, wmDateOn: true, defaultWmStyle: 5, shutterEn: 1, shutterIdx: 0),
      CameraSimProfile(id: 26, name: 'Classic Neg', zhTitle: '富士 Classic Neg', lutSlot: 11, aspectIdx: 1, halation: 1, grainStyle: 1, grainStrengthCode: g2, vignette: 2, frameMode: 1, wmStyle: 3, wmExifOn: true, wmDateOn: true, defaultWmStyle: 3, shutterEn: 1, shutterIdx: 3),
      CameraSimProfile(id: 27, name: 'GR3 Positive', zhTitle: '理光 GR3 正片', lutSlot: 12, aspectIdx: 1, grainStyle: 1, grainStrengthCode: g1, vignette: 1, frameMode: 2, wmStyle: 8, wmExifOn: true, wmDateOn: true, defaultWmStyle: 8, shutterEn: 1, shutterIdx: 3),
      CameraSimProfile(id: 28, name: 'HP5 400', zhTitle: '伊尔福 HP5 400', lutSlot: 13, aspectIdx: 2, grainStyle: 2, grainStrengthCode: g3, vignette: 2, frameMode: 2, wmStyle: 7, wmExifOn: true, wmDateOn: true, defaultWmStyle: 7, shutterEn: 1, shutterIdx: 3),
      CameraSimProfile(id: 29, name: 'Cold Portrait', zhTitle: '冷白人像', lutSlot: 14, skinLevel: 2, softStyle: 1, softLevel: 0, grainStyle: 1, grainStrengthCode: g1, frameMode: 1, wmStyle: 4, wmExifOn: true, wmDateOn: true, defaultWmStyle: 4, shutterEn: 1, shutterIdx: 4),
      CameraSimProfile(id: 30, name: 'Cinema Teal', zhTitle: '电影青橙', lutSlot: 15, aspectIdx: 5, softStyle: 2, softLevel: 0, halation: 2, grainStyle: 1, grainStrengthCode: g1, vignette: 1, frameMode: 4, wmStyle: 9, wmExifOn: true, wmDateOn: true, defaultWmStyle: 9, shutterEn: 1, shutterIdx: 4),
      CameraSimProfile(id: 31, name: 'Airy Day', zhTitle: '日系空气', lutSlot: 16, softStyle: 1, softLevel: 0, halation: 1, frameMode: 3, wmStyle: 2, wmExifOn: true, wmDateOn: true, defaultWmStyle: 2, shutterEn: 1, shutterIdx: 3),
    ];
  }

  /// Packs all 32 simulated cameras into the exact 364-byte `Z30/WL-CAMS.CFG` format.
  static Uint8List packCamsCfg(
    List<CameraSimProfile> profiles, {
    int activeId = CameraSimConstants.profileNone,
    int lastCloudId = 0,
    int lastFilmId = CameraSimConstants.filmStart,
  }) {
    if (profiles.length != CameraSimConstants.totalProfiles) {
      throw ArgumentError('Expected 32 profiles, got ${profiles.length}');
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
    // Reserved words 72..89 remain 0
    var xor = 0;
    for (var i = 0; i < 90; i++) {
      xor = (xor ^ words[i]) & 0xFFFFFFFF;
    }
    words[90] = (~xor) & 0xFFFFFFFF;

    for (var i = 0; i < CameraSimConstants.camsCfgWords; i++) {
      bd.setUint32(i * 4, words[i], Endian.little);
    }
    return out;
  }

  /// Parses an existing 364-byte `Z30/WL-CAMS.CFG` and updates `profiles` in place.
  static bool unpackCamsCfgInto(Uint8List raw, List<CameraSimProfile> profiles) {
    if (raw.length != CameraSimConstants.camsCfgBytes || profiles.length != 32) {
      return false;
    }
    final bd = ByteData.sublistView(raw);
    if (bd.getUint32(0, Endian.little) != CameraSimConstants.camsCfgMagic) return false;
    if (bd.getUint32(4, Endian.little) != CameraSimConstants.camsCfgVersion) return false;
    var xor = 0;
    for (var i = 0; i < 90; i++) {
      xor = (xor ^ bd.getUint32(i * 4, Endian.little)) & 0xFFFFFFFF;
    }
    if (((~xor) & 0xFFFFFFFF) != bd.getUint32(90 * 4, Endian.little)) return false;

    for (var i = 0; i < 32; i++) {
      final w1 = bd.getUint32((8 + i * 2) * 4, Endian.little);
      final w2 = bd.getUint32((8 + i * 2 + 1) * 4, Endian.little);
      profiles[i].applyWords(w1, w2);
    }
    return true;
  }

  /// Generates `Z30/CAM_NAMES.TXT` (ASCII only, max 16 chars per camera).
  static Uint8List buildCamNamesTxt(List<CameraSimProfile> profiles) {
    final sb = StringBuffer()
      ..writeln('# HaloLab Z30 Studio Camera Names (ASCII only, max 16 chars)')
      ..writeln('# C01..C16: Cloud Color Cameras  |  F01..F16: Film Cameras');
    for (var i = 0; i < 16 && i < profiles.length; i++) {
      final safe = CameraSimConstants.sanitizeAsciiName(profiles[i].name);
      sb.writeln('C${(i + 1).toString().padLeft(2, '0')}=${safe.isEmpty ? 'Cloud ${i + 1}' : safe}');
    }
    for (var j = 0; j < 16 && (16 + j) < profiles.length; j++) {
      final safe = CameraSimConstants.sanitizeAsciiName(profiles[16 + j].name);
      sb.writeln('F${(j + 1).toString().padLeft(2, '0')}=${safe.isEmpty ? 'Film ${j + 1}' : safe}');
    }
    return Uint8List.fromList(ascii.encode(sb.toString()));
  }

  /// Parses `Z30/CAM_NAMES.TXT` into `profiles` in place.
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
        if (nOnly != null && nOnly >= 1 && nOnly <= 32) {
          idx = nOnly - 1;
          val = right;
        } else if (left.length >= 2 && (left.startsWith('C') || left.startsWith('F'))) {
          final n = int.tryParse(left.substring(1));
          if (n != null && n >= 1 && n <= 16) {
            idx = left.startsWith('C') ? (n - 1) : (16 + n - 1);
            val = right;
          }
        }
      }
      idx ??= seq < 32 ? seq++ : null;
      if (idx != null && idx < profiles.length) {
        final safe = CameraSimConstants.sanitizeAsciiName(val);
        if (safe.isNotEmpty) profiles[idx].name = safe;
      }
    }
  }
}
