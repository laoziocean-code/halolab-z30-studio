import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/ai_color_service.dart';
import '../core/studio_state.dart';
import '../core/theme.dart';
import 'liquid_glass.dart';

/// 全局统一 AI 中心弹窗（API Key 总控开关 + 厂商预设 + 连通性测试 + 分步申请与排错教程）。
class AiHubDialog extends StatefulWidget {
  const AiHubDialog({super.key, required this.state, this.highlightFeature});

  final StudioState state;
  final String? highlightFeature;

  /// 打开全局 AI 中心，保存后返回最新配置。
  static Future<AiColorConfig?> show(
    BuildContext context,
    StudioState state, {
    String? highlightFeature,
  }) {
    return showDialog<AiColorConfig>(
      context: context,
      builder: (_) => AiHubDialog(state: state, highlightFeature: highlightFeature),
    );
  }

  /// 所有页面在发起云端 AI 请求前统一调用的软拦截守卫：
  /// 若全局总开关已关闭或未填写 API Key，引导打开 AI 中心；返回 `true` 表示允许继续请求。
  static Future<bool> ensureAiReady(
    BuildContext context,
    StudioState state, {
    required String featureName,
  }) async {
    final cfg = state.aiConfig;
    if (cfg.isActive) return true;
    final reason = !cfg.enabled
        ? '全局 AI 总控开关当前已关闭，已阻断所有云端请求以保护隐私与额度。'
        : '尚未填写 API Key 或模型名，配置一次即可在全部工作台共用。';
    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Row(
          children: [
            Icon(Icons.auto_awesome_rounded, size: 18, color: HaloColors.tealBright),
            const SizedBox(width: 8),
            Text('启用 AI · $featureName', style: const TextStyle(fontSize: 15)),
          ],
        ),
        content: SizedBox(
          width: 400,
          child: Text(
            '$reason\n\n是否现在打开左下角「AI 中心」开启总开关或配置 API Key？（内含免费视觉模型申请教程）',
            style: TextStyle(fontSize: 12.5, height: 1.55, color: HaloColors.inkSecondary),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('暂不开启')),
          FilledButton.icon(
            onPressed: () => Navigator.pop(ctx, true),
            icon: const Icon(Icons.tune_rounded, size: 15),
            label: const Text('打开 AI 中心'),
          ),
        ],
      ),
    );
    if (go != true || !context.mounted) return false;
    await show(context, state, highlightFeature: featureName);
    return state.aiConfig.isActive;
  }

  @override
  State<AiHubDialog> createState() => _AiHubDialogState();
}

class _AiHubDialogState extends State<AiHubDialog> {
  late bool _enabled;
  late String _providerId;
  late bool _supportsVision;
  late final TextEditingController _baseUrlCtrl;
  late final TextEditingController _modelCtrl;
  late final TextEditingController _apiKeyCtrl;

  bool _obscureKey = true;
  bool _testing = false;
  ({bool ok, String message, int elapsedMs})? _testResult;
  bool _showTroubleshoot = false;

  AiProviderPreset get _preset => kAiProviderPresets.firstWhere(
        (p) => p.id == _providerId,
        orElse: () => kAiProviderPresets.first,
      );

  @override
  void initState() {
    super.initState();
    final cfg = widget.state.aiConfig;
    _enabled = cfg.enabled;
    _providerId = cfg.providerId;
    _supportsVision = cfg.supportsVision;
    _baseUrlCtrl = TextEditingController(text: cfg.baseUrl);
    _modelCtrl = TextEditingController(text: cfg.model);
    _apiKeyCtrl = TextEditingController(text: cfg.apiKey);
  }

  @override
  void dispose() {
    _baseUrlCtrl.dispose();
    _modelCtrl.dispose();
    _apiKeyCtrl.dispose();
    super.dispose();
  }

  AiColorConfig _buildDraft() => AiColorConfig(
        enabled: _enabled,
        providerId: _providerId,
        baseUrl: _baseUrlCtrl.text.trim(),
        model: _modelCtrl.text.trim(),
        apiKey: _apiKeyCtrl.text.trim(),
        supportsVision: _supportsVision,
      );

  void _selectProvider(AiProviderPreset preset) {
    setState(() {
      _providerId = preset.id;
      if (preset.baseUrl.isNotEmpty) _baseUrlCtrl.text = preset.baseUrl;
      if (preset.defaultModel.isNotEmpty) _modelCtrl.text = preset.defaultModel;
      _supportsVision = preset.supportsVision;
      _testResult = null;
    });
  }

