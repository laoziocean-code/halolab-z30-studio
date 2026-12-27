import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'cull_models.dart';
import 'native_core.dart';

/// Generates a single-file, zero-dependency, interactive HTML photography report
/// styled strictly in HaloLab Z30 Studio's Linear / Raycast precision neutral-dark aesthetic.
class CullHtmlReportGenerator {
  static Future<String> exportReport({
    required String outputPath,
    required List<CullEntry> entries,
    required CullRunConfig config,
    required CullGroupingSummary summary,
    required Duration elapsed,
    required int totalTokens,
  }) async {
    final now = DateTime.now();
    String pad2(int n) => n.toString().padLeft(2, '0');
    final analysisTime =
        '${now.year}-${pad2(now.month)}-${pad2(now.day)} ${pad2(now.hour)}:${pad2(now.minute)}';

    // Encode compact thumbnails for cards (skip only non-essential waste rows to keep HTML snappy).
    final thumbCache = <String, String>{};
    Future<String> getThumb(CullEntry e, {int maxW = 560}) async {
      final hit = thumbCache[e.path];
      if (hit != null) return hit;
      Uint8List? src = e.cachedPreview ?? e.thumbBytes;
      if (src == null) {
        try {
          final raw = await File(e.path).readAsBytes();
          if (e.isNef) {
            final core = Z30NativeCore.tryLoad();
            src = core?.extractNefJpeg(raw);
          } else {
            src = raw;
          }
        } catch (_) {}
      }
      if (src == null) return '';
      try {
        final probe = await ui.instantiateImageCodec(src);
        final first = await probe.getNextFrame();
        final w = first.image.width;
        final h = first.image.height;
        first.image.dispose();
        final targetW = w > maxW ? maxW : w;
        final codec = await ui.instantiateImageCodec(
          src,
          targetWidth: targetW,
          targetHeight: (h * targetW / w).round().clamp(1, maxW * 2),
        );
        final frame = await codec.getNextFrame();
        final bd = await frame.image.toByteData(format: ui.ImageByteFormat.png);
        frame.image.dispose();
        if (bd == null) return '';
        final url = 'data:image/png;base64,${base64Encode(bd.buffer.asUint8List())}';
        thumbCache[e.path] = url;
        return url;
      } catch (_) {
        return '';
      }
    }

    final ranked = entries.where((e) => e.pick != CullPickState.reject && !e.isDupRejected).toList()
      ..sort((a, b) => b.finalScore.compareTo(a.finalScore));
    final topPicks = ranked.where((e) => e.isTopPick).toList();
    final goodOnes = ranked.where((e) => !e.isTopPick && e.finalScore >= 75).toList();
    final normalOnes = ranked.where((e) => !e.isTopPick && e.finalScore < 75).toList();
    final rejected = entries.where((e) => e.pick == CullPickState.reject || e.isDupRejected).toList();

    // Build dup/burst groups for visual compare drawer
    final groupMap = <int, List<CullEntry>>{};
    for (final e in entries) {
      if (e.dupGroupId != null) {
        groupMap.putIfAbsent(e.dupGroupId!, () => []).add(e);
      }
    }
    final dedupGroups = groupMap.values.where((g) => g.length > 1).toList()
      ..sort((a, b) => b.length.compareTo(a.length));

    final aiCount = entries.where((e) => e.ai != null).length;
    final avgScore = ranked.isEmpty
        ? 0.0
        : ranked.map((e) => e.finalScore).reduce((a, b) => a + b) / ranked.length;
    final savedSec = entries.length * 25;
    final savedLabel = savedSec >= 3600
        ? '${(savedSec / 3600).toStringAsFixed(1)} 小时'
        : '${(savedSec / 60).round()} 分钟';
    final durLabel = elapsed.inSeconds >= 60
        ? '${elapsed.inMinutes}m ${elapsed.inSeconds % 60}s'
        : '${elapsed.inSeconds}s';

    // Serialize cards payload into embedded JSON (keeps HTML cleanly structured & fast to filter/sort)
    Future<Map<String, dynamic>> cardJson(CullEntry e, String tier) async {
      final thumb = await getThumb(e, maxW: tier == 't1' ? 680 : 480);
      final ai = e.ai;
      return {
        'name': e.name,
        'tier': tier,
        'score': double.parse(e.finalScore.toStringAsFixed(1)),
        'grade': e.grade,
        'pick': e.pick.name,
        'category': ai?.category ?? (e.faceCount > 0 ? '人像' : '未分类'),
        'reason': e.decisionReason,
        'review': ai?.review ?? '',
        'nima': e.nimaMean10 != null ? double.parse(e.nimaMean10!.toStringAsFixed(2)) : null,
        'sharp': e.sharpness.round(),
        'face': e.faceCount,
        'eyePct': e.minOpenProb >= 0 ? (e.minOpenProb * 100).round() : null,
        'closedEye': e.hasClosedEye,
        'raw': e.isRaw,
        'af': e.exif?.hasAfPoint == true,
        'prot': e.protectedGroupType,
        'dupGroup': e.dupGroupId,
        'isKeeper': e.isDupKeeper,
        'thumb': thumb,
        'exif': e.exif?.toDisplayMap() ?? {},
        'exifShort': e.exif?.compactLine ?? '',
        'scores': ai?.scores ?? {},
        'lr': ai != null && ai.lrAdvice.hasContent
            ? {
                'style': ai.lrAdvice.style,
                'params': [for (final p in ai.lrAdvice.nonZeroParams) {'k': p.label, 'v': p.value}],
                'hsl': ai.lrAdvice.hsl,
                'note': ai.lrAdvice.explanation,
                'copy': ai.lrAdvice.copyText,
              }
            : null,
        'publish': ai != null && ai.publish.hasContent
            ? {
                'platform': ai.publish.bestPlatform,
                'title': ai.publish.title,
                'desc': ai.publish.description,
                'tags': ai.publish.tags,
                'copy': ai.publish.copyText,
              }
            : null,
        'portrait': ai?.portrait != null && ai!.portrait!.hasContent
            ? {
                '表情': ai.portrait!.expression,
                '眼神': ai.portrait!.eyes,
                '姿势': ai.portrait!.pose,
                '背景': ai.portrait!.background,
                '肤色': ai.portrait!.skin,
              }
            : null,
      };
    }

    final cards = <Map<String, dynamic>>[];
    for (final e in topPicks) {
      cards.add(await cardJson(e, 't1'));
    }
    for (final e in goodOnes) {
      cards.add(await cardJson(e, 't2'));
    }
    for (final e in normalOnes) {
      cards.add(await cardJson(e, 't3'));
    }

    final groupsJson = <Map<String, dynamic>>[];
    for (final g in dedupGroups) {
      g.sort((a, b) => (b.isDupKeeper ? 1 : 0).compareTo(a.isDupKeeper ? 1 : 0));
      final items = <Map<String, dynamic>>[];
      for (final e in g) {
        items.add({
          'name': e.name,
          'keeper': e.isDupKeeper,
          'exact': e.isExactDup,
          'score': double.parse(e.finalScore.toStringAsFixed(1)),
          'sharp': e.sharpness.round(),
          'thumb': await getThumb(e, maxW: 320),
          'reason': e.isDupKeeper ? '领头最佳帧' : (e.rejectReason.isNotEmpty ? e.rejectReason : '相似淘汰'),
        });
      }
      groupsJson.add({
        'id': g.first.dupGroupId,
        'count': g.length,
        'items': items,
      });
    }

    final rejectedJson = [
      for (final r in rejected)
        {
          'name': r.name,
          'reason': r.rejectReason.isNotEmpty ? r.rejectReason : (r.decisionReason.isNotEmpty ? r.decisionReason : '已标记淘汰'),
          'isDup': r.isDupRejected,
          'dupOf': r.dupOfName ?? '',
        },
    ];

    final payload = {
      'meta': {
        'time': analysisTime,
        'total': entries.length,
        'aiCount': aiCount,
        'topCount': topPicks.length,
        'goodCount': goodOnes.length,
        'normalCount': normalOnes.length,
        'rejectedCount': rejected.length,
        'dupGroups': dedupGroups.length,
        'dupRejected': summary.dupRejectedCount,
        'protectedGroups': summary.protectedGroupCount,
        'avgScore': double.parse(avgScore.toStringAsFixed(1)),
        'dedupLevel': config.dedupLevel.label,
        'strictness': config.strictness.label,
        'genre': config.genre.label,
        'duration': durLabel,
        'tokens': totalTokens,
        'saved': savedLabel,
      },
      'cards': cards,
      'groups': groupsJson,
      'rejected': rejectedJson,
    };

    // Safely escape `</` inside JSON to prevent breaking the `<script>` tag.
    final safeJson = jsonEncode(payload).replaceAll('</', '<\\/');
    final html = _htmlShell.replaceAll('__REPORT_DATA__', safeJson);
    final outFile = File(outputPath);
    await outFile.parent.create(recursive: true);
    await outFile.writeAsString(html, encoding: utf8);
    return outFile.path;
  }

