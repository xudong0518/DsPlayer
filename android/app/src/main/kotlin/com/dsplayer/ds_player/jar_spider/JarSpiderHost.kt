package com.dsplayer.ds_player.jar_spider

import android.app.Activity
import android.content.Context
import android.os.Handler
import android.os.Looper
import android.util.Log
import com.dsplayer.ds_player.PluginTrust
import dalvik.system.DexClassLoader
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.Executors

/**
 * JAR 爬虫引擎宿主，逐分派对齐官方 v1.4.3（`com.dsplayer.ds_player` 1.4.3）
 * 的 `jar_spider/JarSpiderHost` 反编译实现。
 *
 * 唯一链路：MainActivity.configureFlutterEngine 注册
 * `com.dsplayer/jar_spider` MethodChannel → [pool] 后台线程执行 [handle] →
 * [mainHandler] 回主线程投递 result；[ensureBridge] 在主进程用
 * [DexClassLoader] 加载 `com.dsplayer.plugin.jar.JarSpiderBridge`，
 * `init(applicationContext, codeCacheDir/jar_plugin)` 后六方法原样直调桥。
 *
 * 无非 v1.4.3 的分支：没有 status、没有未装插件专用异常、没有前置守卫、
 * 没有签名拦截、没有补丁层/独立进程/AIDL/Service、没有额外日志落盘。
 *
 * 【临时诊断 AowuTrace】：`java.io.IOException: mkdir failed: <filesDir>/aowu`
 * 来自用户 jar 内部（aowu 加固壳
 * `com.github.catvod.spider.merge.../l1l1I1l1l1l1Il1Il1.Callable.call()`），
 * 宿主侧只做状态打印，不创建/删除/重命名任何目录，不改变 v1.4.3 六方法链路。
 * 诊断完成后删除 [TRACE] 相关代码即可恢复纯净对齐态。
 */
object JarSpiderHost {
    private const val TAG = "JarSpider"
    private const val CHANNEL = "com.dsplayer/jar_spider"

    /** 临时诊断统一 tag：`adb logcat -s AowuTrace` 即可抓全量目录状态 */
    private const val TRACE = "AowuTrace"
    private const val APK_PACKAGE = "com.dsplayer.plugin.jar"
    private const val BRIDGE_CLASS = "com.dsplayer.plugin.jar.JarSpiderBridge"

    /** 主进程插件桥单例（v1.4.3 static bridge） */
    private var bridge: IJarSpiderBridge? = null

    /** v1.4.3 static channel：注册后持有引用 */
    private var channel: MethodChannel? = null

    private val mainHandler = Handler(Looper.getMainLooper())

    /** v1.4.3 Executors.newCachedThreadPool()：桥调用在后台线程，结果回主线程 */
    private val pool = Executors.newCachedThreadPool()

    private val dexName = Regex("classes\\d*\\.dex")

    fun register(activity: Activity, messenger: BinaryMessenger) {
        traceAowuDir(activity, "register", probeMkdir = false)
        // 启动期同步准备的幂等兜底（对齐 Koreplay install 的 `if (installed) return`）：
        // 正常路径已在 MainActivity.configureFlutterEngine 早期同步完成，此处
        // 只在异常降级后补做一次只读复核，失败仍不阻塞 channel 注册。
        if (!JarStartupPrepare.isPrepared()) {
            runCatching { JarStartupPrepare.prepare(activity) }
                .onFailure { JarStartupPrepare.degrade(it) }
        }
        val ch = MethodChannel(messenger, CHANNEL)
        ch.setMethodCallHandler { call, result ->
            pool.execute {
                try {
                    // 统一返回出口：桥 failOf 的 error/errorKind/stack 可能含壳把
                    // 二进制按默认编码解出的孤立代理，直接 result.success 会让
                    // StandardMessageCodec 抛 "string is not well-formed UTF-16"。
                    val out = sanitizeForChannel(handle(activity, call))
                    mainHandler.post { result.success(out) }
                } catch (t: Throwable) {
                    mainHandler.post {
                        result.error(
                            cleanUtf16("JAR_BRIDGE_ERR"),
                            cleanUtf16("${t.javaClass.simpleName}: ${t.message ?: ""}"),
                            null,
                        )
                    }
                }
            }
        }
        channel = ch
    }

