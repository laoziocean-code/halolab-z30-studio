package com.halolab.z30.halolab_z30_studio

import android.content.ContentValues
import android.content.Context
import android.net.Uri
import android.opengl.GLES20
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import android.view.TextureView
import android.view.View
import android.widget.FrameLayout
import androidx.annotation.OptIn
import androidx.media3.common.Effect
import androidx.media3.common.MediaItem
import androidx.media3.common.Player
import androidx.media3.common.util.GlProgram
import androidx.media3.common.util.GlUtil
import androidx.media3.common.util.Size
import androidx.media3.common.util.UnstableApi
import androidx.media3.effect.BaseGlShaderProgram
import androidx.media3.effect.GlEffect
import androidx.media3.effect.GlShaderProgram
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.transformer.Composition
import androidx.media3.transformer.EditedMediaItem
import androidx.media3.transformer.Effects
import androidx.media3.transformer.ExportException
import androidx.media3.transformer.ExportResult
import androidx.media3.transformer.ProgressHolder
import androidx.media3.transformer.Transformer
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference
import kotlin.math.abs

data class CubeLutData(
    val size: Int,
    val rgbFloat: FloatArray, // length = size^3 * 3, RGB order with R fastest
)

data class VideoGradeParams(
    val intensity: Float = 1.0f,
    val exposure: Float = 0.0f,
    val contrast: Float = 1.0f,
    val saturation: Float = 1.0f,
    val temp: Float = 0.0f,
    val highlights: Float = 0.0f,
    val shadows: Float = 0.0f,
    val vignette: Float = 0.0f,
    val bypass: Boolean = false,
)

object CubeLutParser {
    fun parseFile(path: String?): CubeLutData? {
        if (path.isNullOrBlank()) return null
        val file = File(path)
        if (!file.exists() || !file.canRead()) return null
        return parseText(file.readText(Charsets.UTF_8))
    }

    fun parseText(text: String): CubeLutData? {
        var size = 0
        val vals = ArrayList<Float>(33 * 33 * 33 * 3)
        for (raw in text.lineSequence()) {
            val line = raw.substringBefore('#').trim()
            if (line.isEmpty()) continue
            val parts = line.split(Regex("\\s+"))
            when (parts[0]) {
                "TITLE", "DOMAIN_MIN", "DOMAIN_MAX", "LUT_1D_SIZE" -> continue
                "LUT_3D_SIZE" -> {
                    size = parts.getOrNull(1)?.toIntOrNull() ?: return null
                }
                else -> {
                    if (parts.size == 3) {
                        val r = parts[0].toFloatOrNull() ?: return null
                        val g = parts[1].toFloatOrNull() ?: return null
                        val b = parts[2].toFloatOrNull() ?: return null
                        vals.add(r.coerceIn(0f, 1f))
                        vals.add(g.coerceIn(0f, 1f))
                        vals.add(b.coerceIn(0f, 1f))
                    }
                }
            }
        }
        if (size !in 2..65) return null
        val expected = size * size * size * 3
        if (vals.size != expected) return null
        return CubeLutData(size, vals.toFloatArray())
    }
}

@OptIn(UnstableApi::class)
class VideoLutGlEffect(
    @Volatile var lutData: CubeLutData? = null,
    @Volatile var params: VideoGradeParams = VideoGradeParams(),
) : GlEffect {
    override fun toGlShaderProgram(context: Context, useHdr: Boolean): GlShaderProgram {
        return VideoLutShaderProgram(useHdr, { lutData }, { params })
    }

    override fun isNoOp(inputWidth: Int, inputHeight: Int): Boolean = false
}

