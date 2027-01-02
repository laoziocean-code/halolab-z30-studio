import 'dart:convert';

/// 比例坐标 [0, 1] 画笔采样点，与输出分辨率无关。
class PortraitStrokePoint {
  const PortraitStrokePoint({
    required this.x,
    required this.y,
    this.pressure = 1.0,
  });

  final double x;
  final double y;
  final double pressure;

  Map<String, dynamic> toJson() => {
        'x': x.clamp(0.0, 1.0),
        'y': y.clamp(0.0, 1.0),
        'pressure': pressure.clamp(0.0, 1.0),
      };

  factory PortraitStrokePoint.fromJson(Map<String, dynamic> json) =>
      PortraitStrokePoint(
        x: ((json['x'] as num?)?.toDouble() ?? 0.0).clamp(0.0, 1.0),
        y: ((json['y'] as num?)?.toDouble() ?? 0.0).clamp(0.0, 1.0),
        pressure:
            ((json['pressure'] as num?)?.toDouble() ?? 1.0).clamp(0.0, 1.0),
      );
}

/// 蒙版笔画（使用比例坐标 [0, 1]，确保预览与全分辨率导出一致）。
class PortraitMaskStroke {
  const PortraitMaskStroke({
    required this.points,
    this.radius = 0.03,
    this.hardness = 0.5,
    this.opacity = 1.0,
    this.mode = 'add',
  });

  final List<PortraitStrokePoint> points;
  final double radius;
  final double hardness;
  final double opacity;
  final String mode; // 'add' | 'erase'

  Map<String, dynamic> toJson() => {
        'points': [for (final p in points) p.toJson()],
        'radius': radius.clamp(0.001, 0.5),
        'hardness': hardness.clamp(0.0, 1.0),
        'opacity': opacity.clamp(0.0, 1.0),
        'mode': mode,
      };

  factory PortraitMaskStroke.fromJson(Map<String, dynamic> json) {
    final pts = (json['points'] as List? ?? const [])
        .whereType<Map>()
        .map((m) => PortraitStrokePoint.fromJson(Map<String, dynamic>.from(m)))
        .toList();
    return PortraitMaskStroke(
      points: pts,
      radius: ((json['radius'] as num?)?.toDouble() ?? 0.03).clamp(0.001, 0.5),
      hardness: ((json['hardness'] as num?)?.toDouble() ?? 0.5).clamp(0.0, 1.0),
      opacity: ((json['opacity'] as num?)?.toDouble() ?? 1.0).clamp(0.0, 1.0),
      mode: (json['mode'] as String?) ?? 'add',
    );
  }
}

/// M3b 非破坏局部修复图层（Remove / Patch），随 `.portrait.json` 顶层持久化。
class PortraitRepairLayer {
  const PortraitRepairLayer({
    required this.tool,
    required this.strokes,
    this.dx = 0,
    this.dy = 0,
  });

  final String tool; // 'remove' | 'patch'
  final List<PortraitMaskStroke> strokes;
  final int dx;
  final int dy;

  Map<String, dynamic> toJson() => {
        'tool': tool,
        'strokes': [for (final s in strokes) s.toJson()],
        'dx': dx,
        'dy': dy,
      };

  factory PortraitRepairLayer.fromJson(Map<String, dynamic> json) {
    final rawStrokes = (json['strokes'] as List? ?? const [])
        .whereType<Map>()
        .map((m) => PortraitMaskStroke.fromJson(Map<String, dynamic>.from(m)))
        .toList();
    return PortraitRepairLayer(
      tool: (json['tool'] as String?) == 'patch' ? 'patch' : 'remove',
      strokes: rawStrokes,
      dx: ((json['dx'] as num?)?.toInt() ?? 0),
      dy: ((json['dy'] as num?)?.toInt() ?? 0),
    );
  }
}

/// 人像暗房模块标识（对应协议标准模块开关）。
class PortraitModuleIds {
  static const String tone = 'tone';
  static const String skin = 'skin';
  static const String eyes = 'eyes';
  static const String mouth = 'mouth';
  static const String backdrop = 'backdrop';
  static const String dodgeBurn = 'dodgeBurn';
  static const String shape = 'shape';
  static const String hair = 'hair';
  static const String relight = 'relight';
  static const String clothes = 'clothes';