    /**
     * 与 v1.4.3 handle 的 switch 分派逐分支对齐。
     *
     * 同一 jarPath 的桥调用全程持 [JarReadiness.withInitLock] 串行：官方
     * `newCachedThreadPool` 下首页多个 MethodChannel 请求会并发进桥，而壳
     * 的 native 临时库加载（cache 下 `.aowuc*` / `.awenso*` 随机名 +
     * `deleteFilesWithFeature` 清同前缀旧文件 + `System.load`）不是并发安全
     * 的；宿主把 loadJar/createSpider/call/proxy/destroyJar 收进同一把锁，
     * 保证任何时刻只有一个桥操作在飞，不改六方法链路本身。
     */
    private fun handle(activity: Activity, call: MethodCall): Any? {
        when (call.method) {
            "load" -> {
                traceArgs("load", call)
                traceAowuDir(activity, "load", probeMkdir = true)
                ensureBridge(
                    activity,
                    call.argument<String>("dir") ?: "",
                    call.argument<Boolean>("apk") == true,
                )
                return mapOf("ok" to true)
            }
            "call" -> {
                traceArgs("call", call)
                traceAowuDir(activity, "call", probeMkdir = false)
                val jarPath = call.argument<String>("jarPath") ?: ""
                val siteKey = call.argument<String>("siteKey") ?: ""
                val method = call.argument<String>("method") ?: ""
                return JarReadiness.withInitLock(jarPath) {
                    Log.i(TAG, "bridge call enter site=$siteKey method=$method")
                    val out = bridge?.call(
                        jarPath,
                        siteKey,
                        method,
                        call.argument<List<String>>("args") ?: emptyList(),
                    )
                    Log.i(TAG, "bridge call exit site=$siteKey method=$method ok=${out?.get("ok")}")
                    out ?: failNotLoaded()
                }
            }
            "proxy" -> {
                val jarPath = call.argument<String>("jarPath") ?: ""
                return JarReadiness.withInitLock(jarPath) {
                    bridge?.proxy(
                        jarPath,
                        call.argument<Map<String, String>>("params") ?: emptyMap(),
                    ) ?: failNotLoaded()
                }
            }
            "loadJar" -> {
                traceArgs("loadJar", call)
                traceAowuDir(activity, "loadJar", probeMkdir = true)
                val jarPath = call.argument<String>("jarPath") ?: ""
                return JarReadiness.withInitLock(jarPath) {
                    bridge?.loadJar(jarPath) ?: failNotLoaded()
                }
            }
            "release" -> {
                bridge = null
                return mapOf("ok" to true)
            }
            "destroyJar" -> {
                val jarPath = call.argument<String>("jarPath") ?: ""
                return JarReadiness.withInitLock(jarPath) {
                    bridge?.destroyJar(jarPath)
                    mapOf("ok" to true)
                }
            }
            "createSpider" -> {
                traceArgs("createSpider", call)
                traceAowuDir(activity, "createSpider", probeMkdir = true)
                val jarPath = call.argument<String>("jarPath") ?: ""
                return JarReadiness.withInitLock(jarPath) {
                    bridge?.createSpider(
                        jarPath,
                        call.argument<String>("siteKey") ?: "",
                        call.argument<String>("api") ?: "",
                        call.argument<String>("ext") ?: "",
                    )?.let { JarReadiness.checkCreateSpiderResult(jarPath, it) }
                        ?: failNotLoaded()
                }
            }
        }
        Log.d(TAG, "unknown method: ${call.method}")
        return null
    }

