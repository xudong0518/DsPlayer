package com.dsplayer.ds_player.kernel_bridge

import android.app.Activity
import android.os.Handler
import android.os.Looper
import com.dsplayer.ds_player.PluginTrust
import dalvik.system.PathClassLoader
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry
import java.io.File

/**
 * 桥接式内核插件宿主（docs/player/BRIDGE-KERNEL-DESIGN.md）。
 *
 * 与 so-dlopen 型内核插件（MPV/QJS/FJS 走 DynamicLibrary）不同：IJK 等
 * 播放器 API 在 Java 层，这里用 PathClassLoader(插件 sourceDir, 插件
 * nativeLibraryDir, 本体 classloader) 加载插件 APK 内的桥类——parent 指向
 * 本体 classloader，桥类实现的 IKernelBridge 直接可转型；librarySearchPath
 * 让 JVM 能解析插件 dex 里对 so 的绑定。
 *
 * 桥 = 插件粒度单例（同进程一个桥，桥内自管播放器实例与懒重建）；
 * SurfaceProducer 每次内核会话建一个，releaseTexture 时释放。
 */
object KernelBridgeHost {
    private const val CHANNEL = "com.dsplayer/kernel_bridge"

    private val mainHandler = Handler(Looper.getMainLooper())
    private var channel: MethodChannel? = null
    private var engine: FlutterEngine? = null
    private var producer: TextureRegistry.SurfaceProducer? = null
    private var bridge: IKernelBridge? = null

    /** 当前驻留桥所属的插件包（2026-12 多桥接插件：IJK / FS 共用本通道，
     *  一次只能驻留一个桥——目标包变化时丢弃旧桥并按新插件重建） */
    private var bridgePkg: String? = null

    /**
     * 事件转发：桥回调线程 → 主线程 → Dart（MethodChannel 约定主线程调用）。
     *
     * FS 1.0.3+ 的 Surface 尺寸握手中转（2026-12 真机实锤「只有声音无画面、
     * seek 无反应」）：插件按视频尺寸发 `surfaceSize` 事件，宿主必须把
     * Flutter SurfaceProducer 调到该尺寸并回执 `onSurfaceReady(token, surface)`，
     * 插件才会 `setSurface(null→surface)` 重绑并起播。不回执 → 视频管线始终
     * 停在等确认状态：音频照走、画面不出、拖动进度条也看不到变化。
     * 握手方法不在 IKernelBridge 里（旧插件无此方法），一律反射调用。
     */
    private val sink = IKernelEventSink { event ->
        if ((event["type"] as? String) == "surfaceSize") {
            ackSurfaceSize(event)
        }
        mainHandler.post { channel?.invokeMethod("event", event) }
    }

    /** surfaceSize 回执（主线程：SurfaceProducer.setSize 与桥方法都要求）。
     *  [attempt]：Surface 尚未就绪时的重试计数（插件侧有尺寸等待超时，
     *  最多 1.2s 内补齐，超时后插件自行降级，不阻断音频） */
    private fun ackSurfaceSize(event: Map<*, *>, attempt: Int = 0) {
        val token = (event["token"] as? Number)?.toLong()
        val w = (event["w"] as? Number)?.toInt() ?: 0
        val h = (event["h"] as? Number)?.toInt() ?: 0
        if (token == null) return
        mainHandler.post {
            val p = producer ?: return@post
            val b = bridge ?: return@post
            if (w > 0 && h > 0) {
                try {
                    p.setSize(w, h)
                } catch (_: Throwable) {
                    // 旧引擎无 setSize / 已释放：插件仍会按自身尺寸绑窗
                }
            }
            val surface = p.surface
            if (surface == null) {
                if (attempt < 12) {
                    mainHandler.postDelayed(
                        { ackSurfaceSize(event, attempt + 1) },
                        100L,
                    )
                }
                return@post
            }
            try {
                b.javaClass
                    .getMethod(
                        "onSurfaceReady",
                        java.lang.Long.TYPE,
                        android.view.Surface::class.java,
                    )
                    .invoke(b, token, surface)
            } catch (_: Throwable) {
                // 非 FS 桥（无握手方法）：忽略
            }
        }
    }

    /**
     * 每插件 APK 的 PathClassLoader **进程内唯一**（sourceDir 键控）。
     *
     * 铁律：同一个 so 绝对路径不能被两个 ClassLoader 打开——Android linker
     * 报 `UnsatisfiedLinkError: Shared library ".../libfsplayer.so" already
     * opened by ClassLoader A; can't open in ClassLoader B`。桥类静态块里
     * System.loadLibrary，若每次 load 都 new PathClassLoader（FS→Exo→FS 切
     * 内核、或换源重载播放器必现），第二次就炸（2026-12 真机实锤）。
     * 复用 loader 后桥类只初始化一次，rebuild 只重建桥实例本身。
     */
    private val loaders = HashMap<String, PathClassLoader>()

    private fun loaderOf(
        appInfo: android.content.pm.ApplicationInfo,
        libDir: String,
    ): PathClassLoader = synchronized(loaders) {
        loaders.getOrPut(appInfo.sourceDir) {
            PathClassLoader(
                appInfo.sourceDir,
                libDir,
                KernelBridgeHost::class.java.classLoader,
            )
        }
    }