  static const List<String> all = [
    tone, skin, eyes, mouth, backdrop, dodgeBurn, shape, hair, relight, clothes,
  ];
}

/// 全局色调参数。
class PortraitToneParams {
  const PortraitToneParams({
    this.exposureEv = 0.0,
    this.contrast = 0.0,
    this.highlights = 0.0,
    this.shadows = 0.0,
    this.warmth = 0.0,
    this.saturation = 1.0,
  });

  final double exposureEv;
  final double contrast;
  final double highlights;
  final double shadows;
  final double warmth;
  final double saturation;

  PortraitToneParams copyWith({
    double? exposureEv,
    double? contrast,
    double? highlights,
    double? shadows,
    double? warmth,
    double? saturation,
  }) =>
      PortraitToneParams(
        exposureEv: exposureEv ?? this.exposureEv,
        contrast: contrast ?? this.contrast,
        highlights: highlights ?? this.highlights,
        shadows: shadows ?? this.shadows,
        warmth: warmth ?? this.warmth,
        saturation: saturation ?? this.saturation,
      );

  Map<String, dynamic> toJson() => {
        'exposureEv': exposureEv,
        'contrast': contrast,
        'highlights': highlights,
        'shadows': shadows,
        'warmth': warmth,
        'saturation': saturation,
      };

  factory PortraitToneParams.fromJson(Map<String, dynamic>? json) {
    if (json == null) return const PortraitToneParams();
    return PortraitToneParams(
      exposureEv: (json['exposureEv'] as num?)?.toDouble() ?? 0.0,
      contrast: (json['contrast'] as num?)?.toDouble() ?? 0.0,
      highlights: (json['highlights'] as num?)?.toDouble() ?? 0.0,
      shadows: (json['shadows'] as num?)?.toDouble() ?? 0.0,
      warmth: (json['warmth'] as num?)?.toDouble() ?? 0.0,
      saturation: (json['saturation'] as num?)?.toDouble() ?? 1.0,
    );
  }
}

/// 皮肤精修参数（M2b：Face/Neck/Body 分区、纹理保留、痘痘/痣保护、油光抑制）。
class PortraitSkinParams {
  const PortraitSkinParams({
    this.smooth = 0.0,
    this.faceSmooth = 0.0,
    this.neckSmooth = 0.0,
    this.bodySmooth = 0.0,
    this.blemish = 0.0,
    this.evenTone = 0.0,
    this.oilControl = 0.0,
    this.texturePreserve = 0.65,
    this.protectMoles = true,
    this.moleThreshold = 12.0,
  });

  final double smooth;
  final double faceSmooth;
  final double neckSmooth;
  final double bodySmooth;
  final double blemish;
  final double evenTone;
  final double oilControl;
  final double texturePreserve;
  final bool protectMoles;
  final double moleThreshold;

  PortraitSkinParams copyWith({
    double? smooth,
    double? faceSmooth,
    double? neckSmooth,
    double? bodySmooth,
    double? blemish,
    double? evenTone,
    double? oilControl,
    double? texturePreserve,
    bool? protectMoles,
    double? moleThreshold,
  }) =>
      PortraitSkinParams(
        smooth: smooth ?? this.smooth,
        faceSmooth: faceSmooth ?? this.faceSmooth,
        neckSmooth: neckSmooth ?? this.neckSmooth,
        bodySmooth: bodySmooth ?? this.bodySmooth,
        blemish: blemish ?? this.blemish,
        evenTone: evenTone ?? this.evenTone,
        oilControl: oilControl ?? this.oilControl,
        texturePreserve: texturePreserve ?? this.texturePreserve,
        protectMoles: protectMoles ?? this.protectMoles,
        moleThreshold: moleThreshold ?? this.moleThreshold,
      );

  Map<String, dynamic> toJson() => {
        'smooth': smooth,
        'faceSmooth': faceSmooth,
        'neckSmooth': neckSmooth,
        'bodySmooth': bodySmooth,
        'blemish': blemish,
        'evenTone': evenTone,
        'oilControl': oilControl,
        'texturePreserve': texturePreserve,
        'protectMoles': protectMoles,
        'moleThreshold': moleThreshold,
      };