    /**
     * 与 v1.4.3 ensureBridge 对齐：
     * - optDir = `activity.codeCacheDir/jar_plugin`（同时作 init 第二参数）；
     * - 非 apk 形态：目录下 `classes*.dex` 按 `classes.dex`→1 / `classesN.dex`→N
     *   数值排序，绝对路径用 `:` 拼接，libPath = `<dir>/libs`；无 dex 只打日志返回；
     * - apk 形态：先过插件签名信任，取已安装插件的 sourceDir / nativeLibraryDir；
     * - DexClassLoader(dexPath, optDir, libPath, 宿主 ClassLoader) 加载桥类，
     *   无参构造实例化后 `init(activity.applicationContext, optDir)`。
     */
    private fun ensureBridge(activity: Activity, dir: String, apk: Boolean) {
        if (bridge != null) return
        traceAowuDir(activity, "ensureBridge", probeMkdir = true)
        val parentLoader = JarSpiderHost::class.java.classLoader
        val optDir = File(activity.codeCacheDir, "jar_plugin")
            .apply { mkdirs() }.absolutePath
        val dexPath: String
        val libPath: String
        if (apk) {
            if (!PluginTrust.isTrusted(activity, APK_PACKAGE)) {
                throw SecurityException("插件签名未信任，已拒绝加载（$APK_PACKAGE）")
            }
            val info = activity.packageManager
                .getPackageInfo(APK_PACKAGE, 0).applicationInfo
            if (info == null) {
                Log.i(TAG, "插件未安装")
                return
            }
            dexPath = info.sourceDir
            libPath = info.nativeLibraryDir ?: ""
        } else {
            val files = File(dir).listFiles { f -> f.isFile && dexName.matches(f.name) }
            val dexes = files?.sortedBy { f ->
                val n = dexName.matchEntire(f.name)?.groupValues?.get(1) ?: ""
                if (n.isEmpty()) 1 else n.toIntOrNull() ?: 999
            } ?: emptyList()
            dexPath = dexes.joinToString(":") { it.absolutePath }
            if (dexPath.isEmpty()) {
                Log.i(TAG, "插件未安装：$dir 下无 classes.dex")
                return
            }
            libPath = File(dir, "libs").absolutePath
        }
        val inst = DexClassLoader(dexPath, optDir, libPath, parentLoader)
            .loadClass(BRIDGE_CLASS)
            .getDeclaredConstructor()
            .newInstance() as IJarSpiderBridge
        Log.i(
            TRACE,
            "[init] arg0=${activity.applicationContext.javaClass.name}(Context) " +
                "arg1=$optDir(String) " +
                "arg0.filesDir=${activity.applicationContext.filesDir.absolutePath} " +
                "arg0.cacheDir=${activity.applicationContext.cacheDir.absolutePath} " +
                "arg0.codeCacheDir=${activity.applicationContext.codeCacheDir.absolutePath} " +
                "dexPath=$dexPath libPath=$libPath parentLoader=$parentLoader",
        )
        inst.init(activity.applicationContext, optDir)
        Log.i(TRACE, "[init] done bridge=${inst.javaClass.name} classLoader=${inst.javaClass.classLoader}")
        bridge = inst
    }

    /**
     * 分派时序的历史教训（不拦截、不主动重初始化）。
     *
     * 官方 v1.4.3 成功日志时序：`jar Init.init ok` → `loadJar ok` →
     * `createSpider ok`；`<filesDir>/aowu` 下的壳动态资源 jar 是业务 jar
     * 内部 `Init.init` → `NativeAmns.getLoader` 首次触发下载的，`Init.init`
     * 只在桥 `loadJar`→`invokeJarInit` 调用，`createSpider` 在 loaders 未
     * 命中时自调 `loadJar`。宿主若凭文件系统状态前置拦截，就拦住唯一
     * 触发点，壳资源永不落盘、就绪判据恒 false →
     * 永久 RESOURCE_PENDING 死锁（真机日志：45s 内 140 次 createSpider 全被拦，无任何
     * `jar Init.init ok` / `loadJar ok` / `createSpider ok`）。
     *
     * 【本轮收敛 · 不得恢复主动重初始化引导】宿主曾在上一次 createSpider
     * 真实失败后消费 pending 边沿，用官方 destroyJar + loadJar 清桥缓存并
     * 重跑 invokeJarInit。但 `loadJar` 会新建第二个 DexClassLoader，壳第二
     * 阶段（caller 为 `cache/awdatabase.db` 的解密 dex）在每个 ClassLoader
     * 里各自执行静态块：`deleteFilesWithFeature` 清 cache 下同前缀随机名
     * 临时 so 后写新文件再 `System.load`。两个壳实例争用同一前缀，一方
     * 删掉另一方刚写好的文件 → 启动期偶发
     * `dlopen failed: library ".../cache/.awensoXXXX" not found` 并闪退，
     * 开几次后缓存稳定又好 —— 与用户 2026-12-28 实锤一致。官方没有这个
     * 动作，故删除：失败只由桥真实结果经 [JarReadiness.checkCreateSpiderResult]
     * 转可重试码、Flutter 侧有限重试，重试的 createSpider 在 loaders 已命中
     * 时不会再跑 Init.init，天然自愈且不产生第二个壳实例。
     *
     * 这里只保留 [JarReadiness.withInitLock] 串行化（见 [handle] 注释），
     * 其余一律交给官方六方法。
     */

