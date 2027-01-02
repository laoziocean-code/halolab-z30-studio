import 'dart:convert';
import 'dart:io';

import 'portrait_models.dart';

/// 人像预设（内置或用户自定义）。仅保存参数，不绑定具体照片路径。
class PortraitPreset {
  const PortraitPreset({
    required this.id,
    required this.name,
    required this.params,
    this.builtIn = false,
    this.schemaVersion = 1,
  });

  final String id;
  final String name;
  final Map<String, dynamic> params;
  final bool builtIn;
  final int schemaVersion;

  Map<String, dynamic> toJson() => {
        'schemaVersion': schemaVersion,
        'id': id,
        'name': name,
        'builtIn': builtIn,
        'params': params,
      };

  factory PortraitPreset.fromJson(Map<String, dynamic> json) => PortraitPreset(
        schemaVersion: (json['schemaVersion'] as num?)?.toInt() ?? 1,
        id: (json['id'] as String?) ?? '',
        name: (json['name'] as String?) ?? '未命名预设',
        builtIn: json['builtIn'] == true,
        params: json['params'] is Map
            ? Map<String, dynamic>.from(json['params'] as Map)
            : const <String, dynamic>{},
      );
}

Map<String, dynamic> _deepMerge(Map<String, dynamic> base, Map<String, dynamic> patch) {
  final out = Map<String, dynamic>.from(base);
  for (final e in patch.entries) {
    final cur = out[e.key];
    if (cur is Map && e.value is Map) {
      out[e.key] = _deepMerge(
        Map<String, dynamic>.from(cur),
        Map<String, dynamic>.from(e.value as Map),
      );
    } else {
      out[e.key] = e.value;
    }
  }
  return out;
}

/// 四套克制的商业人像预设（不假白、不网红滤镜）。
List<PortraitPreset> builtInPortraitPresets() {
  PortraitEditState base(Map<String, dynamic> patch) {
    final merged = _deepMerge(const PortraitEditState().toParamsJson(), patch);
    return PortraitEditState.fromJson({'schemaVersion': 1, 'params': merged});
  }

  return [
    PortraitPreset(
      id: 'builtin_natural_clear',
      name: '自然清透',
      builtIn: true,
      params: base({
        'skin': {'smooth': 0.28, 'faceSmooth': 0.25, 'texturePreserve': 0.78, 'evenTone': 0.22, 'blemish': 0.2, 'oilControl': 0.15},
        'eyes': {'amount': 0.1, 'darkCircle': 0.2, 'eyeWhite': 0.12},
        'mouth': {'amount': 0.08, 'teethWhiten': 0.15},
        'tone': {'exposureEv': 0.08, 'contrast': 0.03, 'highlights': -0.05, 'shadows': 0.08, 'warmth': 0.02, 'saturation': 1.03},
        'relight': {'exposureEv': 0.18, 'warmth': 0.05, 'radius': 1.0, 'feather': 0.75},
      }).toParamsJson(),
    ),
    PortraitPreset(
      id: 'builtin_commercial',
      name: '商业精修',
      builtIn: true,
      params: base({
        'skin': {'smooth': 0.52, 'faceSmooth': 0.48, 'neckSmooth': 0.3, 'texturePreserve': 0.72, 'evenTone': 0.38, 'blemish': 0.4, 'oilControl': 0.35},
        'eyes': {'amount': 0.2, 'darkCircle': 0.38, 'eyeBag': 0.25, 'eyeWhite': 0.25, 'redness': 0.25},
        'mouth': {'amount': 0.16, 'teethWhiten': 0.32, 'lipColor': 0.12},
        'dodgeBurn': {'amount': 0.24, 'dodge': 0.18, 'burn': 0.16},
        'clothes': {'smooth': 0.25, 'brightness': 0.0},
        'hair': {'smooth': 0.2, 'highlight': -0.08},
        'backdrop': {'amount': 0.2, 'uniformity': 0.3, 'spotSuppress': 0.25},
        'tone': {'exposureEv': 0.05, 'contrast': 0.06, 'highlights': -0.08, 'shadows': 0.06, 'warmth': 0.0, 'saturation': 1.01},
        'relight': {'exposureEv': 0.25, 'warmth': 0.0, 'radius': 1.05, 'feather': 0.7},
      }).toParamsJson(),
    ),
    PortraitPreset(
      id: 'builtin_soft_glow',
      name: '柔润通透',
      builtIn: true,
      params: base({
        'skin': {'smooth': 0.38, 'faceSmooth': 0.35, 'texturePreserve': 0.8, 'evenTone': 0.3, 'blemish': 0.25, 'oilControl': 0.2},
        'eyes': {'darkCircle': 0.3, 'eyeWhite': 0.15},
        'mouth': {'amount': 0.18, 'teethWhiten': 0.2, 'lipColor': 0.18, 'lipSaturation': 0.1},
        'tone': {'exposureEv': 0.14, 'contrast': -0.03, 'highlights': -0.1, 'shadows': 0.14, 'warmth': 0.08, 'saturation': 1.04},
        'relight': {'exposureEv': 0.32, 'warmth': 0.16, 'radius': 1.12, 'feather': 0.8},
      }).toParamsJson(),
    ),
    PortraitPreset(
      id: 'builtin_commute',
      name: '淡颜通勤',
      builtIn: true,
      params: base({
        'skin': {'smooth': 0.22, 'texturePreserve': 0.85, 'evenTone': 0.2, 'blemish': 0.16, 'oilControl': 0.28},
        'eyes': {'amount': 0.08, 'darkCircle': 0.28, 'redness': 0.15},
        'mouth': {'amount': 0.12, 'teethWhiten': 0.18, 'lipColor': 0.1},
        'shape': {'slimFace': 6.0, 'eyeEnlarge': 5.0},
        'tone': {'exposureEv': 0.1, 'contrast': 0.04, 'warmth': -0.02, 'saturation': 0.98},
        'relight': {'exposureEv': 0.2, 'warmth': -0.04, 'radius': 0.95, 'feather': 0.72},
      }).toParamsJson(),
    ),
  ];
}

