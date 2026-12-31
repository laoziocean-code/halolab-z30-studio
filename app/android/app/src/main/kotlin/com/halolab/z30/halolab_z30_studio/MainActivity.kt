package com.halolab.z30.halolab_z30_studio

import android.Manifest
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.location.Location
import android.location.LocationManager
import android.graphics.Matrix
import android.net.Uri
import android.graphics.SurfaceTexture
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import android.media.MediaPlayer
import android.media.MediaScannerConnection
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.provider.MediaStore
import android.util.Log
import android.view.Gravity
import android.view.Surface
import android.view.TextureView
import android.view.View
import android.view.WindowInsetsController
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.TextView
import android.graphics.Color
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import java.io.File
import java.io.FileInputStream
import java.io.IOException
import java.io.OutputStream
import java.io.RandomAccessFile
import java.net.HttpURLConnection
import java.net.Inet4Address
import java.net.NetworkInterface
import java.net.URL
import android.provider.Settings
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

class MainActivity : FlutterActivity() {
    private val channelName = "com.halolab.z30/platform"
    private var activeTrack: AudioTrack? = null
    private lateinit var usbPtp: UsbPtpTransport
    private val usbExecutor = Executors.newSingleThreadExecutor()
    private val httpExecutor = Executors.newCachedThreadPool()
    @Volatile
    private var boundCameraWifi: Boolean = false
    private var currentIsLight: Boolean? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            window.decorView.isForceDarkAllowed = false
        }
    }

    override fun onResume() {
        super.onResume()
        currentIsLight?.let { applySystemBarAppearance(it) }
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) {
            currentIsLight?.let { applySystemBarAppearance(it) }
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        usbPtp = UsbPtpTransport(applicationContext)
        flutterEngine
            .platformViewsController
            .registry
            .registerViewFactory("com.halolab.z30/live_video_view", LiveVideoViewFactory())
        flutterEngine
            .platformViewsController
            .registry
            .registerViewFactory("com.halolab.z30/video_lut_view", VideoLutViewFactory(flutterEngine.dartExecutor.binaryMessenger))
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "bindWifiNetwork" -> {
                        result.success(bindWifiNetwork())
                    }
                    "unbindWifiNetwork" -> {
                        unbindWifiNetwork()
                        result.success(true)
                    }
                    "isOfflineWifiActive" -> {
                        result.success(isOfflineWifiActive())
                    }
                    "getLocalIpv4Subnets" -> {
                        result.success(getLocalIpv4Subnets())
                    }
                    "openHotspotSettings" -> {
                        result.success(openHotspotSettings())
                    }
                    "openBluetoothInfoSettings" -> {
                        result.success(openBluetoothInfoSettings())
                    }
                    "setSystemBarAppearance" -> {
                        val isLight = call.argument<Boolean>("isLight") ?: false
                        runOnUiThread {
                            val forcedWhite = applySystemBarAppearance(isLight)
                            result.success(forcedWhite)
                        }
                    }
                    "httpRequestCellular" -> {
                        val url = call.argument<String>("url") ?: ""
                        val method = call.argument<String>("method") ?: "GET"
                        val rawHeaders = call.argument<Map<*, *>>("headers") ?: emptyMap<String, String>()
                        val headers = buildMap<String, String> {
                            for ((k, v) in rawHeaders) {
                                if (k != null && v != null) put(k.toString(), v.toString())
                            }
                        }
                        val body = call.argument<String>("body")
                        val connectTimeoutMs = (call.argument<Int>("connectTimeoutMs") ?: 15000).coerceIn(3000, 60000)
                        val readTimeoutMs = (call.argument<Int>("readTimeoutMs") ?: 65000).coerceIn(5000, 180000)
                        httpExecutor.execute {
                            try {
                                val resp = httpRequestViaCellular(
                                    urlStr = url,
                                    method = method,
                                    headers = headers,
                                    body = body,
                                    connectTimeoutMs = connectTimeoutMs,
                                    readTimeoutMs = readTimeoutMs,
                                )
                                runOnUiThread { result.success(resp) }
                            } catch (e: CellularUnavailableException) {
                                runOnUiThread { result.error("NO_CELLULAR", e.message, null) }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("CELLULAR_HTTP_FAILED", e.message ?: e.javaClass.simpleName, null) }
                            }
                        }
                    }
                    "playWavMemory" -> {
                        val bytes = call.argument<ByteArray>("bytes")
                        if (bytes == null || bytes.size <= 44) {
                            result.success(false)
                        } else {
                            result.success(playWavMemory(bytes))
                        }
                    }
                    "stopWav" -> {
                        stopActiveTrack()
                        result.success(true)
                    }
                    "saveMediaToGallery" -> {
                        val filename = call.argument<String>("filename") ?: "Z30_IMG.JPG"
                        val bytes = call.argument<ByteArray>("bytes")
                        val mime = call.argument<String>("mimeType") ?: "image/jpeg"
                        val gpsLat = call.argument<Double>("gpsLat")
                        val gpsLng = call.argument<Double>("gpsLng")
                        val gpsAlt = call.argument<Double>("gpsAlt")
                        if (bytes == null) {
                            result.error("INVALID_ARGS", "Missing bytes", null)
                        } else {
                            try {
                                val finalBytes = maybeInjectGps(filename, bytes, gpsLat, gpsLng, gpsAlt)
                                val saved = saveMediaToGalleryV2(filename, finalBytes, mime)
                                result.success(saved["savedPath"])
                            } catch (e: Exception) {
                                result.error("SAVE_FAILED", e.message, null)
                            }
                        }
                    }
                    "saveMediaToGalleryV2" -> {
                        val filename = call.argument<String>("filename") ?: "Z30_IMG.JPG"
                        val bytes = call.argument<ByteArray>("bytes")
                        val mime = call.argument<String>("mimeType") ?: "image/jpeg"
                        val gpsLat = call.argument<Double>("gpsLat")
                        val gpsLng = call.argument<Double>("gpsLng")
                        val gpsAlt = call.argument<Double>("gpsAlt")
                        if (bytes == null) {
                            result.error("INVALID_ARGS", "Missing bytes", null)
                        } else {
                            httpExecutor.execute {
                                try {
                                    val finalBytes = maybeInjectGps(filename, bytes, gpsLat, gpsLng, gpsAlt)
                                    val saved = saveMediaToGalleryV2(filename, finalBytes, mime)
                                    runOnUiThread { result.success(saved) }
                                } catch (e: Exception) {
                                    runOnUiThread { result.error("SAVE_FAILED", e.message, null) }
                                }
                            }
                        }
                    }
                    "getCurrentLocation" -> {
                        getCurrentLocationAsync(result)
                    }
                    "startTransferForeground" -> {
                        val title = call.argument<String>("title") ?: "HaloLab Z30 传图服务"
                        val text = call.argument<String>("text") ?: "即拍即存已开启"
                        try {
                            TransferForegroundService.start(applicationContext, title, text)
                            result.success(true)
                        } catch (_: Exception) {
                            result.success(false)
                        }
                    }
                    "updateTransferForeground" -> {
                        val title = call.argument<String>("title") ?: "HaloLab Z30 传图服务"
                        val text = call.argument<String>("text") ?: ""
                        try {
                            TransferForegroundService.update(applicationContext, title, text)
                            result.success(true)
                        } catch (_: Exception) {
                            result.success(false)
                        }
                    }
                    "stopTransferForeground" -> {
                        try {
                            TransferForegroundService.stop(applicationContext)
                            result.success(true)
                        } catch (_: Exception) {
                            result.success(false)
                        }
                    }
                    "openBatteryOptimizationSettings" -> {
                        val openAppDetails = {
                            val fallback = Intent(android.provider.Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                                data = android.net.Uri.parse("package:$packageName")
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(fallback)
                        }
                        try {
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                                val pm = getSystemService(Context.POWER_SERVICE) as? android.os.PowerManager
                                val alreadyIgnored = pm?.isIgnoringBatteryOptimizations(packageName) == true
                                if (alreadyIgnored) {
                                    // Already whitelisted in Android Doze; open app details so Flyme/OEM users
                                    // can also verify OEM background power-saving toggles directly.
                                    openAppDetails()
                                    result.success("already_ignored_opened_details")
                                } else {
                                    val intent = Intent(android.provider.Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS).apply {
                                        data = android.net.Uri.parse("package:$packageName")
                                        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                    }
                                    if (intent.resolveActivity(packageManager) != null) {
                                        startActivity(intent)
                                        result.success("requested")
                                    } else {
                                        openAppDetails()
                                        result.success("opened_details")
                                    }
                                }
                            } else {
                                openAppDetails()
                                result.success("opened_details")
                            }
                        } catch (_: Exception) {
                            try {
                                openAppDetails()
                                result.success("opened_details")
                            } catch (_: Exception) {
                                result.success("failed")
                            }
                        }
                    }
                    "shareMediaUris" -> {
                        val uris = call.argument<List<String>>("uris") ?: emptyList()
                        val mime = call.argument<String>("mimeType") ?: "image/*"
                        result.success(shareMediaUris(uris, mime))
                    }
                    "openInExternalRawEditor" -> {
                        val filePath = call.argument<String>("filePath") ?: ""
                        result.success(openInExternalRawEditor(filePath))
                    }
                    "exportGradedVideo" -> {
                        val inputPath = call.argument<String>("inputPath") ?: ""
                        val lutPath = call.argument<String>("lutPath")
                        val outFilename = call.argument<String>("outFilename") ?: "Z30_GRADED.mp4"
                        val params = VideoGradeParams(
                            intensity = (call.argument<Double>("intensity")?.toFloat()) ?: 1f,
                            exposure = (call.argument<Double>("exposure")?.toFloat()) ?: 0f,
                            contrast = (call.argument<Double>("contrast")?.toFloat()) ?: 1f,
                            saturation = (call.argument<Double>("saturation")?.toFloat()) ?: 1f,
                            temp = (call.argument<Double>("temp")?.toFloat()) ?: 0f,
                            highlights = (call.argument<Double>("highlights")?.toFloat()) ?: 0f,
                            shadows = (call.argument<Double>("shadows")?.toFloat()) ?: 0f,
                            vignette = (call.argument<Double>("vignette")?.toFloat()) ?: 0f,
                            bypass = false,
                        )
                        VideoLutExporter.exportGradedVideo(
                            applicationContext, inputPath, lutPath, params, outFilename
                        ) { res ->
                            runOnUiThread {
                                res.onSuccess { map -> result.success(map) }
                                    .onFailure { err -> result.error("EXPORT_FAILED", err.message, null) }
                            }
                        }
                    }
                    "getVideoExportProgress" -> {
                        result.success(
                            mapOf(
                                "progress" to VideoLutExporter.progressPct.get(),
                                "state" to VideoLutExporter.state.get(),
                                "error" to (VideoLutExporter.lastError.get() ?: ""),
                            )
                        )
                    }
                    "getAppFilesDir" -> {
                        result.success(applicationContext.filesDir.absolutePath)
                    }
                    "extractVideoThumbnail" -> {
                        val filePath = call.argument<String>("filePath") ?: ""
                        Thread {
                            val bytes = extractVideoThumbnailBytes(filePath)
                            runOnUiThread { result.success(bytes) }
                        }.start()
                    }
                    "openVideoPlayer" -> {
                        val filePath = call.argument<String>("filePath") ?: ""
                        val ok = openNativeVideoDialog(filePath)
                        result.success(ok)
                    }
                    "openUrl" -> {
                        val url = call.argument<String>("url") ?: ""
                        result.success(openExternalUrl(url))
                    }
                    "usbListCameras" -> {
                        result.success(usbPtp.listCameras())
                    }
                    "usbConnect" -> {
                        val preferred = call.argument<String>("deviceName")
                        usbExecutor.execute {
                            try {
                                val label = usbPtp.connect(preferred)
                                runOnUiThread { result.success(label) }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("USB_CONNECT_FAILED", e.message, null) }
                            }
                        }
                    }
                    "usbDisconnect" -> {
                        usbExecutor.execute {
                            usbPtp.disconnect()
                            runOnUiThread { result.success(true) }
                        }
                    }
                    "usbDownloadLive" -> {
                        val folderNum = call.argument<Int>("folderNum") ?: 0
                        val fileNum = call.argument<Int>("fileNum") ?: 0
                        val totalSize = call.argument<Int>("totalSize") ?: 0
                        val filename = call.argument<String>("filename") ?: "LVP_0000.JPG"
                        val chunkSize = call.argument<Int>("chunkSize") ?: (256 * 1024)
                        val saveToGallery = call.argument<Boolean>("saveToGallery") ?: false
                        usbExecutor.execute {
                            try {
                                val safe = filename.replace(Regex("[^a-zA-Z0-9._-]"), "_")
                                val cacheDir = File(applicationContext.filesDir, "halolab_live_cache")
                                val outFile = File(cacheDir, safe)
                                val written = usbPtp.downloadLiveToFile(folderNum, fileNum, totalSize, outFile, chunkSize)
                                if (saveToGallery) {
                                    val savedPath = saveFileToGallery(filename, outFile, "image/jpeg")
                                    runOnUiThread {
                                        result.success(mapOf("path" to outFile.absolutePath, "saved" to savedPath, "bytes" to written))
                                    }
                                } else {
                                    runOnUiThread {
                                        result.success(mapOf("path" to outFile.absolutePath, "bytes" to written))
                                    }
                                }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("USB_LIVE_FAILED", e.message, null) }
                            }
                        }
                    }
                    "usbCommand" -> {
                        val opcode = call.argument<Int>("opcode") ?: 0
                        val paramsList = call.argument<List<Number>>("params") ?: emptyList()
                        val params = IntArray(paramsList.size) { i -> paramsList[i].toInt() }
                        val sendData = call.argument<ByteArray>("sendData")
                        val timeoutMs = call.argument<Int>("timeoutMs") ?: 10000
                        usbExecutor.execute {
                            try {
                                val resp = usbPtp.executeCommand(opcode, params, sendData, timeoutMs)
                                runOnUiThread { result.success(resp) }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("USB_CMD_FAILED", e.message, null) }
                            }
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    override fun onDestroy() {
        stopActiveTrack()
        usbPtp.disconnect()
        usbExecutor.shutdownNow()
        httpExecutor.shutdownNow()
        unbindWifiNetwork()
        super.onDestroy()
    }

    /**
     * Binds process sockets to the active Wi-Fi interface so connecting to a Nikon Z30
     * camera hotspot (which has no internet) never gets routed over cellular 4G/5G.
     */
    private fun bindWifiNetwork(): Boolean {
        val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return false
        var fallbackWifi: Network? = null
        var cameraHotspotWifi: Network? = null
        for (net in cm.allNetworks) {
            val caps = cm.getNetworkCapabilities(net) ?: continue
            if (caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)) {
                if (fallbackWifi == null) fallbackWifi = net
                val hasInternet = caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)
                if (!hasInternet) {
                    cameraHotspotWifi = net
                    break
                }
            }
        }
        val target = cameraHotspotWifi ?: fallbackWifi ?: return false
        val ok = cm.bindProcessToNetwork(target)
        boundCameraWifi = ok && (cameraHotspotWifi != null)
        return ok
    }

    private fun unbindWifiNetwork() {
        val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return
        cm.bindProcessToNetwork(null)
        boundCameraWifi = false
    }

    private fun getLocalIpv4Subnets(): List<Map<String, String>> {
        val out = mutableListOf<Map<String, String>>()
        try {
            val ifaces = NetworkInterface.getNetworkInterfaces() ?: return out
            for (iface in ifaces) {
                if (!iface.isUp || iface.isLoopback) continue
                val name = iface.name.lowercase()
                if (name.startsWith("rmnet") || name.startsWith("ccmni") || name.startsWith("dummy")) {
                    continue
                }
                for (addr in iface.inetAddresses) {
                    if (addr !is Inet4Address || addr.isLoopbackAddress) continue
                    val ip = addr.hostAddress ?: continue
                    if (ip.startsWith("127.") || ip.startsWith("169.254.")) continue
                    val parts = ip.split(".")
                    if (parts.size == 4) {
                        out.add(
                            mapOf(
                                "name" to iface.name,
                                "ip" to ip,
                                "prefix" to "${parts[0]}.${parts[1]}.${parts[2]}",
                            )
                        )
                    }
                }
            }
        } catch (_: Exception) {
        }
        return out
    }

    private fun openHotspotSettings(): Boolean {
        val candidates = listOf(
            Intent().setClassName("com.android.settings", "com.android.settings.TetherSettings"),
            Intent("android.settings.TETHER_SETTINGS"),
            Intent(Settings.ACTION_WIRELESS_SETTINGS),
            Intent(Settings.ACTION_SETTINGS),
        )
        for (intent in candidates) {
            try {
                intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                startActivity(intent)
                return true
            } catch (_: Exception) {
            }
        }
        return false
    }

    private fun openBluetoothInfoSettings(): Boolean {
        val candidates = listOf(
            Intent(Settings.ACTION_BLUETOOTH_SETTINGS),
            Intent(Settings.ACTION_SETTINGS),
        )
        for (intent in candidates) {
            try {
                intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                startActivity(intent)
                return true
            } catch (_: Exception) {
            }
        }
        return false
    }

    @Suppress("DEPRECATION")
    private fun applySystemBarAppearance(isLight: Boolean): Boolean {
        currentIsLight = isLight
        var clearedReverse = false
        try {
            window.addFlags(WindowManager.LayoutParams.FLAG_DRAWS_SYSTEM_BAR_BACKGROUNDS)
            window.clearFlags(
                WindowManager.LayoutParams.FLAG_TRANSLUCENT_STATUS or
                    WindowManager.LayoutParams.FLAG_TRANSLUCENT_NAVIGATION
            )
            window.statusBarColor = Color.TRANSPARENT
            window.navigationBarColor = Color.TRANSPARENT
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                window.isStatusBarContrastEnforced = false
                window.isNavigationBarContrastEnforced = false
                window.decorView.isForceDarkAllowed = false
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                val mask = WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS or
                    WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS
                window.insetsController?.setSystemBarsAppearance(if (isLight) mask else 0, mask)
            } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                var flags = window.decorView.systemUiVisibility
                flags = if (isLight) {
                    flags or View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR
                } else {
                    flags and View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR.inv()
                }
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    flags = if (isLight) {
                        flags or View.SYSTEM_UI_FLAG_LIGHT_NAVIGATION_BAR
                    } else {
                        flags and View.SYSTEM_UI_FLAG_LIGHT_NAVIGATION_BAR.inv()
                    }
                }
                window.decorView.systemUiVisibility = flags
            }
            clearedReverse = applyFlymeWindowFlags(isLight)
        } catch (e: Exception) {
            Log.w("MainActivity", "applySystemBarAppearance failed: ${e.message}")
        }
        val isMeizu = Build.MANUFACTURER.equals("meizu", ignoreCase = true) ||
            Build.BRAND.equals("meizu", ignoreCase = true)
        val osNight = (resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK) ==
            Configuration.UI_MODE_NIGHT_YES
        val forcedWhite = isLight && isMeizu && osNight && !clearedReverse
        Log.i(
            "MainActivity",
            "applySystemBarAppearance(isLight=$isLight) isMeizu=$isMeizu osNight=$osNight clearedReverse=$clearedReverse forcedWhite=$forcedWhite"
        )
        return forcedWhite
    }

    private fun applyFlymeWindowFlags(isLight: Boolean): Boolean {
        var clearedReverse = false
        try {
            val lp = window.attributes
            val lpCls = lp.javaClass
            val meizuNames = lpCls.fields
                .filter { it.name.contains("meizu", ignoreCase = true) || it.name.contains("flyme", ignoreCase = true) }
                .joinToString(",") { it.name }
            val lpDeclared = lpCls.declaredFields
                .filter { it.name.contains("meizu", ignoreCase = true) || it.name.contains("flyme", ignoreCase = true) }
                .joinToString(",") { it.name }
            var changed = false
            var info = "fields=[$meizuNames] declared=[$lpDeclared]"

            fun findStaticIntConst(cls: Class<*>, name: String): Int? {
                return try {
                    val f = cls.getDeclaredField(name)
                    f.isAccessible = true
                    if (f.type == Int::class.javaPrimitiveType) f.getInt(null) else null
                } catch (_: Exception) {
                    null
                }
            }

            // Try direct meizuFlags on LayoutParams
            try {
                val flagsField = lpCls.getDeclaredField("meizuFlags")
                flagsField.isAccessible = true
                val darkIconBit = findStaticIntConst(lpCls, "MEIZU_FLAG_DARK_STATUS_BAR_ICON")
                    ?: findStaticIntConst(lpCls, "MEIZU_FLAG_DARK_STATUS_BAR_ICON_VALUE")
                val revColorBit = findStaticIntConst(lpCls, "MEIZU_FLAG_FORCED_REVERSE_COLOR")
                var v = flagsField.getInt(lp)
                val before = v
                if (revColorBit != null) {
                    if ((v and revColorBit) != 0) clearedReverse = true
                    v = v and revColorBit.inv()
                }
                if (darkIconBit != null) {
                    v = if (isLight) v or darkIconBit else v and darkIconBit.inv()
                }
                if (v != before) {
                    flagsField.setInt(lp, v)
                    changed = true
                }
                info += " meizuFlags=0x${before.toString(16)}->0x${v.toString(16)}" +
                    " darkBit=${darkIconBit?.let { "0x${it.toString(16)}" }}" +
                    " revBit=${revColorBit?.let { "0x${it.toString(16)}" }}"
            } catch (_: Exception) {
            }

            // Try nested meizuParams.flags (Flyme 9+)
            try {
                val paramsField = lpCls.getDeclaredField("meizuParams")
                paramsField.isAccessible = true
                val mp = paramsField.get(lp)
                if (mp != null) {
                    val mpCls = mp.javaClass
                    val mpFields = mpCls.declaredFields.joinToString(",") { it.name }
                    val fFlags = mpCls.getDeclaredField("flags")
                    fFlags.isAccessible = true
                    var v = fFlags.getInt(mp)
                    val before = v
                    val revBit = findStaticIntConst(mpCls, "MEIZU_FLAG_FORCED_REVERSE_COLOR")
                        ?: findStaticIntConst(lpCls, "MEIZU_FLAG_FORCED_REVERSE_COLOR")
                    val darkBit = findStaticIntConst(mpCls, "MEIZU_FLAG_DARK_STATUS_BAR_ICON")
                        ?: findStaticIntConst(lpCls, "MEIZU_FLAG_DARK_STATUS_BAR_ICON")
                    if (revBit != null) {
                        if ((v and revBit) != 0) clearedReverse = true
                        v = v and revBit.inv()
                    }
                    if (darkBit != null) {
                        v = if (isLight) v or darkBit else v and darkBit.inv()
                    }
                    if (v != before) {
                        fFlags.setInt(mp, v)
                        changed = true
                    }
                    info += " meizuParams.flags=0x${before.toString(16)}->0x${v.toString(16)} mpFields=[$mpFields]"
                }
            } catch (_: Exception) {
            }

            if (changed) {
                window.attributes = lp
            }
            Log.i("MainActivity", "applyFlymeWindowFlags(isLight=$isLight) changed=$changed clearedReverse=$clearedReverse $info")
        } catch (e: Exception) {
            Log.i("MainActivity", "applyFlymeWindowFlags unavailable: ${e.message}")
        }
        return clearedReverse
    }

    /**
     * True when the app is explicitly bound to an offline camera hotspot Wi-Fi,
     * or when the currently active Wi-Fi lacks validated internet access.
     */
    private fun isOfflineWifiActive(): Boolean {
        if (boundCameraWifi) return true
        val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return false
        val active = cm.activeNetwork
        if (active != null) {
            val caps = cm.getNetworkCapabilities(active)
            if (caps != null &&
                caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) &&
                !caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)
            ) {
                return true
            }
        }
        return false
    }

    private class CellularUnavailableException(message: String) : IOException(message)

    /**
     * Executes an HTTPS/HTTP request explicitly over Android's cellular network
     * without unbinding the camera Wi-Fi process route (dual-network concurrency).
     */
    private fun httpRequestViaCellular(
        urlStr: String,
        method: String,
        headers: Map<String, String>,
        body: String?,
        connectTimeoutMs: Int,
        readTimeoutMs: Int,
    ): Map<String, Any> {
        val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
            ?: throw CellularUnavailableException("无法获取系统网络服务")

        // 1. Reuse an already-connected cellular network if present; otherwise request one.
        var existing: Network? = null
        for (net in cm.allNetworks) {
            val caps = cm.getNetworkCapabilities(net) ?: continue
            if (caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) &&
                caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
            ) {
                existing = net
                break
            }
        }
        if (existing != null) {
            try {
                return executeHttpOnNetwork(existing, urlStr, method, headers, body, connectTimeoutMs, readTimeoutMs)
            } catch (_: IOException) {
                // Fall through to explicitly requesting a fresh cellular network.
            }
        }

        val request = NetworkRequest.Builder()
            .addTransportType(NetworkCapabilities.TRANSPORT_CELLULAR)
            .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
            .build()
        val netRef = AtomicReference<Network?>(null)
        val latch = CountDownLatch(1)
        val callback = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                if (netRef.compareAndSet(null, network)) {
                    latch.countDown()
                }
            }

            override fun onUnavailable() {
                latch.countDown()
            }
        }
        var registered = false
        try {
            cm.requestNetwork(request, callback)
            registered = true
            latch.await(8, TimeUnit.SECONDS)
            val cellular = netRef.get()
                ?: throw CellularUnavailableException("未检测到可用的移动数据网络，请确认已开启手机流量，或暂时断开相机 Wi-Fi")
            return executeHttpOnNetwork(cellular, urlStr, method, headers, body, connectTimeoutMs, readTimeoutMs)
        } catch (e: SecurityException) {
            throw CellularUnavailableException("缺少切换移动数据网络权限：${e.message}")
        } finally {
            if (registered) {
                try {
                    cm.unregisterNetworkCallback(callback)
                } catch (_: Exception) {
                }
            }
        }
    }

    private fun executeHttpOnNetwork(
        network: Network,
        urlStr: String,
        method: String,
        headers: Map<String, String>,
        body: String?,
        connectTimeoutMs: Int,
        readTimeoutMs: Int,
    ): Map<String, Any> {
        val conn = (network.openConnection(URL(urlStr)) as HttpURLConnection)
        try {
            conn.requestMethod = method.uppercase()
            conn.instanceFollowRedirects = true
            conn.connectTimeout = connectTimeoutMs
            conn.readTimeout = readTimeoutMs
            conn.useCaches = false
            for ((k, v) in headers) {
                conn.setRequestProperty(k, v)
            }
            if (body != null && (conn.requestMethod == "POST" || conn.requestMethod == "PUT" || conn.requestMethod == "PATCH")) {
                conn.doOutput = true
                val bytes = body.toByteArray(Charsets.UTF_8)
                conn.setFixedLengthStreamingMode(bytes.size)
                conn.outputStream.use { out ->
                    out.write(bytes)
                    out.flush()
                }
            }
            val code = conn.responseCode
            val stream = if (code in 200..299) conn.inputStream else (conn.errorStream ?: conn.inputStream)
            val respBody = stream?.bufferedReader(Charsets.UTF_8)?.use { it.readText() } ?: ""
            return mapOf(
                "statusCode" to code,
                "body" to respBody,
                "via" to "cellular",
            )
        } finally {
            conn.disconnect()
        }
    }

    private fun openExternalUrl(url: String): Boolean {
        val trimmed = url.trim()
        if (!trimmed.startsWith("https://") && !trimmed.startsWith("http://")) return false
        return try {
            val intent = Intent(Intent.ACTION_VIEW, Uri.parse(trimmed)).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivity(intent)
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun stopActiveTrack() {
        try {
            activeTrack?.pause()
            activeTrack?.flush()
            activeTrack?.release()
        } catch (_: Exception) {
        }
        activeTrack = null
    }

    private fun playWavMemory(wav: ByteArray): Boolean {
        return try {
            stopActiveTrack()
            val bb = ByteBuffer.wrap(wav).order(ByteOrder.LITTLE_ENDIAN)
            val channels = bb.getShort(22).toInt()
            val sampleRate = bb.getInt(24).coerceIn(4000, 96000)
            val pcmOffset = 44
            val pcmLen = wav.size - pcmOffset
            if (pcmLen <= 0) return false

            val chMask = if (channels >= 2) AudioFormat.CHANNEL_OUT_STEREO else AudioFormat.CHANNEL_OUT_MONO
            val track = AudioTrack.Builder()
                .setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_MEDIA)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                        .build()
                )
                .setAudioFormat(
                    AudioFormat.Builder()
                        .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                        .setSampleRate(sampleRate)
                        .setChannelMask(chMask)
                        .build()
                )
                .setBufferSizeInBytes(pcmLen)
                .setTransferMode(AudioTrack.MODE_STATIC)
                .build()

            track.write(wav, pcmOffset, pcmLen)
            track.play()
            activeTrack = track
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun maybeInjectGps(
        filename: String,
        bytes: ByteArray,
        lat: Double?,
        lng: Double?,
        alt: Double?,
    ): ByteArray {
        if (lat == null || lng == null || !lat.isFinite() || !lng.isFinite()) return bytes
        val lower = filename.lowercase()
        // Never touch .NEF raw sensor bytes; GPS only goes into JPG and LVP_*.JPG.
        if (!lower.endsWith(".jpg") && !lower.endsWith(".jpeg")) return bytes
        return ExifGpsHelper.injectGpsLossless(bytes, lat, lng, alt)
    }

    private fun locationToMap(loc: Location): Map<String, Any> = mapOf(
        "lat" to loc.latitude,
        "lng" to loc.longitude,
        "alt" to (if (loc.hasAltitude()) loc.altitude else 0.0),
        "accuracy" to loc.accuracy.toDouble(),
        "timestampMs" to loc.time,
    )

    private fun getCurrentLocationAsync(result: MethodChannel.Result) {
        val fine = checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED
        val coarse = checkSelfPermission(Manifest.permission.ACCESS_COARSE_LOCATION) == PackageManager.PERMISSION_GRANTED
        if (!fine && !coarse) {
            runOnUiThread {
                requestPermissions(
                    arrayOf(
                        Manifest.permission.ACCESS_FINE_LOCATION,
                        Manifest.permission.ACCESS_COARSE_LOCATION,
                    ),
                    4201,
                )
            }
            result.success(mapOf("error" to "permission_requested"))
            return
        }
        val lm = getSystemService(Context.LOCATION_SERVICE) as? LocationManager
        if (lm == null) {
            result.success(mapOf("error" to "no_location_manager"))
            return
        }
        val providers = listOf(
            LocationManager.GPS_PROVIDER,
            LocationManager.NETWORK_PROVIDER,
            LocationManager.PASSIVE_PROVIDER,
        )
        var best: Location? = null
        val now = System.currentTimeMillis()
        for (p in providers) {
            val loc = try {
                lm.getLastKnownLocation(p)
            } catch (_: SecurityException) {
                null
            } ?: continue
            if (best == null || loc.time > best.time) {
                best = loc
            }
        }
        // Use fresh cached location (<= 5 min) immediately for zero-latency UX.
        if (best != null && (now - best.time) <= 5L * 60L * 1000L) {
            result.success(locationToMap(best))
            return
        }
        val gpsOn = try { lm.isProviderEnabled(LocationManager.GPS_PROVIDER) } catch (_: Exception) { false }
        val netOn = try { lm.isProviderEnabled(LocationManager.NETWORK_PROVIDER) } catch (_: Exception) { false }
        if (!gpsOn && !netOn) {
            if (best != null) {
                result.success(locationToMap(best))
            } else {
                result.success(mapOf("error" to "location_disabled"))
            }
            return
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val provider = if (netOn) LocationManager.NETWORK_PROVIDER else LocationManager.GPS_PROVIDER
            val cancel = android.os.CancellationSignal()
            val replied = java.util.concurrent.atomic.AtomicBoolean(false)
            val fallbackLoc = best
            android.os.Handler(android.os.Looper.getMainLooper()).postDelayed({
                if (replied.compareAndSet(false, true)) {
                    cancel.cancel()
                    if (fallbackLoc != null) {
                        result.success(locationToMap(fallbackLoc))
                    } else {
                        result.success(mapOf("error" to "timeout"))
                    }
                }
            }, 4000L)
            try {
                lm.getCurrentLocation(provider, cancel, mainExecutor) { loc ->
                    if (replied.compareAndSet(false, true)) {
                        if (loc != null) {
                            result.success(locationToMap(loc))
                        } else if (fallbackLoc != null) {
                            result.success(locationToMap(fallbackLoc))
                        } else {
                            result.success(mapOf("error" to "unavailable"))
                        }
                    }
                }
            } catch (_: Exception) {
                if (replied.compareAndSet(false, true)) {
                    result.success(fallbackLoc?.let { locationToMap(it) } ?: mapOf("error" to "unavailable"))
                }
            }
            return
        }
        result.success(best?.let { locationToMap(it) } ?: mapOf("error" to "unavailable"))
    }

    private fun shareMediaUris(uris: List<String>, mimeType: String): Boolean {
        val parsed = ArrayList<Uri>()
        for (u in uris) {
            if (u.startsWith("content://")) {
                parsed.add(Uri.parse(u))
            }
        }
        if (parsed.isEmpty()) return false
        return try {
            val intent = if (parsed.size == 1) {
                Intent(Intent.ACTION_SEND).apply {
                    type = mimeType
                    putExtra(Intent.EXTRA_STREAM, parsed[0])
                }
            } else {
                Intent(Intent.ACTION_SEND_MULTIPLE).apply {
                    type = mimeType
                    putParcelableArrayListExtra(Intent.EXTRA_STREAM, parsed)
                }
            }
            intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            val chooser = Intent.createChooser(intent, "分享作品").apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivity(chooser)
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun openInExternalRawEditor(filePath: String): Map<String, Any> {
        val f = File(filePath)
        if (!f.exists()) return mapOf("launched" to false, "matchedSpektra" to false)
        val uri = Uri.fromFile(f)
        val lower = filePath.lowercase()
        val mime = when {
            lower.endsWith(".nef") || lower.endsWith(".dng") -> "image/x-nikon-nef"
            lower.endsWith(".jpg") || lower.endsWith(".jpeg") -> "image/jpeg"
            else -> "application/octet-stream"
        }
        var spektraPkg: String? = null
        try {
            val pm = packageManager
            val probe = Intent(Intent.ACTION_EDIT).apply { setDataAndType(uri, mime) }
            val candidates = pm.queryIntentActivities(probe, 0) +
                pm.queryIntentActivities(Intent(Intent.ACTION_SEND).apply { type = mime }, 0)
            for (ri in candidates) {
                val pkg = ri.activityInfo?.packageName ?: continue
                if (pkg.contains("spektra", ignoreCase = true)) {
                    spektraPkg = pkg
                    break
                }
            }
        } catch (_: Exception) {
        }
        return try {
            val intent = if (spektraPkg != null) {
                Intent(Intent.ACTION_SEND).apply {
                    `package` = spektraPkg
                    type = mime
                    putExtra(Intent.EXTRA_STREAM, uri)
                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
                }
            } else {
                Intent.createChooser(
                    Intent(Intent.ACTION_EDIT).apply {
                        setDataAndType(uri, mime)
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    },
                    "选择 RAW / 图片精修应用",
                ).apply { addFlags(Intent.FLAG_ACTIVITY_NEW_TASK) }
            }
            startActivity(intent)
            mapOf("launched" to true, "matchedSpektra" to (spektraPkg != null))
        } catch (_: Exception) {
            mapOf("launched" to false, "matchedSpektra" to false)
        }
    }

    private fun extractVideoThumbnailBytes(filePath: String): ByteArray? {
        if (filePath.isEmpty()) return null
        val f = File(filePath)
        if (!f.exists()) return null
        val mmr = android.media.MediaMetadataRetriever()
        return try {
            mmr.setDataSource(filePath)
            val bmp = mmr.getFrameAtTime(500_000L, android.media.MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
                ?: mmr.frameAtTime
                ?: return null
            val maxEdge = 960
            val scaled = if (bmp.width > maxEdge || bmp.height > maxEdge) {
                val scale = maxEdge.toFloat() / maxOf(bmp.width, bmp.height).toFloat()
                android.graphics.Bitmap.createScaledBitmap(
                    bmp,
                    (bmp.width * scale).toInt().coerceAtLeast(1),
                    (bmp.height * scale).toInt().coerceAtLeast(1),
                    true,
                )
            } else {
                bmp
            }
            val bos = java.io.ByteArrayOutputStream()
            scaled.compress(android.graphics.Bitmap.CompressFormat.JPEG, 85, bos)
            if (scaled !== bmp) scaled.recycle()
            bmp.recycle()
            bos.toByteArray()
        } catch (_: Exception) {
            null
        } finally {
            try {
                mmr.release()
            } catch (_: Exception) {
            }
        }
    }

    private fun openNativeVideoDialog(filePath: String): Boolean {
        val f = File(filePath)
        if (!f.exists()) return false
        return try {
            runOnUiThread {
                val dialog = android.app.Dialog(this, android.R.style.Theme_Black_NoTitleBar_Fullscreen)
                val root = android.widget.FrameLayout(this).apply {
                    setBackgroundColor(android.graphics.Color.BLACK)
                }
                val videoView = android.widget.VideoView(this)
                val lp = android.widget.FrameLayout.LayoutParams(
                    android.view.ViewGroup.LayoutParams.MATCH_PARENT,
                    android.view.ViewGroup.LayoutParams.MATCH_PARENT,
                    android.view.Gravity.CENTER,
                )
                root.addView(videoView, lp)
                val closeBtn = android.widget.ImageButton(this).apply {
                    setImageResource(android.R.drawable.ic_menu_close_clear_cancel)
                    setBackgroundColor(0x66000000)
                    setPadding(24, 24, 24, 24)
                    setOnClickListener { dialog.dismiss() }
                }
                val closeLp = android.widget.FrameLayout.LayoutParams(
                    android.view.ViewGroup.LayoutParams.WRAP_CONTENT,
                    android.view.ViewGroup.LayoutParams.WRAP_CONTENT,
                    android.view.Gravity.TOP or android.view.Gravity.START,
                ).apply {
                    topMargin = 72
                    leftMargin = 32
                }
                root.addView(closeBtn, closeLp)
                val mc = android.widget.MediaController(this)
                mc.setAnchorView(videoView)
                videoView.setMediaController(mc)
                videoView.setVideoPath(filePath)
                videoView.setOnPreparedListener { mp ->
                    mp.isLooping = false
                    videoView.start()
                }
                videoView.setOnErrorListener { _, _, _ ->
                    android.widget.Toast.makeText(this, "暂无法解码该视频格式", android.widget.Toast.LENGTH_SHORT).show()
                    true
                }
                dialog.setOnDismissListener {
                    try {
                        videoView.stopPlayback()
                    } catch (_: Exception) {
                    }
                }
                dialog.setContentView(root)
                dialog.show()
            }
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun saveMediaToGalleryV2(filename: String, bytes: ByteArray, mimeType: String): Map<String, String> {
        val lower = filename.lowercase()
        val isJpgOrPng = lower.endsWith(".jpg") || lower.endsWith(".jpeg") || lower.endsWith(".png")
        val isVideo = lower.endsWith(".mp4") || lower.endsWith(".mov")

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val resolver = applicationContext.contentResolver
            val (collection, relPath) = when {
                isJpgOrPng -> Pair(
                    MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
                    "${Environment.DIRECTORY_PICTURES}/HaloLabZ30"
                )
                isVideo -> Pair(
                    MediaStore.Video.Media.EXTERNAL_CONTENT_URI,
                    "${Environment.DIRECTORY_MOVIES}/HaloLabZ30"
                )
                else -> Pair(
                    MediaStore.Downloads.EXTERNAL_CONTENT_URI,
                    "${Environment.DIRECTORY_DOWNLOADS}/HaloLabZ30"
                )
            }
            val values = ContentValues().apply {
                put(MediaStore.MediaColumns.DISPLAY_NAME, filename)
                put(MediaStore.MediaColumns.MIME_TYPE, mimeType)
                put(MediaStore.MediaColumns.RELATIVE_PATH, relPath)
                put(MediaStore.MediaColumns.IS_PENDING, 1)
            }
            val uri = resolver.insert(collection, values)
                ?: throw IllegalStateException("MediaStore insert failed")
            resolver.openOutputStream(uri)?.use { out ->
                out.write(bytes)
                out.flush()
            } ?: throw IllegalStateException("Cannot open output stream")
            values.clear()
            values.put(MediaStore.MediaColumns.IS_PENDING, 0)
            resolver.update(uri, values, null, null)
            return mapOf("savedPath" to "$relPath/$filename", "contentUri" to uri.toString())
        }

        val baseDir = Environment.getExternalStoragePublicDirectory(
            if (isJpgOrPng) Environment.DIRECTORY_PICTURES else Environment.DIRECTORY_DOWNLOADS
        )
        val dir = File(baseDir, "HaloLabZ30")
        dir.mkdirs()
        val outFile = File(dir, filename)
        outFile.writeBytes(bytes)
        MediaScannerConnection.scanFile(applicationContext, arrayOf(outFile.absolutePath), arrayOf(mimeType), null)
        return mapOf("savedPath" to outFile.absolutePath, "contentUri" to Uri.fromFile(outFile).toString())
    }

    private fun saveMediaToGallery(filename: String, bytes: ByteArray, mimeType: String): String {
        return saveMediaToGalleryV2(filename, bytes, mimeType)["savedPath"] ?: filename
    }

    private fun saveMediaToGalleryLegacyUnused(filename: String, bytes: ByteArray, mimeType: String): String {
        val lower = filename.lowercase()
        val isJpgOrPng = lower.endsWith(".jpg") || lower.endsWith(".jpeg") || lower.endsWith(".png")
        val isVideo = lower.endsWith(".mp4") || lower.endsWith(".mov")

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val resolver = applicationContext.contentResolver
            val (collection, relPath) = when {
                isJpgOrPng -> Pair(
                    MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
                    "${Environment.DIRECTORY_PICTURES}/HaloLabZ30"
                )
                isVideo -> Pair(
                    MediaStore.Video.Media.EXTERNAL_CONTENT_URI,
                    "${Environment.DIRECTORY_MOVIES}/HaloLabZ30"
                )
                else -> Pair(
                    MediaStore.Downloads.EXTERNAL_CONTENT_URI,
                    "${Environment.DIRECTORY_DOWNLOADS}/HaloLabZ30"
                )
            }
            val values = ContentValues().apply {
                put(MediaStore.MediaColumns.DISPLAY_NAME, filename)
                put(MediaStore.MediaColumns.MIME_TYPE, mimeType)
                put(MediaStore.MediaColumns.RELATIVE_PATH, relPath)
                put(MediaStore.MediaColumns.IS_PENDING, 1)
            }
            val uri = resolver.insert(collection, values)
                ?: throw IllegalStateException("MediaStore insert failed")
            resolver.openOutputStream(uri)?.use { out ->
                out.write(bytes)
                out.flush()
            } ?: throw IllegalStateException("Cannot open output stream")
            values.clear()
            values.put(MediaStore.MediaColumns.IS_PENDING, 0)
            resolver.update(uri, values, null, null)
            return "$relPath/$filename"
        }

        val baseDir = Environment.getExternalStoragePublicDirectory(
            if (isJpgOrPng) Environment.DIRECTORY_PICTURES else Environment.DIRECTORY_DOWNLOADS
        )
        val dir = File(baseDir, "HaloLabZ30")
        dir.mkdirs()
        val outFile = File(dir, filename)
        outFile.writeBytes(bytes)
        MediaScannerConnection.scanFile(applicationContext, arrayOf(outFile.absolutePath), arrayOf(mimeType), null)
        return outFile.absolutePath
    }

    private fun saveFileToGallery(filename: String, src: File, mimeType: String): String {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val resolver = applicationContext.contentResolver
            val relPath = "${Environment.DIRECTORY_PICTURES}/HaloLabZ30"
            val values = ContentValues().apply {
                put(MediaStore.MediaColumns.DISPLAY_NAME, filename)
                put(MediaStore.MediaColumns.MIME_TYPE, mimeType)
                put(MediaStore.MediaColumns.RELATIVE_PATH, relPath)
                put(MediaStore.MediaColumns.IS_PENDING, 1)
            }
            val uri = resolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values)
                ?: throw IllegalStateException("MediaStore insert failed")
            resolver.openOutputStream(uri)?.use { out ->
                writeNormalizedMotionPhoto(src, out)
                out.flush()
            } ?: throw IllegalStateException("Cannot open output stream")
            values.clear()
            values.put(MediaStore.MediaColumns.IS_PENDING, 0)
            resolver.update(uri, values, null, null)
            return "$relPath/$filename"
        }
        val baseDir = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_PICTURES)
        val dir = File(baseDir, "HaloLabZ30")
        dir.mkdirs()
        val outFile = File(dir, filename)
        outFile.outputStream().use { out -> writeNormalizedMotionPhoto(src, out) }
        MediaScannerConnection.scanFile(applicationContext, arrayOf(outFile.absolutePath), arrayOf(mimeType), null)
        return outFile.absolutePath
    }

    /**
     * Streams a Motion Photo JPEG straight into MediaStore, losslessly stripping legacy
     * Samsung `MotionPhoto_Data` (24B) / `SEFT` (32B) wrappers and rewriting double-quoted
     * XMP after EXIF so strict apps (e.g. Douyin) recognize and play it.
     */
    private fun writeNormalizedMotionPhoto(src: File, out: OutputStream) {
        val totalLen = src.length()
        if (totalLen < 1024L) {
            src.inputStream().use { it.copyTo(out, 64 * 1024) }
            return
        }
        val headLen = minOf(totalLen, 131072L).toInt()
        val head = ByteArray(headLen)
        val tail = ByteArray(minOf(totalLen, 32L).toInt())
        RandomAccessFile(src, "r").use { raf ->
            raf.readFully(head)
            raf.seek(totalLen - tail.size)
            raf.readFully(tail)
        }
        if ((head[0].toInt() and 0xFF) != 0xFF || (head[1].toInt() and 0xFF) != 0xD8) {
            src.inputStream().use { it.copyTo(out, 64 * 1024) }
            return
        }
        val headText = String(head, Charsets.ISO_8859_1)
        val itemLenMatch = Regex("""Item:Mime=["']video/mp4["'][^>]*Item:Length=["'](\d+)["']""").find(headText)
            ?: Regex("""Item:Length=["'](\d+)["'][^>]*Item:Mime=["']video/mp4["']""").find(headText)
            ?: Regex("""MicroVideoOffset=["'](\d+)["']""").find(headText)
        val mp4Offset = itemLenMatch?.groupValues?.get(1)?.toLongOrNull()
        if (mp4Offset == null || mp4Offset <= 32L || mp4Offset >= totalLen) {
            src.inputStream().use { it.copyTo(out, 64 * 1024) }
            return
        }
        val mp4Start = totalLen - mp4Offset
        val isSeftTail = tail.size == 32 &&
            tail[0] == 'S'.code.toByte() && tail[1] == 'E'.code.toByte() && tail[2] == 'F'.code.toByte() && tail[3] == 'H'.code.toByte() &&
            tail[28] == 'S'.code.toByte() && tail[29] == 'E'.code.toByte() && tail[30] == 'F'.code.toByte() && tail[31] == 'T'.code.toByte()
        val mp4End = if (isSeftTail) totalLen - 32L else totalLen
        val mp4Len = mp4End - mp4Start
        if (mp4Start < 32L || mp4Len <= 32L) {
            src.inputStream().use { it.copyTo(out, 64 * 1024) }
            return
        }
        // Validate `ftyp` at mp4Start and check for Samsung 24B prefix.
        val probe = ByteArray(32)
        RandomAccessFile(src, "r").use { raf ->
            raf.seek(mp4Start - 24L)
            raf.readFully(probe)
        }
        val hasFtyp = probe[28] == 'f'.code.toByte() && probe[29] == 't'.code.toByte() &&
            probe[30] == 'y'.code.toByte() && probe[31] == 'p'.code.toByte()
        if (!hasFtyp) {
            src.inputStream().use { it.copyTo(out, 64 * 1024) }
            return
        }
        val hasPrefix = probe[0] == 0.toByte() && probe[1] == 0.toByte() && probe[2] == 0x30.toByte() && probe[3] == 0x0A.toByte() &&
            String(probe, 8, 16, Charsets.ISO_8859_1) == "MotionPhoto_Data"
        val eoiEnd = if (hasPrefix) mp4Start - 24L else mp4Start
        val eoiBytes = ByteArray(2)
        RandomAccessFile(src, "r").use { raf ->
            raf.seek(eoiEnd - 2L)
            raf.readFully(eoiBytes)
        }
        if ((eoiBytes[0].toInt() and 0xFF) != 0xFF || (eoiBytes[1].toInt() and 0xFF) != 0xD9) {
            src.inputStream().use { it.copyTo(out, 64 * 1024) }
            return
        }

        // Parse JPEG header segments inside head buffer.
        var pos = 2
        var exifSeg: ByteArray? = null
        val otherSegs = mutableListOf<ByteArray>()
        var exifPos = -1
        var xmpPos = -1
        var oldXmp: String? = null
        var sosPos = -1
        val xmpHdr = "http://ns.adobe.com/xap/1.0/\u0000"
        while (pos + 4 <= head.size && pos < eoiEnd) {
            if ((head[pos].toInt() and 0xFF) != 0xFF) {
                src.inputStream().use { it.copyTo(out, 64 * 1024) }
                return
            }
            val mk = head[pos + 1].toInt() and 0xFF
            if (mk == 0xDA) {
                sosPos = pos
                break
            }
            val segLen = (((head[pos + 2].toInt() and 0xFF) shl 8) or (head[pos + 3].toInt() and 0xFF)) + 2
            if (segLen < 4 || pos + segLen > head.size || pos + segLen > eoiEnd) {
                src.inputStream().use { it.copyTo(out, 64 * 1024) }
                return
            }
            val seg = head.copyOfRange(pos, pos + segLen)
            if (mk == 0xE1 && segLen >= 10 && String(seg, 4, 6, Charsets.ISO_8859_1) == "Exif\u0000\u0000") {
                if (exifSeg == null) {
                    exifSeg = seg
                    exifPos = pos
                } else {
                    otherSegs.add(seg)
                }
            } else if (mk == 0xE1 && segLen >= 33 && String(seg, 4, xmpHdr.length, Charsets.ISO_8859_1) == xmpHdr) {
                xmpPos = pos
                oldXmp = String(seg, 4 + xmpHdr.length, segLen - 4 - xmpHdr.length, Charsets.UTF_8)
            } else {
                otherSegs.add(seg)
            }
            pos += segLen
        }
        if (sosPos < 0) {
            src.inputStream().use { it.copyTo(out, 64 * 1024) }
            return
        }
        val cleanTail = !isSeftTail && !hasPrefix
        val cleanOrder = xmpPos >= 0 && (exifPos < 0 || exifPos < xmpPos)
        val cleanXmp = oldXmp != null &&
            !oldXmp.contains("'") &&
            oldXmp.contains("Item:Mime=\"video/mp4\"") &&
            oldXmp.contains("Item:Length=\"$mp4Len\"") &&
            oldXmp.contains("Item:Padding=\"0\"") &&
            (!oldXmp.contains("OpCamera:VideoLength=") || oldXmp.contains("OpCamera:VideoLength=\"$mp4Len\""))
        if (cleanTail && cleanOrder && cleanXmp) {
            src.inputStream().use { it.copyTo(out, 64 * 1024) }
            return
        }

        val tsUs = Regex("""PresentationTimestampUs=["'](\d+)["']""").find(oldXmp ?: "")?.groupValues?.get(1) ?: "0"
        val xml = """<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description rdf:about="" xmlns:GCamera="http://ns.google.com/photos/1.0/camera/" xmlns:OpCamera="http://ns.oplus.com/photos/1.0/camera/" xmlns:Container="http://ns.google.com/photos/1.0/container/" xmlns:Item="http://ns.google.com/photos/1.0/container/item/" GCamera:MotionPhoto="1" GCamera:MotionPhotoVersion="1" GCamera:MotionPhotoPresentationTimestampUs="$tsUs" OpCamera:MotionPhotoPrimaryPresentationTimestampUs="$tsUs" OpCamera:MotionPhotoOwner="oplus" OpCamera:OLivePhotoVersion="2" OpCamera:VideoLength="$mp4Len"><Container:Directory><rdf:Seq><rdf:li rdf:parseType="Resource"><Container:Item Item:Semantic="Primary" Item:Mime="image/jpeg" Item:Length="0" Item:Padding="0"/></rdf:li><rdf:li rdf:parseType="Resource"><Container:Item Item:Semantic="MotionPhoto" Item:Mime="video/mp4" Item:Length="$mp4Len" Item:Padding="0"/></rdf:li></rdf:Seq></Container:Directory></rdf:Description></rdf:RDF></x:xmpmeta>"""
        val xmpPayload = (xmpHdr.toByteArray(Charsets.ISO_8859_1)) + xml.toByteArray(Charsets.UTF_8)
        val xmpSegLen = xmpPayload.size + 2
        if (xmpSegLen > 0xFFFF) {
            src.inputStream().use { it.copyTo(out, 64 * 1024) }
            return
        }

        out.write(byteArrayOf(0xFF.toByte(), 0xD8.toByte()))
        if (exifSeg != null) out.write(exifSeg)
        out.write(byteArrayOf(0xFF.toByte(), 0xE1.toByte(), ((xmpSegLen ushr 8) and 0xFF).toByte(), (xmpSegLen and 0xFF).toByte()))
        out.write(xmpPayload)
        for (seg in otherSegs) out.write(seg)

        RandomAccessFile(src, "r").use { raf ->
            val buf = ByteArray(64 * 1024)
            copyRange(raf, sosPos.toLong(), eoiEnd - sosPos.toLong(), out, buf)
            copyRange(raf, mp4Start, mp4Len, out, buf)
        }
    }

    private fun copyRange(raf: RandomAccessFile, offset: Long, length: Long, out: OutputStream, buf: ByteArray) {
        raf.seek(offset)
        var rem = length
        while (rem > 0L) {
            val want = minOf(rem, buf.size.toLong()).toInt()
            val got = raf.read(buf, 0, want)
            if (got <= 0) break
            out.write(buf, 0, got)
            rem -= got.toLong()
        }
    }
}

private class LiveVideoViewFactory : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        val map = args as? Map<*, *>
        val path = map?.get("path") as? String ?: ""
        return LiveVideoPlatformView(context, path)
    }
}

