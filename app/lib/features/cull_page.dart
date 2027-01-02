import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/ai_color_service.dart';
import '../core/cull_ai_service.dart';
import '../core/cull_html_report.dart';
import '../core/cull_models.dart';
import '../core/native_core.dart';
import '../core/studio_state.dart';
import '../core/theme.dart';
import '../widgets/cull_dialogs.dart';
import '../widgets/liquid_glass.dart';

class CullPage extends StatefulWidget {
  const CullPage({super.key, required this.state});
  final StudioState state;

  @override
  State<CullPage> createState() => _CullPageState();
}

class _LocalPreprocessPayload {
  const _LocalPreprocessPayload({
    this.previewBytes,
    this.md5,
    this.exifJson,
  });
  final Uint8List? previewBytes;
  final String? md5;
  final Map<String, dynamic>? exifJson;
}

Future<_LocalPreprocessPayload> _readAndExtractInIsolate(
  String path,
  bool isNef,
  String? libPath,
  bool computeMd5AndExif,
) =>
    Isolate.run(() async {
      final raw = await File(path).readAsBytes();
      final core = Z30NativeCore.openAt(libPath);
      final preview = isNef
          ? (core?.extractNefJpeg(raw))
          : raw;
      String? md5;
      Map<String, dynamic>? exif;
      if (computeMd5AndExif && core != null) {
        md5 = core.md5Hex(raw);
        exif = core.extractExifJson(raw);
      }
      return _LocalPreprocessPayload(previewBytes: preview, md5: md5, exifJson: exif);
    });

Future<QualityResult?> _analyzeRgbaV2InIsolate(
  String libPath,
  Uint8List rgba,
  int w,
  int h,
) =>
    Isolate.run(() {
      final bg = Z30NativeCore.openAt(libPath);
      return bg?.analyzeQualityRgba(rgba, w, h);
    });

Future<double?> _regionSharpInIsolate(
  String libPath,
  Uint8List rgba,
  int w,
  int h,
  double cx,
  double cy,
) =>
    Isolate.run(() {
      final bg = Z30NativeCore.openAt(libPath);
      return bg?.regionSharpnessRgba(rgba, w, h, cx: cx, cy: cy);
    });

class _CullPageState extends State<CullPage> {
  final List<CullEntry> _entries = [];
  final Set<int> _expandedGroups = {};
  final List<CullEntry> _previewLru = [];
  static const int _maxCachedPreviews = 36;

  final CullRunConfig _cfg = CullRunConfig();
  final FocusNode _focus = FocusNode();

  String? _currentDir;
  int _index = 0;
  bool _compareMode = false;
  bool _collapseBursts = true;
  bool _showInspector = true;
  String _inspectorTab = 'summary'; // summary | ai | exif
  bool _permanentDelete = false;
  bool _scoringSingle = false;
  bool _loadingPreview = false;
  bool _analyzing = false;
  bool _cancelAnalyze = false;
  int _stageIndex = 0; // 0 idle, 1 preprocess, 2 eye, 3 nima, 4 ai
  double _analyzeProgress = 0;
  String _stageText = '';
  String _viewFilter = 'ALL'; // ALL | TOP | PICK | MAYBE | REJECT | DUP | CLOSED | PROT
  String _status = '选择照片文件夹，一键完成去重、闭眼与审美初筛；也可开启 AI 大模型深度点评。';
  CullGroupingSummary? _lastSummary;
  Duration _lastElapsed = Duration.zero;
  int _lastTokens = 0;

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

  List<CullEntry> get _filteredBase => _entries.where((e) {
        switch (_viewFilter) {
          case 'TOP':
            return e.isTopPick;
          case 'PICK':
            return e.pick == CullPickState.pick;
          case 'MAYBE':
            return e.pick == CullPickState.maybe;
          case 'REJECT':
            return e.pick == CullPickState.reject;
          case 'DUP':
            return e.dupGroupId != null;
          case 'CLOSED':
            return e.hasClosedEye;
          case 'PROT':
            return e.isProtected;
          default:
            return true;
        }
      }).toList();

  /// Visible filmstrip list respecting burst folding (collapses non-keeper members until expanded).
  List<CullEntry> get _visibleList {
    final base = _filteredBase;
    if (!_collapseBursts || _viewFilter == 'DUP' || _viewFilter == 'REJECT') return base;
    final out = <CullEntry>[];
    for (final e in base) {
      final gid = e.dupGroupId;
      if (gid != null && !e.isDupKeeper && !_expandedGroups.contains(gid)) {
        continue;
      }
      out.add(e);
    }
    return out;
  }

  Map<int, int> get _groupCounts {
    final m = <int, int>{};
    for (final e in _entries) {
      if (e.dupGroupId != null) {
        m[e.dupGroupId!] = (m[e.dupGroupId!] ?? 0) + 1;
      }
    }
    return m;
  }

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
    final list = <CullEntry>[];
    final root = Directory(dir);
    if (!root.existsSync()) return;
    final cache = CullCacheStore.load(dir);

    for (final entity in root.listSync(recursive: _cfg.recursive, followLinks: false)) {
      if (entity is! File) continue;
      final lower = entity.path.toLowerCase();
      if (!exts.any(lower.endsWith)) continue;
      final st = entity.statSync();
      final rel = entity.path.startsWith(dir)
          ? entity.path.substring(dir.length).replaceFirst(RegExp(r'^[\\/]+'), '')
          : entity.path.split(Platform.pathSeparator).last;
      final entry = CullEntry(
        name: entity.path.split(Platform.pathSeparator).last,
        path: entity.path,
        relPath: rel,
        fileSize: st.size,
        mtimeMs: st.modified.millisecondsSinceEpoch,
      );
      final cached = cache[entry.path];
      if (cached != null &&
          cached['fileSize'] == entry.fileSize &&
          cached['mtimeMs'] == entry.mtimeMs) {
        entry.applyCacheJson(cached);
      }
      list.add(entry);
    }
    list.sort((a, b) => a.name.compareTo(b.name));

    if (!mounted) return;
    final cachedCount = list.where((e) => e.analyzed).length;
    CullGroupingSummary? sum;
    if (cachedCount > 0) {
      sum = evaluateAndGroupEntries(list, _cfg);
    }