/// 用户预设库：落盘 `%APPDATA%\HaloLabZ30Studio\portrait_presets\presets.json`，原子写。
class PortraitPresetStore {
  PortraitPresetStore({Directory? baseDir}) : _override = baseDir;

  final Directory? _override;
  static int _seq = 0;

  Directory get dir {
    final o = _override;
    if (o != null) return o;
    final appData = Platform.environment['APPDATA'] ??
        Platform.environment['HOME'] ??
        Directory.systemTemp.path;
    return Directory('$appData${Platform.pathSeparator}HaloLabZ30Studio${Platform.pathSeparator}portrait_presets');
  }

  File get file => File('${dir.path}${Platform.pathSeparator}presets.json');

  Future<List<PortraitPreset>> loadCustom() async {
    if (!await file.exists()) return const [];
    try {
      final raw = jsonDecode(await file.readAsString());
      if (raw is! Map || (raw['schemaVersion'] as num? ?? 1) > 1) return const [];
      return [
        for (final item in (raw['presets'] as List? ?? const []))
          if (item is Map) PortraitPreset.fromJson(Map<String, dynamic>.from(item)),
      ];
    } catch (_) {
      return const [];
    }
  }

  Future<List<PortraitPreset>> saveCustom(List<PortraitPreset> presets) async {
    await dir.create(recursive: true);
    final clean = [
      for (final p in presets) PortraitPreset(id: p.id, name: p.name, params: p.params, builtIn: false, schemaVersion: 1),
    ];
    final payload = jsonEncode({
      'schemaVersion': 1,
      'updatedAt': DateTime.now().toUtc().toIso8601String(),
      'presets': [for (final p in clean) p.toJson()],
    });
    final tmp = File('${file.path}.${pid}.${++_seq}.tmp');
    await tmp.writeAsString(payload, flush: true);
    await tmp.rename(file.path);
    return clean;
  }

  Future<List<PortraitPreset>> upsertCustom(PortraitPreset preset) async {
    final list = List<PortraitPreset>.from(await loadCustom());
    final idx = list.indexWhere((p) => p.id == preset.id);
    final custom = PortraitPreset(id: preset.id, name: preset.name, params: preset.params);
    if (idx >= 0) {
      list[idx] = custom;
    } else {
      list.add(custom);
    }
    return saveCustom(list);
  }

