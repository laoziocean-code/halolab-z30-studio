import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../core/ai_color_service.dart';
import '../core/cull_models.dart';
import '../core/theme.dart';
import 'liquid_glass.dart';

/// Opens a beginner-friendly, restrained Linear-style configuration dialog for Smart Culling.
Future<void> showCullSettingsDialog(
  BuildContext context, {
  required CullRunConfig config,
  required bool eyeReady,
  required bool nimaReady,
  required VoidCallback onChanged,
}) async {
  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setLocal) {
        final aiCfg = AiColorService.loadConfig();
        return AlertDialog(
          title: Row(
            children: [
              Icon(Icons.tune_rounded, size: 18, color: HaloColors.tealBright),
              SizedBox(width: 8),
              Text('选片参数设置', style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w600)),
            ],
          ),
          content: SizedBox(
            width: 500,
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  const _SectionTitle('扫描与去重'),
                  SwitchListTile.adaptive(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    value: config.recursive,
                    onChanged: (v) => setLocal(() => config.recursive = v),
                    title: const Text('包含子文件夹（递归扫描）', style: TextStyle(fontSize: 13)),
                    subtitle: Text('归档时可选择保留原有子目录结构', style: TextStyle(fontSize: 11.5, color: HaloColors.inkMuted)),
                  ),
                  const SizedBox(height: 6),
                  Text('相似去重档位', style: TextStyle(fontSize: 12, color: HaloColors.inkSecondary)),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final lv in CullDedupLevel.values)
                        GlassCapsule(
                          label: lv.label,
                          selected: config.dedupLevel == lv,
                          onTap: () => setLocal(() => config.dedupLevel = lv),
                        ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(config.dedupLevel.desc, style: TextStyle(fontSize: 11, color: HaloColors.inkMuted)),
                  const SizedBox(height: 8),
                  SwitchListTile.adaptive(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    value: config.protectHdrPano,
                    onChanged: (v) => setLocal(() => config.protectHdrPano = v),
                    title: const Text('自动保护 HDR 包围曝光与全景序列', style: TextStyle(fontSize: 13)),
                    subtitle: Text('避免将同一组连拍拼接/曝光阶梯误判为重复片', style: TextStyle(fontSize: 11.5, color: HaloColors.inkMuted)),
                  ),
                  Divider(height: 22, color: HaloColors.hairline),

                  const _SectionTitle('严格度与题材权重'),
                  Text('筛选严格度', style: TextStyle(fontSize: 12, color: HaloColors.inkSecondary)),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    children: [
                      for (final s in CullStrictness.values)
                        GlassCapsule(
                          label: s.label,
                          selected: config.strictness == s,
                          onTap: () => setLocal(() => config.strictness = s),
                        ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(config.strictness.desc, style: TextStyle(fontSize: 11, color: HaloColors.inkMuted)),
                  const SizedBox(height: 10),
                  Text('题材评分权重（AI 8 维）', style: TextStyle(fontSize: 12, color: HaloColors.inkSecondary)),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final g in CullGenrePreset.values)
                        GlassCapsule(
                          label: g.label,
                          selected: config.genre == g,
                          onTap: () => setLocal(() => config.genre = g),
                        ),
                    ],
                  ),
                  Divider(height: 22, color: HaloColors.hairline),

                  const _SectionTitle('四层漏斗 AI 引擎'),
                  SwitchListTile.adaptive(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    value: config.enableEye && eyeReady,
                    onChanged: eyeReady ? (v) => setLocal(() => config.enableEye = v) : null,
                    title: Text(
                      eyeReady ? '第 2 层 · 本地闭眼与人脸锐度（免费离线）' : '第 2 层 · 闭眼检测模型未就绪',
                      style: const TextStyle(fontSize: 13),
                    ),
                    subtitle: Text('YuNet + OCEC-S (MIT)', style: TextStyle(fontSize: 11, color: HaloColors.inkMuted)),
                  ),
                  SwitchListTile.adaptive(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    value: config.enableNima && nimaReady,
                    onChanged: nimaReady ? (v) => setLocal(() => config.enableNima = v) : null,
                    title: Text(
                      nimaReady ? '第 3 层 · 本地 NIMA 离线审美初筛（免费）' : '第 3 层 · NIMA 审美模型未就绪',
                      style: const TextStyle(fontSize: 13),
                    ),
                    subtitle: Text('无 API Key 也能完成客观审美排序与精选', style: TextStyle(fontSize: 11, color: HaloColors.inkMuted)),
                  ),
                  SwitchListTile.adaptive(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    value: config.enableAiVision,
                    onChanged: (v) => setLocal(() => config.enableAiVision = v),
                    title: const Text('第 4 层 · 视觉大模型 8 维精评与修图建议', style: TextStyle(fontSize: 13)),
                    subtitle: Text(
                      aiCfg.isConfigured
                          ? '已配置：${aiCfg.preset.label} · ${aiCfg.model}（共用仿色 Key）'
                          : '尚未配置 API Key，点击下方按钮填写',
                      style: TextStyle(
                        fontSize: 11,
                        color: aiCfg.isConfigured ? HaloColors.ok : HaloColors.warn,
                      ),
                    ),
                  ),
                  if (config.enableAiVision) ...[
                    SwitchListTile.adaptive(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      value: config.aiOnlyPassedLocal,
                      onChanged: (v) => setLocal(() => config.aiOnlyPassedLocal = v),
                      title: const Text('仅评通过本地初筛的照片（省 Token）', style: TextStyle(fontSize: 12.5)),
                      subtitle: Text('自动跳过糊片、闭眼、严重过曝与重复副帧；关闭则全量精评', style: TextStyle(fontSize: 11, color: HaloColors.inkMuted)),
                    ),
                    Row(
                      children: [
                        Text('API 并发请求数', style: TextStyle(fontSize: 12, color: HaloColors.inkSecondary)),
                        const Spacer(),
                        for (final c in [1, 2, 3, 4])
                          Padding(
                            padding: const EdgeInsets.only(left: 6),
                            child: GlassCapsule(
                              label: '$c',
                              selected: config.aiConcurrency == c,
                              onTap: () => setLocal(() => config.aiConcurrency = c),
                            ),
                          ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 10),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: GlassButton(
                      label: aiCfg.isConfigured ? '调整 AI 接口配置' : '配置 AI 接口（共用仿色 Key）',
                      icon: Icons.key_rounded,
                      compact: true,
                      onPressed: () async {
                        await showCullAiConfigDialog(ctx);
                        setLocal(() {});
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            GlassButton(
              label: '完成',
              primary: true,
              compact: true,
              onPressed: () {
                onChanged();
                Navigator.pop(ctx);
              },
            ),
          ],
        );
      },
    ),
  );
}

