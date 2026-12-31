import 'package:flutter/material.dart';

/// 3-column photo grid supporting smooth single-finger swipe multi-selection
/// with automatic viewport edge scrolling (top/bottom 64px zones).
class DragSelectGrid extends StatefulWidget {
  const DragSelectGrid({
    super.key,
    required this.itemCount,
    required this.selectionMode,
    required this.isSelected,
    required this.onToggleSelect,
    required this.onSetSelect,
    required this.itemBuilder,
    this.crossAxisCount = 3,
    this.spacing = 6,
    this.childAspectRatio = 1.0,
    this.padding = const EdgeInsets.fromLTRB(12, 8, 12, 120),
    this.controller,
  });

  final int itemCount;
  final bool selectionMode;
  final bool Function(int index) isSelected;
  final void Function(int index) onToggleSelect;
  final void Function(int index, bool value) onSetSelect;
  final Widget Function(BuildContext context, int index) itemBuilder;
  final int crossAxisCount;
  final double spacing;
  final double childAspectRatio;
  final EdgeInsets padding;
  final ScrollController? controller;

  @override
  State<DragSelectGrid> createState() => _DragSelectGridState();
}

class _DragSelectGridState extends State<DragSelectGrid> {
  final GlobalKey _gridKey = GlobalKey();
  ScrollController? _internalController;
  bool _dragging = false;
  bool _dragTargetValue = true;
  int _lastIndex = -1;

  ScrollController get _scroll => widget.controller ?? (_internalController ??= ScrollController());

  @override
  void dispose() {
    _internalController?.dispose();
    super.dispose();
  }

  int? _hitTestIndex(Offset globalPos) {
    final box = _gridKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return null;
    final local = box.globalToLocal(globalPos);
    final innerW = box.size.width - widget.padding.left - widget.padding.right;
    if (innerW <= 0) return null;
    final colW = (innerW - widget.spacing * (widget.crossAxisCount - 1)) / widget.crossAxisCount;
    final cellH = colW / widget.childAspectRatio;
    final x = local.dx - widget.padding.left;
    final y = local.dy + (_scroll.hasClients ? _scroll.offset : 0.0) - widget.padding.top;
    if (x < 0 || y < 0) return null;
    final col = (x / (colW + widget.spacing)).floor();
    final row = (y / (cellH + widget.spacing)).floor();
    if (col < 0 || col >= widget.crossAxisCount || row < 0) return null;
    final idx = row * widget.crossAxisCount + col;
    if (idx < 0 || idx >= widget.itemCount) return null;
    return idx;
  }

  void _maybeAutoScroll(Offset globalPos) {
    if (!_scroll.hasClients) return;
    final box = _gridKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    final localY = box.globalToLocal(globalPos).dy;
    final h = box.size.height;
    const zone = 64.0;
    double delta = 0;
    if (localY < zone) {
      delta = -8.0 - 6.0 * (1.0 - (localY / zone).clamp(0.0, 1.0));
    } else if (localY > h - zone) {
      delta = 8.0 + 6.0 * ((localY - (h - zone)) / zone).clamp(0.0, 1.0);
    }
    if (delta != 0) {
      final target = (_scroll.offset + delta).clamp(0.0, _scroll.position.maxScrollExtent);
      _scroll.jumpTo(target);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: (e) {
        if (!widget.selectionMode) return;
        final idx = _hitTestIndex(e.position);
        if (idx == null) return;
        _dragging = true;
        _lastIndex = idx;
        _dragTargetValue = !widget.isSelected(idx);
        widget.onSetSelect(idx, _dragTargetValue);
      },
      onPointerMove: (e) {
        if (!_dragging || !widget.selectionMode) return;
        _maybeAutoScroll(e.position);
        final idx = _hitTestIndex(e.position);
        if (idx == null || idx == _lastIndex) return;
        final from = _lastIndex < 0 ? idx : _lastIndex;
        final lo = from < idx ? from : idx;
        final hi = from < idx ? idx : from;
        for (var i = lo; i <= hi; i++) {
          widget.onSetSelect(i, _dragTargetValue);
        }
        _lastIndex = idx;
      },
      onPointerUp: (_) {
        _dragging = false;
        _lastIndex = -1;
      },
      onPointerCancel: (_) {
        _dragging = false;
        _lastIndex = -1;
      },
      child: GridView.builder(
        key: _gridKey,
        controller: _scroll,
        physics: _dragging ? const NeverScrollableScrollPhysics() : const AlwaysScrollableScrollPhysics(),
        padding: widget.padding,
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: widget.crossAxisCount,
          crossAxisSpacing: widget.spacing,
          mainAxisSpacing: widget.spacing,
          childAspectRatio: widget.childAspectRatio,
        ),
        itemCount: widget.itemCount,
        itemBuilder: widget.itemBuilder,
      ),
    );
  }
}
