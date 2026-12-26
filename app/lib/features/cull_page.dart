import 'dart:io';
import 'dart:isolate';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/native_core.dart';
import '../core/studio_state.dart';
import '../core/theme.dart';
import '../widgets/liquid_glass.dart';

enum _PickState { none, pick, reject }

class _CullEntry {
  _CullEntry({required this.name, required this.path});
  final String name;
  final String path;
  int rating = 0;
  _PickState pick = _PickState.none;
  Uint8List? cachedPreview;

  // Smart culling telemetry
  bool analyzed = false;
  int? dhash;
  double sharpness = 0;
  double highlightClipPct = 0;
  double shadowClipPct = 0;
  int faceCount = 0;
  double minOpenProb = -1;
  bool hasClosedEye = false;
  bool isBlurry = false;
  bool isOverexposed = false;
  int? dupGroupId;
  bool isDupKeeper = false;
  double score = 0;

  bool get isNef => path.toLowerCase().endsWith('.nef');
}

class CullPage extends StatefulWidget {
  const CullPage({super.key, required this.state});
  final StudioState state;

  @override
  State<CullPage> createState() => _CullPageState();
}

Future<Uint8List?> _loadCullPreviewInIsolate(String path, bool isNef, String? libPath) =>
    Isolate.run(() async {
      final raw = await File(path).readAsBytes();
      if (!isNef) return raw;
      final core = Z30NativeCore.openAt(libPath);
      final extracted = core?.extractNefJpeg(raw);
      return extracted ?? _CullPageState._scanEmbeddedJpegStatic(raw);
    });

Future<QualityResult?> _analyzeRgbaInIsolate(String libPath, Uint8List rgba, int w, int h) =>
    Isolate.run(() {
      final bg = Z30NativeCore.openAt(libPath);
      return bg?.analyzeQualityRgba(rgba, w, h);
    });

class _CullPageState extends State<CullPage> {
  final List<_CullEntry> _entries = [];
  int _index = 0;
  bool _compareMode = false;
  bool _loadingPreview = false;
  bool _analyzing = false;
  bool _cancelAnalyze = false;
  double _analyzeProgress = 0;
  String _viewFilter = 'ALL'; // ALL | PICK | REJECT | DUP | CLOSED
  int _dupHammingThresh = 8;
  String _status = '←/→ 切图 · 1-5 星标 · P 保留 / X 淘汰（无损打标）· Del 移入回收站。';
  final FocusNode _focus = FocusNode();
  final List<_CullEntry> _previewLru = [];
  static const int _maxCachedPreviews = 36;

