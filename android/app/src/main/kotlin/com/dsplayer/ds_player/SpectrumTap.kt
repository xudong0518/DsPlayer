package com.dsplayer.ds_player

import android.content.Context
import android.media.AudioManager
import android.media.AudioPlaybackConfiguration
import android.media.audiofx.Visualizer
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.MethodChannel
import kotlin.math.max
import kotlin.math.min

/**
 * 音乐播放页真实频谱（对照版 v1.3.9/v1.3.10「Android 真实频谱」）：
 * **不加任何权限**——只抓本 App 自己的播放会话：
 *  1. AudioManager 播放回调取出本进程播放器（just_audio/ExoPlayer）的
 *     audioSessionId（API 26+）；
 *  2. Visualizer(sessionId) 抓该会话的 FFT，对数分桶成 [BAR_COUNT] 根柱子，
 *     动态峰值归一 + 上快下慢平滑后经 MethodChannel 回传 Dart。
 * 部分 ROM/音频策略禁止附加音效时 attach 失败：静默降级（Dart 侧无数据即
 * 不画频谱），异常一律不外抛。
 */
object SpectrumTap {
    private const val BAR_COUNT = 24
    private const val MIN_EMIT_GAP_MS = 55L

    private val main = Handler(Looper.getMainLooper())
    private var channel: MethodChannel? = null
    private var audioManager: AudioManager? = null
    private var visualizer: Visualizer? = null
    private var sessionId = -1
    private var running = false
    private val level = FloatArray(BAR_COUNT)
    private var peak = 1.0
    private var lastEmit = 0L

    fun bind(ch: MethodChannel) {
        channel = ch
    }

    fun start(ctx: Context) {
        if (running) return
        running = true
        // AudioPlaybackCallback 需 API 26；更低版本直接无频谱（不阻塞播放）
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        try {
            val am =
                ctx.applicationContext.getSystemService(Context.AUDIO_SERVICE) as? AudioManager
                    ?: return
            audioManager = am
            am.registerAudioPlaybackCallback(callback, main)
        } catch (_: Throwable) {
            audioManager = null
        }
    }

    fun stop() {
        running = false
        try {
            audioManager?.unregisterAudioPlaybackCallback(callback)
        } catch (_: Throwable) {
        }
        audioManager = null
        release()
        level.fill(0f)
        peak = 1.0
    }

    private val callback = object : AudioManager.AudioPlaybackCallback() {
        override fun onPlaybackConfigChanged(configs: MutableList<AudioPlaybackConfiguration>?) {
            if (!running) return
            // 本回调只上报**本 App 自己**的播放器（系统按 uid 过滤），所以出现
            // 的每个会话都是自己的，不需要额外鉴权。会话 id 是隐藏成员，公开
            // SDK 里没有 → 反射取；取不到（ROM 限制隐藏 API）就保持无频谱。
            var sid = -1
            configs?.forEach { c ->
                if (sid <= 0) sid = sessionIdOf(c)
            }
            if (sid <= 0) return
            if (sid != sessionId) attach(sid)
        }
    }

    /// 反射取会话 id（`getAudioSessionId` 为 @SystemApi，公开 stub 不导出）
    private fun sessionIdOf(config: AudioPlaybackConfiguration): Int = try {
        val m = config.javaClass.getMethod("getAudioSessionId")
        (m.invoke(config) as? Int) ?: -1
    } catch (_: Throwable) {
        -1
    }

    private fun attach(sid: Int) {
        release()
        sessionId = sid
        try {
            val v = Visualizer(sid)
            val range = Visualizer.getCaptureSizeRange()
            // captureSize 必须是 [min,max] 内的 2 的幂，取 1024 上下最接近的合法值
            var size = min(range[1], 1024)
            while (size > range[0] && Integer.bitCount(size) != 1) size -= 1
            v.captureSize = size
            v.setDataCaptureListener(
                listener,
                Visualizer.getMaxCaptureRate(),
                false,
                true,
            )
            v.enabled = true
            visualizer = v
        } catch (_: Throwable) {
            // 常见于 ROM 禁改音效/会话已结束：静默放弃，等下一次播放回调重试
            sessionId = -1
        }
    }

    private fun release() {
        try {
            visualizer?.enabled = false
        } catch (_: Throwable) {
        }
        try {
            visualizer?.release()
        } catch (_: Throwable) {
        }
        visualizer = null
        sessionId = -1
        lastEmit = 0L
    }

    private val listener = object : Visualizer.OnDataCaptureListener {
        override fun onWaveFormDataCapture(
            visualizer: Visualizer?,
            waveform: ByteArray?,
            samplingRate: Int,
        ) = Unit

        override fun onFftDataCapture(
            visualizer: Visualizer?,
            fft: ByteArray?,
            samplingRate: Int,
        ) {
            if (!running || fft == null || fft.size < 8) return
            val now = System.currentTimeMillis()
            if (now - lastEmit < MIN_EMIT_GAP_MS) return
            lastEmit = now
            // FFT 为 (实部,虚部) 交织的 int8 对：fft[0]/fft[1] 是直流分量
            val bins = fft.size / 2
            val raw = FloatArray(BAR_COUNT)
            var maxRaw = 0f
            var from = 1
            for (b in 0 until BAR_COUNT) {
                // 对数分桶：低频密、高频疏，听感上更接近线性
                val frac = (b + 1).toDouble() / BAR_COUNT
                val end = Math.pow(bins.toDouble(), frac).toInt().coerceIn(from + 1, bins)
                var sum = 0.0
                for (i in from until end) {
                    val re = fft[2 * i].toInt().toDouble()
                    val im = fft[2 * i + 1].toInt().toDouble()
                    sum += Math.sqrt(re * re + im * im)
                }
                val mag = (sum / (end - from)).toFloat()
                raw[b] = mag
                if (mag > maxRaw) maxRaw = mag
                from = end
            }
            // 动态峰值归一（机型采集增益差异极大）+ 上快下慢柱体平滑
            peak = max(maxRaw.toDouble(), peak * 0.96).coerceAtLeast(1.0)
            for (b in 0 until BAR_COUNT) {
                val norm = (raw[b] / peak).toFloat().coerceIn(0f, 1f)
                level[b] = if (norm > level[b]) norm else level[b] * 0.72f
            }
            val out = ArrayList<Double>(BAR_COUNT)
            for (v in level) out.add(v.toDouble())
            main.post { if (running) channel?.invokeMethod("bars", out) }
        }
    }
}