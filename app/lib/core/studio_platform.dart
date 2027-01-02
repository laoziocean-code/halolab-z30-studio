import 'dart:io';

import 'package:flutter/services.dart';

import 'android_platform.dart';
import 'native_core.dart';
import 'onnx_eye.dart';
import 'portrait_engine_client.dart';

/// Unified semantic platform & capability layer for HaloLab Z30 Studio
/// (Windows / macOS / Android / iOS / HarmonyOS NEXT).
///
/// Replaces scattered `Platform.isWindows` / `Platform.isAndroid` checks with
/// capability queries so new platforms inherit features consistently.
class StudioPlatform {
  StudioPlatform._();

  static const MethodChannel _desktopChannel = MethodChannel('com.halolab.z30/desktop');

  static bool get isWindows => Platform.isWindows;
  static bool get isMacOS => Platform.isMacOS;
  static bool get isLinux => Platform.isLinux;
  static bool get isAndroid => Platform.isAndroid;
  static bool get isIOS => Platform.isIOS;

  /// OpenHarmony / HarmonyOS NEXT runtime marker (populated when built via flutter_flutter OHOS).
  static bool get isOhos =>
      Platform.operatingSystem.toLowerCase() == 'ohos' ||
      Platform.operatingSystem.toLowerCase().contains('harmony');

  static bool get isDesktop => isWindows || isMacOS || isLinux;
  static bool get isMobile => isAndroid || isIOS || isOhos;

  // ── Feature capability flags ────────────────────────────────────────────────

  /// Direct USB-C OTG PTP bulk transport (Android UsbManager / HarmonyOS usbManager).
  static bool get supportsUsbPtp => isAndroid || isOhos;

  /// Auto-scanning mounted removable SD card volumes (`D:\..Z:\` on Windows, `/Volumes/*` on macOS).
  static bool get supportsSdCardVolumeScan => isWindows || isMacOS;

  /// Folder-picker SD card access (desktop + iOS USB-C card reader via Files).
  static bool get supportsSdCardFolderPicker => isDesktop || isIOS;

  /// Local ONNX eye-state & aesthetic scoring bridge (`z30_onnx_eye.dll` / `libz30_onnx_eye.dylib`).
  static bool get supportsLocalOnnx => isWindows || isMacOS;

  /// Standalone Rust + ONNX Portrait Darkroom engine subprocess (`halolab-portrait-engine`).
  static bool get supportsPortraitEngine => isWindows || isMacOS;

  /// External Spektra Studio native host bridge (currently Windows-only).
  static bool get supportsSpektraHost => isWindows;

  /// Native hardware-accelerated video LUT preview & export (Android Media3 / iOS AVFoundation+Metal).
  static bool get supportsVideoLut => isAndroid || isIOS;

  /// Android-specific Wi-Fi socket binding & cellular fallback bypass for offline camera AP.
  static bool get supportsCellularBypass => isAndroid;

  /// Android foreground service keep-alive during bulk transfers.
  static bool get supportsForegroundService => isAndroid;

  // ── User-facing platform labels & dynamic library names ────────────────────

  static String get osDisplayName {
    if (isWindows) return 'Windows';
    if (isMacOS) return 'macOS';
    if (isIOS) return 'iOS';
    if (isOhos) return 'HarmonyOS';
    if (isAndroid) return 'Android';
    return Platform.operatingSystem;
  }

  static String get coreLibraryName {
    if (isWindows) return 'z30_core_api.dll';
    if (isMacOS) return 'libz30_core_api.dylib';
    if (isIOS) return 'z30_core_api.framework';
    return 'libz30_core_api.so';
  }

  static String get onnxBridgeLibraryName {
    if (isWindows) return 'z30_onnx_eye.dll';
    if (isMacOS) return 'libz30_onnx_eye.dylib';
    return 'libz30_onnx_eye.so';
  }