  factory PortraitSkinParams.fromJson(Map<String, dynamic>? json) {
    if (json == null) return const PortraitSkinParams();
    return PortraitSkinParams(
      smooth: (json['smooth'] as num?)?.toDouble() ?? 0.0,
      faceSmooth: (json['faceSmooth'] as num?)?.toDouble() ?? 0.0,
      neckSmooth: (json['neckSmooth'] as num?)?.toDouble() ?? 0.0,
      bodySmooth: (json['bodySmooth'] as num?)?.toDouble() ?? 0.0,
      blemish: (json['blemish'] as num?)?.toDouble() ?? 0.0,
      evenTone: (json['evenTone'] as num?)?.toDouble() ?? 0.0,
      oilControl: (json['oilControl'] as num?)?.toDouble() ?? 0.0,
      texturePreserve: (json['texturePreserve'] as num?)?.toDouble() ?? 0.65,
      protectMoles: json['protectMoles'] as bool? ?? true,
      moleThreshold: (json['moleThreshold'] as num?)?.toDouble() ?? 12.0,
    );
  }
}

/// 眼部/唇部/背景/中性灰/衣物占位参数。
class PortraitSimpleModuleParams {
  const PortraitSimpleModuleParams({
    this.amount = 0.0,
    this.detail = 0.0,
  });

  final double amount;
  final double detail;

  PortraitSimpleModuleParams copyWith({double? amount, double? detail}) =>
      PortraitSimpleModuleParams(
        amount: amount ?? this.amount,
        detail: detail ?? this.detail,
      );

  Map<String, dynamic> toJson() => {
        'amount': amount,
        'detail': detail,
      };

  factory PortraitSimpleModuleParams.fromJson(Map<String, dynamic>? json) {
    if (json == null) return const PortraitSimpleModuleParams();
    return PortraitSimpleModuleParams(
      amount: (json['amount'] as num?)?.toDouble() ?? 0.0,
      detail: (json['detail'] as num?)?.toDouble() ?? 0.0,
    );
  }
}

/// 眼部独立精修参数（明眸、黑眼圈、眼袋、眼白提亮、去红血丝）。
class PortraitEyesParams {
  const PortraitEyesParams({
    this.amount = 0.0,
    this.darkCircle = 0.0,
    this.eyeBag = 0.0,
    this.eyeWhite = 0.0,
    this.redness = 0.0,
  });

  final double amount;
  final double darkCircle;
  final double eyeBag;
  final double eyeWhite;
  final double redness;

  PortraitEyesParams copyWith({
    double? amount,
    double? darkCircle,
    double? eyeBag,
    double? eyeWhite,
    double? redness,
  }) =>
      PortraitEyesParams(
        amount: amount ?? this.amount,
        darkCircle: darkCircle ?? this.darkCircle,
        eyeBag: eyeBag ?? this.eyeBag,
        eyeWhite: eyeWhite ?? this.eyeWhite,
        redness: redness ?? this.redness,
      );

  Map<String, dynamic> toJson() => {
        'amount': amount,
        'darkCircle': darkCircle,
        'eyeBag': eyeBag,
        'eyeWhite': eyeWhite,
        'redness': redness,
      };

  factory PortraitEyesParams.fromJson(Map<String, dynamic>? json) {
    if (json == null) return const PortraitEyesParams();
    return PortraitEyesParams(
      amount: (json['amount'] as num?)?.toDouble() ?? 0.0,
      darkCircle: (json['darkCircle'] as num?)?.toDouble() ?? 0.0,
      eyeBag: (json['eyeBag'] as num?)?.toDouble() ?? 0.0,
      eyeWhite: (json['eyeWhite'] as num?)?.toDouble() ?? 0.0,
      redness: (json['redness'] as num?)?.toDouble() ?? 0.0,
    );
  }
}

/// 唇齿独立精修参数（气色、牙齿美白、唇色浓淡/色相/饱和度）。
class PortraitMouthParams {
  const PortraitMouthParams({
    this.amount = 0.0,
    this.teethWhiten = 0.0,
    this.lipColor = 0.0,
    this.lipHue = 0.0,
    this.lipSaturation = 0.0,
  });

  final double amount;
  final double teethWhiten;
  final double lipColor;
  final double lipHue;
  final double lipSaturation;

