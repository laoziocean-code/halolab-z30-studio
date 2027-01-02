import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'portrait_models.dart';

/// `.portrait.json` 本地 sidecar 持久化存储。
///
/// 路径：`%APPDATA%\HaloLabZ30Studio\portrait_cache\<sha1>.portrait.json`
/// 同一目标文件串行写入 + 唯一 `.tmp` 名 + `rename` 原子替换（不预先删除目标），
/// 并丢弃低于已排队最高 revision 的旧保存请求。
class PortraitSidecarStore {
  PortraitSidecarStore({Directory? baseDir}) : _overrideBaseDir = baseDir;

  final Directory? _overrideBaseDir;

  final Map<String, Future<void>> _queues = <String, Future<void>>{};
  final Map<String, int> _lastQueuedRevision = <String, int>{};
  static int _tmpSeq = 0;

  Directory get cacheDir {
    final override = _overrideBaseDir;
    if (override != null) return override;
    final appData = Platform.environment['APPDATA'] ??
        Platform.environment['HOME'] ??
        Directory.systemTemp.path;
    final sep = Platform.pathSeparator;
    return Directory('$appData${sep}HaloLabZ30Studio${sep}portrait_cache');
  }

  String _hashForSource(String sourcePath) {
    final normalized = sourcePath.trim().replaceAll('/', '\\').toLowerCase();
    return sha1.convert(utf8.encode(normalized)).toString();
  }

  File fileFor(String sourcePath) {
    final sep = Platform.pathSeparator;
    return File('${cacheDir.path}$sep${_hashForSource(sourcePath)}.portrait.json');
  }

  Future<PortraitEditState?> load(String sourcePath) async {
    final f = fileFor(sourcePath);
    if (!await f.exists()) return null;
    try {
      final raw = await f.readAsString();
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      return PortraitEditState.fromJson(Map<String, dynamic>.from(decoded));
    } catch (_) {
      return null;
    }
  }

  Future<File> save(
    String sourcePath,
    PortraitEditState state, {
    String? sourceSha256,
  }) {
    final target = fileFor(sourcePath);
    final key = target.path;
    final prevQueued = _lastQueuedRevision[key];
    if (prevQueued != null && state.revision < prevQueued) {
      return Future<File>.value(target);
    }
    _lastQueuedRevision[key] = state.revision;

    final content = state.toJsonString(
      sourcePath: sourcePath,
      sourceSha256: sourceSha256,
    );
    final seq = ++_tmpSeq;
    final completer = Completer<File>();

    final prev = _queues[key] ?? Future<void>.value();
    final next = prev.catchError((Object _) {}).then((_) async {
      try {
        await target.parent.create(recursive: true);
        final tmp = File('${target.path}.${pid}.$seq.tmp');
        try {
          await tmp.writeAsString(content, flush: true);
          await tmp.rename(target.path);
          completer.complete(target);
        } catch (e, st) {
          if (await tmp.exists()) {
            try {
              await tmp.delete();
            } catch (_) {}
          }
          completer.completeError(e, st);
        }
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    _queues[key] = next.catchError((Object _) {});
    return completer.future;
  }
}