  static String get onnxRuntimeLibraryName {
    if (isWindows) return 'onnxruntime.dll';
    if (isMacOS) return 'libonnxruntime.dylib';
    return 'libonnxruntime.so';
  }

  static String get portraitExecutableName =>
      isWindows ? 'halolab-portrait-engine.exe' : 'halolab-portrait-engine';

  static String get trashLabel => isMacOS ? 'macOS 废纸篓' : 'Windows 系统回收站';

  // ── Standard directories & bundle paths ────────────────────────────────────

  /// Persistent app support directory:
  /// - Windows: `%APPDATA%\HaloLabZ30Studio` (preserves existing user settings)
  /// - macOS: `~/Library/Application Support/HaloLabZ30Studio`
  /// - Mobile: platform app files dir
  static String get appSupportDir {
    final sep = Platform.pathSeparator;
    if (isMobile) {
      return AndroidPlatformBridge.cachedAppFilesDir ?? Directory.systemTemp.path;
    }
    if (isMacOS) {
      final home = Platform.environment['HOME'] ?? '.';
      return '$home${sep}Library${sep}Application Support${sep}HaloLabZ30Studio';
    }
    final base = Platform.environment['APPDATA'] ?? Platform.environment['HOME'] ?? '.';
    return '$base${sep}HaloLabZ30Studio';
  }

  /// Resolves `<App.app>/Contents` when running from a macOS `.app` bundle, or `null` otherwise.
  static String? get macOsBundleContentsDir {
    if (!isMacOS) return null;
    final exeDir = File(Platform.resolvedExecutable).parent;
    if (exeDir.path.endsWith('/Contents/MacOS')) {
      return exeDir.parent.path;
    }
    return null;
  }

  static String? get macOsBundleFrameworksDir {
    final contents = macOsBundleContentsDir;
    return contents == null ? null : '$contents/Frameworks';
  }

  static String? get macOsBundleResourcesDir {
    final contents = macOsBundleContentsDir;
    return contents == null ? null : '$contents/Resources';
  }