@OptIn(UnstableApi::class)
private class VideoLutShaderProgram(
    useHdr: Boolean,
    private val lutProvider: () -> CubeLutData?,
    private val paramsProvider: () -> VideoGradeParams,
) : BaseGlShaderProgram(useHdr, /* inputTexturePoolCapacity= */ 1) {
    private val glProgram: GlProgram = GlProgram(VERTEX_SHADER, FRAGMENT_SHADER)
    private var lutTexId: Int = 0
    private var uploadedLutRef: CubeLutData? = null
    private var uploadedLutSize: Int = 1

    init {
        glProgram.setBufferAttribute(
            "aFramePosition",
            GlUtil.getNormalizedCoordinateBounds(),
            GlUtil.HOMOGENEOUS_COORDINATE_VECTOR_SIZE,
        )
    }

    override fun configure(inputWidth: Int, inputHeight: Int): Size = Size(inputWidth, inputHeight)

    override fun drawFrame(inputTexId: Int, presentationTimeUs: Long) {
        val lut = lutProvider()
        val p = paramsProvider()
        if (lut !== uploadedLutRef) {
            uploadLutAs2dStrip(lut)
            uploadedLutRef = lut
        }

        glProgram.use()
        glProgram.setSamplerTexIdUniform("uTexSampler", inputTexId, 0)
        glProgram.setSamplerTexIdUniform("uLutTex", lutTexId, 1)
        glProgram.setFloatUniform("uLutSize", uploadedLutSize.toFloat())
        glProgram.setFloatUniform("uHasLut", if (lut != null && !p.bypass) 1f else 0f)
        glProgram.setFloatUniform("uIntensity", if (p.bypass) 0f else p.intensity.coerceIn(0f, 1f))
        glProgram.setFloatUniform("uExposure", if (p.bypass) 0f else p.exposure.coerceIn(-3f, 3f))
        glProgram.setFloatUniform("uContrast", if (p.bypass) 1f else p.contrast.coerceIn(0.2f, 2.5f))
        glProgram.setFloatUniform("uSaturation", if (p.bypass) 1f else p.saturation.coerceIn(0f, 2.5f))
        glProgram.setFloatUniform("uTemp", if (p.bypass) 0f else p.temp.coerceIn(-1f, 1f))
        glProgram.setFloatUniform("uHighlights", if (p.bypass) 0f else p.highlights.coerceIn(-1f, 1f))
        glProgram.setFloatUniform("uShadows", if (p.bypass) 0f else p.shadows.coerceIn(-1f, 1f))
        glProgram.setFloatUniform("uVignette", if (p.bypass) 0f else p.vignette.coerceIn(0f, 1f))
        glProgram.bindAttributesAndUniforms()

        GLES20.glDrawArrays(GLES20.GL_TRIANGLE_STRIP, 0, 4)
    }

    /**
     * Uploads a N^3 .cube table as a portable 2D Hald strip (width = N*N, height = N)
     * with bilinear + slice interpolation inside the shader so it works reliably on
     * both OpenGL ES 2.0 and ES 3.0 GPUs inside Media3 Transformer / ExoPlayer.
     */
    private fun uploadLutAs2dStrip(lut: CubeLutData?) {
        if (lutTexId == 0) {
            val ids = IntArray(1)
            GLES20.glGenTextures(1, ids, 0)
            lutTexId = ids[0]
        }
        GLES20.glActiveTexture(GLES20.GL_TEXTURE1)
        GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, lutTexId)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MIN_FILTER, GLES20.GL_LINEAR)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MAG_FILTER, GLES20.GL_LINEAR)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_S, GLES20.GL_CLAMP_TO_EDGE)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_T, GLES20.GL_CLAMP_TO_EDGE)

        if (lut == null) {
            uploadedLutSize = 1
            val buf = ByteBuffer.allocateDirect(4).order(ByteOrder.nativeOrder())
            buf.put(byteArrayOf(0, 0, 0, 255.toByte())).position(0)
            GLES20.glTexImage2D(GLES20.GL_TEXTURE_2D, 0, GLES20.GL_RGBA, 1, 1, 0, GLES20.GL_RGBA, GLES20.GL_UNSIGNED_BYTE, buf)
            GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
            return
        }

        val n = lut.size
        uploadedLutSize = n
        val texW = n * n
        val texH = n
        val rgba = ByteArray(texW * texH * 4)
        for (b in 0 until n) {
            for (g in 0 until n) {
                for (r in 0 until n) {
                    val srcIdx = ((b * n + g) * n + r) * 3
                    val dstX = b * n + r
                    val dstIdx = (g * texW + dstX) * 4
                    rgba[dstIdx] = (lut.rgbFloat[srcIdx].coerceIn(0f, 1f) * 255f + 0.5f).toInt().toByte()
                    rgba[dstIdx + 1] = (lut.rgbFloat[srcIdx + 1].coerceIn(0f, 1f) * 255f + 0.5f).toInt().toByte()
                    rgba[dstIdx + 2] = (lut.rgbFloat[srcIdx + 2].coerceIn(0f, 1f) * 255f + 0.5f).toInt().toByte()
                    rgba[dstIdx + 3] = 255.toByte()
                }
            }
        }
        val buf = ByteBuffer.allocateDirect(rgba.size).order(ByteOrder.nativeOrder())
        buf.put(rgba).position(0)
        GLES20.glTexImage2D(GLES20.GL_TEXTURE_2D, 0, GLES20.GL_RGBA, texW, texH, 0, GLES20.GL_RGBA, GLES20.GL_UNSIGNED_BYTE, buf)
        GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
    }

    override fun release() {
        super.release()
        if (lutTexId != 0) {
            GLES20.glDeleteTextures(1, intArrayOf(lutTexId), 0)
            lutTexId = 0
        }
        glProgram.delete()
    }

    companion object {
        private const val VERTEX_SHADER = """
            attribute vec4 aFramePosition;
            varying vec2 vTexSamplingCoord;
            void main() {
                gl_Position = aFramePosition;
                vTexSamplingCoord = vec2(aFramePosition.x * 0.5 + 0.5, aFramePosition.y * 0.5 + 0.5);
            }
        """

        private const val FRAGMENT_SHADER = """
            precision mediump float;
            uniform sampler2D uTexSampler;
            uniform sampler2D uLutTex;
            uniform float uLutSize;
            uniform float uHasLut;
            uniform float uIntensity;
            uniform float uExposure;
            uniform float uContrast;
            uniform float uSaturation;
            uniform float uTemp;
            uniform float uHighlights;
            uniform float uShadows;
            uniform float uVignette;
            varying vec2 vTexSamplingCoord;

            vec3 sampleCube3D(vec3 c) {
                float n = uLutSize;
                float slice = clamp(c.b, 0.0, 1.0) * (n - 1.0);
                float slice0 = floor(slice);
                float slice1 = min(slice0 + 1.0, n - 1.0);
                float f = slice - slice0;
                float texW = n * n;
                float u0 = (slice0 * n + clamp(c.r, 0.0, 1.0) * (n - 1.0) + 0.5) / texW;
                float u1 = (slice1 * n + clamp(c.r, 0.0, 1.0) * (n - 1.0) + 0.5) / texW;
                float v = (clamp(c.g, 0.0, 1.0) * (n - 1.0) + 0.5) / n;
                vec3 col0 = texture2D(uLutTex, vec2(u0, v)).rgb;
                vec3 col1 = texture2D(uLutTex, vec2(u1, v)).rgb;
                return mix(col0, col1, f);
            }

            void main() {
                vec4 src = texture2D(uTexSampler, vTexSamplingCoord);
                // Step 1: Pre-LUT exposure & white-balance shift (smooth in N-Log / HLG space).
                vec3 c = clamp(src.rgb * exp2(uExposure), 0.0, 1.0);
                c.r = clamp(c.r * (1.0 + uTemp * 0.12), 0.0, 1.0);
                c.b = clamp(c.b * (1.0 - uTemp * 0.12), 0.0, 1.0);

                // Step 2: 3D LUT transform (N-Log/HLG -> Rec.709 creative grade) mixed by intensity.
                if (uHasLut > 0.5) {
                    vec3 lutCol = sampleCube3D(c);
                    c = mix(c, lutCol, uIntensity);
                }

                // Step 3: Post-LUT display-space highlights, shadows, contrast, saturation & vignette.
                float luma0 = dot(c, vec3(0.2126, 0.7152, 0.0722));
                float hiMask = smoothstep(0.45, 0.95, luma0);
                float shMask = 1.0 - smoothstep(0.02, 0.45, luma0);
                c = clamp(c + hiMask * uHighlights * 0.22 + shMask * uShadows * 0.22, 0.0, 1.0);

                c = clamp((c - 0.5) * uContrast + 0.5, 0.0, 1.0);
                float luma = dot(c, vec3(0.2126, 0.7152, 0.0722));
                c = clamp(mix(vec3(luma), c, uSaturation), 0.0, 1.0);

                if (uVignette > 0.001) {
                    vec2 uv = vTexSamplingCoord - vec2(0.5);
                    float dist = dot(uv, uv) * 2.2;
                    float vig = clamp(1.0 - uVignette * 0.55 * smoothstep(0.22, 1.15, dist), 0.25, 1.0);
                    c *= vig;
                }
                gl_FragColor = vec4(c, src.a);
            }
        """
    }
}

