package com.dsplayer.ds_player.jar_spider

import android.content.Context
import java.io.File
import java.util.concurrent.ConcurrentHashMap
import java.util.zip.ZipFile

/**
 * JAR 引擎首次启动的就绪状态机、初始化串行锁与 MethodChannel 统一返回出口清洗。
 *
 * 事实依据（官方 v1.4.3 反编译存档）：
 * - `07-plugin-jar-1.2.0/.../JarSpiderBridge.java`：loadJar 用
 *   `new DexClassLoader(jarPath, optDir, new File(file.getParentFile(), "libs"),
 *   getClass().getClassLoader())`，invokeJarInit 反射 `Init.init(Context)` 且
 *   对 Init.init 抛出的异常「不阻断」；createSpider 在 loaders 未命中时自调
 *   loadJar，随后 `loadClass` + `invokeInit`（aowu 壳 AowuShinidie.init）；
 *   失败走 failOf 返回 errorKind/error/stack 原样字符串。
 * - `08-config-aowu/.../Init.java`：Init.init 只把 Application Context 与
 *   `aowunnn.amns` 输入流传给 native getLoader，得到 `cache/awdatabase.db`
 *   的 DexClassLoader 即返回；**不等** woshinidie 动态资源准备完成。
 * - `08-config-aowu/.../NativeAmns.java`：`getSpider(loader, name)` 是 native。
 * - `08-config-aowu/.../AowuShinidie.java`：`public final Spider ... =
 *   Init.getSpider(getClass().getName())` 在**构造时**取内部 Spider；资源未
 *   就绪时 native 返回 null，final 字段恒 null，invokeInit 调
 *   `spider.init(context, ext)` 即 `NullPointerException`（日志实锤）。
 * - `08-config-aowu/.../merge/l1lIl1l1IlIlIl1l1I/l1l1I1l1l1l1Il1Il1.java`：
 *   `Executors.newSingleThreadExecutor()` + `submit(Callable).get(30s)`，
 *   Callable 内 `synchronized(类)` + volatile 双检：在 `<filesDir>/aowu` 下
 *   先写 `woshinidie.jar.tmp`、校验 md5、再 renameTo 成正式 `woshinidie.jar`；
 *   异常被 `catch(Throwable)` 吞成 null，静态标志失败时保持 false。
 *
 * 因此 `jar Init.init ok` 只代表主业务 dex 可用，不代表 woshinidie 资源就绪。
 * 本文件只做只读判据 + 记账 + 串行锁 + 统一出口清洗，不改 jar 内部逻辑、
 * 不创建/写/删/改名任何壳资源文件，不恢复旧隔离架构。
 *
 * 【重要 · 不得用作放行判据，也不得驱动宿主重初始化】[stateOf] /
 * [shellResourceReady] / [zipIntact] 仅供启动期只读报告
 * （JarStartupPrepare.Report）与诊断；[shouldGuide] 的 pending 记账同样
 * 只是诊断信息，宿主绝不能据此在分派前拦截 createSpider/call/proxy，
 * 也不能据此触发 destroyJar + loadJar 重建桥（第二个 DexClassLoader 与
 * 既有壳实例争用 cache 下随机名临时 so，启动期偶发 dlopen not found）。
 * `files/aowu/woshinidie.jar` 恰恰是业务 jar 内部 `Init.init` 首次触发下载的，
 * 而 `Init.init` 由桥 loadJar→invokeJarInit 调用、createSpider 在 loaders
 * 未命中时自调 loadJar。宿主前置要求「壳 jar 已落盘」会拦住唯一触发点，
 * 形成永久 RESOURCE_PENDING 死锁（真机日志：45s 内 140 次 createSpider
 * 被拦，无 `jar Init.init ok`）。未就绪一律由桥真实结果经
 * [checkCreateSpiderResult] 转可重试码，Flutter 侧有限重试。
 */
internal object JarReadiness {
    enum class State { JAR_MISSING, PREPARING, READY }

    private const val SHELL_DIR = "aowu"
    private const val SHELL_JAR = "woshinidie.jar"

    /** 壳动态资源 jar 的最小可信体积（官方线上包约 2.68 MB） */
    private const val ZIP_MIN_SIZE = 1024L

    /** 每个 jarPath 只允许一次「资源未就绪 → 就绪」边沿的重初始化引导 */
    private val guided = ConcurrentHashMap.newKeySet<String>()