  Future<void> _runTest() async {
    final draft = _buildDraft();
    if (!draft.isConfigured) {
      setState(() {
        _testResult = (ok: false, message: '请先填写接口地址、模型名称和 API Key', elapsedMs: 0);
      });
      return;
    }
    setState(() {
      _testing = true;
      _testResult = null;
    });
    final res = await AiColorService.testConnection(draft);
    if (!mounted) return;
    setState(() {
      _testing = false;
      _testResult = res;
    });
  }

  Future<void> _saveAndClose() async {
    final draft = _buildDraft();
    await widget.state.updateAiConfig(draft);
    if (!mounted) return;
    Navigator.of(context).pop(draft);
  }

  @override
  Widget build(BuildContext context) {
    final preset = _preset;
    return Dialog(
      backgroundColor: HaloColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: HaloColors.hairlineStrong),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 880, maxHeight: 680),
        child: Column(
          children: [
            // Header
            Container(
              padding: const EdgeInsets.fromLTRB(20, 14, 14, 14),
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: HaloColors.hairline)),
              ),
              child: Row(
                children: [
                  Container(
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(8),
                      color: HaloColors.tealBright.withValues(alpha: 0.14),
                      border: Border.all(color: HaloColors.tealBright.withValues(alpha: 0.35)),
                    ),
                    child: Icon(Icons.auto_awesome_rounded, size: 17, color: HaloColors.tealBright),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Text(
                              '全局 AI 中心与 API Key 总控',
                              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: HaloColors.ink),
                            ),
                            if (widget.highlightFeature != null) ...[
                              const SizedBox(width: 8),
                              GlassBadge(label: widget.highlightFeature!, color: HaloColors.tealBright),
                            ],
                          ],
                        ),
                        Text(
                          '一次配置，暗房筛图 · 人像暗房 · 姿势框智能提线 · 模拟相机色彩逆向 全部共享（Key 仅存本机）',
                          style: TextStyle(fontSize: 11.5, color: HaloColors.inkMuted),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    icon: Icon(Icons.close_rounded, size: 18, color: HaloColors.inkMuted),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),

            // Master kill-switch banner
            Container(
              margin: const EdgeInsets.fromLTRB(20, 14, 20, 0),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(10),
                color: _enabled
                    ? HaloColors.tealBright.withValues(alpha: 0.08)
                    : HaloColors.surfaceSunken,
                border: Border.all(
                  color: _enabled
                      ? HaloColors.tealBright.withValues(alpha: 0.35)
                      : HaloColors.hairlineStrong,
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    _enabled ? Icons.power_settings_new_rounded : Icons.cloud_off_rounded,
                    size: 18,
                    color: _enabled ? HaloColors.tealBright : HaloColors.inkMuted,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _enabled ? '云端 AI 总控开关：已开启' : '云端 AI 总控开关：已关闭（严格离线保护）',
                          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: HaloColors.ink),
                        ),
                        Text(
                          _enabled
                              ? '开启后各工作台的 AI 建议/识图按钮将使用下方 API Key；纯本地引擎始终离线运行。'
                              : '已彻底阻断所有对外 API 请求，防止误触消耗额度；本地筛图、人像精修、胶片冲印不受影响。',
                          style: TextStyle(fontSize: 11, color: HaloColors.inkMuted),
                        ),
                      ],
                    ),
                  ),
                  Switch(
                    value: _enabled,
                    onChanged: (v) => setState(() => _enabled = v),
                  ),
                ],
              ),
            ),

            // Body: Left config + Right detailed step-by-step tutorial
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 14, 20, 12),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Left column: Provider & Key form
                    Expanded(
                      flex: 11,
                      child: SingleChildScrollView(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '1. 选择服务商（推荐使用免费视觉模型）',
                              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: HaloColors.ink),
                            ),
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              children: [
                                for (final p in kAiProviderPresets)
                                  ChoiceChip(
                                    label: Text('${p.label} · ${p.badge}', style: const TextStyle(fontSize: 11.5)),
                                    selected: _providerId == p.id,
                                    onSelected: (_) => _selectProvider(p),
                                    visualDensity: VisualDensity.compact,
                                  ),
                              ],
                            ),
                            const SizedBox(height: 14),
                            Text(
                              '2. 填写接口参数与 API Key',
                              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: HaloColors.ink),
                            ),
                            const SizedBox(height: 8),
                            TextField(
                              controller: _baseUrlCtrl,
                              style: const TextStyle(fontSize: 12.5, fontFamily: 'JetBrainsMono'),
                              decoration: const InputDecoration(
                                labelText: '接口地址 Base URL',
                                hintText: 'https://open.bigmodel.cn/api/paas/v4',
                                isDense: true,
                                border: OutlineInputBorder(),
                              ),
                            ),
                            const SizedBox(height: 10),
                            TextField(
                              controller: _modelCtrl,
                              style: const TextStyle(fontSize: 12.5, fontFamily: 'JetBrainsMono'),
                              decoration: InputDecoration(
                                labelText: '视觉模型名称 Model',
                                hintText: preset.defaultModel.isNotEmpty ? preset.defaultModel : 'gpt-4o-mini / qwen2.5-vl',
                                isDense: true,
                                border: const OutlineInputBorder(),
                                suffixIcon: preset.defaultModel.isNotEmpty
                                    ? Tooltip(
                                        message: '恢复默认推荐模型 (${preset.defaultModel})',
                                        child: IconButton(
                                          icon: const Icon(Icons.restore_rounded, size: 16),
                                          onPressed: () => setState(() => _modelCtrl.text = preset.defaultModel),
                                        ),
                                      )
                                    : null,
                              ),
                            ),
                            const SizedBox(height: 10),
                            TextField(
                              controller: _apiKeyCtrl,
                              obscureText: _obscureKey,
                              style: const TextStyle(fontSize: 12.5, fontFamily: 'JetBrainsMono'),
                              decoration: InputDecoration(
                                labelText: 'API Key（仅保存在本机 settings）',
                                hintText: preset.keyFormatHint,
                                isDense: true,
                                border: const OutlineInputBorder(),
                                suffixIcon: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    IconButton(
                                      tooltip: '从剪贴板粘贴',
                                      icon: const Icon(Icons.content_paste_rounded, size: 16),
                                      onPressed: () async {
                                        final data = await Clipboard.getData('text/plain');
                                        if (data?.text != null && mounted) {
                                          setState(() => _apiKeyCtrl.text = data!.text!.trim());
                                        }
                                      },
                                    ),
                                    IconButton(
                                      tooltip: _obscureKey ? '显示 Key' : '隐藏 Key',
                                      icon: Icon(
                                        _obscureKey ? Icons.visibility_outlined : Icons.visibility_off_outlined,
                                        size: 16,
                                      ),
                                      onPressed: () => setState(() => _obscureKey = !_obscureKey),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(height: 8),
                            SwitchListTile(
                              dense: true,
                              contentPadding: EdgeInsets.zero,
                              title: const Text('启用视觉识图（发送压缩参考图给多模态模型）', style: TextStyle(fontSize: 12)),
                              subtitle: Text(
                                '人像诊断、姿势框智能提线与色彩逆向均强烈建议开启；仅纯文本模型时关闭。',
                                style: TextStyle(fontSize: 10.5, color: HaloColors.inkMuted),
                              ),
                              value: _supportsVision,
                              onChanged: (v) => setState(() => _supportsVision = v),
                            ),
                            const SizedBox(height: 8),
                            Row(
                              children: [
                                OutlinedButton.icon(
                                  onPressed: _testing ? null : _runTest,
                                  icon: _testing
                                      ? const SizedBox(
                                          width: 13,
                                          height: 13,
                                          child: CircularProgressIndicator(strokeWidth: 2),
                                        )
                                      : const Icon(Icons.wifi_tethering_rounded, size: 15),
                                  label: Text(_testing ? '正在测试连通性…' : '一键测试连通性'),
                                ),
                                const SizedBox(width: 10),
                                if (_testResult != null)
                                  Expanded(
                                    child: Text(
                                      _testResult!.ok
                                          ? '✅ ${_testResult!.message} (${_testResult!.elapsedMs} ms)'
                                          : '❌ ${_testResult!.message}',
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        color: _testResult!.ok ? HaloColors.ok : HaloColors.danger,
                                      ),
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 16),
                    // Right column: Step-by-step tutorial & troubleshooting
                    Expanded(
                      flex: 10,
                      child: Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(10),
                          color: HaloColors.surfaceSunken,
                          border: Border.all(color: HaloColors.hairline),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(Icons.menu_book_rounded, size: 15, color: HaloColors.tealBright),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    _showTroubleshoot ? '常见问题排错指南' : '${preset.label} · 申请与配置教程',
                                    style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: HaloColors.ink),
                                  ),
                                ),
                                TextButton(
                                  style: TextButton.styleFrom(
                                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                    minimumSize: Size.zero,
                                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                  ),
                                  onPressed: () => setState(() => _showTroubleshoot = !_showTroubleshoot),
                                  child: Text(
                                    _showTroubleshoot ? '返回申请步骤' : '报错排错表',
                                    style: const TextStyle(fontSize: 11.5),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            Expanded(
                              child: SingleChildScrollView(
                                child: _showTroubleshoot
                                    ? _buildTroubleshootList()
                                    : _buildProviderGuide(preset),
                              ),
                            ),
                            if (!_showTroubleshoot && preset.signupUrl.isNotEmpty) ...[
                              const SizedBox(height: 10),
                              SizedBox(
                                width: double.infinity,
                                child: OutlinedButton.icon(
                                  onPressed: () => AiColorService.openExternalUrl(preset.signupUrl),
                                  icon: const Icon(Icons.open_in_new_rounded, size: 14),
                                  label: Text('打开 ${preset.label} 控制台申请 Key'),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),

            // Footer actions
            Container(
              padding: const EdgeInsets.fromLTRB(20, 10, 20, 14),
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: HaloColors.hairline)),
              ),
              child: Row(
                children: [
                  Icon(Icons.lock_outline_rounded, size: 14, color: HaloColors.inkMuted),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '安全承诺：API Key 仅保存在本机用户目录，仅在你主动点击 AI 按钮时直连所选服务商，不经过任何第三方中转。',
                      style: TextStyle(fontSize: 11, color: HaloColors.inkMuted),
                    ),
                  ),
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('取消'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.icon(
                    onPressed: _saveAndClose,
                    icon: const Icon(Icons.check_rounded, size: 16),
                    label: const Text('保存并全局生效'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildProviderGuide(AiProviderPreset preset) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(9),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            color: HaloColors.tealBright.withValues(alpha: 0.08),
            border: Border.all(color: HaloColors.tealBright.withValues(alpha: 0.25)),
          ),
          child: Text(
            '💡 额度与推荐：${preset.freeQuotaNote}',
            style: TextStyle(fontSize: 11.5, height: 1.45, color: HaloColors.ink),
          ),
        ),
        const SizedBox(height: 10),
        for (var i = 0; i < preset.guideSteps.length; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 19,
                  height: 19,
                  margin: const EdgeInsets.only(top: 1),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: HaloColors.navActive,
                    border: Border.all(color: HaloColors.hairlineStrong),
                  ),
                  child: Text(
                    '${i + 1}',
                    style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w600, color: HaloColors.tealBright),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    preset.guideSteps[i],
                    style: TextStyle(fontSize: 11.8, height: 1.5, color: HaloColors.inkSecondary),
                  ),
                ),
              ],
            ),
          ),
        if (preset.note.isNotEmpty) ...[
          const SizedBox(height: 4),
          Text(
            '补充提示：${preset.note}',
            style: TextStyle(fontSize: 11, height: 1.45, color: HaloColors.inkMuted),
          ),
        ],
      ],
    );
  }

  Widget _buildTroubleshootList() {
    const items = <(String, String)>[
      ('HTTP 401 未授权', 'API Key 粘贴不完整、前后带空格、或 Key 已被吊销。请重新复制完整 Key（如 sk-... 或智谱 id.secret）后再测。'),
      ('HTTP 403 / 余额不足', '账户未完成实名认证（智谱/硅基流动必须实名才释放免费额度）或所选付费模型余额为 0，建议切到免费视觉模型。'),
      ('HTTP 404 模型不存在', '模型名称拼写错误，或该中转/平台不支持此模型 ID。点输入框右侧「恢复默认推荐模型」图标即可复位。'),
      ('HTTP 429 请求过于频繁', '免费模型触发并发或 RPM 限流，等待 5~10 秒后重试即可；批量筛图可调低并发数。'),
      ('连接超时 / TLS 失败', 'OpenAI / Gemini / Claude 需稳定海外网络；国内直连优先推荐「智谱开放平台」或「硅基流动」。'),
      ('使用本地 Ollama / LM Studio', '选「自定义 OpenAI 兼容」，Base URL 填 http://127.0.0.1:11434/v1，模型填 qwen2.5vl:7b，API Key 随便填 ollama 即可完全离线运行。'),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final (title, desc) in items)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('• $title', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: HaloColors.ink)),
                const SizedBox(height: 2),
                Text(desc, style: TextStyle(fontSize: 11.3, height: 1.45, color: HaloColors.inkSecondary)),
              ],
            ),
          ),
      ],
    );
  }
}
