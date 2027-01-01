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

/// 人像暗房模块标识（对应协议标准模块开关）。
class PortraitModuleIds {
  static const String tone = 'tone';
  static const String skin = 'skin';
  static const String eyes = 'eyes';
  static const String mouth = 'mouth';
  static const String backdrop = 'backdrop';
  static const String dodgeBurn = 'dodgeBurn';
  static const String relight = 'relight';
  static const String clothes = 'clothes';

  static const List<String> all = [
    tone,
    skin,
    eyes,
    mouth,
    backdrop,
    dodgeBurn,
    relight,
    clothes,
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

/// 皮肤磨皮与匀色参数（M1 占位契约）。
class PortraitSkinParams {
  const PortraitSkinParams({
    this.smooth = 0.0,
    this.blemish = 0.0,
    this.evenTone = 0.0,
    this.texturePreserve = 0.65,
  });

  final double smooth;
  final double blemish;
  final double evenTone;
  final double texturePreserve;

  PortraitSkinParams copyWith({
    double? smooth,
    double? blemish,
    double? evenTone,
    double? texturePreserve,
  }) =>
      PortraitSkinParams(
        smooth: smooth ?? this.smooth,
        blemish: blemish ?? this.blemish,
        evenTone: evenTone ?? this.evenTone,
        texturePreserve: texturePreserve ?? this.texturePreserve,
      );

  Map<String, dynamic> toJson() => {
        'smooth': smooth,
        'blemish': blemish,
        'evenTone': evenTone,
        'texturePreserve': texturePreserve,
      };

  factory PortraitSkinParams.fromJson(Map<String, dynamic>? json) {
    if (json == null) return const PortraitSkinParams();
    return PortraitSkinParams(
      smooth: (json['smooth'] as num?)?.toDouble() ?? 0.0,
      blemish: (json['blemish'] as num?)?.toDouble() ?? 0.0,
      evenTone: (json['evenTone'] as num?)?.toDouble() ?? 0.0,
      texturePreserve: (json['texturePreserve'] as num?)?.toDouble() ?? 0.65,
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

/// `.portrait.json` 核心编辑状态（`schemaVersion: 1`）。
class PortraitEditState {
  const PortraitEditState({
    this.schemaVersion = currentSchemaVersion,
    this.revision = 1,
    this.tone = const PortraitToneParams(),
    this.skin = const PortraitSkinParams(),
    this.eyes = const PortraitSimpleModuleParams(),
    this.mouth = const PortraitSimpleModuleParams(),
    this.backdrop = const PortraitSimpleModuleParams(),
    this.dodgeBurn = const PortraitSimpleModuleParams(),
    this.relight = const PortraitSimpleModuleParams(),
    this.clothes = const PortraitSimpleModuleParams(),
    this.disabled = const <String>{},
    this.opacity = 1.0,
    this.flipHorizontal = false,
    this.masks = const <String, List<PortraitMaskStroke>>{},
    this.faceParams = const <String, Map<String, dynamic>>{},
    this.selectedFaceId,
  });

  static const int currentSchemaVersion = 1;

  final int schemaVersion;
  final int revision;
  final PortraitToneParams tone;
  final PortraitSkinParams skin;
  final PortraitSimpleModuleParams eyes;
  final PortraitSimpleModuleParams mouth;
  final PortraitSimpleModuleParams backdrop;
  final PortraitSimpleModuleParams dodgeBurn;
  final PortraitSimpleModuleParams relight;
  final PortraitSimpleModuleParams clothes;
  final Set<String> disabled;
  final double opacity;
  final bool flipHorizontal;
  final Map<String, List<PortraitMaskStroke>> masks;
  final Map<String, Map<String, dynamic>> faceParams;
  final String? selectedFaceId;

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
    PortraitSimpleModuleParams? eyes,
    PortraitSimpleModuleParams? mouth,
    PortraitSimpleModuleParams? backdrop,
    PortraitSimpleModuleParams? dodgeBurn,
    PortraitSimpleModuleParams? relight,
    PortraitSimpleModuleParams? clothes,
    Set<String>? disabled,
    double? opacity,
    bool? flipHorizontal,
    Map<String, List<PortraitMaskStroke>>? masks,
    Map<String, Map<String, dynamic>>? faceParams,
    Object? selectedFaceId = _unset,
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
        relight: relight ?? this.relight,
        clothes: clothes ?? this.clothes,
        disabled: disabled ?? this.disabled,
        opacity: (opacity ?? this.opacity).clamp(0.0, 1.0),
        flipHorizontal: flipHorizontal ?? this.flipHorizontal,
        masks: masks ?? this.masks,
        faceParams: faceParams ?? this.faceParams,
        selectedFaceId: identical(selectedFaceId, _unset)
            ? this.selectedFaceId
            : selectedFaceId as String?,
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
        'relight': relight.toJson(),
        'clothes': clothes.toJson(),
        'disabled': (disabled.toList()..sort()),
        'opacity': opacity,
        'flipHorizontal': flipHorizontal,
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
      eyes: PortraitSimpleModuleParams.fromJson(section('eyes')),
      mouth: PortraitSimpleModuleParams.fromJson(section('mouth')),
      backdrop: PortraitSimpleModuleParams.fromJson(section('backdrop')),
      dodgeBurn: PortraitSimpleModuleParams.fromJson(section('dodgeBurn')),
      relight: PortraitSimpleModuleParams.fromJson(section('relight')),
      clothes: PortraitSimpleModuleParams.fromJson(section('clothes')),
      disabled: disabledSet,
      opacity: ((params['opacity'] as num?)?.toDouble() ?? 1.0).clamp(0.0, 1.0),
      flipHorizontal: params['flipHorizontal'] == true,
      masks: masksMap,
      faceParams: {
        if (params['faceParams'] is Map)
          for (final e in (params['faceParams'] as Map).entries)
            if (e.value is Map)
              e.key.toString(): Map<String, dynamic>.from(e.value as Map),
      },
      selectedFaceId: params['selectedFaceId']?.toString(),
    );
  }
}