    fun register(activity: Activity, messenger: BinaryMessenger, flutterEngine: FlutterEngine) {
        engine = flutterEngine
        channel = MethodChannel(messenger, CHANNEL).also { ch ->
            ch.setMethodCallHandler { call, result ->
                try {
                    handle(activity, call, result)
                } catch (e: Throwable) {
                    result.error("BRIDGE_ERR", e.toString(), null)
                }
            }
        }
    }

    private fun handle(activity: Activity, call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "load" -> {
                val pkg = call.argument<String>("package") ?: ""
                val lib = call.argument<String>("lib") ?: "libijkplayer.so"
                val className = call.argument<String>("className") ?: ""
                // 签名校验（2026-10-22 外部报告 §1）：PathClassLoader 会执行
                // 插件 dex 里任意代码并解析其 so 绑定，同包名冒充包等于在本进程
                // 里跑攻击者的代码。不可信一律拒绝（fail closed）。
                if (!PluginTrust.isTrusted(activity, pkg)) {
                    result.error(
                        "UNTRUSTED_PLUGIN",
                        "插件签名与本项目不一致，已拒绝加载（$pkg）",
                        null,
                    )
                    return
                }
                @Suppress("DEPRECATION")
                val info = activity.packageManager.getPackageInfo(pkg, 0)
                val appInfo = info.applicationInfo
                val libDir = appInfo?.nativeLibraryDir
                if (appInfo == null || libDir.isNullOrEmpty() || !File(libDir, lib).exists()) {
                    result.error("NOT_INSTALLED", "插件未安装或缺少 $lib", null)
                    return
                }
                if (bridge == null || bridgePkg != pkg) {
                    // 换目标插件：旧桥与其播放器实例属于上一个内核会话，
                    // 宿主侧已先 release 内核（KernelSwitcher 顺序保证），
                    // 这里直接丢弃引用并由新插件重建桥
                    try {
                        bridge?.release()
                    } catch (e: Throwable) {
                        // 旧桥释放失败不影响新桥构建（最坏内存残留一个实例）
                    }
                    bridge = null
                    bridgePkg = null
                    val cl = loaderOf(appInfo, libDir)
                    val b = cl.loadClass(className)
                        .getDeclaredConstructor().newInstance() as IKernelBridge
                    b.init(activity.applicationContext, libDir)
                    b.setEventSink(sink)
                    // FS 1.0.3+：显式开启 Surface 尺寸握手（旧插件无此方法，
                    // 反射失败即保持旧起播路径——IJK 不受影响）
                    try {
                        b.javaClass
                            .getMethod(
                                "setSurfaceSizeHandshakeEnabled",
                                java.lang.Boolean.TYPE,
                            )
                            .invoke(b, true)
                    } catch (_: Throwable) {}
                    bridge = b
                    bridgePkg = pkg
                }
                result.success(mapOf("libDir" to libDir))
            }
            "createTexture" -> {
                producer?.release()
                val p = engine?.renderer?.createSurfaceProducer()
                if (p == null) {
                    result.error("NO_ENGINE", "FlutterEngine 未就绪", null)
                    return
                }
                producer = p
                result.success(mapOf("id" to p.id()))
            }
            "releaseTexture" -> {
                producer?.release()
                producer = null
                result.success(true)
            }
            "attachSurface" -> {
                bridge?.setSurface(producer?.surface)
                result.success(true)
            }
            "setDataSource" -> {
                bridge?.setDataSource(
                    call.argument<String>("url") ?: "",
                    call.argument<Map<String, String>>("headers") ?: emptyMap(),
                    call.argument<Map<String, Any?>>("options") ?: emptyMap(),
                )
                result.success(true)
            }
            // 桥未驻留时不再假成功：seek 静默丢失正是「快进无反应」
            // 无从定性的来源之一（2026-12-31 FS 真机），报错让 Dart
            // 侧落日志并走验证/重试链
            "play" -> {
                val b = bridge
                if (b == null) result.error("NO_BRIDGE", "桥未驻留", null)
                else { b.play(); result.success(true) }
            }
            "pause" -> {
                val b = bridge
                if (b == null) result.error("NO_BRIDGE", "桥未驻留", null)
                else { b.pause(); result.success(true) }
            }
            "seekTo" -> {
                val b = bridge
                if (b == null) {
                    result.error("NO_BRIDGE", "桥未驻留，seek 未下发", null)
                } else {
                    b.seekTo((call.argument<Number>("ms") ?: 0).toLong())
                    result.success(true)
                }
            }
            "setSpeed" -> {
                val b = bridge
                if (b == null) {
                    result.error("NO_BRIDGE", "桥未驻留，setSpeed 未下发", null)
                } else {
                    b.setSpeed((call.argument<Number>("speed") ?: 1.0).toFloat())
                    result.success(true)
                }
            }
            "release" -> {
                try {
                    bridge?.release()
                } catch (_: Throwable) {}
                result.success(true)
            }
            else -> result.notImplemented()
        }
    }
}
