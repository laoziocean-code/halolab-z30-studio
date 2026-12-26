import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:z30_ptpip/z30_ptpip.dart';

import '../core/studio_state.dart';
import '../core/theme.dart';
import '../widgets/ios_liquid_glass.dart';
import '../widgets/liquid_glass.dart';

class FirmwarePage extends StatefulWidget {
  const FirmwarePage({super.key, required this.state});
  final StudioState state;

  @override
  State<FirmwarePage> createState() => _FirmwarePageState();
}

class _FirmwarePageState extends State<FirmwarePage> {
  String? _filePath;
  Uint8List? _fileBytes;
  String? _sha256;
  int? _crc32;
  bool _isLoaderBin = false;
  double _progress = 0;
  bool _busy = false;
  String _status = '选择本地 WL.PATCH（日常热更新）或 EG209020.BIN（首刷 Loader v2.5）校验并写入。';

  final _catalogUrlCtrl = TextEditingController(
    text: 'https://raw.githubusercontent.com/laoziocean-code/halolab-z30-studio/main/manifests/sample-catalog.json',
  );

  @override
  void dispose() {
    _catalogUrlCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickFile() async {
    final res = await FilePicker.platform.pickFiles(
      dialogTitle: '选择 WL.PATCH 或 EG209020.BIN',
      type: FileType.any,
    );
    if (res == null || res.files.single.path == null) return;
    final path = res.files.single.path!;
    final bytes = await File(path).readAsBytes();
    final name = path.split(Platform.pathSeparator).last.toUpperCase();
    final sha = sha256.convert(bytes).toString().toUpperCase();
    final crc = widget.state.nativeCore?.crc32(bytes) ?? Crc32.compute(bytes);
    setState(() {
      _filePath = path;
      _fileBytes = bytes;
      _sha256 = sha;
      _crc32 = crc;
      _isLoaderBin = name.endsWith('.BIN');
      _status = '已加载 $name（${bytes.length} B）。';
    });
  }

  Future<void> _writeToCard() async {
    final card = widget.state.activeCard;
    final bytes = _fileBytes;
    if (card == null || bytes == null) {
      setState(() => _status = '请先选好 SD 卡并加载固件文件。');
      return;
    }
    final target = _isLoaderBin ? card.loaderBinPath : card.wlPatchPath;
    setState(() => _busy = true);
    try {
      await card.writeAtomic(target, bytes);
      final msg = _isLoaderBin
          ? '已写入 $target。相机升级完后请务必回来一键删除 EG209020.BIN。'
          : '已原子更新 $target，插卡重启相机生效。';
      setState(() => _status = msg);
      widget.state.log(msg);
      widget.state.refreshCards();
    } catch (e) {
      setState(() => _status = '写入失败：$e');
    } finally {
      setState(() => _busy = false);
    }
  }

  Future<void> _pushWifi() async {
    final client = widget.state.client;
    final bytes = _fileBytes;
    if (client == null || !client.isConnected || bytes == null) {
      setState(() => _status = '请先连接相机 Wi-Fi 并加载固件文件。');
      return;
    }
    setState(() {
      _busy = true;
      _progress = 0;
    });
    try {
      await client.writeResidentFile(
        _isLoaderBin ? WlResidentTarget.egBin : WlResidentTarget.wlPatch,
        bytes,
        onProgress: (sent, total) => setState(() => _progress = sent / total),
      );
      final msg = _isLoaderBin
          ? '已通过 0x9FF2 推送 EG209020.BIN，请在机内菜单确认升级。'
          : '已通过 0x9FF2 热更新 WL.PATCH，重启相机生效。';
      setState(() => _status = msg);
      widget.state.log(msg);
    } catch (e) {
      setState(() => _status = 'Wi-Fi 推送失败：$e');
    } finally {
      setState(() => _busy = false);
    }
  }

  Future<void> _deleteBin() async {
    final card = widget.state.activeCard;
    if (card == null) return;
    final deleted = await card.deletePendingLoaderBin();
    widget.state.refreshCards();
    final msg = deleted ? '已删除 SD 卡根目录 EG209020.BIN。' : 'SD 卡根目录无残留 EG209020.BIN。';
    setState(() => _status = msg);
    widget.state.log(msg);
  }

  Future<void> _refreshCatalog() async {
    try {
      await widget.state.fetchRemoteCatalog(_catalogUrlCtrl.text);
      setState(() => _status = '已拉取最新清单。');
    } catch (e) {
      setState(() => _status = '拉取失败：$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.state;
    if (isMobileIosLayout(context)) {
      return _buildMobileView(context, s);
    }
    final releases = ((s.catalog?['firmware_releases']) as List?) ?? const [];
    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 20, 12, 28),
      children: [
        StaggerReveal(
          index: 0,
          child: HaloPageHeader(
            eyebrow: 'FIRMWARE · LOADER v2.5 · 0x6926A9DF',
            title: '固件更新',
            subtitle: '本地 CRC-32 / SHA-256 校验，原子写入 SD 卡或 Wi-Fi 热更新 WL.PATCH。',
            trailing: (s.activeCard?.hasPendingLoaderBin ?? false)
                ? GlassButton(label: '删除残留 BIN', icon: Icons.delete_outline_rounded, danger: true, onPressed: _deleteBin)
                : const GlassBadge(label: '无残留 BIN', color: HaloColors.ok, dot: true),
          ),
        ),
        const SizedBox(height: 22),
        StaggerReveal(
          index: 1,
          child: LiquidGlassPanel(
            highlight: _fileBytes != null,
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('本地固件校验与部署', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                const SizedBox(height: 14),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    GlassButton(label: '选择 WL.PATCH / BIN', icon: Icons.upload_file_rounded, primary: true, onPressed: _busy ? null : _pickFile),
                    GlassButton(label: '写入 SD 卡', icon: Icons.sd_card_rounded, onPressed: _busy || _fileBytes == null ? null : _writeToCard),
                    GlassButton(label: 'Wi-Fi 推送 (0x9FF2)', icon: Icons.wifi_rounded, onPressed: _busy || _fileBytes == null ? null : _pushWifi),
                  ],
                ),
                if (_busy) ...[
                  const SizedBox(height: 14),
                  ClipRRect(borderRadius: BorderRadius.circular(999), child: LinearProgressIndicator(value: _progress > 0 ? _progress : null, minHeight: 5)),
                ],
                const SizedBox(height: 12),
                Text(_status, style: const TextStyle(fontSize: 12.5, color: HaloColors.inkSecondary)),
                if (_filePath != null) ...[
                  const SizedBox(height: 16),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(borderRadius: BorderRadius.circular(10), color: HaloColors.surfaceSunken, border: Border.all(color: HaloColors.hairline)),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Wrap(
                          spacing: 8,
                          runSpacing: 6,
                          children: [
                            GlassBadge(label: _isLoaderBin ? 'Loader EG209020.BIN' : '扩展包 WL.PATCH', color: _isLoaderBin ? HaloColors.warn : HaloColors.teal),
                            GlassBadge(label: '${_fileBytes!.length} B', color: HaloColors.inkSecondary),
                            GlassBadge(label: 'CRC32 0x${_crc32!.toRadixString(16).toUpperCase().padLeft(8, '0')}', color: HaloColors.ok),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Text('SHA-256: $_sha256\n$_filePath', style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 11.2, height: 1.55, color: HaloColors.inkSecondary)),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 18),
        StaggerReveal(
          index: 2,
          child: LiquidGlassPanel(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('GitHub 版本清单', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                const SizedBox(height: 12),
                const Text('清单 JSON URL', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: HaloColors.inkSecondary)),
                const SizedBox(height: 7),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _catalogUrlCtrl,
                        style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 12, color: HaloColors.ink),
                        decoration: const InputDecoration(
                          contentPadding: EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                          prefixIcon: Icon(Icons.public_rounded, size: 16, color: HaloColors.inkMuted),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    GlassButton(label: '拉取', icon: Icons.sync_rounded, onPressed: _refreshCatalog),
                  ],
                ),
                const SizedBox(height: 14),
                for (final item in releases)
                  Container(
                    margin: const EdgeInsets.only(bottom: 8),
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(borderRadius: BorderRadius.circular(10), color: HaloColors.surfaceSunken, border: Border.all(color: HaloColors.hairline)),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const Icon(Icons.verified_outlined, size: 17, color: HaloColors.teal),
                            const SizedBox(width: 8),
                            Expanded(child: Text('${item['name']}  (${item['version']})', style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600))),
                            GlassBadge(label: '0x9F8x: ${item['supports_ptp_ext'] == true ? '支持' : '否'}', color: item['supports_ptp_ext'] == true ? HaloColors.ok : HaloColors.inkMuted),
                            const SizedBox(width: 6),
                            GlassBadge(label: 'POSE.BIN: ${item['supports_pose_override'] == true ? '支持' : '否'}', color: item['supports_pose_override'] == true ? HaloColors.ok : HaloColors.inkMuted),
                          ],
                        ),
                        const SizedBox(height: 5),
                        Text('Loader ${item['required_resident_id']}  ·  SHA-256 ${item['wl_patch_sha256']}',
                            style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 11, color: HaloColors.inkSecondary)),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildMobileView(BuildContext context, StudioState s) {
    final t = IosGlassTokens.of(context);
    return ListView(
      padding: iosPageScrollPadding(context),
      physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
      children: [
        IosGlassSurface(
          radius: 24,
          padding: const EdgeInsets.all(16),
          highlight: _fileBytes != null,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.system_update_alt_rounded, size: 18, color: t.accent),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'WL.PATCH 无线热更',
                      style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700, color: t.ink),
                    ),
                  ),
                  IosStatusPill(
                    label: s.isWifiConnected ? '0x9FF2 就绪' : '未连相机',
                    color: s.isWifiConnected ? t.ok : t.inkMuted,
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                _status,
                style: TextStyle(fontSize: 12.5, height: 1.45, color: t.inkSecondary),
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: IosGlassButton(
                      label: '选择 WL.PATCH',
                      icon: Icons.upload_file_rounded,
                      expanded: true,
                      onPressed: _busy ? null : _pickFile,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: IosGlassButton(
                      label: 'Wi-Fi 推送',
                      icon: Icons.wifi_rounded,
                      primary: true,
                      loading: _busy,
                      expanded: true,
                      onPressed: _busy || _fileBytes == null ? null : _pushWifi,
                    ),
                  ),
                ],
              ),
              if (_busy) ...[
                const SizedBox(height: 12),
                ClipRRect(
                  borderRadius: BorderRadius.circular(999),
                  child: LinearProgressIndicator(
                    value: _progress > 0 ? _progress : null,
                    minHeight: 4,
                    color: t.accent,
                  ),
                ),
              ],
              if (_filePath != null) ...[
                const SizedBox(height: 12),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(14),
                    color: t.glassFillSunken,
                    border: Border.all(color: t.borderBottom),
                  ),
                  child: Text(
                    '大小：${_fileBytes!.length} B · CRC32：0x${_crc32!.toRadixString(16).toUpperCase().padLeft(8, '0')}\n'
                    'SHA-256：${_sha256!.substring(0, 24)}…',
                    style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 11.5, height: 1.5, color: t.inkSecondary),
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}