  /// Moves files into the native OS Recycle Bin / Trash when supported.
  /// Returns `null` on success, or an error message if the OS trash command failed.
  static Future<String?> moveFilesToTrash(List<String> paths) async {
    if (paths.isEmpty) return null;
    if (isWindows) {
      final escaped = paths.map((p) => "'${p.replaceAll("'", "''")}'").join(',');
      final script = "Add-Type -AssemblyName Microsoft.VisualBasic; "
          "foreach (\$f in @($escaped)) { "
          "if (Test-Path -LiteralPath \$f) { "
          "[Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile(\$f, 'OnlyErrorDialogs', 'SendToRecycleBin') "
          "} }";
      final res = await Process.run(
        'powershell.exe',
        ['-NoProfile', '-NonInteractive', '-Command', script],
      );
      if (res.exitCode != 0) {
        return '移入回收站失败：${res.stderr}';
      }
      return null;
    }

    if (isMacOS) {
      // 1) Prefer native Cocoa FileManager.default.trashItem (instant, zero Finder permission prompt).
      try {
        final ok = await _desktopChannel.invokeMethod<bool>('trashFiles', {'paths': paths});
        if (ok == true) return null;
      } catch (_) {}

      // 2) Fallback: AppleScript Finder trash.
      for (final p in paths) {
        if (!File(p).existsSync()) continue;
        final escaped = p.replaceAll('\\', '\\\\').replaceAll('"', '\\"');
        final res = await Process.run(
          'osascript',
          ['-e', 'tell application "Finder" to delete POSIX file "$escaped"'],
        );
        if (res.exitCode != 0) {
          // 3) Final fallback: sibling _淘汰回收 folder so user data is never lost.
          final f = File(p);
          if (f.existsSync()) {
            final dir = Directory('${f.parent.path}${Platform.pathSeparator}_淘汰回收');
            dir.createSync(recursive: true);
            final name = p.split(Platform.pathSeparator).last;
            await f.rename('${dir.path}${Platform.pathSeparator}$name');
          }
        }
      }
      return null;
    }

    for (final p in paths) {
      final f = File(p);
      if (!f.existsSync()) continue;
      final dir = Directory('${f.parent.path}${Platform.pathSeparator}_淘汰回收');
      dir.createSync(recursive: true);
      final name = p.split(Platform.pathSeparator).last;
      await f.rename('${dir.path}${Platform.pathSeparator}$name');
    }
    return null;
  }

  /// Collects a privacy-safe diagnostic report for cross-platform community troubleshooting.
  static Future<String> buildDiagnosticsReport({
    required List<String> recentLogs,
    String? connectionMode,
    String? cameraHost,
    String? staHost,
    bool? isConnected,
    String? portraitModelsDir,
  }) async {
    final buf = StringBuffer();
    buf.writeln('=== HaloLab Z30 Studio Diagnostics Report ===');
    buf.writeln('GeneratedAt: ${DateTime.now().toIso8601String()}');
    buf.writeln('OS: $osDisplayName (${Platform.operatingSystem} ${Platform.operatingSystemVersion})');
    buf.writeln('Processors: ${Platform.numberOfProcessors}');
    buf.writeln('Executable: ${Platform.resolvedExecutable}');
    buf.writeln('AppSupportDir: $appSupportDir');
    if (macOsBundleContentsDir != null) {
      buf.writeln('MacBundleContents: $macOsBundleContentsDir');
    }
    buf.writeln(
      'Capabilities: desktop=$isDesktop mobile=$isMobile usbPtp=$supportsUsbPtp '
      'sdScan=$supportsSdCardVolumeScan onnx=$supportsLocalOnnx '
      'portrait=$supportsPortraitEngine videoLut=$supportsVideoLut',
    );
    buf.writeln('');
    buf.writeln('--- Native Libraries & Engines ---');
    buf.writeln('CoreLib ($coreLibraryName): ${Z30NativeCore.libraryPath ?? "NOT LOADED (Pure Dart fallback)"}');
    buf.writeln('OnnxEye ($onnxBridgeLibraryName): ${Z30OnnxEyeBridge.statusText}');
    if (supportsPortraitEngine) {
      final pExe = PortraitEngineClient.detectExecutable();
      final pModels = PortraitEngineClient.resolveModelsDir(configuredDir: portraitModelsDir);
      final hasManifest = File('$pModels${Platform.pathSeparator}manifest.json').existsSync();
      buf.writeln('PortraitEngine: ${pExe ?? "NOT FOUND"}');
      buf.writeln('PortraitModelsDir: $pModels (manifest=$hasManifest)');
    }
    buf.writeln('');
    buf.writeln('--- Network & Camera State ---');
    buf.writeln('Mode: ${connectionMode ?? "unknown"} | Connected: ${isConnected ?? false}');
    buf.writeln('CameraAPHost: ${cameraHost ?? "-"} | StaHost: ${staHost ?? "-"}');
    try {
      final ifaces = await NetworkInterface.list(type: InternetAddressType.IPv4);
      for (final iface in ifaces) {
        final addrs = iface.addresses.map((a) => a.address).join(', ');
        buf.writeln('Interface ${iface.name}: $addrs');
      }
    } catch (e) {
      buf.writeln('Interface list error: $e');
    }
    buf.writeln('');
    buf.writeln('--- Recent Logs (up to 200 lines) ---');
    final tail = recentLogs.length > 200
        ? recentLogs.sublist(recentLogs.length - 200)
        : recentLogs;
    if (tail.isEmpty) {
      buf.writeln('(empty)');
    } else {
      for (final line in tail) {
        buf.writeln(line);
      }
    }
    return buf.toString();
  }
}

/// Cross-platform alias for the mobile native bridge (`com.halolab.z30/platform`).
/// Android (Kotlin), iOS (Swift), and HarmonyOS (ArkTS) share this exact channel contract.
typedef MobilePlatformBridge = AndroidPlatformBridge;
