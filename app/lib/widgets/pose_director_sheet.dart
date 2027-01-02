import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:z30_ptpip/z30_ptpip.dart';

import '../core/pose_ai_service.dart';
import '../core/pose_codec.dart';
import 'ios_liquid_glass.dart';
import 'pose_painter.dart';

/// Full-screen "导演提词模式" for showing huge pose wireframes + spoken coaching tips
/// to the model while swiping across all 30 camera slots (live-synced via param_id = 10).
class PoseDirectorSheet extends StatefulWidget {
  const PoseDirectorSheet({
    super.key,
    required this.slotNames,
    required this.slotSegs,
    required this.slotTips,
    required this.initialIndex,
    required this.mirror,
    required this.color,
    required this.scale,
    this.client,
    this.onIndexChanged,
  });

  final List<String> slotNames;
  final List<List<PoseSegment>> slotSegs;
  final List<String> slotTips;
  final int initialIndex;
  final bool mirror;
  final Color color;
  final double scale;
  final PtpIpClient? client;
  final ValueChanged<int>? onIndexChanged;

  @override
  State<PoseDirectorSheet> createState() => _PoseDirectorSheetState();
}

class _PoseDirectorSheetState extends State<PoseDirectorSheet> {
  late final PageController _pageCtrl;
  late int _index;
  late bool _mirror;
  PoseGuideOverlay _guide = PoseGuideOverlay.headroom;

  @override
  void initState() {
    super.initState();
    _index = widget.initialIndex.clamp(0, widget.slotSegs.length - 1);
    _mirror = widget.mirror;
    _pageCtrl = PageController(initialPage: _index);
  }

  @override
  void dispose() {
    _pageCtrl.dispose();
    super.dispose();
  }

  void _syncToCamera(int idx) {
    final c = widget.client;
    if (c != null && c.isConnected) {
      c.setCameraParam(10, idx + 1).catchError((_) => false);
    }
  }

  void _onPageChanged(int idx) {
    HapticFeedback.selectionClick();
    setState(() => _index = idx);
    widget.onIndexChanged?.call(idx);
    _syncToCamera(idx);
  }

  @override
  Widget build(BuildContext context) {
    final total = widget.slotSegs.length;
    final name = _index < widget.slotNames.length ? widget.slotNames[_index] : '姿势 ${_index + 1}';
    final rawTip = (_index < widget.slotTips.length && widget.slotTips[_index].trim().isNotEmpty)
        ? widget.slotTips[_index].trim()
        : '自然放松肩膀，轻微侧脸看向斜前方光影，抓拍松弛瞬间';
    final parsed = ParsedDirectorTip.parse(rawTip);
    final tip = parsed.spokenTip.isNotEmpty ? parsed.spokenTip : rawTip;

    return Material(
      color: const Color(0xF507090D),
      child: SafeArea(
        child: Column(
          children: [
            // Top HUD bar
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.10),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: Colors.white.withValues(alpha: 0.18)),
                    ),
                    child: Text(
                      '#${(_index + 1).toString().padLeft(2, '0')} / $total · $name',
                      style: const TextStyle(color: Colors.white, fontSize: 13.5, fontWeight: FontWeight.w700),
                    ),
                  ),
                  const Spacer(),
                  IosGlassChip(
                    label: _guide.label,
                    icon: Icons.grid_on_rounded,
                    selected: _guide != PoseGuideOverlay.none,
                    onTap: () {
                      final values = PoseGuideOverlay.values;
                      setState(() => _guide = values[(values.indexOf(_guide) + 1) % values.length]);
                    },
                  ),
                  const SizedBox(width: 6),
                  IosGlassChip(
                    label: _mirror ? '镜像已开' : '水平镜像',
                    icon: Icons.flip_rounded,
                    selected: _mirror,
                    onTap: () => setState(() => _mirror = !_mirror),
                  ),
                  const SizedBox(width: 8),
                  IosGlassIconButton(
                    icon: Icons.close_rounded,
                    size: 36,
                    tooltip: '退出导演模式',
                    onTap: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),
            // Swipeable giant wireframe canvas
            Expanded(
              child: PageView.builder(
                controller: _pageCtrl,
                itemCount: total,
                onPageChanged: _onPageChanged,
                itemBuilder: (_, idx) {
                  return Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
                    child: Container(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(24),
                        color: const Color(0xFF0E131B),
                        border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
                      ),
                      child: CustomPaint(
                        size: Size.infinite,
                        painter: PoseOverlayPainter(
                          widget.slotSegs[idx],
                          strokeWidth: 3.0,
                          dashed: true,
                          viewfinder: true,
                          mirror: _mirror,
                          scale: widget.scale,
                          color: widget.color,
                          guideOverlay: _guide,
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
            // Bottom coaching tip + prev/next controls
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 6, 18, 16),
              child: IosGlassSurface(
                radius: 22,
                strong: true,
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        const Icon(Icons.record_voice_over_rounded, size: 17, color: Color(0xFF28D6C8)),
                        const SizedBox(width: 7),
                        const Text(
                          '口播提词要点',
                          style: TextStyle(color: Color(0xFF28D6C8), fontSize: 11.5, fontWeight: FontWeight.w700),
                        ),
                        const Spacer(),
                        if (widget.client != null && widget.client!.isConnected)
                          const Text(
                            '已实时联动相机',
                            style: TextStyle(color: Color(0xFF34D399), fontSize: 10.5, fontWeight: FontWeight.w600),
                          ),
                      ],
                    ),
                    if (parsed.hasProMeta) ...[
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          if (parsed.focalLength.isNotEmpty)
                            _proMetaPill(Icons.camera_rounded, '焦段 ${parsed.focalLength}'),
                          if (parsed.cameraAngle.isNotEmpty)
                            _proMetaPill(Icons.videocam_outlined, '机位 ${parsed.cameraAngle}'),
                          if (parsed.lighting.isNotEmpty)
                            _proMetaPill(Icons.wb_sunny_outlined, '光位 ${parsed.lighting}'),
                          if (parsed.composition.isNotEmpty)
                            _proMetaPill(Icons.crop_free_rounded, parsed.composition),
                        ],
                      ),
                    ],
                    const SizedBox(height: 6),
                    Text(
                      tip,
                      style: const TextStyle(color: Colors.white, fontSize: 15, height: 1.45, fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: IosGlassButton(
                            label: '上一个',
                            icon: Icons.chevron_left_rounded,
                            compact: true,
                            expanded: true,
                            onPressed: _index > 0
                                ? () => _pageCtrl.previousPage(
                                      duration: const Duration(milliseconds: 220),
                                      curve: Curves.easeOutCubic,
                                    )
                                : null,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: IosGlassButton(
                            label: '下一个',
                            icon: Icons.chevron_right_rounded,
                            primary: true,
                            compact: true,
                            expanded: true,
                            onPressed: _index < total - 1
                                ? () => _pageCtrl.nextPage(
                                      duration: const Duration(milliseconds: 220),
                                      curve: Curves.easeOutCubic,
                                    )
                                : null,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _proMetaPill(IconData icon, String text) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: Colors.white.withValues(alpha: 0.16)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: const Color(0xFF28D6C8)),
          const SizedBox(width: 4),
          Text(
            text,
            style: const TextStyle(color: Color(0xFFE2E8F0), fontSize: 11, fontWeight: FontWeight.w500),
          ),
        ],
      ),
    );
  }
}