/// Shared AI API config dialog reusing [AiColorService] storage (supports OpenAI-compat & Anthropic).
Future<void> showCullAiConfigDialog(BuildContext context) async {
  final cfg = AiColorService.loadConfig();
  final urlCtrl = TextEditingController(text: cfg.baseUrl);
  final modelCtrl = TextEditingController(text: cfg.model);
  final keyCtrl = TextEditingController(text: cfg.apiKey);
  var obscure = true;

  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setLocal) {
        final preset = kAiProviderPresets.firstWhere(
          (p) => p.id == cfg.providerId,
          orElse: () => kAiProviderPresets.first,
        );
        return AlertDialog(
          title: Row(
            children: [
              Icon(Icons.auto_awesome_rounded, size: 18, color: HaloColors.tealBright),
              SizedBox(width: 8),
              Text('AI 视觉模型接口（与模拟相机共用）', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
            ],
          ),
          content: SizedBox(
            width: 480,
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('选择服务商预设', style: TextStyle(fontSize: 12, color: HaloColors.inkSecondary)),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final p in kAiProviderPresets)
                        GlassCapsule(
                          label: p.label,
                          selected: cfg.providerId == p.id,
                          onTap: () => setLocal(() {
                            cfg.providerId = p.id;
                            if (p.baseUrl.isNotEmpty) urlCtrl.text = p.baseUrl;
                            if (p.defaultModel.isNotEmpty) modelCtrl.text = p.defaultModel;
                          }),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(preset.note, style: TextStyle(fontSize: 11.5, color: HaloColors.inkMuted, height: 1.45)),
                  if (preset.signupUrl.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    TextButton.icon(
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 0, vertical: 4),
                        foregroundColor: HaloColors.tealBright,
                      ),
                      onPressed: () => AiColorService.openExternalUrl(preset.signupUrl),
                      icon: const Icon(Icons.open_in_new_rounded, size: 14),
                      label: const Text('打开控制台申请 API Key', style: TextStyle(fontSize: 12)),
                    ),
                  ],
                  const SizedBox(height: 10),
                  TextField(
                    controller: urlCtrl,
                    decoration: const InputDecoration(labelText: '接口地址 Base URL'),
                    style: const TextStyle(fontSize: 12.5, fontFamily: 'JetBrainsMono'),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: modelCtrl,
                    decoration: const InputDecoration(labelText: '视觉模型名'),
                    style: const TextStyle(fontSize: 12.5, fontFamily: 'JetBrainsMono'),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: keyCtrl,
                    obscureText: obscure,
                    decoration: InputDecoration(
                      labelText: 'API Key（仅保存在本机）',
                      suffixIcon: IconButton(
                        icon: Icon(obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined, size: 18),
                        onPressed: () => setLocal(() => obscure = !obscure),
                      ),
                    ),
                    style: const TextStyle(fontSize: 12.5, fontFamily: 'JetBrainsMono'),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            GlassButton(label: '取消', compact: true, onPressed: () => Navigator.pop(ctx)),
            GlassButton(
              label: '保存配置',
              primary: true,
              compact: true,
              onPressed: () {
                cfg.baseUrl = urlCtrl.text.trim();
                cfg.model = modelCtrl.text.trim();
                cfg.apiKey = keyCtrl.text.trim();
                AiColorService.saveConfig(cfg);
                Navigator.pop(ctx);
              },
            ),
          ],
        );
      },
    ),
  );
  urlCtrl.dispose();
  modelCtrl.dispose();
  keyCtrl.dispose();
}