    /** 资源/初始化未就绪记账：Init.init 或 createSpider 失败后登记，
     *  资源完整后由 [shouldGuide] 消费，触发一次 destroyJar+loadJar。 */
    private val pending = ConcurrentHashMap.newKeySet<String>()

    /** 同一 jarPath 的初始化串行锁（synchronized 可重入，嵌套安全） */
    private val locks = ConcurrentHashMap<String, Any>()

    private fun lockFor(jarPath: String): Any = locks.computeIfAbsent(jarPath) { Any() }

    /** 对同一 jar 的就绪判据、引导、createSpider 结果记账整体加锁 */
    inline fun <T> withInitLock(jarPath: String, block: () -> T): T =
        synchronized(lockFor(jarPath), block)

    /**
     * 状态由文件系统只读推导，无目录/文件写操作：
     * - 业务 jar 未落盘或头不合法 → [State.JAR_MISSING]
     * - 壳目录已建但 `.tmp` 在写 / 正式 `.jar` 未落盘 / ZIP 不完整
     *   → [State.PREPARING]
     * - 其余（含不使用壳资源的普通 jar 源）→ [State.READY]，走官方链路
     */
    fun stateOf(ctx: Context, jarPath: String): State {
        if (!looksLoadable(File(jarPath))) return State.JAR_MISSING
        val shell = File(ctx.applicationContext.filesDir, "aowu")
        // 非壳源（或壳尚未启动）：不放行会死锁，交给官方链路自行 loadJar
        if (!shell.isDirectory) return State.READY
        val names = shell.list()
        if (names == null || names.isEmpty()) return State.PREPARING
        if (names.any { it.endsWith(".tmp") }) return State.PREPARING
        if (names.none { it.endsWith(".jar") }) return State.PREPARING
        if (!shellResourceReady(ctx)) return State.PREPARING
        return State.READY
    }

    /** 业务 jar 可加载性：已落盘、非空、ZIP(`PK\x03\x04`) 或裸 dex(`dex\n`) 头 */
    fun looksLoadable(f: File): Boolean {
        if (!f.isFile || f.length() <= 4) return false
        return try {
            f.inputStream().use { s ->
                val h = ByteArray(4)
                val n = s.read(h)
                n == 4 && (
                    h[0] == 0x50.toByte() && h[1] == 0x4B.toByte() &&
                        h[2] == 0x03.toByte() && h[3] == 0x04.toByte() ||
                        h[0] == 0x64.toByte() && h[1] == 0x65.toByte() &&
                        h[2] == 0x78.toByte() && h[3] == 0x0A.toByte()
                    )
            }
        } catch (_: Throwable) {
            false
        }
    }

    /**
     * 壳动态资源就绪判据（只读）：无 `.tmp` 在写，且存在 ZIP 完整的正式 jar。
     * 优先校验 `woshinidie.jar`；壳目录里有其它完整资源 jar 时也放行
     * （官方日志有 `files/aowu/pvideo-v8`，不误判非壳文件）。
     */
    fun shellResourceReady(ctx: Context): Boolean {
        val shell = File(ctx.applicationContext.filesDir, SHELL_DIR)
        if (!shell.isDirectory) return true
        val names = shell.list() ?: return false
        if (names.any { it.endsWith(".tmp") }) return false
        val jars = names.filter { it.endsWith(".jar") }
        if (jars.isEmpty()) return false
        val main = File(shell, SHELL_JAR)
        if (main.exists()) return zipIntact(main)
        return jars.any { zipIntact(File(shell, it)) }
    }

    /** ZIP 完整性：体积下限 + 头合法 + 可枚举到非目录 entry（只读打开） */
    fun zipIntact(f: File): Boolean {
        if (!f.isFile || f.length() < ZIP_MIN_SIZE) return false
        if (!looksLoadable(f)) return false
        return try {
            ZipFile(f).use { zf ->
                val entries = zf.entries()
                while (entries.hasMoreElements()) {
                    if (!entries.nextElement().isDirectory) return true
                }
                false
            }
        } catch (_: Throwable) {
            false
        }
    }

    /** PREPARING/INIT_FAILED 记账：资源就绪后由 [shouldGuide] 消费一次 */
    fun markPending(jarPath: String) {
        pending.add(jarPath)
    }