  PortraitMouthParams copyWith({
    double? amount,
    double? teethWhiten,
    double? lipColor,
    double? lipHue,
    double? lipSaturation,
  }) =>
      PortraitMouthParams(
        amount: amount ?? this.amount,
        teethWhiten: teethWhiten ?? this.teethWhiten,
        lipColor: lipColor ?? this.lipColor,
        lipHue: lipHue ?? this.lipHue,
        lipSaturation: lipSaturation ?? this.lipSaturation,
      );

  Map<String, dynamic> toJson() => {
        'amount': amount,
        'teethWhiten': teethWhiten,
        'lipColor': lipColor,
        'lipHue': lipHue,
        'lipSaturation': lipSaturation,
      };

  factory PortraitMouthParams.fromJson(Map<String, dynamic>? json) {
    if (json == null) return const PortraitMouthParams();
    return PortraitMouthParams(
      amount: (json['amount'] as num?)?.toDouble() ?? 0.0,
      teethWhiten: (json['teethWhiten'] as num?)?.toDouble() ?? 0.0,
      lipColor: (json['lipColor'] as num?)?.toDouble() ?? 0.0,
      lipHue: (json['lipHue'] as num?)?.toDouble() ?? 0.0,
      lipSaturation: (json['lipSaturation'] as num?)?.toDouble() ?? 0.0,
    );
  }
}

/// 背景平滑、亮度均匀与瑕疵压制参数。
class PortraitBackdropParams {
  const PortraitBackdropParams({
    this.amount = 0.0, this.brightness = 0.0, this.uniformity = 0.0, this.spotSuppress = 0.0,
  });
  final double amount, brightness, uniformity, spotSuppress;
  PortraitBackdropParams copyWith({double? amount, double? brightness, double? uniformity, double? spotSuppress}) =>
      PortraitBackdropParams(amount: amount ?? this.amount, brightness: brightness ?? this.brightness, uniformity: uniformity ?? this.uniformity, spotSuppress: spotSuppress ?? this.spotSuppress);
  Map<String, dynamic> toJson() => {'amount': amount, 'brightness': brightness, 'uniformity': uniformity, 'spotSuppress': spotSuppress};
  factory PortraitBackdropParams.fromJson(Map<String, dynamic>? json) {
    if (json == null) return const PortraitBackdropParams();
    return PortraitBackdropParams(
      amount: (json['amount'] as num?)?.toDouble() ?? 0.0,
      brightness: (json['brightness'] as num?)?.toDouble() ?? 0.0,
      uniformity: (json['uniformity'] as num?)?.toDouble() ?? 0.0,
      spotSuppress: (json['spotSuppress'] as num?)?.toDouble() ?? 0.0,
    );
  }
}

class PortraitShapeParams {
  const PortraitShapeParams({
    this.slimFace = 0.0,
    this.jawline = 0.0,
    this.headSize = 0.0,
    this.faceSymmetry = 0.0,
    this.eyeEnlarge = 0.0,
    this.eyeHeight = 0.0,
    this.eyeTilt = 0.0,
    this.noseSlim = 0.0,
    this.noseBridge = 0.0,
    this.noseLength = 0.0,
    this.mouthSmile = 0.0,
    this.mouthWidth = 0.0,
    this.mouthThickness = 0.0,
    this.waistSlim = 0.0,
    this.shoulderSlim = 0.0,
    this.legLength = 0.0,
  });
  final double slimFace,
      jawline,
      headSize,
      faceSymmetry,
      eyeEnlarge,
      eyeHeight,
      eyeTilt,
      noseSlim,
      noseBridge,
      noseLength,
      mouthSmile,
      mouthWidth,
      mouthThickness,
      waistSlim,
      shoulderSlim,
      legLength;
  Map<String, dynamic> toJson() => {
        'slimFace': slimFace,
        'jawline': jawline,
        'headSize': headSize,
        'faceSymmetry': faceSymmetry,
        'eyeEnlarge': eyeEnlarge,
        'eyeHeight': eyeHeight,
        'eyeTilt': eyeTilt,
        'noseSlim': noseSlim,
        'noseBridge': noseBridge,
        'noseLength': noseLength,
        'mouthSmile': mouthSmile,
        'mouthWidth': mouthWidth,
        'mouthThickness': mouthThickness,
        'waistSlim': waistSlim,
        'shoulderSlim': shoulderSlim,
        'legLength': legLength,
      };
  factory PortraitShapeParams.fromJson(Map<String, dynamic>? json) {
    if (json == null) return const PortraitShapeParams();
    double v(String k) => (json[k] as num?)?.toDouble() ?? 0.0;
    return PortraitShapeParams(
      slimFace: v('slimFace'),
      jawline: v('jawline'),
      headSize: v('headSize'),
      faceSymmetry: v('faceSymmetry'),
      eyeEnlarge: v('eyeEnlarge'),
      eyeHeight: v('eyeHeight'),
      eyeTilt: v('eyeTilt'),
      noseSlim: v('noseSlim'),
      noseBridge: v('noseBridge'),
      noseLength: v('noseLength'),
      mouthSmile: v('mouthSmile'),
      mouthWidth: v('mouthWidth'),
      mouthThickness: v('mouthThickness'),
      waistSlim: v('waistSlim'),
      shoulderSlim: v('shoulderSlim'),
      legLength: v('legLength'),
    );
  }
}