/// Dialog for exporting the 4-folder organized archive (`精选 / 普通 / 废片 / 去重`).
Future<CullArchiveOptions?> showCullArchiveDialog(
  BuildContext context, {
  required String? initialDir,
}) async {
  String outDir = initialDir ?? '';
  var archiveAll = true;
  var keepStructure = false;
  var autoRename = false;

  return showDialog<CullArchiveOptions>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setLocal) => AlertDialog(
        title: Row(
          children: [
            Icon(Icons.drive_file_move_outlined, size: 18, color: HaloColors.tealBright),
            SizedBox(width: 8),
            Text('四文件夹归档导出', style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w600)),
          ],
        ),
        content: SizedBox(
          width: 460,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '默认复制文件到目标目录，不修改也不删除原始照片（同名 .xmp 会一并复制）。',
                style: TextStyle(fontSize: 12, color: HaloColors.inkSecondary, height: 1.45),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                      decoration: BoxDecoration(
                        color: HaloColors.surfaceSunken,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: HaloColors.hairline),
                      ),
                      child: Text(
                        outDir.isEmpty ? '请选择输出目录…' : outDir,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: outDir.isEmpty ? HaloColors.inkMuted : HaloColors.ink,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  GlassButton(
                    label: '选择目录',
                    compact: true,
                    onPressed: () async {
                      final picked = await FilePicker.platform.getDirectoryPath(
                        dialogTitle: '选择归档输出目录',
                        initialDirectory: outDir.isNotEmpty ? outDir : null,
                      );
                      if (picked != null) setLocal(() => outDir = picked);
                    },
                  ),
                ],
              ),
              const SizedBox(height: 12),
              SwitchListTile.adaptive(
                dense: true,
                contentPadding: EdgeInsets.zero,
                value: archiveAll,
                onChanged: (v) => setLocal(() => archiveAll = v),
                title: const Text('导出完整四分类（精选 / 普通 / 废片 / 去重）', style: TextStyle(fontSize: 12.5)),
                subtitle: Text('精选 = 达到当前档位门槛或你手动标记「保留」的照片', style: TextStyle(fontSize: 11, color: HaloColors.inkMuted)),
              ),
              SwitchListTile.adaptive(
                dense: true,
                contentPadding: EdgeInsets.zero,
                value: keepStructure,
                onChanged: (v) => setLocal(() => keepStructure = v),
                title: const Text('保留原文件夹子目录结构', style: TextStyle(fontSize: 12.5)),
              ),
              SwitchListTile.adaptive(
                dense: true,
                contentPadding: EdgeInsets.zero,
                value: autoRename,
                onChanged: (v) => setLocal(() => autoRename = v),
                title: const Text('按「特质-拍摄时间」自动重命名精选与普通照片', style: TextStyle(fontSize: 12.5)),
                subtitle: Text('例：人像-2026-12-27_143025.jpg', style: TextStyle(fontSize: 11, color: HaloColors.inkMuted)),
              ),
            ],
          ),
        ),
        actions: [
          GlassButton(label: '取消', compact: true, onPressed: () => Navigator.pop(ctx)),
          GlassButton(
            label: '开始导出',
            primary: true,
            compact: true,
            onPressed: outDir.isEmpty
                ? null
                : () => Navigator.pop(
                      ctx,
                      CullArchiveOptions(
                        outputDir: outDir,
                        archiveAll: archiveAll,
                        keepStructure: keepStructure,
                        autoRename: autoRename,
                      ),
                    ),
          ),
        ],
      ),
    ),
  );
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.8,
          color: HaloColors.tealBright,
        ),
      ),
    );
  }
}