    /** 资源未就绪 → 就绪的边沿（只作只读记账/诊断，宿主不消费）。
     *  失败自愈一律由桥真实结果 + Flutter 有限重试完成，不在此重建桥。 */
    fun shouldGuide(jarPath: String): Boolean = pending.remove(jarPath) && guided.add(jarPath)

    fun markReady(jarPath: String) {
        guided.remove(jarPath)
    }

    /**
     * createSpider 结果检查：命中「内部 Spider 为 null / 资源文件缺失」特征时
     * 登记 pending 并返回可重试的 INIT_FAILED，不透传 failOf 的原始 stack
     * （原始 stack 可能含损坏字节，且对 Flutter 无重试语义）。其余错误原样返回。
     */
    fun checkCreateSpiderResult(jarPath: String, out: Map<String, Any?>): Map<String, Any?> {
        if (out["ok"] == true) return out
        val kind = out["errorKind"]?.toString() ?: ""
        val err = out["error"]?.toString() ?: ""
        val stack = out["stack"]?.toString() ?: ""
        val initFailure = kind == "NullPointerException" ||
            kind == "FileNotFoundException" ||
            err.contains("Spider.init") ||
            err.contains("null object reference") ||
            stack.contains("AowuShinidie") ||
            stack.contains("FileNotFoundException")
        if (!initFailure) return out
        markPending(jarPath)
        return initFailed()
    }

    /** 可识别的「初始化中/未就绪」结果，字段兼顾 Dart 的 code/message 与
     *  既有 errorKind/error 错误映射。文案固定，不含损坏字节。 */
    fun notReady(): Map<String, Any?> = mapOf(
        "ok" to false,
        "code" to "JAR_NOT_READY",
        "message" to "jar 正在准备，请稍后重试",
        "errorKind" to "JAR_NOT_READY",
        "error" to "jar 正在准备，请稍后重试",
    )

    /** 壳资源（含 .tmp / 正式 jar）尚未就绪：不标永久 READY */
    fun resourcePending(): Map<String, Any?> = mapOf(
        "ok" to false,
        "code" to "RESOURCE_PENDING",
        "message" to "引擎资源准备中，请稍后重试",
        "errorKind" to "RESOURCE_PENDING",
        "error" to "引擎资源准备中，请稍后重试",
    )

    /** Init.init / AowuShinidie 初始化失败：标记失败并等待资源就绪后重初始化 */
    fun initFailed(): Map<String, Any?> = mapOf(
        "ok" to false,
        "code" to "INIT_FAILED",
        "message" to "引擎初始化失败，正在重试",
        "errorKind" to "INIT_FAILED",
        "error" to "引擎初始化失败，正在重试",
    )
}

/** 递归清洗返回给 Flutter 的所有字符串（Map key / value / List / Array / String）。 */
internal fun sanitizeForChannel(value: Any?): Any? = when (value) {
    is String -> cleanUtf16(value)
    is Map<*, *> -> {
        val out = LinkedHashMap<Any?, Any?>(value.size)
        for ((k, v) in value) out[sanitizeForChannel(k)] = sanitizeForChannel(v)
        out
    }
    is Iterable<*> -> value.map { sanitizeForChannel(it) }
    is Array<*> -> value.map { sanitizeForChannel(it) }
    else -> value
}

/**
 * 移除孤立高代理、孤立低代理等非法 UTF-16 序列；合法的 high+low 代理对保留。
 * 异常 message / error code 也走这里，避免 result.error 传入损坏字符串。
 */
internal fun cleanUtf16(s: String): String {
    if (s.isEmpty()) return s
    var wellFormed = true
    for (i in s.indices) {
        val c = s[i]
        val orphanHigh = c.isHighSurrogate() &&
            (i + 1 == s.length || !s[i + 1].isLowSurrogate())
        val orphanLow = c.isLowSurrogate() &&
            (i == 0 || !s[i - 1].isHighSurrogate())
        if (orphanHigh || orphanLow) {
            wellFormed = false
            break
        }
    }
    if (wellFormed) return s
    val sb = StringBuilder(s.length)
    var i = 0
    while (i < s.length) {
        val c = s[i]
        if (c.isHighSurrogate() && i + 1 < s.length && s[i + 1].isLowSurrogate()) {
            sb.append(c).append(s[i + 1])
            i += 2
        } else if (c.isHighSurrogate() || c.isLowSurrogate()) {
            i++
        } else {
            sb.append(c)
            i++
        }
    }
    return sb.toString()
}