/// 画布手动推拉液化笔触（归一化 `[0, 1]` 坐标，预览与全分辨率导出像素一致）。
class PortraitLiquifyStroke {
  const PortraitLiquifyStroke({
    required this.fromX,
    required this.fromY,
    required this.toX,
    required this.toY,
    this.radius = 0.06,
    this.strength = 0.55,
  });

  final double fromX;
  final double fromY;
  final double toX;
  final double toY;
  final double radius;
  final double strength;

  Map<String, dynamic> toJson() => {
        'fromX': fromX,
        'fromY': fromY,
        'toX': toX,
        'toY': toY,
        'radius': radius,
        'strength': strength,
      };

  factory PortraitLiquifyStroke.fromJson(Map<String, dynamic> json) =>
      PortraitLiquifyStroke(
        fromX: ((json['fromX'] as num?)?.toDouble() ?? 0.5).clamp(0.0, 1.0),
        fromY: ((json['fromY'] as num?)?.toDouble() ?? 0.5).clamp(0.0, 1.0),
        toX: ((json['toX'] as num?)?.toDouble() ?? 0.5).clamp(0.0, 1.0),
        toY: ((json['toY'] as num?)?.toDouble() ?? 0.5).clamp(0.0, 1.0),
        radius: ((json['radius'] as num?)?.toDouble() ?? 0.06).clamp(0.01, 0.35),
        strength: ((json['strength'] as num?)?.toDouble() ?? 0.55).clamp(0.05, 1.0),
      );
}

class PortraitHairParams {
  const PortraitHairParams({this.exposure = 0.0, this.highlight = 0.0, this.smooth = 0.0});
  final double exposure, highlight, smooth;
  Map<String, dynamic> toJson() => {'exposure': exposure, 'highlight': highlight, 'smooth': smooth};
  factory PortraitHairParams.fromJson(Map<String, dynamic>? json) {
    if (json == null) return const PortraitHairParams();
    return PortraitHairParams(
      exposure: (json['exposure'] as num?)?.toDouble() ?? 0.0,
      highlight: (json['highlight'] as num?)?.toDouble() ?? 0.0,
      smooth: (json['smooth'] as num?)?.toDouble() ?? 0.0,
    );
  }
}

class PortraitRelightParams {
  const PortraitRelightParams({
    this.exposureEv = 0.0, this.warmth = 0.0, this.offsetX = 0.0,
    this.offsetY = 0.0, this.radius = 1.0, this.feather = 0.7,
  });
  final double exposureEv, warmth, offsetX, offsetY, radius, feather;
  PortraitRelightParams copyWith({double? exposureEv, double? warmth, double? offsetX, double? offsetY, double? radius, double? feather}) =>
      PortraitRelightParams(
        exposureEv: exposureEv ?? this.exposureEv, warmth: warmth ?? this.warmth,
        offsetX: offsetX ?? this.offsetX, offsetY: offsetY ?? this.offsetY,
        radius: radius ?? this.radius, feather: feather ?? this.feather,
      );
  Map<String, dynamic> toJson() => {'exposureEv': exposureEv, 'warmth': warmth, 'offsetX': offsetX, 'offsetY': offsetY, 'radius': radius, 'feather': feather};
  factory PortraitRelightParams.fromJson(Map<String, dynamic>? json) {
    if (json == null) return const PortraitRelightParams();
    final ev = json['exposureEv'] ?? json['amount'];
    return PortraitRelightParams(
      exposureEv: (ev as num?)?.toDouble() ?? 0.0,
      warmth: (json['warmth'] as num?)?.toDouble() ?? 0.0,
      offsetX: (json['offsetX'] as num?)?.toDouble() ?? 0.0,
      offsetY: (json['offsetY'] as num?)?.toDouble() ?? 0.0,
      radius: (json['radius'] as num?)?.toDouble() ?? 1.0,
      feather: (json['feather'] as num?)?.toDouble() ?? 0.7,
    );
  }
}