  Future<List<PortraitPreset>> deleteCustom(String id) async {
    final list = (await loadCustom()).where((p) => p.id != id).toList();
    return saveCustom(list);
  }
}

/// 复制当前修图参数（可选保留/排除单脸 faceParams）。Relight 在引擎侧始终
/// 相对目标人脸中心锚定，因此跨照片粘贴会自动重定位到新照片人脸中心。
Map<String, dynamic> copyPortraitParams(
  PortraitEditState state, {
  bool includeFaceParams = true,
}) {
  final map = state.toParamsJson();
  if (!includeFaceParams) {
    map.remove('faceParams');
    map.remove('selectedFaceId');
  }
  return map;
}

PortraitEditState pastePortraitParams(
  PortraitEditState target,
  Map<String, dynamic> copied, {
  bool includeFaceParams = true,
}) {
  final merged = _deepMerge(target.toParamsJson(), copied);
  if (!includeFaceParams) {
    merged.remove('faceParams');
    merged.remove('selectedFaceId');
  }
  final next = PortraitEditState.fromJson({
    'schemaVersion': target.schemaVersion,
    'revision': target.revision + 1,
    'params': merged,
  });
  // Preserve local brush masks and non-destructive repair layers on the destination photo.
  return next.copyWith(
    masks: target.masks,
    repairLayers: target.repairLayers,
    selectedFaceId: includeFaceParams ? next.selectedFaceId : null,
  );
}

enum PortraitBatchStatus { pending, running, success, failed, cancelled }

class PortraitBatchItem {
  PortraitBatchItem({required this.sourcePath, this.status = PortraitBatchStatus.pending, this.outputPath, this.error, this.progress = 0.0});

  final String sourcePath;
  PortraitBatchStatus status;
  String? outputPath;
  String? error;
  double progress;
}

/// 串行批处理队列：同一时刻只处理一张，完成后关闭引擎会话释放大缓冲。
class PortraitBatchQueue {
  bool _cancelled = false;
  String? _activeJobId;
  Future<void> Function(String jobId)? _activeCancelFn;

  bool get isCancelled => _cancelled;

  void cancel() {
    _cancelled = true;
    final jid = _activeJobId;
    final fn = _activeCancelFn;
    if (jid != null && fn != null) {
      fn(jid).catchError((_) {});
    }
  }

  Future<List<PortraitBatchItem>> run({
    required List<PortraitBatchItem> items,
    required String format,
    required int quality,
    required Future<String> Function(String sourcePath, Map<String, dynamic>? stateJson) prepareSession,
    required Map<String, dynamic>? Function(String sourcePath) paramsFor,
    required Future<void> Function(String sessionId, String outputPath, String format, int quality, String jobId) exportOne,
    required Future<void> Function(String sessionId) closeSession,
    required Future<void> Function(String jobId) cancelJob,
    String outputDir = '',
    String Function(String sourcePath, String format)? outputPathBuilder,
    void Function(PortraitBatchItem item)? onUpdate,
  }) async {
    _cancelled = false;
    for (var i = 0; i < items.length; i++) {
      final item = items[i];
      if (_cancelled) {
        item.status = PortraitBatchStatus.cancelled;
        onUpdate?.call(item);
        continue;
      }
      item.status = PortraitBatchStatus.running;
      item.progress = 0.05;
      onUpdate?.call(item);
      final builder = outputPathBuilder ?? defaultPortraitBatchOutputPath;
      var outPath = item.outputPath ?? builder(item.sourcePath, format);
      if (outputDir.trim().isNotEmpty) {
        final sep = outputDir.contains('\\') ? '\\' : '/';
        final base = builder(item.sourcePath, format).split(RegExp(r'[\\/]')).last;
        outPath = '${outputDir.replaceAll(RegExp(r'[\\/]+$'), '')}$sep$base';
      }
      item.outputPath = outPath;
      final jobId = 'batch-$i-${DateTime.now().microsecondsSinceEpoch}';
      _activeJobId = jobId;
      _activeCancelFn = cancelJob;
      String? sid;
      try {
        if (item.sourcePath.replaceAll('/', '\\').toLowerCase() == outPath.replaceAll('/', '\\').toLowerCase()) {
          throw StateError('OUTPUT_OVERWRITES_SOURCE: $outPath');
        }
        await Directory(outputDir).create(recursive: true).then((_) => null).catchError((_) {});
        sid = await prepareSession(item.sourcePath, paramsFor(item.sourcePath));
        if (_cancelled) {
          await cancelJob(jobId);
          item.status = PortraitBatchStatus.cancelled;
          onUpdate?.call(item);
          await closeSession(sid);
          continue;
        }
        await exportOne(sid, outPath, format, quality, jobId);
        item.status = _cancelled ? PortraitBatchStatus.cancelled : PortraitBatchStatus.success;
        item.progress = 1.0;
      } catch (e) {
        item.status = _cancelled ? PortraitBatchStatus.cancelled : PortraitBatchStatus.failed;
        item.error = '$e';
      } finally {
        _activeJobId = null;
        if (sid != null) {
          try {
            await closeSession(sid);
          } catch (_) {}
        }
      }
      onUpdate?.call(item);
    }
    return items;
  }
}