    setState(() {
      _currentDir = dir;
      _previewLru.clear();
      _expandedGroups.clear();
      _entries
        ..clear()
        ..addAll(list);
      _lastSummary = sum;
      _index = 0;
      _viewFilter = 'ALL';
      _status = list.isEmpty
          ? '该目录没有 JPG / PNG / NEF 照片。'
          : cachedCount > 0
              ? '已载入 ${list.length} 张照片（恢复本地缓存 $cachedCount 张）。'
              : '已载入 ${list.length} 张照片，点击「开始智能选片」即可分析。';
    });
    if (!silent) widget.state.log('暗房筛图载入目录：$dir（${list.length} 张，缓存命中 $cachedCount）');
    if (list.isNotEmpty) {
      await _ensurePreview(list[0]);
      if (_compareMode && list.length > 1) await _ensurePreview(list[1]);
    }
    if (!silent) _focus.requestFocus();
  }

  void _touchPreviewLru(CullEntry entry) {
    _previewLru.remove(entry);
    _previewLru.add(entry);
    final list = _visibleList;
    final protected = <CullEntry>{entry};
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

  Future<Uint8List?> _loadPreviewBytes(CullEntry entry) async {
    final res = await _readAndExtractInIsolate(
      entry.path,
      entry.isNef,
      Z30NativeCore.libraryPath,
      false,
    );
    return res.previewBytes;
  }

  Future<void> _ensurePreview(CullEntry entry) async {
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

  static List<Uint8List> _scanAllEmbeddedJpegs(Uint8List bytes) {
    final found = <Uint8List>[];
    var i = 0;
    while (i + 3 < bytes.length) {
      if (bytes[i] == 0xFF && bytes[i + 1] == 0xD8 && bytes[i + 2] == 0xFF) {
        var j = i + 3;
        while (j + 1 < bytes.length) {
          if (bytes[j] == 0xFF && bytes[j + 1] == 0xD9) {
            final len = j + 2 - i;
            if (len > 4096) {
              found.add(Uint8List.sublistView(bytes, i, j + 2));
            }
            i = j + 2;
            break;
          }
          j++;
        }
      }
      i++;
    }
    found.sort((a, b) => b.length.compareTo(a.length));
    return found;
  }

  Future<(Uint8List? preview, ui.Image? decoded)> _decodeWithFallback(
    CullEntry entry,
    Uint8List? primaryPreview, {
    int targetWidth = 420,
  }) async {
    Future<ui.Image?> tryDecode(Uint8List bytes) async {
      try {
        final codec = await ui.instantiateImageCodec(bytes, targetWidth: targetWidth);
        final frame = await codec.getNextFrame();
        return frame.image;
      } catch (_) {
        return null;
      }
    }

    if (primaryPreview != null) {
      final img = await tryDecode(primaryPreview);
      if (img != null) return (primaryPreview, img);
    }

    // Fallback for Nikon NEF where sub0 (largest preview) is corrupted but sub2 (1620x1080) is intact!
    if (entry.isNef) {
      try {
        final raw = await File(entry.path).readAsBytes();
        final cands = _scanAllEmbeddedJpegs(raw);
        for (final cand in cands.take(4)) {
          if (primaryPreview != null && cand.length == primaryPreview.length) continue;
          final img = await tryDecode(cand);
          if (img != null) return (cand, img);
        }
      } catch (_) {}
    }
    return (null, null);
  }

  Future<Uint8List?> _makeMiniThumb(Uint8List encodedBytes) async {
    try {
      final codec = await ui.instantiateImageCodec(encodedBytes, targetWidth: 160);
      final frame = await codec.getNextFrame();
      final bd = await frame.image.toByteData(format: ui.ImageByteFormat.png);
      frame.image.dispose();
      return bd?.buffer.asUint8List();
    } catch (_) {
      return null;
    }
  }

  Future<void> _runFullPipeline() async {
    if (_entries.isEmpty || _analyzing) return;
    final core = widget.state.nativeCore;
    final eye = widget.state.onnxEye;
    final libPath = Z30NativeCore.libraryPath;
    if (core == null) {
      setState(() => _status = '缺少 z30_core_api.dll，无法执行本地预处理。');
      return;
    }

    final sw = Stopwatch()..start();
    var tokensUsed = 0;

    setState(() {
      _analyzing = true;
      _cancelAnalyze = false;
      _stageIndex = 1;
      _analyzeProgress = 0;
      _stageText = '正在执行本地预处理（MD5 / pHash / EXIF / 清晰度）…';
      _status = _stageText;
    });

    try {
      // Stages 1..3: Local preprocess + optional Eye/Face + optional NIMA aesthetic (resumes from cache!)
      final useEye = _cfg.enableEye && eye != null && eye.eyeReady;
      final useNima = _cfg.enableNima && eye != null && eye.aestheticReady;

      var damagedCount = 0;
      for (var i = 0; i < _entries.length; i++) {
        if (_cancelAnalyze || !mounted) break;
        final e = _entries[i];
        final needsStage1 = !e.analyzed || e.md5 == null || e.phash == null || e.exif == null;
        final needsEye = useEye && e.minOpenProb < 0 && e.faceCount == 0;
        final needsNima = useNima && e.nimaScore100 == null;
        final needsThumb = e.thumbBytes == null;

        if (needsStage1 || needsEye || needsNima || needsThumb) {
          try {
            final ioRes = await _readAndExtractInIsolate(e.path, e.isNef, libPath, needsStage1);
            if (needsStage1) {
              if (ioRes.md5 != null) e.md5 = ioRes.md5;
              if (ioRes.exifJson != null) e.exif = CullExifInfo.fromJson(ioRes.exifJson!);
            }
            final (preview, img) = await _decodeWithFallback(e, ioRes.previewBytes, targetWidth: 420);
            if (preview == null || img == null) {
              e.isDamaged = true;
              e.analyzed = true;
              damagedCount++;
              widget.state.log('暗房跳过损坏文件：${e.name}（无法解码预览）');
            } else {
              e.isDamaged = false;
              if (needsThumb) {
                e.thumbBytes = await _makeMiniThumb(preview);
              }
              final bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
              final imgW = img.width;
              final imgH = img.height;
              img.dispose();

              if (bd != null) {
                final rgba = bd.buffer.asUint8List();
                if (needsStage1) {
                  final q = libPath != null
                      ? await _analyzeRgbaV2InIsolate(libPath, rgba, imgW, imgH)
                      : core.analyzeQualityRgba(rgba, imgW, imgH);
                  if (q != null) {
                    e.dhash = q.dhash;
                    e.phash = q.phash;
                    e.sharpness = q.sharpness;
                    e.highlightClipPct = q.highlightClipPct;
                    e.shadowClipPct = q.shadowClipPct;
                    e.meanLuma = q.meanLuma;
                  }
                  if (e.exif?.hasAfPoint == true && libPath != null) {
                    final afS = await _regionSharpInIsolate(
                      libPath,
                      rgba,
                      imgW,
                      imgH,
                      e.exif!.afX!,
                      e.exif!.afY!,
                    );
                    if (afS != null && afS > 0) {
                      e.afSharpness = afS;
                      e.sharpness = e.sharpness * 0.40 + afS * 0.60;
                    }
                  }
                  e.analyzed = true;
                }
                if (needsEye) {
                  if (mounted) {
                    setState(() {
                      _stageIndex = 2;
                      _stageText = '闭眼检测 (${i + 1}/${_entries.length})：${e.name}';
                    });
                  }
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
                if (needsNima) {
                  if (mounted) {
                    setState(() {
                      _stageIndex = 3;
                      _stageText = '离线审美评分 (${i + 1}/${_entries.length})：${e.name}';
                    });
                  }
                  await Future<void>.delayed(Duration.zero);
                  final nima = eye.scoreAestheticRgba(rgba, imgW, imgH);
                  if (nima != null) {
                    e.nimaMean10 = nima.mean10;
                    e.nimaStd10 = nima.std10;
                    e.nimaScore100 = nima.score100;
                  }
                }
              }
              if (e.cachedPreview == null && _previewLru.length < _maxCachedPreviews) {
                e.cachedPreview = preview;
                _touchPreviewLru(e);
              }
            }
          } catch (err) {
            e.isDamaged = true;
            e.analyzed = true;
            damagedCount++;
            widget.state.log('暗房跳过异常文件：${e.name}（$err）');
          }
        }
        if (!mounted) return;
        setState(() {
          _stageIndex = useNima ? 3 : (useEye ? 2 : 1);
          _analyzeProgress = (i + 1) / _entries.length;
          _stageText = '本地分析 ${i + 1} / ${_entries.length} · ${e.name}${damagedCount > 0 ? '（损坏跳过 $damagedCount）' : ''}';
          _status = _stageText;
        });
      }

      if (_cancelAnalyze) {
        if (mounted) setState(() => _status = '已中止分析（已完成部分已自动保存进度）。');
        if (_currentDir != null) CullCacheStore.save(_currentDir!, _entries);
        return;
      }

      // Compute grouping, HDR/Pano protection, local ranking & rationale
      var sum = evaluateAndGroupEntries(_entries, _cfg);
      if (_currentDir != null) CullCacheStore.save(_currentDir!, _entries);

      // Stage 4: Optional Vision LLM 8-dim deep review (by default only on photos passing local pre-filter!)
      if (_cfg.enableAiVision && !_cancelAnalyze) {
        final aiCfg = AiColorService.loadConfig();
        if (!aiCfg.isConfigured) {
          if (mounted) {
            setState(() => _status = '已完成本地三层初筛；尚未配置 AI 接口，已跳过第 4 层深度评片。');
          }
        } else {
          final queue = _entries
              .where((e) =>
                  e.ai == null &&
                  (!_cfg.aiOnlyPassedLocal ||
                      (e.pick != CullPickState.reject && !e.isDupRejected)))
              .toList()
            ..sort((a, b) => b.finalScore.compareTo(a.finalScore));
          if (queue.isNotEmpty) {
            setState(() {
              _stageIndex = 4;
              _analyzeProgress = 0;
              _stageText = 'AI 深度评片 0 / ${queue.length}（${aiCfg.preset.label} · ${aiCfg.model}）';
              _status = _stageText;
            });
            var done = 0;
            var failCount = 0;
            var cursor = 0;
            final isZhipuFree = aiCfg.providerId == 'zhipu' ||
                aiCfg.model.toLowerCase().contains('flash');
            final workers = isZhipuFree ? 1 : _cfg.aiConcurrency.clamp(1, 4);

            Future<void> worker() async {
              while (!_cancelAnalyze && mounted) {
                final idx = cursor++;
                if (idx >= queue.length) break;
                final e = queue[idx];
                try {
                  final bytes = e.cachedPreview ?? await _loadPreviewBytes(e);
                  if (bytes != null) {
                    final res = await CullAiService.scorePhoto(
                      config: aiCfg,
                      imageBytes: bytes,
                      entry: e,
                    );
                    e.ai = res;
                    tokensUsed += res.tokensUsed;
                    if (isZhipuFree && !_cancelAnalyze) {
                      await Future<void>.delayed(const Duration(milliseconds: 450));
                    }
                  }
                } catch (err) {
                  failCount++;
                  widget.state.log('AI 评片跳过 ${e.name}：$err');
                  if (err.toString().contains('429')) {
                    await Future<void>.delayed(const Duration(milliseconds: 2200));
                  }
                } finally {
                  done++;
                  if (mounted) {
                    setState(() {
                      _analyzeProgress = done / queue.length;
                      _stageText = 'AI 深度评片 $done / ${queue.length}${failCount > 0 ? '（失败 $failCount）' : ''}';
                      _status = _stageText;
                    });
                  }
                }
              }
            }

            await Future.wait([for (var w = 0; w < workers; w++) worker()]);
            sum = evaluateAndGroupEntries(_entries, _cfg);
            if (_currentDir != null) CullCacheStore.save(_currentDir!, _entries);
          }
        }
      }

      sw.stop();
      final aiCount = _entries.where((e) => e.ai != null).length;
      final msg =
          '完成（${sw.elapsed.inSeconds}s）：精选 ${sum.topPickCount} 张 · 相似去重 ${sum.dupRejectedCount} 张（${sum.dupGroupCount} 组）'
          '${sum.protectedGroupCount > 0 ? ' · 保护 HDR/全景 ${sum.protectedGroupCount} 组' : ''}'
          '${sum.closedEyeCount > 0 ? ' · 闭眼 ${sum.closedEyeCount} 张' : ''}'
          '${sum.blurCount > 0 ? ' · 糊片 ${sum.blurCount} 张' : ''}'
          '${damagedCount > 0 ? ' · 损坏/跳过 $damagedCount 张' : ''}'
          '${aiCount > 0 ? ' · AI 精评 $aiCount 张' : ''}。';
      if (!mounted) return;
      setState(() {
        _lastSummary = sum;
        _lastElapsed = sw.elapsed;
        _lastTokens += tokensUsed;
        _status = msg;
      });
      widget.state.log('暗房智能选片：$msg');
    } catch (err) {
      if (mounted) setState(() => _status = '选片分析失败：$err');
      widget.state.log('暗房选片失败：$err');
    } finally {
      if (mounted) {
        setState(() {
          _analyzing = false;
          _stageIndex = 0;
        });
      }
    }
  }

  Future<void> _exportHtmlReport() async {
    if (_entries.isEmpty) return;
    final savePath = await FilePicker.platform.saveFile(
      dialogTitle: '导出 HaloLab 暗房智能选片报告 (HTML)',
      fileName: 'HaloLab选片报告_${DateTime.now().month}月${DateTime.now().day}日.html',
      type: FileType.custom,
      allowedExtensions: ['html'],
      initialDirectory: _currentDir,
    );
    if (savePath == null) return;
    setState(() => _status = '正在生成单文件交互式 HTML 摄影报告…');
    try {
      final sum = _lastSummary ?? evaluateAndGroupEntries(_entries, _cfg);
      final out = await CullHtmlReportGenerator.exportReport(
        outputPath: savePath,
        entries: _entries,
        config: _cfg,
        summary: sum,
        elapsed: _lastElapsed,
        totalTokens: _lastTokens,
      );
      if (!mounted) return;
      setState(() => _status = '已生成 HTML 报告：$out');
      widget.state.log('暗房导出 HTML 报告：$out');
      await AiColorService.openExternalUrl(out);
    } catch (e) {
      if (mounted) setState(() => _status = '生成 HTML 报告失败：$e');
    }
  }

  Future<void> _scoreSingleWithAi(CullEntry e) async {
    if (_scoringSingle || _analyzing) return;
    final aiCfg = AiColorService.loadConfig();
    if (!aiCfg.isConfigured) {
      await showCullAiConfigDialog(context);
      return;
    }
    setState(() {
      _scoringSingle = true;
      _status = '正在用 ${aiCfg.model} 精评 ${e.name}…';
    });
    try {
      final bytes = e.cachedPreview ?? await _loadPreviewBytes(e);
      if (bytes == null) throw StateError('无法读取照片预览');
      final res = await CullAiService.scorePhoto(config: aiCfg, imageBytes: bytes, entry: e);
      e.ai = res;
      final sum = evaluateAndGroupEntries(_entries, _cfg);
      if (_currentDir != null) CullCacheStore.save(_currentDir!, _entries);
      if (!mounted) return;
      setState(() {
        _lastSummary = sum;
        _lastTokens += res.tokensUsed;
        _status = '已完成 ${e.name} 的 AI 精评：${e.finalScore.round()} 分（${e.grade} 级）。';
      });
    } catch (err) {
      if (mounted) setState(() => _status = 'AI 精评失败：$err');
      widget.state.log('单张 AI 精评失败 ${e.name}：$err');
    } finally {
      if (mounted) setState(() => _scoringSingle = false);
    }
  }

  Future<void> _exportArchive() async {
    if (_entries.isEmpty) return;
    final opts = await showCullArchiveDialog(
      context,
      initialDir: _currentDir != null ? '${_currentDir!}${Platform.pathSeparator}_HaloLab选片归档' : null,
    );
    if (opts == null) return;
    setState(() => _status = '正在归档导出照片（默认复制，不破坏原片）…');
    try {
      final res = await exportOrganizedArchive(_entries, opts);
      final msg = opts.archiveAll
          ? '归档完成：精选 ${res.pickCount} · 普通 ${res.normalCount} · 废片 ${res.wasteCount} · 去重 ${res.dupCount} → ${res.outputDir}'
          : '已导出精选 ${res.pickCount} 张 → ${res.outputDir}';
      if (!mounted) return;
      setState(() => _status = msg);
      widget.state.log(msg);
      await AiColorService.openExternalUrl(res.outputDir);
    } catch (e) {
      if (mounted) setState(() => _status = '归档失败：$e');
    }
  }

  Future<void> _exportXmp() async {
    var count = 0;
    for (final e in _entries) {
      if (e.rating == 0 && e.pick == CullPickState.none) continue;
      final effectiveRating = e.pick == CullPickState.reject ? -1 : e.rating;
      final urgency = e.pick == CullPickState.pick
          ? '\n      <photoshop:Urgency>1</photoshop:Urgency>'
          : e.pick == CullPickState.reject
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
    setState(() => _status = '已导出 $count 个 Adobe .xmp sidecar。');
    widget.state.log('筛图导出 $count 个 .xmp');
  }

  void _clearFlags() {
    setState(() {
      for (final e in _entries) {
        e.pick = CullPickState.none;
        e.dupGroupId = null;
        e.isDupKeeper = false;
        e.isExactDup = false;
        e.dupOfName = null;
        e.protectedGroupType = null;
        e.protectedGroupId = null;
        e.hasClosedEye = false;
        e.isBlurry = false;
        e.isOverexposed = false;
        e.isUnderexposed = false;
        e.isTopPick = false;
        e.rejectReason = '';
        e.decisionReason = '';
      }
      _expandedGroups.clear();
      _viewFilter = 'ALL';
      _index = 0;
      _status = '已清除所有筛选与分组标记（本地缓存仍保留，可随时重新分组）。';
    });
  }

  Future<void> _go(int next) async {
    final list = _visibleList;
    if (list.isEmpty) return;
    final clamped = next.clamp(0, list.length - 1);
    setState(() => _index = clamped);
    await _ensurePreview(list[clamped]);
    if (_compareMode && clamped + 1 < list.length) {
      await _ensurePreview(list[clamped + 1]);
    }
  }

  Future<bool> _removeFiles(List<String> paths, {required bool permanent}) async {
    if (paths.isEmpty) return true;
    if (permanent) {
      for (final p in paths) {
        try {
          final f = File(p);
          if (await f.exists()) await f.delete();
        } catch (err) {
          if (mounted) setState(() => _status = '彻底删除失败：$err');
          return false;
        }
      }
      return true;
    }
    if (Platform.isWindows) {
      final escaped = paths.map((p) => "'${p.replaceAll("'", "''")}'").join(',');
      final script = "Add-Type -AssemblyName Microsoft.VisualBasic; "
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

  Future<void> _deleteEntries(List<CullEntry> targets, String title) async {
    if (targets.isEmpty) return;
    final perm = _permanentDelete;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title, style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w600, color: perm ? HaloColors.danger : HaloColors.ink)),
        content: Text(
          perm
              ? '⚠️ 将永久彻底删除 ${targets.length} 张照片（及同名 .xmp），不经过系统回收站，删除后无法恢复！确定继续吗？'
              : '将把 ${targets.length} 张照片（及同名 .xmp）移入 Windows 系统回收站。\n需要后悔时可直接打开桌面回收站右键还原，不会永久擦除。',
          style: TextStyle(fontSize: 13, height: 1.5, color: perm ? HaloColors.danger : HaloColors.inkSecondary),
        ),
        actions: [
          GlassButton(label: '取消', compact: true, onPressed: () => Navigator.pop(ctx, false)),
          GlassButton(
            label: perm ? '确认永久删除' : '移入回收站',
            danger: true,
            compact: true,
            onPressed: () => Navigator.pop(ctx, true),
          ),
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
    if (!await _removeFiles(filePaths, permanent: perm)) return;

    final targetSet = targets.toSet();
    if (!mounted) return;
    setState(() {
      _entries.removeWhere(targetSet.contains);
      if (_entries.any((e) => e.analyzed)) {
        _lastSummary = evaluateAndGroupEntries(_entries, _cfg);
      }
      final list = _visibleList;
      _index = list.isEmpty ? 0 : _index.clamp(0, list.length - 1);
      _status = perm
          ? '已彻底删除 ${targets.length} 张照片。'
          : '已将 ${targets.length} 张照片移入系统回收站。';
    });
    widget.state.log(perm ? '筛图已彻底删除：${targets.length} 张' : '筛图已移入回收站：${targets.length} 张');
    final list = _visibleList;
    if (list.isNotEmpty) {
      await _ensurePreview(list[_index.clamp(0, list.length - 1)]);
    }
  }

  /// Dynamic batch delete action tailored to the currently active filter tab.
  Future<void> _deleteActiveBucket() async {
    final permLabel = _permanentDelete ? '永久删除' : '移入回收站';
    switch (_viewFilter) {
      case 'DUP':
        final dupExtras = _entries.where((e) => e.dupGroupId != null && !e.isDupKeeper).toList();
        if (dupExtras.isEmpty) return;
        await _deleteEntries(dupExtras, '一键移除多连拍 · $permLabel (${dupExtras.length} 张重复副帧，保留最佳帧)');
      case 'REJECT':
        final rej = _entries.where((e) => e.pick == CullPickState.reject).toList();
        if (rej.isEmpty) return;
        await _deleteEntries(rej, '删除全部淘汰 · $permLabel (${rej.length} 张)');
      case 'CLOSED':
        final closed = _entries.where((e) => e.hasClosedEye).toList();
        if (closed.isEmpty) return;
        await _deleteEntries(closed, '删除全部闭眼 · $permLabel (${closed.length} 张)');
      default:
        final items = List<CullEntry>.of(_filteredBase);
        if (items.isEmpty) return;
        await _deleteEntries(items, '删除当前分类全部照片 · $permLabel (${items.length} 张)');
    }
  }

  Future<void> _deleteCurrent() async {
    final list = _visibleList;
    if (list.isEmpty) return;
    final cur = list[_index.clamp(0, list.length - 1)];
    await _deleteEntries([cur], '移入回收站：${cur.name}');
  }

  Future<void> _deleteAllRejected() async {
    final rejected = _entries.where((e) => e.pick == CullPickState.reject).toList();
    if (rejected.isEmpty) return;
    await _deleteEntries(rejected, '批量清理已淘汰照片 (${rejected.length} 张)');
  }

  void _onKey(KeyEvent event) {
    final list = _visibleList;
    if (event is! KeyDownEvent || list.isEmpty) return;
    final k = event.logicalKey;
    final cur = list[_index.clamp(0, list.length - 1)];
    if (k == LogicalKeyboardKey.arrowLeft) {
      _go(_index - 1);
    } else if (k == LogicalKeyboardKey.arrowRight) {
      _go(_index + 1);
    } else if (k == LogicalKeyboardKey.keyP) {
      setState(() => cur.pick = CullPickState.pick);
    } else if (k == LogicalKeyboardKey.keyM) {
      setState(() => cur.pick = CullPickState.maybe);
    } else if (k == LogicalKeyboardKey.keyX) {
      setState(() => cur.pick = CullPickState.reject);
    } else if (k == LogicalKeyboardKey.keyU) {
      setState(() => cur.pick = CullPickState.none);
    } else if (k == LogicalKeyboardKey.keyC && list.length >= 2) {
      setState(() => _compareMode = !_compareMode);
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

  Future<void> _copyToClipboard(String text, String label) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    setState(() => _status = '已复制$label到剪贴板。');
  }

  Widget _buildEmptyGuide(bool eyeReady, bool nimaReady) {
    final aiReady = AiColorService.loadConfig().isConfigured;
    return LiquidGlassPanel(
      radius: 14,
      interactive: false,
      padding: const EdgeInsets.all(32),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  color: HaloColors.tealSoftBg,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: HaloColors.teal.withValues(alpha: 0.35)),
                ),
                child: Icon(Icons.auto_awesome_rounded, color: HaloColors.tealBright, size: 24),
              ),
              const SizedBox(height: 16),
              const Text(
                '三步完成智能选片',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, letterSpacing: -0.3),
              ),
              const SizedBox(height: 6),
              Text(
                '全程离线免费完成去重、防误杀、闭眼检测与审美初筛；按需开启视觉大模型深度点评。',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12.5, color: HaloColors.inkSecondary, height: 1.5),
              ),
              const SizedBox(height: 22),
              const Row(
                children: [
                  Expanded(
                    child: _GuideStep(
                      num: '01',
                      title: '打开照片目录',
                      desc: '支持 JPG / PNG / NEF\n可选递归子文件夹',
                    ),
                  ),
                  SizedBox(width: 10),
                  Expanded(
                    child: _GuideStep(
                      num: '02',
                      title: '四层漏斗初筛',
                      desc: 'EXIF · 去重 · 闭眼\n离线审美 · AI 精评',
                    ),
                  ),
                  SizedBox(width: 10),
                  Expanded(
                    child: _GuideStep(
                      num: '03',
                      title: '报告与联动调色',
                      desc: '交互式 HTML 报告\n归档 / 发送模拟相机',
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 22),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  GlassBadge(label: 'Rust EXIF / pHash / MD5', color: HaloColors.ok, dot: true),
                  GlassBadge(
                    label: eyeReady ? 'YuNet + OCEC 闭眼就绪' : '闭眼模型未加载',
                    color: eyeReady ? HaloColors.ok : HaloColors.warn,
                    dot: true,
                  ),
                  GlassBadge(
                    label: nimaReady ? 'NIMA 离线审美就绪' : '审美模型未加载',
                    color: nimaReady ? HaloColors.ok : HaloColors.warn,
                    dot: true,
                  ),
                  GlassBadge(
                    label: aiReady ? 'AI 大模型已配置' : 'AI 大模型待配置（可选）',
                    color: aiReady ? HaloColors.tealBright : HaloColors.inkMuted,
                    dot: true,
                  ),
                ],
              ),
              const SizedBox(height: 24),
              GlassButton(
                label: '打开照片目录',
                icon: Icons.folder_open_rounded,
                primary: true,
                onPressed: _openFolder,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPipelineBar() {
    const stages = [
      (1, '预处理'),
      (2, '闭眼'),
      (3, '离线审美'),
      (4, 'AI 精评'),
    ];
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: HaloColors.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: HaloColors.hairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              for (final (idx, label) in stages) ...[
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2.5),
                  decoration: BoxDecoration(
                    color: _stageIndex == idx
                        ? HaloColors.tealSoftBg
                        : (_stageIndex > idx ? HaloColors.ok.withValues(alpha: 0.12) : HaloColors.surfaceSunken),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: _stageIndex == idx
                          ? HaloColors.tealBright
                          : (_stageIndex > idx ? HaloColors.ok.withValues(alpha: 0.5) : HaloColors.hairline),
                    ),
                  ),
                  child: Text(
                    '${_stageIndex > idx ? '✓ ' : ''}$label',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: _stageIndex == idx ? FontWeight.w600 : FontWeight.w400,
                      color: _stageIndex == idx
                          ? HaloColors.tealBright
                          : (_stageIndex > idx ? HaloColors.ok : HaloColors.inkMuted),
                    ),
                  ),
                ),
                if (idx < 4) const SizedBox(width: 6),
              ],
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  _stageText,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11.5, color: HaloColors.inkSecondary),
                ),
              ),
              Text(
                '${(_analyzeProgress * 100).round()}%',
                style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 11.5, color: HaloColors.tealBright),
              ),
            ],
          ),
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: BorderRadius.circular(999),
            child: LinearProgressIndicator(
              value: _analyzeProgress > 0 ? _analyzeProgress : null,
              minHeight: 3,
            ),
          ),
        ],
      ),
    );
  }

  int get _pendingAiCount => _entries
      .where((e) =>
          e.ai == null &&
          (!_cfg.aiOnlyPassedLocal ||
              (e.pick != CullPickState.reject && !e.isDupRejected)))
      .length;

  Widget _buildQuickParamsBar() {
    final aiCfg = AiColorService.loadConfig();
    final pendingAi = _entries.isNotEmpty ? _pendingAiCount : 0;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      decoration: BoxDecoration(
        color: HaloColors.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: HaloColors.hairline),
      ),
      child: Wrap(
        spacing: 12,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('档位', style: TextStyle(fontSize: 11.5, color: HaloColors.inkMuted)),
              const SizedBox(width: 6),
              for (final s in CullStrictness.values) ...[
                GlassCapsule(
                  label: s.label,
                  selected: _cfg.strictness == s,
                  padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3.5),
                  onTap: () {
                    setState(() {
                      _cfg.strictness = s;
                      if (_entries.any((e) => e.analyzed)) {
                        _lastSummary = evaluateAndGroupEntries(_entries, _cfg);
                        _index = 0;
                      }
                      _status = '已切换「${s.label}」：${s.desc}';
                    });
                  },
                ),
                const SizedBox(width: 4),
              ],
            ],
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('去重', style: TextStyle(fontSize: 11.5, color: HaloColors.inkMuted)),
              const SizedBox(width: 6),
              for (final lv in const [
                CullDedupLevel.off,
                CullDedupLevel.strict,
                CullDedupLevel.standard,
                CullDedupLevel.loose,
              ]) ...[
                GlassCapsule(
                  label: lv.label,
                  selected: _cfg.dedupLevel == lv,
                  padding: const EdgeInsets.symmetric(horizontal: 8.5, vertical: 3.5),
                  onTap: () {
                    setState(() {
                      _cfg.dedupLevel = lv;
                      if (_entries.any((e) => e.analyzed)) {
                        _lastSummary = evaluateAndGroupEntries(_entries, _cfg);
                        _index = 0;
                      }
                    });
                  },
                ),
                const SizedBox(width: 4),
              ],
            ],
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              InkWell(
                borderRadius: BorderRadius.circular(7),
                onTap: () => setState(() => _cfg.enableAiVision = !_cfg.enableAiVision),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3.5),
                  decoration: BoxDecoration(
                    color: _cfg.enableAiVision ? HaloColors.tealSoftBg : HaloColors.surfaceSunken,
                    borderRadius: BorderRadius.circular(7),
                    border: Border.all(
                      color: _cfg.enableAiVision ? HaloColors.tealBright.withValues(alpha: 0.55) : HaloColors.hairline,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        _cfg.enableAiVision ? Icons.check_box_rounded : Icons.check_box_outline_blank_rounded,
                        size: 13.5,
                        color: _cfg.enableAiVision ? HaloColors.tealBright : HaloColors.inkMuted,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        _cfg.enableAiVision && _entries.isNotEmpty
                            ? 'AI 精评 · 待评 $pendingAi'
                            : 'AI 精评',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: _cfg.enableAiVision ? FontWeight.w600 : FontWeight.w400,
                          color: _cfg.enableAiVision ? HaloColors.tealBright : HaloColors.inkSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (_cfg.enableAiVision) ...[
                const SizedBox(width: 5),
                Tooltip(
                  message: _cfg.aiOnlyPassedLocal
                      ? '当前：仅评通过本地初筛的照片（跳过糊片/闭眼/重复，省 Token）'
                      : '当前：全部照片都会送去 AI 评片',
                  child: GlassCapsule(
                    label: _cfg.aiOnlyPassedLocal ? '仅评初筛' : '全量评',
                    selected: _cfg.aiOnlyPassedLocal,
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
                    onTap: () => setState(() => _cfg.aiOnlyPassedLocal = !_cfg.aiOnlyPassedLocal),
                  ),
                ),
              ],
              const SizedBox(width: 6),
              GlassButton(
                label: aiCfg.isConfigured ? 'API 已连' : '配置 API',
                icon: Icons.key_rounded,
                compact: true,
                onPressed: () async {
                  await showCullAiConfigDialog(context);
                  if (mounted) setState(() {});
                },
              ),
              const SizedBox(width: 6),
              GlassButton(
                label: '更多',
                icon: Icons.tune_rounded,
                compact: true,
                onPressed: () => showCullSettingsDialog(
                  context,
                  config: _cfg,
                  eyeReady: widget.state.onnxEye?.eyeReady == true,
                  nimaReady: widget.state.onnxEye?.aestheticReady == true,
                  onChanged: () {
                    if (_entries.any((e) => e.analyzed)) {
                      setState(() {
                        _lastSummary = evaluateAndGroupEntries(_entries, _cfg);
                        _index = 0;
                      });
                    }
                  },
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildFilmstrip(List<CullEntry> list, int safeIdx, Map<int, int> groupCounts) {
    final counts = {
      'ALL': _entries.length,
      'TOP': _entries.where((e) => e.isTopPick).length,
      'PICK': _entries.where((e) => e.pick == CullPickState.pick).length,
      'MAYBE': _entries.where((e) => e.pick == CullPickState.maybe).length,
      'REJECT': _entries.where((e) => e.pick == CullPickState.reject).length,
      'DUP': _entries.where((e) => e.dupGroupId != null).length,
      'CLOSED': _entries.where((e) => e.hasClosedEye).length,
      'PROT': _entries.where((e) => e.isProtected).length,
    };
    final dupExtrasCount = _entries.where((e) => e.dupGroupId != null && !e.isDupKeeper).length;
    final (batchLabel, batchCount) = switch (_viewFilter) {
      'DUP' => ('一键移除多连拍', dupExtrasCount),
      'REJECT' => ('删除全部淘汰', counts['REJECT']!),
      'CLOSED' => ('删除全部闭眼', counts['CLOSED']!),
      _ => ('删除当前分类', _filteredBase.length),
    };

    return Container(
      width: 222,
      decoration: BoxDecoration(
        color: HaloColors.sidebar,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: HaloColors.hairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 10, 10, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 4,
                  runSpacing: 4,
                  children: [
                    _MiniFilterChip('全部', counts['ALL']!, _viewFilter == 'ALL', null, () => setState(() { _viewFilter = 'ALL'; _index = 0; })),
                    _MiniFilterChip('精选', counts['TOP']!, _viewFilter == 'TOP', HaloColors.tealBright, () => setState(() { _viewFilter = 'TOP'; _index = 0; })),
                    _MiniFilterChip('保留', counts['PICK']!, _viewFilter == 'PICK', HaloColors.ok, () => setState(() { _viewFilter = 'PICK'; _index = 0; })),
                    _MiniFilterChip('待定', counts['MAYBE']!, _viewFilter == 'MAYBE', HaloColors.warn, () => setState(() { _viewFilter = 'MAYBE'; _index = 0; })),
                    _MiniFilterChip('淘汰', counts['REJECT']!, _viewFilter == 'REJECT', HaloColors.danger, () => setState(() { _viewFilter = 'REJECT'; _index = 0; })),
                    if (counts['DUP']! > 0)
                      _MiniFilterChip('连拍', counts['DUP']!, _viewFilter == 'DUP', HaloColors.warn, () => setState(() { _viewFilter = 'DUP'; _index = 0; })),
                    if (counts['CLOSED']! > 0)
                      _MiniFilterChip('闭眼', counts['CLOSED']!, _viewFilter == 'CLOSED', HaloColors.danger, () => setState(() { _viewFilter = 'CLOSED'; _index = 0; })),
                    if (counts['PROT']! > 0)
                      _MiniFilterChip('保护', counts['PROT']!, _viewFilter == 'PROT', HaloColors.ok, () => setState(() { _viewFilter = 'PROT'; _index = 0; })),
                  ],
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '${list.length} 张可见',
                        style: TextStyle(fontSize: 11, color: HaloColors.inkMuted, fontFamily: 'JetBrainsMono'),
                      ),
                    ),
                    if (counts['DUP']! > 0)
                      InkWell(
                        borderRadius: BorderRadius.circular(5),
                        onTap: () => setState(() {
                          _collapseBursts = !_collapseBursts;
                          _index = 0;
                        }),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                          child: Text(
                            _collapseBursts ? '折叠连拍 ✓' : '展开全部',
                            style: TextStyle(
                              fontSize: 10.5,
                              color: _collapseBursts ? HaloColors.tealBright : HaloColors.inkMuted,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
          Divider(height: 1, color: HaloColors.hairline),
          Expanded(
            child: list.isEmpty
                ? Center(
                    child: Text('无匹配照片', style: TextStyle(fontSize: 12, color: HaloColors.inkMuted)),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.all(6),
                    itemCount: list.length,
                    itemBuilder: (_, i) {
                      final e = list[i];
                      final selected = i == safeIdx;
                      final gCount = e.dupGroupId != null ? (groupCounts[e.dupGroupId!] ?? 1) : 1;
                      final isCollapsedHead = _collapseBursts && e.isDupKeeper && gCount > 1;
                      final isExpanded = e.dupGroupId != null && _expandedGroups.contains(e.dupGroupId);
                      final barColor = switch (e.pick) {
                        CullPickState.pick => HaloColors.ok,
                        CullPickState.maybe => HaloColors.warn,
                        CullPickState.reject => HaloColors.danger,
                        CullPickState.none => Colors.transparent,
                      };
                      final thumbSrc = e.thumbBytes ?? e.cachedPreview;
                      return GestureDetector(
                        onTap: () => _go(i),
                        child: Container(
                          margin: const EdgeInsets.only(bottom: 5),
                          padding: const EdgeInsets.all(5),
                          decoration: BoxDecoration(
                            color: selected ? HaloColors.navActive : Colors.transparent,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: selected ? HaloColors.tealBright.withValues(alpha: 0.7) : Colors.transparent,
                            ),
                          ),
                          child: Row(
                            children: [
                              Container(width: 2.5, height: 40, decoration: BoxDecoration(color: barColor, borderRadius: BorderRadius.circular(2))),
                              const SizedBox(width: 5),
                              ClipRRect(
                                borderRadius: BorderRadius.circular(5),
                                child: SizedBox(
                                  width: 52,
                                  height: 40,
                                  child: ColoredBox(
                                    color: HaloColors.wellDark,
                                    child: thumbSrc != null
                                        ? Image.memory(
                                            thumbSrc,
                                            fit: BoxFit.cover,
                                            gaplessPlayback: true,
                                            errorBuilder: (_, __, ___) => Icon(Icons.broken_image_outlined, size: 16, color: HaloColors.danger),
                                          )
                                        : Icon(Icons.image_outlined, size: 16, color: HaloColors.inkMuted),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      e.name,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                                        color: selected ? HaloColors.ink : HaloColors.inkSecondary,
                                      ),
                                    ),
                                    const SizedBox(height: 3),
                                    Row(
                                      children: [
                                        if (e.analyzed)
                                          Text(
                                            '${e.finalScore.round()}分 ${e.grade}',
                                            style: TextStyle(
                                              fontSize: 10.5,
                                              fontFamily: 'JetBrainsMono',
                                              color: e.isTopPick ? HaloColors.tealBright : HaloColors.inkMuted,
                                              fontWeight: e.isTopPick ? FontWeight.w600 : FontWeight.w400,
                                            ),
                                          ),
                                        if (e.isProtected) ...[
                                          const SizedBox(width: 4),
                                          Text(
                                            e.protectedGroupType!,
                                            style: TextStyle(fontSize: 9.5, color: HaloColors.ok, fontWeight: FontWeight.w600),
                                          ),
                                        ],
                                        const Spacer(),
                                        if (isCollapsedHead)
                                          InkWell(
                                            onTap: () {
                                              setState(() {
                                                if (isExpanded) {
                                                  _expandedGroups.remove(e.dupGroupId);
                                                } else {
                                                  _expandedGroups.add(e.dupGroupId!);
                                                }
                                              });
                                            },
                                            child: Container(
                                              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                                              decoration: BoxDecoration(
                                                color: HaloColors.warn.withValues(alpha: 0.16),
                                                borderRadius: BorderRadius.circular(4),
                                              ),
                                              child: Text(
                                                isExpanded ? '收起' : '×$gCount',
                                                style: TextStyle(fontSize: 9.5, color: HaloColors.warn, fontWeight: FontWeight.w600),
                                              ),
                                            ),
                                          ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
          if (batchCount > 0) ...[
            Divider(height: 1, color: HaloColors.hairline),
            Padding(
              padding: const EdgeInsets.all(8),
              child: SizedBox(
                width: double.infinity,
                child: GlassButton(
                  label: '$batchLabel ($batchCount)',
                  icon: _permanentDelete ? Icons.delete_forever_rounded : Icons.delete_sweep_outlined,
                  danger: true,
                  compact: true,
                  onPressed: _deleteActiveBucket,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _previewPane(CullEntry e) {
    final (label, color) = switch (e.pick) {
      CullPickState.pick => ('保留', HaloColors.ok),
      CullPickState.maybe => ('待定', HaloColors.warn),
      CullPickState.reject => ('淘汰', HaloColors.danger),
      CullPickState.none => ('未标记', HaloColors.inkSecondary),
    };
    return LiquidGlassPanel(
      radius: 12,
      padding: const EdgeInsets.all(10),
      highlight: e.pick == CullPickState.pick || e.isTopPick,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(e.name, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
                      if (e.exif?.compactLine.isNotEmpty == true)
                        Text(
                          e.exif!.compactLine,
                          style: TextStyle(fontSize: 10.5, fontFamily: 'JetBrainsMono', color: HaloColors.inkMuted),
                        ),
                    ],
                  ),
                ),
                if (e.isTopPick) ...[
                  GlassBadge(label: '精选 TOP', color: HaloColors.tealBright),
                  const SizedBox(width: 4),
                ],
                if (e.isProtected) ...[
                  GlassBadge(label: '${e.protectedGroupType} 保护', color: HaloColors.ok),
                  const SizedBox(width: 4),
                ],
                if (e.dupGroupId != null) ...[
                  GlassBadge(
                    label: e.isDupKeeper ? '连拍#${e.dupGroupId} 最佳' : '连拍#${e.dupGroupId} 重复',
                    color: e.isDupKeeper ? HaloColors.ok : HaloColors.warn,
                  ),
                  const SizedBox(width: 4),
                ],
                if (e.hasClosedEye) ...[
                  GlassBadge(label: '闭眼 ${(e.minOpenProb * 100).round()}%', color: HaloColors.danger),
                  const SizedBox(width: 4),
                ],
                if (e.isNef) ...[
                  GlassBadge(label: 'NEF', color: HaloColors.tealBright),
                  const SizedBox(width: 4),
                ],
                GlassBadge(label: label, color: color, dot: e.pick != CullPickState.none),
              ],
            ),
          ),
          if (e.decisionReason.isNotEmpty) ...[
            const SizedBox(height: 6),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(
                color: HaloColors.surfaceSunken,
                borderRadius: BorderRadius.circular(7),
                border: Border.all(color: HaloColors.hairline),
              ),
              child: Text(
                e.decisionReason,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11.5, color: HaloColors.inkSecondary),
              ),
            ),
          ],
          const SizedBox(height: 6),
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(9),
              child: ColoredBox(
                color: HaloColors.wellDark,
                child: e.cachedPreview == null
                    ? Center(
                        child: _loadingPreview
                            ? CircularProgressIndicator(color: HaloColors.tealBright)
                            : Text('无可用预览', style: TextStyle(color: HaloColors.inkMuted)),
                      )
                    : InteractiveViewer(
                        maxScale: 5.0,
                        child: Center(
                          child: Image.memory(
                            e.cachedPreview!,
                            fit: BoxFit.contain,
                            gaplessPlayback: true,
                            errorBuilder: (_, __, ___) => Text('该文件预览流已损坏', style: TextStyle(color: HaloColors.danger, fontSize: 12.5)),
                          ),
                        ),
                      ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildInspector(CullEntry e) {
    final ai = e.ai;
    final exifMap = e.exif?.toDisplayMap() ?? const <String, String>{};
    return Container(
      width: 288,
      decoration: BoxDecoration(
        color: HaloColors.sidebar,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: HaloColors.hairline),
      ),
      child: Column(
        children: [
          // 顶部紧凑 3 分页（总评 / AI 详情 / EXIF），告别长滚
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 10, 10, 6),
            child: Row(
              children: [
                for (final (id, lbl) in const [
                  ('summary', '总评'),
                  ('ai', 'AI 详情'),
                  ('exif', 'EXIF'),
                ])
                  Expanded(
                    child: Padding(
                      padding: EdgeInsets.only(right: id == 'exif' ? 0 : 4),
                      child: GlassCapsule(
                        label: lbl,
                        selected: _inspectorTab == id,
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                        onTap: () => setState(() => _inspectorTab = id),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          Divider(height: 1, color: HaloColors.hairline),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (_inspectorTab == 'summary') ...[
                    // Score Header
                    Row(
                      children: [
                        Text(
                          e.analyzed ? e.finalScore.toStringAsFixed(1) : '--',
                          style: TextStyle(
                            fontFamily: 'JetBrainsMono',
                            fontSize: 26,
                            fontWeight: FontWeight.w700,
                            color: HaloColors.tealBright,
                            height: 1.0,
                          ),
                        ),
                        const SizedBox(width: 8),
                        if (e.analyzed)
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                            decoration: BoxDecoration(
                              color: HaloColors.tealSoftBg,
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(color: HaloColors.teal.withValues(alpha: 0.4)),
                            ),
                            child: Text(
                              '${e.grade} 级',
                              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: HaloColors.tealBright),
                            ),
                          ),
                        const Spacer(),
                        if (ai != null)
                          GlassBadge(label: ai.category, color: HaloColors.inkSecondary),
                      ],
                    ),
                    const SizedBox(height: 10),
                    GridView.count(
                      crossAxisCount: 2,
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      mainAxisSpacing: 6,
                      crossAxisSpacing: 6,
                      childAspectRatio: 2.35,
                      children: [
                        _MetricTile('清晰度', e.analyzed ? '${e.sharpness.round()}' : '--', e.isBlurry ? HaloColors.warn : null),
                        _MetricTile('NIMA 审美', e.nimaMean10 != null ? '${e.nimaMean10!.toStringAsFixed(2)}/10' : '待评', e.nimaScore100 != null && e.nimaScore100! >= 72 ? HaloColors.tealBright : null),
                        _MetricTile(
                          '人脸/睁眼',
                          e.faceCount > 0 ? '${(e.minOpenProb * 100).round()}%' : '无人脸',
                          e.hasClosedEye ? HaloColors.danger : (e.faceCount > 0 ? HaloColors.ok : null),
                        ),
                        _MetricTile(
                          '高光/暗部',
                          e.analyzed ? '${e.highlightClipPct.toStringAsFixed(0)}% / ${e.shadowClipPct.toStringAsFixed(0)}%' : '--',
                          e.isOverexposed || e.isUnderexposed ? HaloColors.warn : null,
                        ),
                      ],
                    ),
                    if (ai != null && ai.review.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      const _InspectorLabel('AI 速评'),
                      const SizedBox(height: 4),
                      Text(ai.review, style: TextStyle(fontSize: 11.5, height: 1.5, color: HaloColors.ink)),
                    ],
                    const SizedBox(height: 12),
                    const _InspectorLabel('下一步暗房接力'),
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        Expanded(
                          child: GlassButton(
                            label: '送往色彩管理',
                            icon: Icons.palette_outlined,
                            compact: true,
                            onPressed: () => widget.state.sendPhotosToFilmDevelop([e.path]),
                          ),
                        ),
                        if (Platform.isWindows) ...[
                          const SizedBox(width: 6),
                          Expanded(
                            child: GlassButton(
                              label: '送往人像暗房',
                              icon: Icons.face_retouching_natural_outlined,
                              compact: true,
                              onPressed: () => widget.state.sendPhotosToPortraitDarkroom([e.path]),
                            ),
                          ),
                        ],
                      ],
                    ),
                    if (ai == null) ...[
                      const SizedBox(height: 10),
                      SizedBox(
                        width: double.infinity,
                        child: GlassButton(
                          label: _scoringSingle ? '精评中…' : 'AI 深度精评此张',
                          icon: Icons.auto_awesome_rounded,
                          primary: true,
                          compact: true,
                          loading: _scoringSingle,
                          onPressed: _scoringSingle ? null : () => _scoreSingleWithAi(e),
                        ),
                      ),
                    ],
                  ] else if (_inspectorTab == 'ai') ...[
                    if (ai != null) ...[
                      const _InspectorLabel('8 维 AI 评分'),
                      const SizedBox(height: 6),
                      for (final d in kCullScoreDims)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 5),
                          child: Row(
                            children: [
                              SizedBox(
                                width: 52,
                                child: Text(d.label, style: TextStyle(fontSize: 11.5, color: HaloColors.inkSecondary)),
                              ),
                              Expanded(
                                child: ClipRRect(
                                  borderRadius: BorderRadius.circular(999),
                                  child: LinearProgressIndicator(
                                    value: ((ai.scores[d.key] ?? 0) / 100.0).clamp(0.0, 1.0),
                                    minHeight: 5,
                                    backgroundColor: HaloColors.hairline,
                                    color: HaloColors.tealBright,
                                  ),
                                ),
                              ),
                              SizedBox(
                                width: 28,
                                child: Text(
                                  '${(ai.scores[d.key] ?? 0).round()}',
                                  textAlign: TextAlign.right,
                                  style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 11, color: HaloColors.ink),
                                ),
                              ),
                            ],
                          ),
                        ),
                      if (ai.lrAdvice.hasContent) ...[
                        Divider(height: 18, color: HaloColors.hairline),
                        _InspectorLabel('修图建议${ai.lrAdvice.style.isNotEmpty ? ' · ${ai.lrAdvice.style}' : ''}'),
                        const SizedBox(height: 6),
                        Container(
                          padding: const EdgeInsets.all(9),
                          decoration: BoxDecoration(
                            color: HaloColors.surfaceSunken,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: HaloColors.hairline),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              for (final p in ai.lrAdvice.nonZeroParams)
                                Padding(
                                  padding: const EdgeInsets.symmetric(vertical: 2),
                                  child: Row(
                                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                    children: [
                                      Text(p.label, style: TextStyle(fontSize: 11.5, color: HaloColors.inkSecondary)),
                                      Text(p.value, style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 11.5, fontWeight: FontWeight.w600, color: HaloColors.tealBright)),
                                    ],
                                  ),
                                ),
                              if (ai.lrAdvice.hsl.isNotEmpty) ...[
                                const SizedBox(height: 4),
                                Text('HSL：${ai.lrAdvice.hsl}', style: TextStyle(fontSize: 11, color: HaloColors.inkMuted, height: 1.4)),
                              ],
                              const SizedBox(height: 8),
                              Row(
                                children: [
                                  Expanded(
                                    child: GlassButton(
                                      label: '复制 LR',
                                      icon: Icons.copy_rounded,
                                      compact: true,
                                      onPressed: () => _copyToClipboard(ai.lrAdvice.copyText, ' LR 参数'),
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Expanded(
                                    child: GlassButton(
                                      label: '模拟相机',
                                      icon: Icons.camera_rounded,
                                      primary: true,
                                      compact: true,
                                      onPressed: () {
                                        final recipe = ai.lrAdvice.toColorRecipe(photoName: e.name);
                                        widget.state.sendRecipeToColorStudio(recipe);
                                      },
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ],
                      if (ai.portrait != null && ai.portrait!.hasContent) ...[
                        Divider(height: 18, color: HaloColors.hairline),
                        const _InspectorLabel('人像专项分析'),
                        const SizedBox(height: 4),
                        _KeyVal('表情', ai.portrait!.expression),
                        _KeyVal('眼神', ai.portrait!.eyes),
                        _KeyVal('姿势', ai.portrait!.pose),
                        _KeyVal('背景', ai.portrait!.background),
                        _KeyVal('肤色', ai.portrait!.skin),
                      ],
                      if (ai.publish.hasContent) ...[
                        Divider(height: 18, color: HaloColors.hairline),
                        _InspectorLabel('发布建议${ai.publish.bestPlatform.isNotEmpty ? ' · ${ai.publish.bestPlatform}' : ''}'),
                        const SizedBox(height: 4),
                        if (ai.publish.title.isNotEmpty)
                          Text(ai.publish.title, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                        if (ai.publish.description.isNotEmpty) ...[
                          const SizedBox(height: 3),
                          Text(ai.publish.description, style: TextStyle(fontSize: 11.5, color: HaloColors.inkSecondary, height: 1.45)),
                        ],
                        if (ai.publish.tags.isNotEmpty) ...[
                          const SizedBox(height: 4),
                          Text(ai.publish.tags.map((t) => '#$t').join(' '), style: TextStyle(fontSize: 11, color: HaloColors.tealBright)),
                        ],
                        const SizedBox(height: 6),
                        GlassButton(
                          label: '复制发布文案',
                          icon: Icons.copy_all_rounded,
                          compact: true,
                          onPressed: () => _copyToClipboard(ai.publish.copyText, '发布文案'),
                        ),
                      ],
                    ] else ...[
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: HaloColors.surfaceSunken,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: HaloColors.hairline),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '尚未运行 AI 深度评片。点击下方按钮单独精评当前照片，解锁 8 维评分、LR 建议与发布文案。',
                              style: TextStyle(fontSize: 11.5, color: HaloColors.inkMuted, height: 1.45),
                            ),
                            const SizedBox(height: 8),
                            SizedBox(
                              width: double.infinity,
                              child: GlassButton(
                                label: _scoringSingle ? '精评中…' : 'AI 精评此张',
                                icon: Icons.auto_awesome_rounded,
                                primary: true,
                                compact: true,
                                loading: _scoringSingle,
                                onPressed: _scoringSingle ? null : () => _scoreSingleWithAi(e),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ] else ...[
                    if (exifMap.isEmpty)
                      Text('该照片未检出 EXIF 参数', style: TextStyle(fontSize: 11.5, color: HaloColors.inkMuted))
                    else ...[
                      const _InspectorLabel('EXIF 与对焦信息'),
                      const SizedBox(height: 4),
                      for (final entry in exifMap.entries) _KeyVal(entry.key, entry.value),
                    ],
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final list = _visibleList;
    final safeIdx = list.isEmpty ? 0 : _index.clamp(0, list.length - 1);
    final cur = list.isEmpty ? null : list[safeIdx];
    final next = (_compareMode && safeIdx + 1 < list.length) ? list[safeIdx + 1] : null;
    final rejCount = _entries.where((e) => e.pick == CullPickState.reject).length;
    final eye = widget.state.onnxEye;
    final eyeReady = eye?.eyeReady == true;
    final nimaReady = eye?.aestheticReady == true;
    final groupCounts = _groupCounts;

    return KeyboardListener(
      focusNode: _focus,
      autofocus: true,
      onKeyEvent: _onKey,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text('暗房筛图', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: HaloColors.ink)),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    _status,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11.5, color: HaloColors.inkSecondary),
                  ),
                ),
                const SizedBox(width: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    GlassButton(label: '打开目录', icon: Icons.folder_open_rounded, compact: true, onPressed: _openFolder),
                    GlassButton(
                      label: _analyzing ? '停止' : '开始智能选片',
                      icon: _analyzing ? Icons.stop_rounded : Icons.auto_awesome_rounded,
                      primary: !_analyzing,
                      danger: _analyzing,
                      compact: true,
                      onPressed: _entries.isEmpty
                          ? null
                          : (_analyzing
                              ? () => setState(() => _cancelAnalyze = true)
                              : _runFullPipeline),
                    ),
                    GlassButton(
                      label: '色彩管理',
                      icon: Icons.palette_outlined,
                      compact: true,
                      onPressed: _entries.isEmpty
                          ? null
                          : () {
                              final picked = _entries
                                  .where((e) => e.pick == CullPickState.pick)
                                  .map((e) => e.path)
                                  .toList();
                              final targets = picked.isNotEmpty
                                  ? picked
                                  : list.map((e) => e.path).toList();
                              widget.state.sendPhotosToFilmDevelop(targets);
                            },
                    ),
                    if (Platform.isWindows)
                      GlassButton(
                        label: '人像暗房',
                        icon: Icons.face_retouching_natural_outlined,
                        compact: true,
                        onPressed: _entries.isEmpty
                            ? null
                            : () {
                                final picked = _entries
                                    .where((e) => e.pick == CullPickState.pick)
                                    .map((e) => e.path)
                                    .toList();
                                final targets = picked.isNotEmpty
                                    ? picked
                                    : list.map((e) => e.path).toList();
                                widget.state.sendPhotosToPortraitDarkroom(targets);
                              },
                      ),
                    GlassCapsule(
                      label: _showInspector ? '收起详评' : '展开详评',
                      icon: Icons.info_outline_rounded,
                      selected: _showInspector,
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      onTap: () => setState(() => _showInspector = !_showInspector),
                    ),
                    PopupMenuButton<String>(
                      tooltip: '报告 / 归档 / 更多操作',
                      color: HaloColors.popupBg,
                      onSelected: (v) {
                        if (v == 'html') {
                          _exportHtmlReport();
                        } else if (v == 'archive') {
                          _exportArchive();
                        } else if (v == 'compare' && list.length >= 2) {
                          setState(() => _compareMode = !_compareMode);
                        } else if (v == 'xmp') {
                          _exportXmp();
                        } else if (v == 'clean') {
                          _deleteAllRejected();
                        } else if (v == 'clear') {
                          _clearFlags();
                        }
                      },
                      itemBuilder: (_) => [
                        PopupMenuItem(
                          value: 'html',
                          enabled: _entries.isNotEmpty,
                          child: const Text('导出交互式 HTML 报告', style: TextStyle(fontSize: 12.5)),
                        ),
                        PopupMenuItem(
                          value: 'archive',
                          enabled: _entries.isNotEmpty,
                          child: const Text('一键归档导出精选照片', style: TextStyle(fontSize: 12.5)),
                        ),
                        PopupMenuItem(
                          value: 'compare',
                          enabled: list.length >= 2,
                          child: Text(_compareMode ? '切回单图预览 (C)' : '双图并排对比 (C)', style: const TextStyle(fontSize: 12.5)),
                        ),
                        PopupMenuItem(
                          value: 'xmp',
                          enabled: _entries.isNotEmpty,
                          child: const Text('导出 Adobe .xmp 标记', style: TextStyle(fontSize: 12.5)),
                        ),
                        PopupMenuItem(
                          value: 'clean',
                          enabled: rejCount > 0,
                          child: Text('清理已淘汰到回收站 ($rejCount)', style: TextStyle(fontSize: 12.5, color: HaloColors.danger)),
                        ),
                        PopupMenuItem(
                          value: 'clear',
                          enabled: _entries.isNotEmpty,
                          child: const Text('清除自动分组标记', style: TextStyle(fontSize: 12.5)),
                        ),
                      ],
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6.5),
                        decoration: BoxDecoration(
                          color: HaloColors.surface,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: HaloColors.hairlineStrong),
                        ),
                        child: Icon(Icons.more_horiz_rounded, size: 16, color: HaloColors.inkSecondary),
                      ),
                    ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 8),
            _buildQuickParamsBar(),
            if (_analyzing) _buildPipelineBar(),
            Expanded(
              child: _entries.isEmpty
                  ? _buildEmptyGuide(eyeReady, nimaReady)
                  : Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _buildFilmstrip(list, safeIdx, groupCounts),
                        const SizedBox(width: 10),
                        Expanded(
                          child: cur == null
                              ? LiquidGlassPanel(
                                  radius: 12,
                                  interactive: false,
                                  child: Center(
                                    child: Text('当前筛选条件下没有照片，请切回「全部」', style: TextStyle(color: HaloColors.inkSecondary)),
                                  ),
                                )
                              : Row(
                                  children: [
                                    Expanded(child: _previewPane(cur)),
                                    if (next != null) ...[
                                      const SizedBox(width: 10),
                                      Expanded(child: _previewPane(next)),
                                    ],
                                  ],
                                ),
                        ),
                        if (_showInspector && cur != null) ...[
                          const SizedBox(width: 10),
                          _buildInspector(cur),
                        ],
                      ],
                    ),
            ),
            if (cur != null) ...[
              const SizedBox(height: 10),
              Center(
                child: LiquidGlassPanel(
                  radius: 999,
                  blur: 24,
                  frosted: true,
                  highlight: true,
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        onPressed: () => _go(safeIdx - 1),
                        icon: const Icon(Icons.chevron_left_rounded, size: 19),
                      ),
                      Text(
                        '${safeIdx + 1} / ${list.length}',
                        style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 12, fontWeight: FontWeight.w600),
                      ),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        onPressed: () => _go(safeIdx + 1),
                        icon: const Icon(Icons.chevron_right_rounded, size: 19),
                      ),
                      Container(width: 1, height: 18, margin: EdgeInsets.symmetric(horizontal: 8), color: HaloColors.hairlineStrong),
                      for (var star = 1; star <= 5; star++)
                        SpringPress(
                          onTap: () => setState(() => cur.rating = star),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 2.5),
                            child: Icon(
                              star <= cur.rating ? Icons.star_rounded : Icons.star_outline_rounded,
                              color: star <= cur.rating ? HaloColors.tealBright : HaloColors.inkMuted,
                              size: 18,
                            ),
                          ),
                        ),
                      Container(width: 1, height: 18, margin: EdgeInsets.symmetric(horizontal: 8), color: HaloColors.hairlineStrong),
                      GlassCapsule(
                        label: '保留 P',
                        accent: HaloColors.ok,
                        selected: cur.pick == CullPickState.pick,
                        onTap: () => setState(() => cur.pick = CullPickState.pick),
                      ),
                      const SizedBox(width: 5),
                      GlassCapsule(
                        label: '待定 M',
                        accent: HaloColors.warn,
                        selected: cur.pick == CullPickState.maybe,
                        onTap: () => setState(() => cur.pick = CullPickState.maybe),
                      ),
                      const SizedBox(width: 5),
                      GlassCapsule(
                        label: '淘汰 X',
                        accent: HaloColors.danger,
                        selected: cur.pick == CullPickState.reject,
                        onTap: () => setState(() => cur.pick = CullPickState.reject),
                      ),
                      const SizedBox(width: 5),
                      GlassCapsule(
                        label: '取消 U',
                        selected: cur.pick == CullPickState.none,
                        onTap: () => setState(() => cur.pick = CullPickState.none),
                      ),
                      Container(width: 1, height: 18, margin: EdgeInsets.symmetric(horizontal: 8), color: HaloColors.hairlineStrong),
                      GlassButton(
                        label: _permanentDelete ? '永久删除 Del' : '回收站 Del',
                        icon: _permanentDelete ? Icons.delete_forever_rounded : Icons.delete_outline_rounded,
                        danger: true,
                        compact: true,
                        onPressed: _deleteCurrent,
                      ),
                      const SizedBox(width: 8),
                      InkWell(
                        borderRadius: BorderRadius.circular(6),
                        onTap: () => setState(() => _permanentDelete = !_permanentDelete),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                _permanentDelete ? Icons.check_box_rounded : Icons.check_box_outline_blank_rounded,
                                size: 15,
                                color: _permanentDelete ? HaloColors.danger : HaloColors.inkMuted,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                '彻底删除',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: _permanentDelete ? FontWeight.w600 : FontWeight.w400,
                                  color: _permanentDelete ? HaloColors.danger : HaloColors.inkMuted,
                                ),
                              ),
                            ],
                          ),
                        ),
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

class _GuideStep extends StatelessWidget {
  const _GuideStep({required this.num, required this.title, required this.desc});
  final String num;
  final String title;
  final String desc;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: HaloColors.surfaceSunken,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: HaloColors.hairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(num, style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 11, fontWeight: FontWeight.w700, color: HaloColors.tealBright)),
          const SizedBox(height: 6),
          Text(title, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
          const SizedBox(height: 4),
          Text(desc, style: TextStyle(fontSize: 11.5, color: HaloColors.inkMuted, height: 1.45)),
        ],
      ),
    );
  }
}

class _MiniFilterChip extends StatelessWidget {
  const _MiniFilterChip(this.label, this.count, this.selected, this.accent, this.onTap);
  final String label;
  final int count;
  final bool selected;
  final Color? accent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = accent ?? HaloColors.tealBright;
    return InkWell(
      borderRadius: BorderRadius.circular(6),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 6.5, vertical: 3),
        decoration: BoxDecoration(
          color: selected ? c.withValues(alpha: 0.16) : HaloColors.surfaceSunken,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: selected ? c.withValues(alpha: 0.55) : HaloColors.hairline),
        ),
        child: Text(
          '$label $count',
          style: TextStyle(
            fontSize: 10.5,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
            color: selected ? c : HaloColors.inkSecondary,
          ),
        ),
      ),
    );
  }
}

class _MetricTile extends StatelessWidget {
  const _MetricTile(this.label, this.value, this.accent);
  final String label;
  final String value;
  final Color? accent;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
      decoration: BoxDecoration(
        color: HaloColors.surfaceSunken,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: HaloColors.hairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(label, style: TextStyle(fontSize: 10, color: HaloColors.inkMuted)),
          const SizedBox(height: 1),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontFamily: 'JetBrainsMono',
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: accent ?? HaloColors.ink,
            ),
          ),
        ],
      ),
    );
  }
}

class _InspectorLabel extends StatelessWidget {
  const _InspectorLabel(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, letterSpacing: 0.4, color: HaloColors.tealBright),
    );
  }
}

class _KeyVal extends StatelessWidget {
  const _KeyVal(this.k, this.v);
  final String k;
  final String v;

  @override
  Widget build(BuildContext context) {
    if (v.trim().isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2.5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 58, child: Text(k, style: TextStyle(fontSize: 11, color: HaloColors.inkMuted))),
          Expanded(child: Text(v, style: TextStyle(fontSize: 11, color: HaloColors.inkSecondary, height: 1.35))),
        ],
      ),
    );
  }
}