class PortraitClothesParams {
  const PortraitClothesParams({this.smooth = 0.0, this.brightness = 0.0});
  final double smooth, brightness;
  Map<String, dynamic> toJson() => {'smooth': smooth, 'brightness': brightness};
  factory PortraitClothesParams.fromJson(Map<String, dynamic>? json) {
    if (json == null) return const PortraitClothesParams();
    return PortraitClothesParams(
      smooth: (json['smooth'] as num?)?.toDouble() ?? (json['amount'] as num?)?.toDouble() ?? 0.0,
      brightness: (json['brightness'] as num?)?.toDouble() ?? 0.0,
    );
  }
}

/// Dodge & Burn 局部提亮/压暗与轮廓塑形参数。
class PortraitDodgeBurnParams {
  const PortraitDodgeBurnParams({
    this.amount = 0.0,
    this.dodge = 0.0,
    this.burn = 0.0,
  });

  final double amount;
  final double dodge;
  final double burn;

  PortraitDodgeBurnParams copyWith({
    double? amount,
    double? dodge,
    double? burn,
  }) =>
      PortraitDodgeBurnParams(
        amount: amount ?? this.amount,
        dodge: dodge ?? this.dodge,
        burn: burn ?? this.burn,
      );

  Map<String, dynamic> toJson() => {
        'amount': amount,
        'dodge': dodge,
        'burn': burn,
      };

  factory PortraitDodgeBurnParams.fromJson(Map<String, dynamic>? json) {
    if (json == null) return const PortraitDodgeBurnParams();
    return PortraitDodgeBurnParams(
      amount: (json['amount'] as num?)?.toDouble() ?? 0.0,
      dodge: (json['dodge'] as num?)?.toDouble() ?? 0.0,
      burn: (json['burn'] as num?)?.toDouble() ?? 0.0,
    );
  }
}

/// `.portrait.json` 核心编辑状态（`schemaVersion: 1`）。
class PortraitEditState {
  const PortraitEditState({
    this.schemaVersion = currentSchemaVersion,
    this.revision = 1,
    this.tone = const PortraitToneParams(),
    this.skin = const PortraitSkinParams(),
    this.eyes = const PortraitEyesParams(),
    this.mouth = const PortraitMouthParams(),
    this.backdrop = const PortraitBackdropParams(),
    this.dodgeBurn = const PortraitDodgeBurnParams(),
    this.shape = const PortraitShapeParams(),
    this.hair = const PortraitHairParams(),
    this.relight = const PortraitRelightParams(),
    this.clothes = const PortraitClothesParams(),
    this.disabled = const <String>{},
    this.opacity = 1.0,
    this.flipHorizontal = false,
    this.rotationQuarter = 0,
    this.liquifyStrokes = const <PortraitLiquifyStroke>[],
    this.masks = const <String, List<PortraitMaskStroke>>{},
    this.repairLayers = const <PortraitRepairLayer>[],
    this.faceParams = const <String, Map<String, dynamic>>{},
    this.selectedFaceId,
    this.subjectMatting = 'selfie_only',
  });

  static const int currentSchemaVersion = 1;

  final int schemaVersion;
  final int revision;
  final PortraitToneParams tone;
  final PortraitSkinParams skin;
  final PortraitEyesParams eyes;
  final PortraitMouthParams mouth;
  final PortraitBackdropParams backdrop;
  final PortraitDodgeBurnParams dodgeBurn;
  final PortraitShapeParams shape;
  final PortraitHairParams hair;
  final PortraitRelightParams relight;
  final PortraitClothesParams clothes;
  final Set<String> disabled;
  final double opacity;
  final bool flipHorizontal;
  /// 顺时针 90° 旋转次数（0=0°, 1=90°, 2=180°, 3=270°），预览/人脸检测/导出同步生效。
  final int rotationQuarter;
  /// 手动画布推拉液化笔触（分辨率无关，纳入撤销栈与 sidecar 持久化）。
  final List<PortraitLiquifyStroke> liquifyStrokes;
  final Map<String, List<PortraitMaskStroke>> masks;
  final List<PortraitRepairLayer> repairLayers;
  final Map<String, Map<String, dynamic>> faceParams;
  final String? selectedFaceId;