  @override
  void initState() {
    super.initState();
    final saved = widget.state.lastCullDir;
    if (saved != null && Directory(saved).existsSync()) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _loadDirectory(saved, silent: true));
    }
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  List<_CullEntry> get _filtered => _entries.where((e) {
        switch (_viewFilter) {
          case 'PICK':
            return e.pick == _PickState.pick;
          case 'REJECT':
            return e.pick == _PickState.reject;
          case 'DUP':
            return e.dupGroupId != null;
          case 'CLOSED':
            return e.hasClosedEye;
          default:
            return true;
        }
      }).toList();

  Future<void> _openFolder() async {
    final dir = await FilePicker.platform.getDirectoryPath(
      dialogTitle: '选择要筛选的照片目录',
      initialDirectory: widget.state.lastCullDir,
    );
    if (dir == null) return;
    widget.state.setCullDir(dir);
    await _loadDirectory(dir);
  }

  Future<void> _loadDirectory(String dir, {bool silent = false}) async {
    final exts = {'.jpg', '.jpeg', '.png', '.nef'};
    final list = <_CullEntry>[];
    for (final e in Directory(dir).listSync()) {
      if (e is! File) continue;
      final lower = e.path.toLowerCase();
      if (!exts.any(lower.endsWith)) continue;
      list.add(_CullEntry(name: e.path.split(Platform.pathSeparator).last, path: e.path));
    }
    list.sort((a, b) => a.name.compareTo(b.name));
    if (!mounted) return;
    setState(() {
      _previewLru.clear();
      _entries
        ..clear()
        ..addAll(list);
      _index = 0;
      _viewFilter = 'ALL';
      _status = list.isEmpty
          ? '该目录没有 JPG / PNG / NEF。'
          : '已载入 ${list.length} 张照片（目录已记忆）。';
    });
    if (!silent) widget.state.log('筛图载入目录：$dir（${list.length} 张）');
    if (list.isNotEmpty) {
      await _ensurePreview(list[0]);
      if (_compareMode && list.length > 1) await _ensurePreview(list[1]);
    }
    if (!silent) _focus.requestFocus();
  }

  void _touchPreviewLru(_CullEntry entry) {
    _previewLru.remove(entry);
    _previewLru.add(entry);
    final list = _filtered;
    final protected = <_CullEntry>{entry};
    if (list.isNotEmpty) {
      final idx = _index.clamp(0, list.length - 1);
      protected.add(list[idx]);
      if (idx + 1 < list.length) protected.add(list[idx + 1]);
      if (idx - 1 >= 0) protected.add(list[idx - 1]);
    }
    while (_previewLru.length > _maxCachedPreviews) {
      final victimIdx = _previewLru.indexWhere((e) => !protected.contains(e));
      if (victimIdx < 0) break;
      final victim = _previewLru.removeAt(victimIdx);
      victim.cachedPreview = null;
    }
  }

  Future<Uint8List?> _loadPreviewBytes(_CullEntry entry) async {
    return _loadCullPreviewInIsolate(entry.path, entry.isNef, Z30NativeCore.libraryPath);
  }

  Future<void> _ensurePreview(_CullEntry entry) async {
    if (entry.cachedPreview != null) {
      _touchPreviewLru(entry);
      return;
    }
    if (mounted) setState(() => _loadingPreview = true);
    try {
      final preview = await _loadPreviewBytes(entry);
      entry.cachedPreview = preview;
      if (preview != null) _touchPreviewLru(entry);
    } catch (e) {
      if (mounted) setState(() => _status = '读取失败：$e');
    } finally {
      if (mounted) setState(() => _loadingPreview = false);
    }
  }

  static Uint8List? _scanEmbeddedJpegStatic(Uint8List bytes) {
    int bestStart = -1, bestLen = 0;
    var i = 0;
    while (i + 3 < bytes.length) {
      if (bytes[i] == 0xFF && bytes[i + 1] == 0xD8 && bytes[i + 2] == 0xFF) {
        var j = i + 3;
        while (j + 1 < bytes.length) {
          if (bytes[j] == 0xFF && bytes[j + 1] == 0xD9) {
            final len = j + 2 - i;
            if (len > bestLen) {
              bestStart = i;
              bestLen = len;
            }
            i = j + 2;
            break;
          }
          j++;
        }
      }
      i++;
    }
    return bestLen > 1024 ? Uint8List.sublistView(bytes, bestStart, bestStart + bestLen) : null;
  }

  Future<void> _runSmartCullAndDedup() async {
    if (_entries.isEmpty || _analyzing) return;
    final core = widget.state.nativeCore;
    final eye = widget.state.onnxEye;
    final libPath = Z30NativeCore.libraryPath;
    if (core == null) {
      setState(() => _status = '缺少 z30_core_api.dll，无法执行清晰度与去重分析。');
      return;
    }

    setState(() {
      _analyzing = true;
      _cancelAnalyze = false;
      _analyzeProgress = 0;
      _status = '正在分析清晰度、曝光、相似连拍${eye != null ? ' 与人脸闭眼' : ''}…';
    });

    try {
      for (var i = 0; i < _entries.length; i++) {
        if (_cancelAnalyze || !mounted) break;
        final e = _entries[i];
        final wasCached = e.cachedPreview != null;
        final bytes = e.cachedPreview ?? await _loadPreviewBytes(e);
        if (bytes != null) {
          final codec = await ui.instantiateImageCodec(bytes, targetWidth: 420);
          final frame = await codec.getNextFrame();
          final img = frame.image;
          final bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
          final imgW = img.width;
          final imgH = img.height;
          img.dispose();
          if (bd != null) {
            final rgba = bd.buffer.asUint8List();
            final q = libPath != null
                ? await _analyzeRgbaInIsolate(libPath, rgba, imgW, imgH)
                : core.analyzeQualityRgba(rgba, imgW, imgH);
            if (q != null) {
              e.dhash = q.dhash;
              e.sharpness = q.sharpness;
              e.highlightClipPct = q.highlightClipPct;
              e.shadowClipPct = q.shadowClipPct;
              e.isOverexposed = q.highlightClipPct >= 12.0;
            }
            if (eye != null) {
              await Future<void>.delayed(Duration.zero);
              final fr = eye.analyzeRgba(rgba, imgW, imgH);
              if (fr != null) {
                e.faceCount = fr.faceCount;
                e.minOpenProb = fr.minOpenProb;
                e.hasClosedEye = fr.hasClosedEye;
                if (fr.bestFaceSharpness > 0) {
                  e.sharpness = e.sharpness * 0.35 + fr.bestFaceSharpness * 0.65;
                }
              }
            }
            e.analyzed = true;
          }
          if (!wasCached && _previewLru.length < _maxCachedPreviews) {
            e.cachedPreview = bytes;
            _touchPreviewLru(e);
          }
        }
        if (!mounted) return;
        setState(() {
          _analyzeProgress = (i + 1) / _entries.length;
          _status = '智能筛图分析中：${i + 1} / ${_entries.length}';
        });
      }
      if (_cancelAnalyze) {
        if (mounted) setState(() => _status = '已中止智能筛图分析。');
        return;
      }

      final sharpVals = _entries.where((e) => e.analyzed).map((e) => e.sharpness).toList()..sort();
      final medianSharp = sharpVals.isEmpty ? 0.0 : sharpVals[sharpVals.length ~/ 2];
      final blurCutoff = (medianSharp * 0.38).clamp(8.0, 220.0);

      for (final e in _entries) {
        if (!e.analyzed) continue;
        e.isBlurry = e.sharpness < blurCutoff;
        var s = e.sharpness;
        if (e.hasClosedEye) s *= 0.20;
        if (e.isOverexposed) s *= 0.72;
        if (e.shadowClipPct >= 35.0) s *= 0.80;
        e.score = s;
        e.dupGroupId = null;
        e.isDupKeeper = false;
      }

      var groupSeq = 0;
      final visited = <int>{};
      var dupRejected = 0;
      var closedCount = 0;
      var blurCount = 0;

      for (var i = 0; i < _entries.length; i++) {
        if (visited.contains(i) || _entries[i].dhash == null) continue;
        final members = <int>[i];
        visited.add(i);
        for (var j = i + 1; j < _entries.length; j++) {
          if (visited.contains(j) || _entries[j].dhash == null) continue;
          if (Z30NativeCore.hammingDistance(_entries[i].dhash!, _entries[j].dhash!) <= _dupHammingThresh) {
            members.add(j);
            visited.add(j);
          }
        }
        if (members.length > 1) {
          groupSeq++;
          var bestIdx = members.first;
          for (final idx in members) {
            _entries[idx].dupGroupId = groupSeq;
            if (_entries[idx].score > _entries[bestIdx].score) bestIdx = idx;
          }
          for (final idx in members) {
            if (idx == bestIdx) {
              _entries[idx].isDupKeeper = true;
              if (!_entries[idx].hasClosedEye && !_entries[idx].isBlurry) {
                _entries[idx].pick = _PickState.pick;
              }
            } else {
              _entries[idx].pick = _PickState.reject;
              dupRejected++;
            }
          }
        }
      }

      for (final e in _entries) {
        if (e.hasClosedEye) {
          closedCount++;
          if (e.dupGroupId == null) e.pick = _PickState.reject;
        }
        if (e.isBlurry) blurCount++;
      }

      final msg = '完成：发现 $groupSeq 组相似连拍（已标淘汰 $dupRejected 张）、闭眼 $closedCount 张、疑似模糊 $blurCount 张。';
      setState(() => _status = msg);
      widget.state.log('AI 智能筛图去重：$msg');
    } catch (err) {
      setState(() => _status = '智能筛图失败：$err');
      widget.state.log('智能筛图失败：$err');
    } finally {
      if (mounted) setState(() => _analyzing = false);
    }
  }

  void _clearAiFlags() {
    setState(() {
      for (final e in _entries) {
        e.pick = _PickState.none;
        e.dupGroupId = null;
        e.isDupKeeper = false;
        e.hasClosedEye = false;
        e.isBlurry = false;
        e.isOverexposed = false;
      }
      _viewFilter = 'ALL';
      _index = 0;
      _status = '已清除所有自动筛选与去重标记。';
    });
  }

  Future<void> _go(int next) async {
    final list = _filtered;
    if (list.isEmpty) return;
    final clamped = next.clamp(0, list.length - 1);
    setState(() => _index = clamped);
    await _ensurePreview(list[clamped]);
    if (_compareMode && clamped + 1 < list.length) {
      await _ensurePreview(list[clamped + 1]);
    }
  }

  Future<void> _exportXmp() async {
    var count = 0;
    for (final e in _entries) {
      if (e.rating == 0 && e.pick == _PickState.none) continue;
      final effectiveRating = e.pick == _PickState.reject ? -1 : e.rating;
      final urgency = e.pick == _PickState.pick
          ? '\n      <photoshop:Urgency>1</photoshop:Urgency>'
          : e.pick == _PickState.reject
              ? '\n      <photoshop:Urgency>8</photoshop:Urgency>'
              : '';
      final xml = '<?xpacket begin="\ufeff" id="W5M0MpCehiHzreSzNTczkc9d"?>\n'
          '<x:xmpmeta xmlns:x="adobe:ns:meta/">\n'
          '  <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">\n'
          '    <rdf:Description rdf:about=""\n'
          '      xmlns:xmp="http://ns.adobe.com/xap/1.0/"\n'
          '      xmlns:photoshop="http://ns.adobe.com/photoshop/1.0/"\n'
          '      xmp:Rating="$effectiveRating">$urgency\n'
          '    </rdf:Description>\n'
          '  </rdf:RDF>\n'
          '</x:xmpmeta>\n'
          '<?xpacket end="w"?>\n';
      final dot = e.path.lastIndexOf('.');
      final xmpPath = '${dot > 0 ? e.path.substring(0, dot) : e.path}.xmp';
      await File(xmpPath).writeAsString(xml);
      count++;
    }
    setState(() => _status = '已导出 $count 个 .xmp sidecar。');
    widget.state.log('筛图导出 $count 个 .xmp');
  }

  Future<bool> _moveFilesToRecycleBin(List<String> paths) async {
    if (paths.isEmpty) return true;
    if (Platform.isWindows) {
      // Escape single quotes for PowerShell array literal and use native SendToRecycleBin
      final escaped = paths.map((p) => "'${p.replaceAll("'", "''")}'").join(',');
      final script =
          "Add-Type -AssemblyName Microsoft.VisualBasic; "
          "foreach (\$f in @($escaped)) { "
          "if (Test-Path -LiteralPath \$f) { "
          "[Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile(\$f, 'OnlyErrorDialogs', 'SendToRecycleBin') "
          "} }";
      final res = await Process.run(
        'powershell.exe',
        ['-NoProfile', '-NonInteractive', '-Command', script],
      );
      if (res.exitCode != 0) {
        if (mounted) setState(() => _status = '移入回收站失败：${res.stderr}');
        return false;
      }
      return true;
    }
    // Fallback on non-Windows: move into safe _rejected sibling folder
    for (final p in paths) {
      final f = File(p);
      if (!f.existsSync()) continue;
      final dir = Directory('${f.parent.path}${Platform.pathSeparator}_淘汰回收');
      dir.createSync(recursive: true);
      final name = p.split(Platform.pathSeparator).last;
      await f.rename('${dir.path}${Platform.pathSeparator}$name');
    }
    return true;
  }

  Future<void> _deleteEntries(List<_CullEntry> targets, String title) async {
    if (targets.isEmpty) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(
          '将把 ${targets.length} 张照片（及同名 .xmp）移入 Windows 系统回收站。\n'
          '需要后悔时可直接打开桌面回收站右键还原，不会永久擦除。',
          style: const TextStyle(fontSize: 13, height: 1.5, color: HaloColors.inkSecondary),
        ),
        actions: [
          GlassButton(label: '取消', compact: true, onPressed: () => Navigator.pop(ctx, false)),
          GlassButton(label: '移入回收站', danger: true, compact: true, onPressed: () => Navigator.pop(ctx, true)),
        ],
      ),
    );
    if (ok != true) return;

    final filePaths = <String>[];
    for (final e in targets) {
      filePaths.add(e.path);
      final dot = e.path.lastIndexOf('.');
      if (dot > 0) {
        final xmp = '${e.path.substring(0, dot)}.xmp';
        if (File(xmp).existsSync()) filePaths.add(xmp);
      }
    }

    final success = await _moveFilesToRecycleBin(filePaths);
    if (!success) return;

    final targetSet = targets.toSet();
    if (!mounted) return;
    setState(() {
      _entries.removeWhere(targetSet.contains);
      if (_entries.isEmpty) {
        _index = 0;
      } else {
        final list = _filtered;
        _index = list.isEmpty ? 0 : _index.clamp(0, list.length - 1);
      }
      _status = '已将 ${targets.length} 张照片移入系统回收站。';
    });
    widget.state.log('筛图已移入回收站：${targets.length} 张');
    final list = _filtered;
    if (list.isNotEmpty) {
      await _ensurePreview(list[_index.clamp(0, list.length - 1)]);
    }
  }

  Future<void> _deleteCurrent() async {
    final list = _filtered;
    if (list.isEmpty) return;
    final cur = list[_index.clamp(0, list.length - 1)];
    await _deleteEntries([cur], '移入回收站：${cur.name}');
  }

  Future<void> _deleteAllRejected() async {
    final rejected = _entries.where((e) => e.pick == _PickState.reject).toList();
    if (rejected.isEmpty) return;
    await _deleteEntries(rejected, '批量清理已淘汰照片 (${rejected.length} 张)');
  }

  void _onKey(KeyEvent event) {
    final list = _filtered;
    if (event is! KeyDownEvent || list.isEmpty) return;
    final k = event.logicalKey;
    final cur = list[_index.clamp(0, list.length - 1)];
    if (k == LogicalKeyboardKey.arrowLeft) {
      _go(_index - 1);
    } else if (k == LogicalKeyboardKey.arrowRight) {
      _go(_index + 1);
    } else if (k == LogicalKeyboardKey.keyP) {
      setState(() => cur.pick = _PickState.pick);
    } else if (k == LogicalKeyboardKey.keyX) {
      setState(() => cur.pick = _PickState.reject);
    } else if (k == LogicalKeyboardKey.keyU) {
      setState(() => cur.pick = _PickState.none);
    } else if (k == LogicalKeyboardKey.digit0) {
      setState(() => cur.rating = 0);
    } else if (k == LogicalKeyboardKey.digit1) {
      setState(() => cur.rating = 1);
    } else if (k == LogicalKeyboardKey.digit2) {
      setState(() => cur.rating = 2);
    } else if (k == LogicalKeyboardKey.digit3) {
      setState(() => cur.rating = 3);
    } else if (k == LogicalKeyboardKey.digit4) {
      setState(() => cur.rating = 4);
    } else if (k == LogicalKeyboardKey.digit5) {
      setState(() => cur.rating = 5);
    } else if (k == LogicalKeyboardKey.delete) {
      _deleteCurrent();
    }
  }

  Widget _previewPane(_CullEntry e) {
    final color = e.pick == _PickState.pick
        ? HaloColors.ok
        : e.pick == _PickState.reject
            ? HaloColors.danger
            : HaloColors.inkSecondary;
    final label = e.pick == _PickState.pick
        ? '保留'
        : e.pick == _PickState.reject
            ? '淘汰'
            : '未标记';
    return LiquidGlassPanel(
      radius: 12,
      padding: const EdgeInsets.all(10),
      highlight: e.pick == _PickState.pick,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
            child: Row(
              children: [
                Expanded(
                  child: Text(e.name, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
                ),
                if (e.dupGroupId != null) ...[
                  GlassBadge(
                    label: e.isDupKeeper ? '组#${e.dupGroupId} 最佳' : '组#${e.dupGroupId} 重复',
                    color: e.isDupKeeper ? HaloColors.ok : HaloColors.warn,
                  ),
                  const SizedBox(width: 5),
                ],
                if (e.hasClosedEye) ...[
                  GlassBadge(label: '闭眼 ${(e.minOpenProb * 100).round()}%', color: HaloColors.danger),
                  const SizedBox(width: 5),
                ],
                if (e.isBlurry) ...[
                  const GlassBadge(label: '偏糊', color: HaloColors.warn),
                  const SizedBox(width: 5),
                ],
                if (e.analyzed) ...[
                  GlassBadge(label: '锐 ${e.sharpness.round()}', color: HaloColors.inkSecondary),
                  const SizedBox(width: 5),
                ],
                if (e.isNef) ...[
                  const GlassBadge(label: 'NEF', color: HaloColors.tealBright),
                  const SizedBox(width: 5),
                ],
                GlassBadge(label: label, color: color, dot: e.pick != _PickState.none),
              ],
            ),
          ),
          const SizedBox(height: 6),
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(9),
              child: ColoredBox(
                color: HaloColors.wellDark,
                child: e.cachedPreview == null
                    ? Center(
                        child: _loadingPreview
                            ? const CircularProgressIndicator(color: HaloColors.tealBright)
                            : const Text('无可用预览', style: TextStyle(color: HaloColors.inkMuted)),
                      )
                    : InteractiveViewer(
                        maxScale: 5.0,
                        child: Center(
                          child: Image.memory(e.cachedPreview!, fit: BoxFit.contain, gaplessPlayback: true),
                        ),
                      ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final list = _filtered;
    final safeIdx = list.isEmpty ? 0 : _index.clamp(0, list.length - 1);
    final cur = list.isEmpty ? null : list[safeIdx];
    final next = (_compareMode && safeIdx + 1 < list.length) ? list[safeIdx + 1] : null;
    final dupCount = _entries.where((e) => e.dupGroupId != null).length;
    final closedCount = _entries.where((e) => e.hasClosedEye).length;
    final pickCount = _entries.where((e) => e.pick == _PickState.pick).length;
    final rejCount = _entries.where((e) => e.pick == _PickState.reject).length;
    final eyeReady = widget.state.onnxEye != null;

    return KeyboardListener(
      focusNode: _focus,
      autofocus: true,
      onKeyEvent: _onKey,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 20, 12, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            StaggerReveal(
              index: 0,
              child: HaloPageHeader(
                eyebrow: 'DARKROOM · SMART CULL & DEDUP',
                title: '暗房筛图',
                subtitle: _status,
                trailing: Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    GlassBadge(
                      label: eyeReady ? 'ONNX 闭眼检测已就绪' : '纯 Rust 去重/锐度',
                      color: eyeReady ? HaloColors.ok : HaloColors.warn,
                      dot: true,
                    ),
                    GlassButton(label: '打开目录', icon: Icons.folder_open_rounded, primary: true, onPressed: _openFolder),
                    GlassButton(
                      label: _analyzing ? '停止分析' : '一键去重筛图',
                      icon: _analyzing ? Icons.stop_rounded : Icons.auto_awesome_rounded,
                      danger: _analyzing,
                      onPressed: _entries.isEmpty
                          ? null
                          : (_analyzing
                              ? () => setState(() => _cancelAnalyze = true)
                              : _runSmartCullAndDedup),
                    ),
                    GlassButton(
                      label: _compareMode ? '单图' : '对比',
                      icon: _compareMode ? Icons.crop_square_rounded : Icons.compare_rounded,
                      onPressed: list.length < 2
                          ? null
                          : () async {
                              setState(() => _compareMode = !_compareMode);
                              if (_compareMode && safeIdx + 1 < list.length) await _ensurePreview(list[safeIdx + 1]);
                            },
                    ),
                    GlassButton(label: '导出 XMP', icon: Icons.save_alt_rounded, onPressed: _entries.isEmpty ? null : _exportXmp),
                    GlassButton(
                      label: '清理已淘汰 ($rejCount)',
                      icon: Icons.delete_sweep_outlined,
                      danger: rejCount > 0,
                      onPressed: rejCount == 0 ? null : _deleteAllRejected,
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            if (_entries.isNotEmpty) ...[
              Row(
                children: [
                  GlassCapsule(label: '全部 (${_entries.length})', selected: _viewFilter == 'ALL', onTap: () => setState(() { _viewFilter = 'ALL'; _index = 0; })),
                  const SizedBox(width: 6),
                  GlassCapsule(label: '保留 ($pickCount)', accent: HaloColors.ok, selected: _viewFilter == 'PICK', onTap: () => setState(() { _viewFilter = 'PICK'; _index = 0; })),
                  const SizedBox(width: 6),
                  GlassCapsule(label: '淘汰 ($rejCount)', accent: HaloColors.danger, selected: _viewFilter == 'REJECT', onTap: () => setState(() { _viewFilter = 'REJECT'; _index = 0; })),
                  const SizedBox(width: 6),
                  GlassCapsule(label: '重复 ($dupCount)', accent: HaloColors.warn, selected: _viewFilter == 'DUP', onTap: () => setState(() { _viewFilter = 'DUP'; _index = 0; })),
                  const SizedBox(width: 6),
                  GlassCapsule(label: '闭眼 ($closedCount)', accent: HaloColors.danger, selected: _viewFilter == 'CLOSED', onTap: () => setState(() { _viewFilter = 'CLOSED'; _index = 0; })),
                  const Spacer(),
                  const Text('去重阈值', style: TextStyle(fontSize: 11.5, color: HaloColors.inkMuted)),
                  SizedBox(
                    width: 110,
                    child: Slider(
                      value: _dupHammingThresh.toDouble(),
                      min: 3,
                      max: 16,
                      divisions: 13,
                      onChanged: (v) => setState(() => _dupHammingThresh = v.round()),
                    ),
                  ),
                  Text('$_dupHammingThresh', style: const TextStyle(fontSize: 11.5, fontFamily: 'JetBrainsMono', color: HaloColors.inkSecondary)),
                  const SizedBox(width: 10),
                  GlassButton(label: '清标记', compact: true, onPressed: _clearAiFlags),
                ],
              ),
              const SizedBox(height: 8),
            ],
            if (_analyzing) ...[
              ClipRRect(
                borderRadius: BorderRadius.circular(999),
                child: LinearProgressIndicator(value: _analyzeProgress > 0 ? _analyzeProgress : null, minHeight: 4),
              ),
              const SizedBox(height: 8),
            ],
            Expanded(
              child: StaggerReveal(
                index: 1,
                child: cur == null
                    ? LiquidGlassPanel(
                        radius: 12,
                        interactive: false,
                        child: Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(Icons.grid_view_outlined, size: 42, color: HaloColors.inkMuted),
                              const SizedBox(height: 12),
                              Text(
                                _entries.isEmpty
                                    ? '点击右上角「打开目录」开始极速筛图与一键去重'
                                    : '当前筛选条件下没有照片，请切回「全部」',
                                style: const TextStyle(color: HaloColors.inkSecondary),
                              ),
                              if (eyeReady) ...[
                                const SizedBox(height: 6),
                                const Text(
                                  '本地 MIT AI 模型：YuNet 人脸关键点 + OCEC-S 闭眼识别（全离线）',
                                  style: TextStyle(fontSize: 11.5, color: HaloColors.inkMuted),
                                ),
                              ],
                            ],
                          ),
                        ),
                      )
                    : Row(
                        children: [
                          Expanded(child: _previewPane(cur)),
                          if (next != null) ...[const SizedBox(width: 12), Expanded(child: _previewPane(next))],
                        ],
                      ),
              ),
            ),
            if (cur != null) ...[
              const SizedBox(height: 12),
              Center(
                child: LiquidGlassPanel(
                  radius: 999,
                  blur: 24,
                  frosted: true,
                  highlight: true,
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        onPressed: () => _go(safeIdx - 1),
                        icon: const Icon(Icons.chevron_left_rounded),
                      ),
                      Text(
                        '${safeIdx + 1} / ${list.length}',
                        style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 12.5, fontWeight: FontWeight.w600),
                      ),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        onPressed: () => _go(safeIdx + 1),
                        icon: const Icon(Icons.chevron_right_rounded),
                      ),
                      Container(width: 1, height: 20, margin: const EdgeInsets.symmetric(horizontal: 8), color: HaloColors.hairlineStrong),
                      for (var star = 1; star <= 5; star++)
                        SpringPress(
                          onTap: () => setState(() => cur.rating = star),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 3),
                            child: Icon(
                              star <= cur.rating ? Icons.star_rounded : Icons.star_outline_rounded,
                              color: star <= cur.rating ? HaloColors.tealBright : HaloColors.inkMuted,
                              size: 19,
                            ),
                          ),
                        ),
                      Container(width: 1, height: 20, margin: const EdgeInsets.symmetric(horizontal: 10), color: HaloColors.hairlineStrong),
                      GlassCapsule(
                        label: '保留 P',
                        accent: HaloColors.ok,
                        selected: cur.pick == _PickState.pick,
                        onTap: () => setState(() => cur.pick = _PickState.pick),
                      ),
                      const SizedBox(width: 6),
                      GlassCapsule(
                        label: '淘汰 X',
                        accent: HaloColors.danger,
                        selected: cur.pick == _PickState.reject,
                        onTap: () => setState(() => cur.pick = _PickState.reject),
                      ),
                      const SizedBox(width: 6),
                      GlassCapsule(
                        label: '取消 U',
                        selected: cur.pick == _PickState.none,
                        onTap: () => setState(() => cur.pick = _PickState.none),
                      ),
                      Container(width: 1, height: 20, margin: const EdgeInsets.symmetric(horizontal: 10), color: HaloColors.hairlineStrong),
                      GlassButton(
                        label: '移入回收站 Del',
                        icon: Icons.delete_outline_rounded,
                        danger: true,
                        compact: true,
                        onPressed: _deleteCurrent,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