@OptIn(UnstableApi::class)
class VideoLutViewFactory(private val messenger: BinaryMessenger) :
    PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        val map = args as? Map<*, *>
        val videoPath = map?.get("videoPath") as? String ?: ""
        val lutPath = map?.get("lutPath") as? String
        return VideoLutPlatformView(context, messenger, viewId, videoPath, lutPath)
    }
}

@OptIn(UnstableApi::class)
private class VideoLutPlatformView(
    context: Context,
    messenger: BinaryMessenger,
    viewId: Int,
    videoPath: String,
    lutPath: String?,
) : PlatformView {
    private val container = FrameLayout(context)
    private val textureView = TextureView(context)
    private val effect = VideoLutGlEffect(CubeLutParser.parseFile(lutPath), VideoGradeParams())
    private val player: ExoPlayer = ExoPlayer.Builder(context).build()
    private val channel = MethodChannel(messenger, "com.halolab.z30/video_lut_view_$viewId")

    init {
        textureView.layoutParams = FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT,
            FrameLayout.LayoutParams.MATCH_PARENT,
        )
        container.addView(textureView)
        player.setVideoTextureView(textureView)
        player.repeatMode = Player.REPEAT_MODE_ALL
        player.volume = 0f
        player.setVideoEffects(listOf<Effect>(effect))
        if (videoPath.isNotEmpty()) {
            player.setMediaItem(MediaItem.fromUri(Uri.fromFile(File(videoPath))))
            player.prepare()
            player.playWhenReady = true
        }
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "updateParams" -> {
                    val newLutPath = call.argument<String>("lutPath")
                    if (newLutPath != null) {
                        effect.lutData = CubeLutParser.parseFile(newLutPath)
                    }
                    val cur = effect.params
                    effect.params = VideoGradeParams(
                        intensity = (call.argument<Double>("intensity")?.toFloat()) ?: cur.intensity,
                        exposure = (call.argument<Double>("exposure")?.toFloat()) ?: cur.exposure,
                        contrast = (call.argument<Double>("contrast")?.toFloat()) ?: cur.contrast,
                        saturation = (call.argument<Double>("saturation")?.toFloat()) ?: cur.saturation,
                        temp = (call.argument<Double>("temp")?.toFloat()) ?: cur.temp,
                        highlights = (call.argument<Double>("highlights")?.toFloat()) ?: cur.highlights,
                        shadows = (call.argument<Double>("shadows")?.toFloat()) ?: cur.shadows,
                        vignette = (call.argument<Double>("vignette")?.toFloat()) ?: cur.vignette,
                        bypass = call.argument<Boolean>("bypass") ?: cur.bypass,
                    )
                    result.success(true)
                }
                "togglePlay" -> {
                    val play = !player.playWhenReady
                    player.playWhenReady = play
                    result.success(play)
                }
                "seekTo" -> {
                    val ms = call.argument<Number>("ms")?.toLong() ?: 0L
                    player.seekTo(ms.coerceAtLeast(0L))
                    result.success(true)
                }
                "setMuted" -> {
                    val muted = call.argument<Boolean>("muted") ?: true
                    player.volume = if (muted) 0f else 1f
                    result.success(muted)
                }
                "getPosition" -> {
                    val dur = player.duration.let { if (it > 0L) it else 0L }
                    result.success(
                        mapOf(
                            "positionMs" to player.currentPosition.coerceAtLeast(0L),
                            "durationMs" to dur,
                            "playing" to player.playWhenReady,
                            "muted" to (player.volume <= 0.01f),
                        )
                    )
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun getView(): View = container

    override fun dispose() {
        channel.setMethodCallHandler(null)
        player.release()
    }
}

@OptIn(UnstableApi::class)
object VideoLutExporter {
    val progressPct = AtomicInteger(0)
    val state = AtomicReference("idle") // idle | running | done | error
    val lastError = AtomicReference<String?>(null)
    private val mainHandler = Handler(Looper.getMainLooper())

    fun exportGradedVideo(
        context: Context,
        inputPath: String,
        lutPath: String?,
        params: VideoGradeParams,
        outFilename: String,
        onComplete: (Result<Map<String, String>>) -> Unit,
    ) {
        progressPct.set(0)
        state.set("running")
        lastError.set(null)

        val safeName = if (outFilename.endsWith(".mp4", ignoreCase = true)) outFilename else "$outFilename.mp4"
        val tmpOut = File(context.cacheDir, "hl_export_${System.currentTimeMillis()}.mp4")
        val effect = VideoLutGlEffect(CubeLutParser.parseFile(lutPath), params)

        mainHandler.post {
            try {
                val edited = EditedMediaItem.Builder(MediaItem.fromUri(Uri.fromFile(File(inputPath))))
                    .setEffects(Effects(emptyList(), listOf<Effect>(effect)))
                    .build()
                val progressHolder = ProgressHolder()
                lateinit var transformer: Transformer
                val poll = object : Runnable {
                    override fun run() {
                        if (state.get() != "running") return
                        val s = transformer.getProgress(progressHolder)
                        if (s == Transformer.PROGRESS_STATE_AVAILABLE) {
                            progressPct.set(progressHolder.progress.coerceIn(0, 99))
                        }
                        mainHandler.postDelayed(this, 200)
                    }
                }
                transformer = Transformer.Builder(context)
                    .addListener(object : Transformer.Listener {
                        override fun onCompleted(composition: Composition, exportResult: ExportResult) {
                            mainHandler.removeCallbacks(poll)
                            progressPct.set(100)
                            state.set("done")
                            try {
                                val saved = saveVideoToGallery(context, safeName, tmpOut)
                                tmpOut.delete()
                                onComplete(Result.success(saved))
                            } catch (e: Exception) {
                                tmpOut.delete()
                                state.set("error")
                                lastError.set(e.message)
                                onComplete(Result.failure(e))
                            }
                        }

                        override fun onError(
                            composition: Composition,
                            exportResult: ExportResult,
                            exportException: ExportException,
                        ) {
                            mainHandler.removeCallbacks(poll)
                            tmpOut.delete()
                            state.set("error")
                            lastError.set(exportException.message)
                            onComplete(Result.failure(exportException))
                        }
                    })
                    .build()
                transformer.start(edited, tmpOut.absolutePath)
                mainHandler.postDelayed(poll, 200)
            } catch (e: Exception) {
                tmpOut.delete()
                state.set("error")
                lastError.set(e.message)
                onComplete(Result.failure(e))
            }
        }
    }

    private fun saveVideoToGallery(context: Context, filename: String, src: File): Map<String, String> {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val resolver = context.contentResolver
            val relPath = "${Environment.DIRECTORY_MOVIES}/HaloLabZ30"
            val values = ContentValues().apply {
                put(MediaStore.MediaColumns.DISPLAY_NAME, filename)
                put(MediaStore.MediaColumns.MIME_TYPE, "video/mp4")
                put(MediaStore.MediaColumns.RELATIVE_PATH, relPath)
                put(MediaStore.MediaColumns.IS_PENDING, 1)
            }
            val uri = resolver.insert(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, values)
                ?: throw IllegalStateException("MediaStore video insert failed")
            resolver.openOutputStream(uri)?.use { out ->
                src.inputStream().use { it.copyTo(out, 64 * 1024) }
                out.flush()
            } ?: throw IllegalStateException("Cannot open video output stream")
            values.clear()
            values.put(MediaStore.MediaColumns.IS_PENDING, 0)
            resolver.update(uri, values, null, null)
            return mapOf("savedPath" to "$relPath/$filename", "contentUri" to uri.toString())
        }
        val dir = File(Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_MOVIES), "HaloLabZ30")
        dir.mkdirs()
        val dst = File(dir, filename)
        src.copyTo(dst, overwrite = true)
        return mapOf("savedPath" to dst.absolutePath, "contentUri" to Uri.fromFile(dst).toString())
    }
}