  /// 主体抠图模式：`birefnet`（高质量）或 `selfie_only`（轻量快速护显存）。
  final String subjectMatting;

  bool isModuleEnabled(String moduleId) => !disabled.contains(moduleId);

  PortraitEditState toggleModule(String moduleId) {
    final next = Set<String>.from(disabled);
    if (!next.add(moduleId)) {
      next.remove(moduleId);
    }
    return copyWith(disabled: next, revision: revision + 1);
  }

  PortraitEditState copyWith({
    int? schemaVersion,
    int? revision,
    PortraitToneParams? tone,
    PortraitSkinParams? skin,
    PortraitEyesParams? eyes,
    PortraitMouthParams? mouth,
    PortraitBackdropParams? backdrop,
    PortraitDodgeBurnParams? dodgeBurn,
    PortraitShapeParams? shape,
    PortraitHairParams? hair,
    PortraitRelightParams? relight,
    PortraitClothesParams? clothes,
    Set<String>? disabled,
    double? opacity,
    bool? flipHorizontal,
    int? rotationQuarter,
    List<PortraitLiquifyStroke>? liquifyStrokes,
    Map<String, List<PortraitMaskStroke>>? masks,
    List<PortraitRepairLayer>? repairLayers,
    Map<String, Map<String, dynamic>>? faceParams,
    Object? selectedFaceId = _unset,
    String? subjectMatting,
  }) =>
      PortraitEditState(
        schemaVersion: schemaVersion ?? this.schemaVersion,
        revision: revision ?? this.revision,
        tone: tone ?? this.tone,
        skin: skin ?? this.skin,
        eyes: eyes ?? this.eyes,
        mouth: mouth ?? this.mouth,
        backdrop: backdrop ?? this.backdrop,
        dodgeBurn: dodgeBurn ?? this.dodgeBurn,
        shape: shape ?? this.shape,
        hair: hair ?? this.hair,
        relight: relight ?? this.relight,
        clothes: clothes ?? this.clothes,
        disabled: disabled ?? this.disabled,
        opacity: (opacity ?? this.opacity).clamp(0.0, 1.0),
        flipHorizontal: flipHorizontal ?? this.flipHorizontal,
        rotationQuarter: ((rotationQuarter ?? this.rotationQuarter) % 4 + 4) % 4,
        liquifyStrokes: liquifyStrokes ?? this.liquifyStrokes,
        masks: masks ?? this.masks,
        repairLayers: repairLayers ?? this.repairLayers,
        faceParams: faceParams ?? this.faceParams,
        selectedFaceId: identical(selectedFaceId, _unset)
            ? this.selectedFaceId
            : selectedFaceId as String?,
        subjectMatting: subjectMatting ?? this.subjectMatting,
      );

  static const Object _unset = Object();

  /// 转换为 RPC `applyAdjustment.params` 线格式。
  Map<String, dynamic> toParamsJson() => {
        'tone': tone.toJson(),
        'skin': skin.toJson(),
        'eyes': eyes.toJson(),
        'mouth': mouth.toJson(),
        'backdrop': backdrop.toJson(),
        'dodgeBurn': dodgeBurn.toJson(),
        'shape': shape.toJson(),
        'hair': hair.toJson(),
        'relight': relight.toJson(),
        'clothes': clothes.toJson(),
        'disabled': (disabled.toList()..sort()),
        'opacity': opacity,
        'flipHorizontal': flipHorizontal,
        if (rotationQuarter % 4 != 0) 'rotationQuarter': rotationQuarter % 4,
        if (liquifyStrokes.isNotEmpty)
          'liquifyStrokes': [for (final s in liquifyStrokes) s.toJson()],
        'subjectMatting':
            subjectMatting == 'selfie_only' ? 'selfie_only' : 'birefnet',
        if (faceParams.isNotEmpty) 'faceParams': faceParams,
        if (selectedFaceId != null) 'selectedFaceId': selectedFaceId,
      };

