import 'portrait_models.dart';

/// 人像暗房 100 步快照 Undo/Redo 历史栈，支持连续滑块拖动 800ms 自动合并。
class PortraitHistory {
  PortraitHistory({
    PortraitEditState initial = const PortraitEditState(),
    this.maxSteps = 100,
    this.mergeWindow = const Duration(milliseconds: 800),
    DateTime Function()? clock,
  })  : _clock = clock ?? DateTime.now,
        _entries = [initial];

  final int maxSteps;
  final Duration mergeWindow;
  final DateTime Function() _clock;

  final List<PortraitEditState> _entries;
  int _cursor = 0;
  String? _lastCoalesceKey;
  DateTime? _lastCommitAt;

  PortraitEditState get current => _entries[_cursor];
  int get length => _entries.length;
  bool get canUndo => _cursor > 0;
  bool get canRedo => _cursor < _entries.length - 1;

  /// 提交一个新编辑快照。
  /// 若 [coalesceKey] 非空且与上一次提交相同，且时间间隔 <= [mergeWindow]，则合并覆盖当前栈顶。
  void push(PortraitEditState next, {String? coalesceKey}) {
    final now = _clock();
    final canMerge = coalesceKey != null &&
        coalesceKey.isNotEmpty &&
        coalesceKey == _lastCoalesceKey &&
        _lastCommitAt != null &&
        now.difference(_lastCommitAt!) <= mergeWindow &&
        _cursor > 0 &&
        _cursor == _entries.length - 1;

    if (canMerge) {
      _entries[_cursor] = next;
      _lastCommitAt = now;
      return;
    }

    if (_cursor < _entries.length - 1) {
      _entries.removeRange(_cursor + 1, _entries.length);
    }
    _entries.add(next);
    if (_entries.length > maxSteps) {
      final drop = _entries.length - maxSteps;
      _entries.removeRange(0, drop);
    }
    _cursor = _entries.length - 1;
    _lastCoalesceKey = coalesceKey;
    _lastCommitAt = now;
  }

  /// 立即撤销一步。
  PortraitEditState? undo() {
    if (!canUndo) return null;
    _cursor -= 1;
    _lastCoalesceKey = null;
    _lastCommitAt = null;
    return _entries[_cursor];
  }

  /// 立即重做一步。
  PortraitEditState? redo() {
    if (!canRedo) return null;
    _cursor += 1;
    _lastCoalesceKey = null;
    _lastCommitAt = null;
    return _entries[_cursor];
  }

  /// 切换照片或从 `.portrait.json` 恢复时重置栈。
  void reset(PortraitEditState initial) {
    _entries
      ..clear()
      ..add(initial);
    _cursor = 0;
    _lastCoalesceKey = null;
    _lastCommitAt = null;
  }
}
