import 'dart:io';

import 'package:flutter/material.dart';

import '../core/android_platform.dart';
import '../core/transfer_models.dart';
import 'ios_liquid_glass.dart';

/// Transfer history drawer grouped by 今天 / 昨天 / 本周 / 更早,
/// supporting multi-select share via `shareMediaUris`, darkroom/video jumps, and record cleanup.
class TransferHistoryDrawer extends StatefulWidget {
  const TransferHistoryDrawer({
    super.key,
    required this.ledger,
    required this.onPersist,
    this.onOpenDarkroom,
    this.onOpenVideoLut,
  });

  final TransferLedger ledger;
  final Future<void> Function() onPersist;
  final void Function(LedgerRecord rec)? onOpenDarkroom;
  final void Function(LedgerRecord rec)? onOpenVideoLut;

  @override
  State<TransferHistoryDrawer> createState() => _TransferHistoryDrawerState();
}

class _TransferHistoryDrawerState extends State<TransferHistoryDrawer> {
  bool _shareMode = false;
  final Set<String> _pickedKeys = {};

  @override
  Widget build(BuildContext context) {
    final t = IosGlassTokens.of(context);
    final groups = widget.ledger.groupedByPeriod();

    return Scaffold(
      backgroundColor: t.canvasBg,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        title: Text(
          _shareMode ? '已选 ${_pickedKeys.length} 项' : '传输记录',
          style: TextStyle(color: t.ink, fontSize: 16, fontWeight: FontWeight.w600),
        ),
        iconTheme: IconThemeData(color: t.ink),
        actions: [
          if (!_shareMode)
            TextButton(
              onPressed: () => setState(() => _shareMode = true),
              child: Text('分享', style: TextStyle(color: t.accent)),
            )
          else ...[
            TextButton(
              onPressed: () async {
                final uris = widget.ledger.records
                    .where((r) => _pickedKeys.contains(r.key) && r.contentUri.isNotEmpty)
                    .map((r) => r.contentUri)
                    .toList();
                if (uris.isNotEmpty) {
                  await AndroidPlatformBridge.shareMediaUris(uris);
                }
                if (mounted) {
                  setState(() {
                    _shareMode = false;
                    _pickedKeys.clear();
                  });
                }
              },
              child: Text('发送', style: TextStyle(color: t.accent, fontWeight: FontWeight.w700)),
            ),
            TextButton(
              onPressed: () => setState(() {
                _shareMode = false;
                _pickedKeys.clear();
              }),
              child: Text('取消', style: TextStyle(color: t.inkSecondary)),
            ),
          ],
          IconButton(
            tooltip: '清空记录',
            icon: Icon(Icons.delete_sweep_outlined, color: t.inkSecondary),
            onPressed: widget.ledger.records.isEmpty
                ? null
                : () async {
                    widget.ledger.clear();
                    await widget.onPersist();
                    if (mounted) setState(() {});
                  },
          ),
        ],
      ),
      body: widget.ledger.records.isEmpty
          ? Center(child: Text('暂无已传输记录', style: TextStyle(color: t.inkMuted)))
          : ListView(
              padding: const EdgeInsets.all(12),
              children: [
                for (final g in groups)
                  if (g.records.isNotEmpty)
                    ExpansionTile(
                      initiallyExpanded: g.label == '今天' || g.label == '昨天',
                      title: Text(
                        '${g.label} · ${g.count} 项 (${g.totalMb.toStringAsFixed(1)} MB)',
                        style: TextStyle(color: t.ink, fontSize: 13.5, fontWeight: FontWeight.w600),
                      ),
                      iconColor: t.accent,
                      collapsedIconColor: t.inkSecondary,
                      children: [
                        for (final r in g.records) _buildRow(t, r),
                      ],
                    ),
              ],
            ),
    );
  }

  Widget _buildRow(IosGlassTokens t, LedgerRecord r) {
    final picked = _pickedKeys.contains(r.key);
    final isVideo = r.format == 'MOV';
    final cacheExists = r.localCachePath.isNotEmpty && File(r.localCachePath).existsSync();

    return ListTile(
      dense: true,
      leading: _shareMode
          ? Icon(
              picked ? Icons.check_circle : Icons.radio_button_unchecked,
              color: picked ? t.accent : t.inkMuted,
            )
          : Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: t.glassFillSunken,
                borderRadius: BorderRadius.circular(8),
              ),
              clipBehavior: Clip.antiAlias,
              child: cacheExists && !isVideo && r.format != 'NEF'
                  ? Image.file(File(r.localCachePath), fit: BoxFit.cover)
                  : Center(
                      child: Text(
                        r.format,
                        style: TextStyle(color: t.accent, fontSize: 10, fontWeight: FontWeight.w700),
                      ),
                    ),
            ),
      title: Text(r.filename, style: TextStyle(color: t.ink, fontSize: 13)),
      subtitle: Text(
        '${(r.sizeBytes / (1024 * 1024)).toStringAsFixed(1)} MB · ${r.transferredAt.hour.toString().padLeft(2, '0')}:${r.transferredAt.minute.toString().padLeft(2, '0')}${r.hasGps ? ' · 📍 ${r.gpsSummary}' : ''}',
        style: TextStyle(color: r.hasGps ? t.accent : t.inkMuted, fontSize: 11),
      ),
      trailing: _shareMode
          ? null
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (isVideo && widget.onOpenVideoLut != null)
                  IconButton(
                    icon: Icon(Icons.movie_filter, color: t.accent, size: 18),
                    onPressed: () => widget.onOpenVideoLut!(r),
                  )
                else if (!isVideo && widget.onOpenDarkroom != null)
                  IconButton(
                    icon: Icon(Icons.auto_fix_high, color: t.accent, size: 18),
                    onPressed: () => widget.onOpenDarkroom!(r),
                  ),
                IconButton(
                  icon: Icon(Icons.delete_outline, color: t.inkMuted, size: 18),
                  onPressed: () async {
                    widget.ledger.remove(r);
                    await widget.onPersist();
                    if (mounted) setState(() {});
                  },
                ),
              ],
            ),
      onTap: _shareMode
          ? () => setState(() {
                if (picked) {
                  _pickedKeys.remove(r.key);
                } else {
                  _pickedKeys.add(r.key);
                }
              })
          : null,
    );
  }
}
