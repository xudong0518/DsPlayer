package com.dsplayer.ds_player.jar_spider

import android.content.Context
import android.os.SystemClock
import android.util.Log
import java.io.File

/**
 * 启动期运行环境同步准备（按 Koreplay `feat/arm64-seed-core` 的
 * `CapabilityBootstrap.install` 时序映射）。
 *
 * Koreplay 的做法（反编译/源码已核对）：
 * - `MobileApp.attachBaseContext` 在任何业务代码之前**同步**调用
 *   `CapabilityBootstrap.install(this)`；install 内用 `Future.get()` 等待
 *   所有插件 staging 完成，随后 `installed = true`，才放行业务；
 * - `seedBundledPlugins` 把 `assets/koreplay/seed/<id>-<abi>.koreplugin`
 *   预装到 `noBackupFilesDir/plugins/`，先写临时文件、验签/验 pluginId、
 *   比版本，再 `Files.move(REPLACE_EXISTING)` 原子落盘，`.seeded.json` 记账；
 * - `loadCache`/`verifyEntries` 用 stamp + size + sha256 只读复核缓存，
 *   命中直接用、未命中才重建；失败只记 `pluginFailures`，
 *   「插件加载失败只当作没有这个能力，不能连累整个启动流程」。
 *
 * 映射到本工程（保持 v1.4.3 对齐，不改 jar 内部逻辑、不动依赖）：
 * - [prepare] 在 FlutterEngine 就绪后、任何桥注册/MethodChannel 调用之前
 *   同步完成一次**只读**环境完整性复核，登记 [isPrepared] 与 [Report]；
 * - 就绪判据仍由 [JarReadiness.stateOf] / [JarReadiness.zipIntact] 承担，
 *   资源未就绪时 `JarSpiderHost.guardReady` 返回可重试码，不放行 createSpider；
 * - 资源就绪边沿用官方六方法 destroyJar + loadJar 清失败缓存并重跑
 *   invokeJarInit，等价于 Koreplay 的重建/重启宿主的缓存恢复效果；
 * - [environmentOrder] 固定运行环境准备顺序，与 `MainActivity` 的注册顺序
 *   一一对应（Koreplay「Assemble in catalog order so the dex path is the
 *   same on every launch」）。
 *
 * 本对象**只读**：不创建、不写、不删、不改名任何文件；任何异常只降级为
 * 「未完成准备」，不抛出、不阻塞冷启动。
 */
internal object JarStartupPrepare {
    private const val TAG = "JarStartupPrepare"
    private const val CACHE_DIR = "jar_cache"

    /**
     * 运行环境准备顺序（catalog order，每次启动一致）。
     * 与 `MainActivity.configureFlutterEngine` 的注册顺序逐项对应：
     * FlutterEngine → QJS → Python → 路径选择 → Media3 内核桥 → JAR 引擎桥
     * → 业务 jar 缓存 → 壳自身异步资源（不阻塞宿主）。
     */
    val environmentOrder: List<String> = listOf(
        "flutter_engine",
        "qjs",
        "python",
        "path_picker",
        "media3_kernel",
        "jar_engine",
        "jar_user_cache",
        "jar_shell_resource",
    )

    /** 同步准备报告：只读复核结果，供日志与就绪边沿判定。 */
    data class Report(
        val cacheDirExists: Boolean,
        val cachedJars: Int,
        val intactJars: Int,
        val staleTemps: Int,
        val shellResourceReady: Boolean,
        val elapsedMs: Long,
    )

    @Volatile
    private var prepared = false

    @Volatile
    private var last: Report? = null

    fun isPrepared(): Boolean = prepared

    fun report(): Report? = last

    /**
     * 启动期同步准备：只读复核业务 jar 缓存与壳资源状态并登记就绪。
     * 对齐 Koreplay `install()` 的「宿主同步等待准备完成」时序，但本工程
     * 的落盘/校验由 `JarStore`（Dart）与官方桥承担，此处只做只读复核，
     * 不重复下载、不预置任何资源文件。
     */
    fun prepare(ctx: Context): Report {
        val started = SystemClock.elapsedRealtime()
        val appCtx = ctx.applicationContext
        val cache = File(appCtx.filesDir, CACHE_DIR)
        val jars = cache.listFiles { f -> f.isFile && f.name.endsWith(".jar") }
            ?: emptyArray()
        var intact = 0
        for (f in jars) {
            if (JarReadiness.zipIntact(f)) intact++
        }
        val temps = cache.listFiles { f -> f.isFile && f.name.endsWith(".tmp") }
            ?: emptyArray()
        val shellReady = JarReadiness.shellResourceReady(appCtx)
        val r = Report(
            cacheDirExists = cache.isDirectory,
            cachedJars = jars.size,
            intactJars = intact,
            staleTemps = temps.size,
            shellResourceReady = shellReady,
            elapsedMs = SystemClock.elapsedRealtime() - started,
        )
        last = r
        prepared = true
        Log.i(
            TAG,
            "startup prepare order=${environmentOrder.joinToString(" -> ")} " +
                "cache=${r.cacheDirExists} jars=${r.cachedJars}/${r.intactJars} " +
                "temps=${r.staleTemps} shellReady=${r.shellResourceReady} " +
                "elapsed=${r.elapsedMs}ms",
        )
        return r
    }

    /** 失败降级：只读复核异常时仅清空就绪登记，不抛、不阻塞宿主启动。 */
    fun degrade(t: Throwable) {
        prepared = false
        last = null
        Log.w(TAG, "startup prepare degraded: ${t.javaClass.simpleName}", t)
    }
}
