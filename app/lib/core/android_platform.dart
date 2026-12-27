import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';

import 'live_photo.dart';

/// Native Android platform bridge (`com.halolab.z30/platform`) for camera hotspot Wi-Fi
/// socket binding, zero-dependency WAV playback, and MediaStore gallery export.
class AndroidPlatformBridge {
  static const MethodChannel _ch = MethodChannel('com.halolab.z30/platform');
  static String? cachedAppFilesDir;

  static bool get isAndroid => Platform.isAndroid;

  static Future<void> warmUp() async {
    if (!Platform.isAndroid) return;
    try {
      cachedAppFilesDir = await _ch.invokeMethod<String>('getAppFilesDir');
    } catch (_) {}
  }

  static Future<bool> openUrl(String url) async {
    if (!Platform.isAndroid || url.trim().isEmpty) return false;
    try {
      return (await _ch.invokeMethod<bool>('openUrl', {'url': url.trim()})) ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Binds process TCP sockets to the Wi-Fi network so Nikon Z30 hotspot IP (`192.168.1.1`)
  /// is never hijacked by cellular 4G/5G routing.
  static Future<bool> bindWifiNetwork() async {
    if (!Platform.isAndroid) return false;
    try {
      return (await _ch.invokeMethod<bool>('bindWifiNetwork')) ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> unbindWifiNetwork() async {
    if (!Platform.isAndroid) return;
    try {
      await _ch.invokeMethod<bool>('unbindWifiNetwork');
    } catch (_) {}
  }

  /// True on Android when the app is bound to an offline camera hotspot Wi-Fi
  /// or the currently active Wi-Fi lacks validated internet access.
  static Future<bool> isOfflineWifiActive() async {
    if (!Platform.isAndroid) return false;
    try {
      return (await _ch.invokeMethod<bool>('isOfflineWifiActive')) ?? false;
    } catch (_) {
      return false;
    }
  }

  static bool _isPublicHttpUrl(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) return false;
    final host = uri.host.toLowerCase();
    if (host.isEmpty || host == 'localhost' || host == '::1') return false;
    if (host.startsWith('127.') || host.startsWith('10.') || host.startsWith('192.168.')) {
      return false;
    }
    final m172 = RegExp(r'^172\.(\d+)\.').firstMatch(host);
    if (m172 != null) {
      final second = int.tryParse(m172.group(1) ?? '') ?? 0;
      if (second >= 16 && second <= 31) return false;
    }
    return true;
  }

  /// Runs an external HTTP/HTTPS request that stays working while Wi-Fi is connected
  /// to the offline Nikon Z30 camera hotspot by routing public endpoints over cellular.
  static Future<({int statusCode, String body, String via})> smartExternalHttp({
    required String url,
    String method = 'GET',
    Map<String, String> headers = const {},
    String? body,
    Duration connectTimeout = const Duration(seconds: 15),
    Duration readTimeout = const Duration(seconds: 65),
  }) async {
    final canUseCellular = Platform.isAndroid && _isPublicHttpUrl(url);
    if (canUseCellular && await isOfflineWifiActive()) {
      return _httpRequestCellular(
        url: url,
        method: method,
        headers: headers,
        body: body,
        connectTimeout: connectTimeout,
        readTimeout: readTimeout,
      );
    }

    final client = HttpClient()
      ..connectionTimeout = connectTimeout
      ..findProxy = (_) => 'DIRECT';
    try {
      final upper = method.toUpperCase();
      final req = await (upper == 'POST'
              ? client.postUrl(Uri.parse(url))
              : client.getUrl(Uri.parse(url)))
          .timeout(connectTimeout + const Duration(seconds: 5));
      headers.forEach((k, v) => req.headers.set(k, v));
      if (body != null && upper == 'POST') {
        req.add(utf8.encode(body));
      }
      final resp = await req.close().timeout(readTimeout);
      final respBody = await utf8.decoder.bind(resp).join();
      return (statusCode: resp.statusCode, body: respBody, via: 'default');
    } on SocketException catch (e) {
      if (!canUseCellular) rethrow;
      try {
        return await _httpRequestCellular(
          url: url,
          method: method,
          headers: headers,
          body: body,
          connectTimeout: connectTimeout,
          readTimeout: readTimeout,
        );
      } on StateError {
        rethrow;
      } catch (_) {
        throw StateError('网络不可达：${e.message}（若手机连着相机 Wi-Fi，请确认已开启移动数据流量）');
      }
    } finally {
      client.close(force: true);
    }
  }

  static Future<({int statusCode, String body, String via})> _httpRequestCellular({
    required String url,
    required String method,
    required Map<String, String> headers,
    String? body,
    required Duration connectTimeout,
    required Duration readTimeout,
  }) async {
    try {
      final raw = await _ch.invokeMethod<Map<dynamic, dynamic>>('httpRequestCellular', {
        'url': url,
        'method': method.toUpperCase(),
        'headers': headers,
        if (body != null) 'body': body,
        'connectTimeoutMs': connectTimeout.inMilliseconds,
        'readTimeoutMs': readTimeout.inMilliseconds,
      });
      if (raw == null) {
        throw StateError('蜂窝网络通道未返回响应');
      }
      return (
        statusCode: (raw['statusCode'] as num?)?.toInt() ?? 0,
        body: (raw['body'] as String?) ?? '',
        via: (raw['via'] as String?) ?? 'cellular',
      );
    } on PlatformException catch (e) {
      if (e.code == 'NO_CELLULAR') {
        throw StateError(e.message ?? '未检测到可用的移动数据网络，请确认已开启手机流量，或暂时断开相机 Wi-Fi');
      }
      throw StateError('移动数据请求失败：${e.message ?? e.code}');
    }
  }

  static Future<bool> playWavMemory(Uint8List wavBytes) async {
    if (!Platform.isAndroid || wavBytes.length <= 44) return false;
    try {
      return (await _ch.invokeMethod<bool>('playWavMemory', {'bytes': wavBytes})) ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> stopWav() async {
    if (!Platform.isAndroid) return;
    try {
      await _ch.invokeMethod<bool>('stopWav');
    } catch (_) {}
  }

  /// Saves a transferred image/RAW/video straight into Android system gallery / Downloads
  /// via MediaStore (`Pictures/HaloLabZ30`, `Movies/HaloLabZ30`, or `Download/HaloLabZ30`).
  static Future<String?> saveMediaToGallery(String filename, Uint8List bytes) async {
    if (!Platform.isAndroid) return null;
    final lower = filename.toLowerCase();
    final mime = lower.endsWith('.jpg') || lower.endsWith('.jpeg')
        ? 'image/jpeg'
        : lower.endsWith('.png')
            ? 'image/png'
            : lower.endsWith('.mp4')
                ? 'video/mp4'
                : lower.endsWith('.mov')
                    ? 'video/quicktime'
                    : 'application/octet-stream';
    final outBytes = mime == 'image/jpeg' ? LivePhotoParser.normalizeForGallery(bytes) : bytes;
    try {
      return await _ch.invokeMethod<String>('saveMediaToGallery', {
        'filename': filename,
        'bytes': outBytes,
        'mimeType': mime,
      });
    } catch (_) {
      return null;
    }
  }

  /// Lists attached USB-C OTG PTP/Nikon cameras.
  static Future<List<Map<String, dynamic>>> usbListCameras() async {
    if (!Platform.isAndroid) return const [];
    try {
      final raw = await _ch.invokeMethod<List<dynamic>>('usbListCameras');
      if (raw == null) return const [];
      return raw.whereType<Map>().map((m) => Map<String, dynamic>.from(m)).toList();
    } catch (_) {
      return const [];
    }
  }

  static Future<String> usbConnect([String? deviceName]) async {
    final label = await _ch.invokeMethod<String>('usbConnect', {
      if (deviceName != null) 'deviceName': deviceName,
    });
    return label ?? 'Nikon Z30 (USB)';
  }

  static Future<void> usbDisconnect() async {
    if (!Platform.isAndroid) return;
    try {
      await _ch.invokeMethod<bool>('usbDisconnect');
    } catch (_) {}
  }

  /// Fast native Android USB stream download for Live Photo (`0x9F87`) straight to cache / gallery.
  static Future<({String path, String? saved, int bytes})> usbDownloadLive({
    required int folderNum,
    required int fileNum,
    required int totalSize,
    required String filename,
    bool saveToGallery = false,
    int chunkSize = 256 * 1024,
  }) async {
    final res = await _ch.invokeMethod<Map<dynamic, dynamic>>('usbDownloadLive', {
      'folderNum': folderNum,
      'fileNum': fileNum,
      'totalSize': totalSize,
      'filename': filename,
      'saveToGallery': saveToGallery,
      'chunkSize': chunkSize,
    });
    if (res == null) {
      throw const FormatException('USB 实况下载未返回结果');
    }
    return (
      path: res['path'] as String? ?? '',
      saved: res['saved'] as String?,
      bytes: (res['bytes'] as num?)?.toInt() ?? 0,
    );
  }

  static Future<({int code, List<int> params, Uint8List data})> usbCommand({
    required int opcode,
    List<int> params = const [],
    Uint8List? sendData,
    Duration timeout = const Duration(seconds: 12),
  }) async {
    final res = await _ch.invokeMethod<Map<dynamic, dynamic>>('usbCommand', {
      'opcode': opcode,
      'params': params,
      'sendData': sendData,
      'timeoutMs': timeout.inMilliseconds,
    });
    if (res == null) {
      throw const FormatException('USB 相机未返回响应');
    }
    final code = (res['code'] as num?)?.toInt() ?? 0x2002;
    final outParams = (res['params'] as List<dynamic>? ?? const []).map((e) => (e as num).toInt()).toList();
    final data = (res['data'] as Uint8List?) ?? Uint8List(0);
    return (code: code, params: outParams, data: data);
  }
}