private class LiveVideoPlatformView(context: Context, private val path: String) :
    PlatformView, TextureView.SurfaceTextureListener {
    private val container = FrameLayout(context)
    private val textureView = TextureView(context)
    private val errView = TextView(context).apply {
        setTextColor(Color.WHITE)
        textSize = 12f
        gravity = Gravity.CENTER
        setPadding(24, 24, 24, 24)
        visibility = View.GONE
    }
    private var mediaPlayer: MediaPlayer? = null
    private var surface: Surface? = null
    private var fis: FileInputStream? = null

    init {
        textureView.layoutParams = FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT,
            FrameLayout.LayoutParams.MATCH_PARENT,
            Gravity.CENTER,
        )
        textureView.surfaceTextureListener = this
        container.addView(textureView)
        container.addView(
            errView,
            FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.MATCH_PARENT,
                Gravity.CENTER,
            ),
        )
    }

    private fun showError(msg: String) {
        container.post {
            errView.text = msg
            errView.visibility = View.VISIBLE
        }
    }

    private fun startPlayback(st: SurfaceTexture) {
        if (path.isEmpty()) {
            showError("未获取到实况视频路径")
            return
        }
        val f = File(path)
        if (!f.exists() || f.length() <= 0L) {
            showError("实况缓存文件不存在或为空")
            return
        }
        releasePlayer()
        try {
            val s = Surface(st)
            surface = s
            val stream = FileInputStream(f)
            fis = stream
            val mp = MediaPlayer().apply {
                setDataSource(stream.fd)
                setSurface(s)
                isLooping = true
                setVolume(0f, 0f)
                setOnErrorListener { _, what, extra ->
                    showError("实况播放失败 (what=$what, extra=$extra)")
                    true
                }
                setOnVideoSizeChangedListener { _, vw, vh ->
                    applyFitCenterMatrix(vw, vh)
                }
                setOnPreparedListener { player ->
                    container.post { errView.visibility = View.GONE }
                    applyFitCenterMatrix(player.videoWidth, player.videoHeight)
                    player.start()
                }
                prepareAsync()
            }
            mediaPlayer = mp
        } catch (e: Exception) {
            showError("实况解码异常：${e.message ?: e.javaClass.simpleName}")
        }
    }

    private fun applyFitCenterMatrix(videoW: Int, videoH: Int) {
        val viewW = textureView.width.toFloat()
        val viewH = textureView.height.toFloat()
        if (videoW <= 0 || videoH <= 0 || viewW <= 0f || viewH <= 0f) return
        val videoAspect = videoW.toFloat() / videoH.toFloat()
        val viewAspect = viewW / viewH
        val scaleX: Float
        val scaleY: Float
        if (videoAspect > viewAspect) {
            scaleX = 1f
            scaleY = viewAspect / videoAspect
        } else {
            scaleX = videoAspect / viewAspect
            scaleY = 1f
        }
        val matrix = Matrix()
        matrix.setScale(scaleX, scaleY, viewW / 2f, viewH / 2f)
        textureView.setTransform(matrix)
    }

    private fun releasePlayer() {
        try {
            mediaPlayer?.stop()
        } catch (_: Exception) {
        }
        try {
            mediaPlayer?.release()
        } catch (_: Exception) {
        }
        mediaPlayer = null
        try {
            surface?.release()
        } catch (_: Exception) {
        }
        surface = null
        try {
            fis?.close()
        } catch (_: Exception) {
        }
        fis = null
    }

    override fun onSurfaceTextureAvailable(st: SurfaceTexture, width: Int, height: Int) {
        startPlayback(st)
    }

    override fun onSurfaceTextureSizeChanged(st: SurfaceTexture, width: Int, height: Int) {
        mediaPlayer?.let { applyFitCenterMatrix(it.videoWidth, it.videoHeight) }
    }

    override fun onSurfaceTextureDestroyed(st: SurfaceTexture): Boolean {
        releasePlayer()
        return true
    }

    override fun onSurfaceTextureUpdated(st: SurfaceTexture) {}

    override fun getView(): View = container

    override fun dispose() {
        releasePlayer()
    }
}