    /** v1.4.3 failNotLoaded */
    private fun failNotLoaded(): Map<String, Any?> = mapOf(
        "ok" to false,
        "errorKind" to "BRIDGE_NOT_LOADED",
        "error" to "插件桥未加载",
    )

    /** 供 PluginShutdown 清算：与 v1.4.3 release 分支同一动作（丢弃桥引用） */
    fun release() {
        bridge = null
    }

    /**
     * 临时诊断：打印 `context.filesDir` / `cacheDir` / `codeCacheDir` /
     * optDir（codeCacheDir/jar_plugin）以及 `<filesDir>/aowu` 与父目录 files
     * 的真实状态，供 `adb logcat -s AowuTrace` 判定 mkdir 失败原因。
     *
     * [probeMkdir] 为 true 时复现 jar 内部 `Callable.call()` 的同一动作
     * （`!exists() && !mkdirs()` 条件下调一次 mkdirs），只打印返回值与失败后
     * 状态；**不删除、不重命名、不吞异常**，不改变 v1.4.3 六方法链路。
     */
    private fun traceAowuDir(ctx: Context, node: String, probeMkdir: Boolean) {
        val app = ctx.applicationContext
        val files = app.filesDir
        val cache = app.cacheDir
        val codeCache = app.codeCacheDir
        val opt = File(codeCache, "jar_plugin")
        val aowu = File(files, "aowu")
        Log.i(
            TRACE,
            "[$node] ctx=${ctx.javaClass.name} app=${app.javaClass.name} " +
                "pkg=${app.packageName} filesDir=${files.absolutePath} " +
                "cacheDir=${cache.absolutePath} codeCacheDir=${codeCache.absolutePath} " +
                "optDir=${opt.absolutePath} optExists=${opt.exists()} " +
                "optIsDirectory=${opt.isDirectory} optCanWrite=${opt.canWrite()}",
        )
        Log.i(
            TRACE,
            "[$node] files(parent) exists=${files.exists()} " +
                "isDirectory=${files.isDirectory} isFile=${files.isFile} " +
                "canRead=${files.canRead()} canWrite=${files.canWrite()} " +
                "canExecute=${files.canExecute()}",
        )
        Log.i(
            TRACE,
            "[$node] aowu path=${aowu.absolutePath} exists=${aowu.exists()} " +
                "isDirectory=${aowu.isDirectory} isFile=${aowu.isFile} " +
                "canRead=${aowu.canRead()} canWrite=${aowu.canWrite()} " +
                "canExecute=${aowu.canExecute()}",
        )
        if (aowu.isFile) {
            Log.i(
                TRACE,
                "[$node] aowu IS FILE length=${aowu.length()} " +
                    "lastModified=${aowu.lastModified()} " +
                    "perm(r/w/x)=${aowu.canRead()}/${aowu.canWrite()}/${aowu.canExecute()} " +
                    "parentCanWrite=${aowu.parentFile?.canWrite()} " +
                    "renameFeasible=${aowu.parentFile?.canWrite() == true && aowu.canWrite()}",
            )
        }
        if (probeMkdir && !aowu.exists()) {
            val made = aowu.mkdirs()
            Log.i(
                TRACE,
                "[$node] aowu.mkdirs()=$made after: exists=${aowu.exists()} " +
                    "isDirectory=${aowu.isDirectory} isFile=${aowu.isFile} " +
                    "canRead=${aowu.canRead()} canWrite=${aowu.canWrite()} " +
                    "parentExists=${files.exists()} parentCanWrite=${files.canWrite()}",
            )
        }
    }

    /** 临时诊断：打印 MethodChannel 实参 key、类型与值（含所有目录参数） */
    private fun traceArgs(node: String, call: MethodCall) {
        val args = call.arguments
        val desc = if (args is Map<*, *>) {
            args.entries.joinToString(",") { (k, v) ->
                val shown = if (v is Collection<*>) "size=${v.size}" else "$v"
                "$k=${v?.javaClass?.simpleName}:$shown"
            }
        } else {
            "${args?.javaClass?.simpleName}:$args"
        }
        Log.i(TRACE, "[$node] argsType=${args?.javaClass?.name} $desc")
    }
}