/// M3b 局部修复工作流纯函数助手（用于状态管理与单测）。
List<PortraitRepairLayer> appendPortraitRepairLayer(
  List<PortraitRepairLayer> current,
  PortraitRepairLayer layer,
) =>
    <PortraitRepairLayer>[...current, layer];

List<PortraitRepairLayer> undoPortraitRepairLayer(
  List<PortraitRepairLayer> current, {
  String? tool,
}) {
  if (current.isEmpty) return const [];
  final next = List<PortraitRepairLayer>.from(current);
  final idx = tool == null
      ? next.length - 1
      : next.lastIndexWhere((l) => l.tool == tool);
  if (idx >= 0) next.removeAt(idx);
  return next;
}

List<PortraitRepairLayer> clearPortraitRepairLayers(
  List<PortraitRepairLayer> current, {
  String? tool,
}) {
  if (tool == null) return const [];
  return [for (final l in current) if (l.tool != tool) l];
}

/// 从 capabilities.models 或 verifyModels.models 解析 LaMa 状态。
Map<String, dynamic> lamaModelReadiness(
  List<Map<String, dynamic>> models, {
  String modelsDir = r'E:\HaloLabModels\portrait',
}) {
  for (final m in models) {
    final id = (m['id'] ?? '').toString();
    if (id == 'lama_inpaint' || id == 'lama') {
      final st = (m['status'] ?? '').toString();
      final ok = st == 'ready' || st == 'ok' || st == 'mock_ready';
      final path = (m['path'] as String?) ?? '$modelsDir\\lama_fp32.onnx';
      return {
        'ready': ok,
        'status': st,
        'path': path,
        'loaded': m['loaded'] == true,
        'label': ok
            ? 'LaMa 模型已就绪 · $path（首次消除懒加载 · Apache-2.0）'
            : 'LaMa 未就绪：请将 lama_fp32.onnx 放入 $modelsDir 并通过 manifest.json 校验',
      };
    }
  }
  return {
    'ready': false,
    'status': 'missing',
    'path': '$modelsDir\\lama_fp32.onnx',
    'loaded': false,
    'label': 'LaMa 未就绪：请将 lama_fp32.onnx 放入 $modelsDir 并通过 manifest.json 校验',
  };
}

String defaultPortraitBatchOutputPath(String sourcePath, String format) {
  final ext = (format == 'tiff16' || format == 'tiff') ? 'tiff' : 'jpg';
  final sep = sourcePath.contains('\\') ? '\\' : '/';
  final idx = sourcePath.lastIndexOf(RegExp(r'[\\/]'));
  final dir = idx >= 0 ? sourcePath.substring(0, idx) : '.';
  final name = idx >= 0 ? sourcePath.substring(idx + 1) : sourcePath;
  final dot = name.lastIndexOf('.');
  final stem = dot > 0 ? name.substring(0, dot) : name;
  return '$dir${sep}${stem}_portrait.$ext';
}