  /// 转换为 `.portrait.json` 持久化结构（含 `schemaVersion: 1` 与画笔蒙版）。
  Map<String, dynamic> toJson({String? sourcePath, String? sourceSha256}) => {
        'schemaVersion': schemaVersion,
        'revision': revision,
        if (sourcePath != null) 'sourcePath': sourcePath,
        if (sourceSha256 != null) 'sourceSha256': sourceSha256,
        'params': toParamsJson(),
        'masks': {
          for (final entry in masks.entries)
            entry.key: [for (final s in entry.value) s.toJson()],
        },
        if (repairLayers.isNotEmpty)
          'repairLayers': [for (final l in repairLayers) l.toJson()],
        'updatedAt': DateTime.now().toUtc().toIso8601String(),
      };

  String toJsonString({String? sourcePath, String? sourceSha256}) =>
      const JsonEncoder.withIndent('  ')
          .convert(toJson(sourcePath: sourcePath, sourceSha256: sourceSha256));

  factory PortraitEditState.fromJson(Map<String, dynamic> json) {
    final version = (json['schemaVersion'] as num?)?.toInt() ?? 1;
    // 预留未来 schema 迁移入口：当前仅 v1。
    final Map<String, dynamic> params = json['params'] is Map
        ? Map<String, dynamic>.from(json['params'] as Map)
        : json;

    Map<String, dynamic>? section(String key) => params[key] is Map
        ? Map<String, dynamic>.from(params[key] as Map)
        : null;

    final disabledSet = <String>{
      for (final item in (params['disabled'] as List? ?? const []))
        if (item is String && item.isNotEmpty) item,
    };

    final masksMap = <String, List<PortraitMaskStroke>>{};
    final rawMasks = json['masks'];
    if (rawMasks is Map) {
      for (final entry in rawMasks.entries) {
        final key = entry.key.toString();
        final list = (entry.value as List? ?? const [])
            .whereType<Map>()
            .map((m) =>
                PortraitMaskStroke.fromJson(Map<String, dynamic>.from(m)))
            .toList();
        masksMap[key] = list;
      }
    }

    return PortraitEditState(
      schemaVersion: version < 1 ? currentSchemaVersion : version,
      revision: (json['revision'] as num?)?.toInt() ?? 1,
      tone: PortraitToneParams.fromJson(section('tone')),
      skin: PortraitSkinParams.fromJson(section('skin')),
      eyes: PortraitEyesParams.fromJson(section('eyes')),
      mouth: PortraitMouthParams.fromJson(section('mouth')),
      backdrop: PortraitBackdropParams.fromJson(section('backdrop')),
      dodgeBurn: PortraitDodgeBurnParams.fromJson(section('dodgeBurn')),
      shape: PortraitShapeParams.fromJson(section('shape')),
      hair: PortraitHairParams.fromJson(section('hair')),
      relight: PortraitRelightParams.fromJson(section('relight')),
      clothes: PortraitClothesParams.fromJson(section('clothes')),
      disabled: disabledSet,
      opacity: ((params['opacity'] as num?)?.toDouble() ?? 1.0).clamp(0.0, 1.0),
      flipHorizontal: params['flipHorizontal'] == true,
      rotationQuarter: (((params['rotationQuarter'] as num?)?.toInt() ?? 0) % 4 + 4) % 4,
      liquifyStrokes: [
        for (final item in (params['liquifyStrokes'] as List? ?? const []))
          if (item is Map)
            PortraitLiquifyStroke.fromJson(Map<String, dynamic>.from(item)),
      ],
      masks: masksMap,
      repairLayers: [
        for (final item in (json['repairLayers'] as List? ?? const []))
          if (item is Map)
            PortraitRepairLayer.fromJson(Map<String, dynamic>.from(item)),
      ],
      faceParams: {
        if (params['faceParams'] is Map)
          for (final e in (params['faceParams'] as Map).entries)
            if (e.value is Map)
              e.key.toString(): Map<String, dynamic>.from(e.value as Map),
      },
      selectedFaceId: params['selectedFaceId']?.toString(),
      subjectMatting: params['subjectMatting'] == 'birefnet'
          ? 'birefnet'
          : 'selfie_only',
    );
  }
}
