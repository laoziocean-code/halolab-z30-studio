import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

import 'live_photo.dart';

/// Native Android platform bridge (`com.halolab.z30/platform`) for camera hotspot Wi-Fi
/// socket binding, zero-dependency WAV playback, and MediaStore gallery export.
class AndroidPlatformBridge {
  static const MethodChannel _ch = MethodChannel('com.halolab.z30/platform');
  static String? cachedAppFilesDir;

  static bool get isAndroid => Platform.isAndroid;

  static Future<void> warmUp() async {
    await getAppFilesDir();
  }

  static Future<String?> getAppFilesDir() async {
    if (cachedAppFilesDir != null && cachedAppFilesDir!.isNotEmpty) {
      return cachedAppFilesDir;
    }
    if (!Platform.isAndroid) {
      cachedAppFilesDir = Directory.systemTemp.path;
      return cachedAppFilesDir;
    }
    try {
      cachedAppFilesDir = await _ch.invokeMethod<String>('getAppFilesDir');
    } catch (_) {}
    return cachedAppFilesDir;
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

  /// Returns active non-cellular IPv4 interfaces (Wi-Fi / phone hotspot `/24` prefixes).
  static Future<List<({String name, String ip, String prefix})>> getLocalIpv4Subnets() async {
    if (!Platform.isAndroid) return const [];
    try {
      final raw = await _ch.invokeMethod<List<dynamic>>('getLocalIpv4Subnets');
      if (raw == null) return const [];
      return raw
          .whereType<Map>()
          .map((m) => (
                name: m['name']?.toString() ?? '',
                ip: m['ip']?.toString() ?? '',
                prefix: m['prefix']?.toString() ?? '',
              ))
          .where((e) => e.prefix.isNotEmpty)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  static Future<bool> openHotspotSettings() async {
    if (!Platform.isAndroid) return false;
    try {
      return (await _ch.invokeMethod<bool>('openHotspotSettings')) ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<String> openBatteryOptimizationSettings() async {
    if (!Platform.isAndroid) return 'unsupported';
    try {
      final res = await _ch.invokeMethod<dynamic>('openBatteryOptimizationSettings');
      if (res is String) return res;
      if (res == true) return 'requested';
      return 'failed';
    } catch (_) {
      return 'failed';
    }
  }

  static Future<bool> openBluetoothInfoSettings() async {
    if (!Platform.isAndroid) return false;
    try {
      return (await _ch.invokeMethod<bool>('openBluetoothInfoSettings')) ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> setSystemBarAppearance({required bool isLight}) async {
    if (!Platform.isAndroid) return false;
    try {
      return (await _ch.invokeMethod<bool>('setSystemBarAppearance', {'isLight': isLight})) ?? false;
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
  static Future<String?> saveMediaToGallery(
    String filename,
    Uint8List bytes, {
    double? gpsLat,
    double? gpsLng,
    double? gpsAlt,
  }) async {
    final res = await saveMediaToGalleryV2(
      filename,
      bytes,
      gpsLat: gpsLat,
      gpsLng: gpsLng,
      gpsAlt: gpsAlt,
    );
    return res?.savedPath;
  }

  static Future<({String savedPath, String contentUri})?> saveMediaToGalleryV2(
    String filename,
    Uint8List bytes, {
    double? gpsLat,
    double? gpsLng,
    double? gpsAlt,
  }) async {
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
      final raw = await _ch.invokeMethod<Map<dynamic, dynamic>>('saveMediaToGalleryV2', {
        'filename': filename,
        'bytes': outBytes,
        'mimeType': mime,
        if (gpsLat != null) 'gpsLat': gpsLat,
        if (gpsLng != null) 'gpsLng': gpsLng,
        if (gpsAlt != null) 'gpsAlt': gpsAlt,
      });
      if (raw == null) return null;
      return (
        savedPath: raw['savedPath']?.toString() ?? '',
        contentUri: raw['contentUri']?.toString() ?? '',
      );
    } catch (_) {
      return null;
    }
  }

  static Future<({double? lat, double? lng, double alt, double accuracy, int timestampMs, String? error})>
      getCurrentLocationDetailed() async {
    if (!Platform.isAndroid) {
      return (lat: null, lng: null, alt: 0.0, accuracy: 0.0, timestampMs: 0, error: 'unsupported');
    }
    try {
      final raw = await _ch.invokeMethod<Map<dynamic, dynamic>>('getCurrentLocation');
      if (raw == null) {
        return (lat: null, lng: null, alt: 0.0, accuracy: 0.0, timestampMs: 0, error: 'unavailable');
      }
      final err = raw['error']?.toString();
      final lat = (raw['lat'] as num?)?.toDouble();
      final lng = (raw['lng'] as num?)?.toDouble();
      if (lat == null || lng == null) {
        return (lat: null, lng: null, alt: 0.0, accuracy: 0.0, timestampMs: 0, error: err ?? 'unavailable');
      }
      return (
        lat: lat,
        lng: lng,
        alt: (raw['alt'] as num?)?.toDouble() ?? 0.0,
        accuracy: (raw['accuracy'] as num?)?.toDouble() ?? 0.0,
        timestampMs: (raw['timestampMs'] as num?)?.toInt() ?? 0,
        error: null,
      );
    } catch (e) {
      return (lat: null, lng: null, alt: 0.0, accuracy: 0.0, timestampMs: 0, error: e.toString());
    }
  }

  static Future<({double lat, double lng, double alt, double accuracy, int timestampMs})?>
      getCurrentLocation() async {
    final res = await getCurrentLocationDetailed();
    if (res.lat == null || res.lng == null) return null;
    return (
      lat: res.lat!,
      lng: res.lng!,
      alt: res.alt,
      accuracy: res.accuracy,
      timestampMs: res.timestampMs,
    );
  }

  static Future<void> startTransferForeground({required String title, required String text}) async {
    if (!Platform.isAndroid) return;
    try {
      await _ch.invokeMethod<bool>('startTransferForeground', {'title': title, 'text': text});
    } catch (_) {}
  }

  static Future<void> updateTransferForeground({required String title, required String text}) async {
    if (!Platform.isAndroid) return;
    try {
      await _ch.invokeMethod<bool>('updateTransferForeground', {'title': title, 'text': text});
    } catch (_) {}
  }

  static Future<void> stopTransferForeground() async {
    if (!Platform.isAndroid) return;
    try {
      await _ch.invokeMethod<bool>('stopTransferForeground');
    } catch (_) {}
  }

  static Future<bool> shareMediaUris(List<String> uris, {String mimeType = 'image/*'}) async {
    if (!Platform.isAndroid || uris.isEmpty) return false;
    try {
      return (await _ch.invokeMethod<bool>('shareMediaUris', {
            'uris': uris,
            'mimeType': mimeType,
          })) ??
          false;
    } catch (_) {
      return false;
    }
  }

  static Future<({bool launched, bool matchedSpektra})> openInExternalRawEditor(String filePath) async {
    if (!Platform.isAndroid || filePath.isEmpty) {
      return (launched: false, matchedSpektra: false);
    }
    try {
      final raw = await _ch.invokeMethod<Map<dynamic, dynamic>>('openInExternalRawEditor', {
        'filePath': filePath,
      });
      return (
        launched: raw?['launched'] == true,
        matchedSpektra: raw?['matchedSpektra'] == true,
      );
    } catch (_) {
      return (launched: false, matchedSpektra: false);
    }
  }

  static Future<Uint8List?> extractVideoThumbnail(String filePath) async {
    if (!Platform.isAndroid || filePath.isEmpty) return null;
    try {
      return await _ch.invokeMethod<Uint8List>('extractVideoThumbnail', {'filePath': filePath});
    } catch (_) {
      return null;
    }
  }

  static Future<bool> openVideoPlayer(String filePath) async {
    if (!Platform.isAndroid || filePath.isEmpty) return false;
    try {
      return await _ch.invokeMethod<bool>('openVideoPlayer', {'filePath': filePath}) ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<({String savedPath, String contentUri})?> exportGradedVideo({
    required String inputPath,
    String? lutPath,
    required String outFilename,
    double intensity = 1.0,
    double exposure = 0.0,
    double contrast = 1.0,
    double saturation = 1.0,
    double temp = 0.0,
    double highlights = 0.0,
    double shadows = 0.0,
    double vignette = 0.0,
  }) async {
    if (!Platform.isAndroid || inputPath.isEmpty) return null;
    try {
      final raw = await _ch.invokeMethod<Map<dynamic, dynamic>>('exportGradedVideo', {
        'inputPath': inputPath,
        if (lutPath != null) 'lutPath': lutPath,
        'outFilename': outFilename,
        'intensity': intensity,
        'exposure': exposure,
        'contrast': contrast,
        'saturation': saturation,
        'temp': temp,
        'highlights': highlights,
        'shadows': shadows,
        'vignette': vignette,
      });
      if (raw == null) return null;
      return (
        savedPath: raw['savedPath']?.toString() ?? '',
        contentUri: raw['contentUri']?.toString() ?? '',
      );
    } catch (_) {
      return null;
    }
  }

  static Future<({int progress, String state, String error})> getVideoExportProgress() async {
    if (!Platform.isAndroid) return (progress: 0, state: 'idle', error: '');
    try {
      final raw = await _ch.invokeMethod<Map<dynamic, dynamic>>('getVideoExportProgress');
      return (
        progress: (raw?['progress'] as num?)?.toInt() ?? 0,
        state: raw?['state']?.toString() ?? 'idle',
        error: raw?['error']?.toString() ?? '',
      );
    } catch (_) {
      return (progress: 0, state: 'idle', error: '');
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