  /// Helper for quick 8-dim score preview SVG in Dart or tests.
  static String radarSvgPlaceholder(Map<String, double> scores) {
    final pts = <String>[];
    for (var i = 0; i < 8; i++) {
      final a = -math.pi / 2 + i * (math.pi / 4);
      final r = ((scores[kCullScoreDims[i].key] ?? 0) / 100.0).clamp(0.08, 1.0) * 40;
      pts.add('${(50 + math.cos(a) * r).toStringAsFixed(1)},${(50 + math.sin(a) * r).toStringAsFixed(1)}');
    }
    return '<polygon points="${pts.join(' ')}" />';
  }
}

const String _htmlShell = r'''<!DOCTYPE html>
<html lang="zh-CN" data-theme="dark">
<head>
<meta charset="utf-8" />
<meta name="viewport" content="width=device-width, initial-scale=1" />
<title>HaloLab Z30 Studio · 智能选片报告</title>
<style>
  :root, [data-theme="dark"] {
    --canvas: #0F1012;
    --sidebar: #141518;
    --surface: #17181C;
    --surface-hover: #1E2025;
    --sunken: #0C0D0F;
    --hairline: #23252B;
    --hairline-strong: #31343C;
    --ink: #F2F4F7;
    --ink-2: #9EA5B1;
    --ink-3: #727885;
    --accent: #3CD8CC;
    --accent-dim: rgba(60, 216, 204, 0.14);
    --accent-deep: #23BFB3;
    --ok: #34D399;
    --ok-bg: rgba(52, 211, 153, 0.14);
    --warn: #F0B44C;
    --warn-bg: rgba(240, 180, 76, 0.14);
    --danger: #EC6B77;
    --danger-bg: rgba(236, 107, 119, 0.14);
    --shadow: 0 12px 32px rgba(0, 0, 0, 0.36);
  }
  [data-theme="light"] {
    --canvas: #F5F6F8;
    --sidebar: #FFFFFF;
    --surface: #FFFFFF;
    --surface-hover: #F0F2F5;
    --sunken: #F2F4F7;
    --hairline: #E2E5EB;
    --hairline-strong: #CBD1DC;
    --ink: #111318;
    --ink-2: #4B5262;
    --ink-3: #7A8294;
    --accent: #0D9488;
    --accent-dim: rgba(13, 148, 136, 0.10);
    --accent-deep: #0F766E;
    --ok: #059669;
    --ok-bg: rgba(5, 150, 105, 0.10);
    --warn: #B45309;
    --warn-bg: rgba(180, 83, 9, 0.10);
    --danger: #BE123C;
    --danger-bg: rgba(190, 18, 60, 0.10);
    --shadow: 0 6px 20px rgba(17, 19, 24, 0.06);
  }
  * { box-sizing: border-box; }
  html, body { margin: 0; padding: 0; background: var(--canvas); color: var(--ink);
    font-family: "Inter", "MiSans", "Microsoft YaHei UI", system-ui, sans-serif;
    -webkit-font-smoothing: antialiased; }
  .mono { font-family: "JetBrains Mono", "Cascadia Mono", ui-monospace, monospace; font-variant-numeric: tabular-nums; }
  .wrap { max-width: 1360px; margin: 0 auto; padding: 0 28px 64px; }

  /* Header */
  header { border-bottom: 1px solid var(--hairline); background: var(--sidebar);
    padding: 36px 28px 28px; }
  .head-inner { max-width: 1360px; margin: 0 auto; }
  .head-top { display: flex; justify-content: space-between; align-items: flex-start; gap: 16px; flex-wrap: wrap; }
  .eyebrow { font-size: 11px; letter-spacing: 0.16em; color: var(--accent); text-transform: uppercase; font-weight: 600; }
  h1 { margin: 8px 0 6px; font-size: 28px; letter-spacing: -0.02em; font-weight: 700; }
  .subtitle { color: var(--ink-2); font-size: 13px; margin: 0; }
  .head-actions { display: flex; gap: 8px; flex-wrap: wrap; }
  .btn { background: var(--surface); color: var(--ink); border: 1px solid var(--hairline-strong);
    border-radius: 8px; padding: 7px 12px; font-size: 12.5px; cursor: pointer; font-family: inherit;
    transition: background .12s, border-color .12s; }
  .btn:hover { background: var(--surface-hover); border-color: var(--accent); }
  .btn.primary { background: var(--accent-dim); color: var(--accent); border-color: var(--accent); font-weight: 600; }

  /* KPI Grid */
  .kpi-grid { display: grid; grid-template-columns: repeat(auto-fit, minmax(128px, 1fr));
    gap: 10px; margin-top: 22px; }
  .kpi { background: var(--surface); border: 1px solid var(--hairline); border-radius: 10px; padding: 12px 14px; }
  .kpi .val { font-size: 22px; font-weight: 700; color: var(--ink); line-height: 1.2; }
  .kpi .val.accent { color: var(--accent); }
  .kpi .val.ok { color: var(--ok); }
  .kpi .val.warn { color: var(--warn); }
  .kpi .val.danger { color: var(--danger); }
  .kpi .lbl { font-size: 11.5px; color: var(--ink-3); margin-top: 4px; }

  /* Sticky filter toolbar */
  .toolbar { position: sticky; top: 0; z-index: 20; background: var(--canvas);
    border-bottom: 1px solid var(--hairline); padding: 12px 0; margin-top: 18px;
    display: flex; gap: 10px; flex-wrap: wrap; align-items: center; }
  .search { flex: 1; min-width: 180px; max-width: 280px; background: var(--sunken);
    color: var(--ink); border: 1px solid var(--hairline); border-radius: 8px;
    padding: 7px 11px; font-size: 12.5px; outline: none; font-family: inherit; }
  .search:focus { border-color: var(--accent); }
  select { background: var(--sunken); color: var(--ink); border: 1px solid var(--hairline);
    border-radius: 8px; padding: 7px 10px; font-size: 12.5px; outline: none; font-family: inherit; cursor: pointer; }
  .pills { display: flex; gap: 6px; flex-wrap: wrap; }
  .pill { font-size: 12px; padding: 5px 11px; border-radius: 999px; border: 1px solid var(--hairline);
    background: var(--surface); color: var(--ink-2); cursor: pointer; transition: all .12s; }
  .pill:hover { border-color: var(--hairline-strong); color: var(--ink); }
  .pill.active { background: var(--accent-dim); border-color: var(--accent); color: var(--accent); font-weight: 600; }

  /* Section */
  .section { margin-top: 30px; }
  .section-head { display: flex; align-items: center; justify-content: space-between; margin-bottom: 14px; gap: 10px; }
  .section-head h2 { margin: 0; font-size: 16px; font-weight: 600; display: flex; align-items: center; gap: 8px; }
  .section-head .cnt { font-size: 12px; color: var(--ink-3); font-weight: 500; }

  /* Cards */
  .grid { display: grid; grid-template-columns: repeat(auto-fill, minmax(350px, 1fr)); gap: 16px; }
  .card { background: var(--surface); border: 1px solid var(--hairline); border-radius: 12px;
    overflow: hidden; display: flex; flex-direction: column; transition: border-color .15s, transform .15s; }
  .card:hover { border-color: var(--hairline-strong); transform: translateY(-1px); }
  .card.t1 { border-color: rgba(60, 216, 204, 0.35); }
  .thumb-wrap { position: relative; aspect-ratio: 4/3; background: var(--sunken); cursor: zoom-in; overflow: hidden; }
  .thumb-wrap img { width: 100%; height: 100%; object-fit: cover; display: block; }
  .thumb-badges { position: absolute; top: 10px; left: 10px; right: 10px; display: flex; justify-content: space-between; align-items: flex-start; gap: 6px; pointer-events: none; }
  .badge { font-size: 11px; padding: 2px 8px; border-radius: 999px; font-weight: 600;
    background: rgba(15, 16, 18, 0.78); color: #F2F4F7; border: 1px solid rgba(255,255,255,0.14); backdrop-filter: blur(8px); }
  .badge.t1 { background: rgba(35, 191, 179, 0.90); color: #051817; border-color: transparent; }
  .badge.t2 { background: rgba(52, 211, 153, 0.85); color: #052016; border-color: transparent; }
  .badge.prot { background: rgba(240, 180, 76, 0.90); color: #1F1606; border-color: transparent; }
  .card-body { padding: 14px 16px 16px; flex: 1; display: flex; flex-direction: column; gap: 10px; }
  .card-head { display: flex; justify-content: space-between; align-items: baseline; gap: 10px; }
  .score-box { display: flex; align-items: baseline; gap: 6px; }
  .score-num { font-size: 22px; font-weight: 700; color: var(--accent); }
  .grade-tag { font-size: 11px; padding: 1px 7px; border-radius: 6px; font-weight: 700;
    background: var(--accent-dim); color: var(--accent); }
  .fname { font-size: 12.5px; color: var(--ink-2); word-break: break-all; margin: 0; font-weight: 500; }
  .reason { font-size: 12px; color: var(--ink); background: var(--sunken); border: 1px solid var(--hairline);
    border-radius: 8px; padding: 6px 10px; line-height: 1.45; }
  .chips { display: flex; flex-wrap: wrap; gap: 5px; }
  .chip { font-size: 11px; color: var(--ink-2); background: var(--sunken);
    border: 1px solid var(--hairline); border-radius: 6px; padding: 2px 7px; }
  .chip.ok { color: var(--ok); background: var(--ok-bg); border-color: transparent; }
  .chip.warn { color: var(--warn); background: var(--warn-bg); border-color: transparent; }
  .chip.danger { color: var(--danger); background: var(--danger-bg); border-color: transparent; }

  /* 8-dim radar + bars */
  .dim-panel { display: grid; grid-template-columns: 112px 1fr; gap: 12px; align-items: center;
    background: var(--sunken); border: 1px solid var(--hairline); border-radius: 10px; padding: 10px; }
  .bars { display: flex; flex-direction: column; gap: 4px; }
  .bar-row { display: grid; grid-template-columns: 44px 1fr 24px; align-items: center; gap: 6px; font-size: 11px; }
  .bar-row .k { color: var(--ink-3); }
  .bar-track { height: 5px; background: var(--hairline); border-radius: 999px; overflow: hidden; }
  .bar-fill { height: 100%; background: var(--accent); border-radius: 999px; }
  .bar-row .v { color: var(--ink-2); text-align: right; }

  .block-lbl { font-size: 11px; color: var(--accent); letter-spacing: 0.06em; font-weight: 600; margin-bottom: 4px; }
  .review-txt { font-size: 12.5px; color: var(--ink); line-height: 1.65; margin: 0; white-space: pre-wrap; }
  .sub-box { background: var(--sunken); border: 1px solid var(--hairline); border-radius: 9px; padding: 10px 12px; }
  .lr-row { display: flex; justify-content: space-between; font-size: 12px; padding: 3px 0; border-bottom: 1px dashed var(--hairline); }
  .lr-row:last-of-type { border-bottom: none; }
  .lr-row .k { color: var(--ink-3); }
  .lr-row .v { color: var(--accent); font-weight: 600; }
  .mini-copy { margin-top: 8px; background: var(--surface); color: var(--ink); border: 1px solid var(--hairline-strong);
    border-radius: 7px; padding: 4px 10px; font-size: 11.5px; cursor: pointer; font-family: inherit; }
  .mini-copy:hover { border-color: var(--accent); color: var(--accent); }
  .note { font-size: 11.5px; color: var(--ink-3); line-height: 1.5; margin-top: 6px; }
  .portrait-grid { display: grid; grid-template-columns: 1fr 1fr; gap: 6px; font-size: 11.5px; color: var(--ink-2); }
  .portrait-grid b { color: var(--ink); }

  /* Dedup groups */
  .grp { background: var(--surface); border: 1px solid var(--hairline); border-radius: 10px; margin-bottom: 10px; overflow: hidden; }
  .grp summary { cursor: pointer; padding: 11px 14px; font-size: 13px; display: flex; justify-content: space-between; align-items: center; list-style: none; }
  .grp summary::-webkit-details-marker { display: none; }
  .grp summary:hover { background: var(--surface-hover); }
  .grp-strip { display: grid; grid-template-columns: repeat(auto-fill, minmax(150px, 1fr)); gap: 10px; padding: 12px 14px; border-top: 1px solid var(--hairline); background: var(--sunken); }
  .grp-item { border: 1px solid var(--hairline); border-radius: 8px; overflow: hidden; background: var(--surface); }
  .grp-item.keeper { border-color: var(--ok); }
  .grp-item img { width: 100%; aspect-ratio: 4/3; object-fit: cover; display: block; cursor: zoom-in; }
  .grp-item .meta { padding: 6px 8px; font-size: 11px; color: var(--ink-2); }
  .grp-item .meta b { display: block; color: var(--ink); white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }

  /* Reject table */
  table { width: 100%; border-collapse: collapse; background: var(--surface); border: 1px solid var(--hairline); border-radius: 10px; overflow: hidden; }
  th, td { text-align: left; padding: 9px 14px; font-size: 12.5px; border-bottom: 1px solid var(--hairline); }
  th { color: var(--ink-3); font-weight: 600; background: var(--sunken); font-size: 11.5px; }
  tr:last-child td { border-bottom: none; }

  /* Lightbox */
  .lb { position: fixed; inset: 0; background: rgba(6, 7, 9, 0.92); backdrop-filter: blur(12px);
    display: none; align-items: center; justify-content: center; flex-direction: column; z-index: 100; padding: 24px; }
  .lb.open { display: flex; }
  .lb img { max-width: 92vw; max-height: 80vh; border-radius: 10px; box-shadow: var(--shadow); }
  .lb-cap { margin-top: 12px; color: #E2E5EB; font-size: 13px; text-align: center; }
  .lb-close { position: fixed; top: 18px; right: 22px; background: rgba(255,255,255,0.1); color: #fff;
    border: 1px solid rgba(255,255,255,0.2); border-radius: 999px; width: 38px; height: 38px; font-size: 18px; cursor: pointer; }
  .empty { text-align: center; color: var(--ink-3); padding: 36px; border: 1px dashed var(--hairline); border-radius: 12px; font-size: 13px; }
  footer { margin-top: 48px; padding-top: 20px; border-top: 1px solid var(--hairline); text-align: center; color: var(--ink-3); font-size: 12px; }
  @media print {
    .toolbar, .head-actions, .mini-copy, .lb { display: none !important; }
    .card { break-inside: avoid; }
  }
</style>
</head>
<body>
<header>
  <div class="head-inner">
    <div class="head-top">
      <div>
        <div class="eyebrow">HALOLAB Z30 STUDIO · SMART CULL REPORT</div>
        <h1>暗房智能选片报告</h1>
        <p class="subtitle" id="meta-line"></p>
      </div>
      <div class="head-actions">
        <button class="btn" id="theme-btn" type="button" onclick="toggleTheme()">切换浅色打印版</button>
        <button class="btn primary" type="button" onclick="window.print()">打印 / 存为 PDF</button>
      </div>
    </div>
    <div class="kpi-grid" id="kpi-grid"></div>
  </div>
</header>

<main class="wrap">
  <div class="toolbar">
    <input class="search" id="search-input" type="search" placeholder="搜索文件名 / 点评 / 分类 / 理由…" oninput="renderCards()" />
    <div class="pills" id="tier-pills">
      <button class="pill active" data-tier="all" onclick="setTier('all')">全部候选</button>
      <button class="pill" data-tier="t1" onclick="setTier('t1')">精选 Top</button>
      <button class="pill" data-tier="t2" onclick="setTier('t2')">良好</button>
      <button class="pill" data-tier="t3" onclick="setTier('t3')">普通</button>
    </div>
    <select id="cat-select" onchange="renderCards()"><option value="all">全部分类</option></select>
    <select id="sort-select" onchange="renderCards()">
      <option value="score_desc">按综合分降序</option>
      <option value="sharp_desc">按清晰度降序</option>
      <option value="name_asc">按文件名排序</option>
    </select>
  </div>

  <section class="section">
    <div class="section-head">
      <h2>筛选结果卡片 <span class="cnt mono" id="cards-cnt"></span></h2>
    </div>
    <div class="grid" id="cards-grid"></div>
  </section>

  <section class="section" id="groups-sec" style="display:none;">
    <div class="section-head">
      <h2>连拍与相似去重对比组 <span class="cnt mono" id="groups-cnt"></span></h2>
    </div>
    <div id="groups-list"></div>
  </section>

  <section class="section" id="rej-sec" style="display:none;">
    <div class="section-head">
      <h2>淘汰与废片记录 <span class="cnt mono" id="rej-cnt"></span></h2>
    </div>
    <table>
      <thead><tr><th style="width:42%">文件名</th><th>淘汰原因</th></tr></thead>
      <tbody id="rej-tbody"></tbody>
    </table>
  </section>

  <footer>由 HaloLab Z30 Studio 离线生成 · 数据完全内嵌、无外链依赖 · 节省时间按每张人工筛选 25 秒估算</footer>
</main>

<div class="lb" id="lb" onclick="if(event.target===this) closeLb()">
  <button class="lb-close" type="button" onclick="closeLb()">×</button>
  <img id="lb-img" alt="" />
  <div class="lb-cap" id="lb-cap"></div>
</div>

<script>
const DATA = __REPORT_DATA__;
const DIMS = [
  ['composition','构图'],['lighting','光影'],['color','色彩'],['sharpness','清晰'],
  ['subject','主体'],['emotion','情绪'],['story','故事'],['publish_value','传播']
];
let curTier = 'all';
let lbItems = [];
let lbIdx = 0;

function esc(s) {
  return String(s ?? '').replace(/[&<>"']/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
}

function toggleTheme() {
  const root = document.documentElement;
  const next = root.getAttribute('data-theme') === 'light' ? 'dark' : 'light';
  root.setAttribute('data-theme', next);
  document.getElementById('theme-btn').textContent = next === 'light' ? '切换暗色暗房版' : '切换浅色打印版';
}

function setTier(t) {
  curTier = t;
  document.querySelectorAll('#tier-pills .pill').forEach(b => b.classList.toggle('active', b.dataset.tier === t));
  renderCards();
}

function radarSvg(scores) {
  const cx = 54, cy = 54, R = 36;
  const grid = [0.33, 0.66, 1.0].map(f => {
    const pts = DIMS.map((_, i) => {
      const a = -Math.PI / 2 + i * Math.PI / 4;
      return `${(cx + Math.cos(a) * R * f).toFixed(1)},${(cy + Math.sin(a) * R * f).toFixed(1)}`;
    }).join(' ');
    return `<polygon points="${pts}" fill="none" stroke="var(--hairline-strong)" stroke-width="0.8"/>`;
  }).join('');
  const axes = DIMS.map((d, i) => {
    const a = -Math.PI / 2 + i * Math.PI / 4;
    const x = cx + Math.cos(a) * R, y = cy + Math.sin(a) * R;
    const lx = cx + Math.cos(a) * (R + 11), ly = cy + Math.sin(a) * (R + 11) + 3;
    return `<line x1="${cx}" y1="${cy}" x2="${x.toFixed(1)}" y2="${y.toFixed(1)}" stroke="var(--hairline)" stroke-width="0.7"/>` +
           `<text x="${lx.toFixed(1)}" y="${ly.toFixed(1)}" font-size="7.5" fill="var(--ink-3)" text-anchor="middle">${d[1]}</text>`;
  }).join('');
  const dataPts = DIMS.map((d, i) => {
    const v = Math.max(8, Math.min(100, Number(scores[d[0]] || 0))) / 100;
    const a = -Math.PI / 2 + i * Math.PI / 4;
    return `${(cx + Math.cos(a) * R * v).toFixed(1)},${(cy + Math.sin(a) * R * v).toFixed(1)}`;
  }).join(' ');
  return `<svg viewBox="0 0 108 108" width="108" height="108">${grid}${axes}<polygon points="${dataPts}" fill="var(--accent-dim)" stroke="var(--accent)" stroke-width="1.5"/></svg>`;
}

function copyText(btn, txt) {
  const done = () => { const o = btn.textContent; btn.textContent = '✓ 已复制'; setTimeout(() => btn.textContent = o, 1300); };
  if (navigator.clipboard && navigator.clipboard.writeText) {
    navigator.clipboard.writeText(txt).then(done, fallback);
  } else fallback();
  function fallback() {
    const ta = document.createElement('textarea'); ta.value = txt; ta.style.position = 'fixed'; ta.style.opacity = '0';
    document.body.appendChild(ta); ta.select(); try { document.execCommand('copy'); done(); } catch(e){} document.body.removeChild(ta);
  }
}

function openLb(items, idx) {
  lbItems = items.filter(x => x.thumb);
  lbIdx = Math.max(0, Math.min(lbItems.length - 1, idx));
  if (!lbItems.length) return;
  showLbFrame();
  document.getElementById('lb').classList.add('open');
}
function showLbFrame() {
  const it = lbItems[lbIdx];
  document.getElementById('lb-img').src = it.thumb;
  document.getElementById('lb-cap').textContent = `${lbIdx + 1} / ${lbItems.length} · ${it.name}${it.cap ? ' · ' + it.cap : ''}`;
}
function closeLb() { document.getElementById('lb').classList.remove('open'); }
window.addEventListener('keydown', e => {
  const lb = document.getElementById('lb');
  if (!lb.classList.contains('open')) return;
  if (e.key === 'Escape') closeLb();
  if (e.key === 'ArrowRight' && lbIdx < lbItems.length - 1) { lbIdx++; showLbFrame(); }
  if (e.key === 'ArrowLeft' && lbIdx > 0) { lbIdx--; showLbFrame(); }
});

function init() {
  const m = DATA.meta;
  document.getElementById('meta-line').textContent =
    `分析时间 ${m.time} · 去重「${m.dedupLevel}」 · 严格度「${m.strictness}」 · 题材权重「${m.genre}」`;
  const kpis = [
    ['扫描照片', m.total, ''],
    ['精选 TOP', m.topCount, 'accent'],
    ['良好候选', m.goodCount, 'ok'],
    ['普通候选', m.normalCount, ''],
    ['已去重', m.dupRejected, 'warn'],
    ['保护序列', m.protectedGroups, 'ok'],
    ['废片/淘汰', m.rejectedCount, 'danger'],
    ['均分', m.avgScore, 'accent'],
    ['耗时', m.duration, ''],
    ['估算省时', m.saved, 'ok'],
  ];
  if (m.aiCount > 0) kpis.splice(1, 0, ['AI 精评', m.aiCount, 'accent']);
  if (m.tokens > 0) kpis.push(['Token', m.tokens, '']);
  document.getElementById('kpi-grid').innerHTML = kpis.map(([l, v, c]) =>
    `<div class="kpi"><div class="val mono ${c}">${esc(v)}</div><div class="lbl">${esc(l)}</div></div>`
  ).join('');

  const cats = [...new Set(DATA.cards.map(c => c.category).filter(Boolean))];
  const sel = document.getElementById('cat-select');
  cats.forEach(c => { const o = document.createElement('option'); o.value = c; o.textContent = c; sel.appendChild(o); });

  renderCards();
  renderGroups();
  renderRejected();
}

function renderCards() {
  const q = document.getElementById('search-input').value.trim().toLowerCase();
  const cat = document.getElementById('cat-select').value;
  const sort = document.getElementById('sort-select').value;
  let list = DATA.cards.filter(c => {
    if (curTier !== 'all' && c.tier !== curTier) return false;
    if (cat !== 'all' && c.category !== cat) return false;
    if (q) {
      const hay = `${c.name} ${c.category} ${c.reason} ${c.review} ${c.exifShort}`.toLowerCase();
      if (!hay.includes(q)) return false;
    }
    return true;
  });
  if (sort === 'score_desc') list.sort((a, b) => b.score - a.score);
  if (sort === 'sharp_desc') list.sort((a, b) => b.sharp - a.sharp);
  if (sort === 'name_asc') list.sort((a, b) => a.name.localeCompare(b.name));

  document.getElementById('cards-cnt').textContent = `(${list.length} 张)`;
  const grid = document.getElementById('cards-grid');
  if (!list.length) { grid.innerHTML = '<div class="empty">当前筛选条件下没有照片。</div>'; return; }

  const gallery = list.map(c => ({thumb: c.thumb, name: c.name, cap: `${c.score}分 · ${c.grade}级`}));
  grid.innerHTML = list.map((c, idx) => {
    const tierBadge = c.tier === 't1' ? '<span class="badge t1">精选 TOP</span>' : (c.tier === 't2' ? '<span class="badge t2">良好</span>' : '<span class="badge">普通</span>');
    const protBadge = c.prot ? `<span class="badge prot">${esc(c.prot)} 保护</span>` : '';
    const hasAiScores = c.scores && Object.keys(c.scores).length > 0;
    const bars = hasAiScores ? DIMS.map(([k, l]) => {
      const v = Math.round(Number(c.scores[k] || 0));
      return `<div class="bar-row"><span class="k">${l}</span><div class="bar-track"><div class="bar-fill" style="width:${v}%"></div></div><span class="v mono">${v}</span></div>`;
    }).join('') : '';

    const chips = [
      `<span class="chip mono">锐 ${c.sharp}</span>`,
      c.nima !== null ? `<span class="chip mono">NIMA ${c.nima}/10</span>` : '',
      c.raw ? `<span class="chip ok">RAW</span>` : '',
      c.af ? `<span class="chip ok">AF 对焦点</span>` : '',
      c.face > 0 ? `<span class="chip ${c.closedEye ? 'danger' : 'ok'}">${c.closedEye ? '闭眼' : '睁眼'} ${c.eyePct ?? ''}%</span>` : '',
      c.exifShort ? `<span class="chip mono">${esc(c.exifShort)}</span>` : '',
    ].filter(Boolean).join('');

    const lrHtml = c.lr ? `<div class="sub-box">
      <div class="block-lbl">Lightroom 修图建议${c.lr.style ? ' · ' + esc(c.lr.style) : ''}</div>
      ${c.lr.params.map(p => `<div class="lr-row"><span class="k">${esc(p.k)}</span><span class="v mono">${esc(p.v)}</span></div>`).join('')}
      ${c.lr.hsl ? `<div class="note">HSL：${esc(c.lr.hsl)}</div>` : ''}
      ${c.lr.note ? `<div class="note">${esc(c.lr.note)}</div>` : ''}
      <button class="mini-copy" type="button" onclick='copyText(this, ${JSON.stringify(c.lr.copy)})'>复制 LR 参数</button>
    </div>` : '';

    const pubHtml = c.publish ? `<div class="sub-box">
      <div class="block-lbl">发布建议${c.publish.platform ? ' · ' + esc(c.publish.platform) : ''}</div>
      <div class="note" style="color:var(--ink);margin-top:0;"><b>${esc(c.publish.title)}</b></div>
      <div class="note">${esc(c.publish.desc)}</div>
      ${c.publish.tags.length ? `<div class="note" style="color:var(--accent);">${c.publish.tags.map(t => '#' + esc(t)).join(' ')}</div>` : ''}
      <button class="mini-copy" type="button" onclick='copyText(this, ${JSON.stringify(c.publish.copy)})'>复制发布文案</button>
    </div>` : '';

    const portraitHtml = c.portrait ? `<div class="sub-box">
      <div class="block-lbl">人像专项分析</div>
      <div class="portrait-grid">${Object.entries(c.portrait).filter(([,v])=>v).map(([k,v])=>`<div><b>${esc(k)}：</b>${esc(v)}</div>`).join('')}</div>
    </div>` : '';

    return `<article class="card ${c.tier}">
      <div class="thumb-wrap" data-idx="${idx}">
        ${c.thumb ? `<img src="${c.thumb}" loading="lazy" alt="${esc(c.name)}" />` : ''}
        <div class="thumb-badges"><div>${tierBadge} ${protBadge}</div><span class="badge">${esc(c.category)}</span></div>
      </div>
      <div class="card-body">
        <div class="card-head">
          <div class="score-box"><span class="score-num mono">${c.score}</span><span class="grade-tag mono">${esc(c.grade)}</span></div>
          <span class="mono" style="font-size:11px;color:var(--ink-3);">#${idx + 1}</span>
        </div>
        <h3 class="fname">${esc(c.name)}</h3>
        ${c.reason ? `<div class="reason">${esc(c.reason)}</div>` : ''}
        <div class="chips">${chips}</div>
        ${hasAiScores ? `<div class="dim-panel">${radarSvg(c.scores)}<div class="bars">${bars}</div></div>` : ''}
        ${c.review ? `<div><div class="block-lbl">摄影师点评</div><p class="review-txt">${esc(c.review)}</p></div>` : ''}
        ${lrHtml}${portraitHtml}${pubHtml}
      </div>
    </article>`;
  }).join('');

  grid.querySelectorAll('.thumb-wrap').forEach(el => {
    el.addEventListener('click', () => openLb(gallery, Number(el.dataset.idx)));
  });
}

function renderGroups() {
  if (!DATA.groups.length) return;
  document.getElementById('groups-sec').style.display = 'block';
  document.getElementById('groups-cnt').textContent = `(${DATA.groups.length} 组)`;
  document.getElementById('groups-list').innerHTML = DATA.groups.map((g, gi) => {
    const itemsHtml = g.items.map((it, ii) => `<div class="grp-item ${it.keeper ? 'keeper' : ''}">
      ${it.thumb ? `<img src="${it.thumb}" loading="lazy" alt="${esc(it.name)}" data-g="${gi}" data-i="${ii}" />` : ''}
      <div class="meta"><b>${esc(it.name)}</b><span style="color:${it.keeper ? 'var(--ok)' : 'var(--ink-3)'}">${esc(it.reason)}</span> · <span class="mono">${it.score}分</span></div>
    </div>`).join('');
    return `<details class="grp" ${gi < 3 ? 'open' : ''}>
      <summary><span><b>相似/连拍组 #${esc(g.id)}</b> · 共 ${g.count} 张</span><span style="color:var(--ink-3);font-size:12px;">点击展开 / 收起</span></summary>
      <div class="grp-strip">${itemsHtml}</div>
    </details>`;
  }).join('');
  document.querySelectorAll('#groups-list img').forEach(img => {
    img.addEventListener('click', () => {
      const g = DATA.groups[Number(img.dataset.g)];
      openLb(g.items.map(x => ({thumb: x.thumb, name: x.name, cap: x.reason})), Number(img.dataset.i));
    });
  });
}

function renderRejected() {
  if (!DATA.rejected.length) return;
  document.getElementById('rej-sec').style.display = 'block';
  document.getElementById('rej-cnt').textContent = `(${DATA.rejected.length} 张)`;
  document.getElementById('rej-tbody').innerHTML = DATA.rejected.map(r =>
    `<tr><td class="mono">${esc(r.name)}</td><td>${esc(r.reason)}</td></tr>`
  ).join('');
}

init();
</script>
</body>
</html>
''';
