package com.halolab.z30.halolab_z30_studio

import android.content.ContentValues
import android.content.Context
import android.content.Intent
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
import android.os.Environment
import android.provider.MediaStore
import android.view.Gravity
import android.view.Surface
import android.view.TextureView
import android.view.View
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
import java.net.HttpURLConnection
import java.net.URL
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

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        usbPtp = UsbPtpTransport(applicationContext)
        flutterEngine
            .platformViewsController
            .registry
            .registerViewFactory("com.halolab.z30/live_video_view", LiveVideoViewFactory())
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
                        if (bytes == null) {
                            result.error("INVALID_ARGS", "Missing bytes", null)
                        } else {
                            try {
                                val saved = saveMediaToGallery(filename, bytes, mime)
                                result.success(saved)
                            } catch (e: Exception) {
                                result.error("SAVE_FAILED", e.message, null)
                            }
                        }
                    }
                    "getAppFilesDir" -> {
                        result.success(applicationContext.filesDir.absolutePath)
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

    private fun saveMediaToGallery(filename: String, bytes: ByteArray, mimeType: String): String {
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
                src.inputStream().use { inp -> inp.copyTo(out, 64 * 1024) }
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
        src.copyTo(outFile, overwrite = true)
        MediaScannerConnection.scanFile(applicationContext, arrayOf(outFile.absolutePath), arrayOf(mimeType), null)
        return outFile.absolutePath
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
