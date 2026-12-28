package com.dsplayer.ds_player.jar_spider

import android.content.Context

/**
 * JAR 爬虫引擎桥契约（docs/plugin/JAR-ENGINE-DESIGN.md）。
 *
 * 与 kernel_bridge 同构：插件包（dex 载体 zip，市场条目 `jar`）内实现
 * `com.dsplayer.plugin.jar.JarSpiderBridge`，本接口是本体的跨包契约——
 * **包名/方法签名必须与插件 stub 逐字一致**，否则 PathClassLoader 会在插件
 * dex 内自载一份 stub 接口，与本体的接口成为两个 Class，强转必抛
 * ClassCastException（release 混淆实锤范式，proguard keep 见规则文件）。
 *
 * 六方法语义（TVBox 生态约定）：
 * - init(context, optDir)：落 appContext 与用户 jar 的 DexClassLoader 优化目录
 * - loadJar(jarPath)：DexClassLoader 加载用户 jar（dexPath 支持任意段）
 * - createSpider(jarPath, siteKey, api, ext)：按 api（`csp_类名`）反射实例化
 *   站点 spider，siteKey 写实例字段、ext 走 spider.init(context, ext)
 * - call(jarPath, siteKey, method, args)：六方法透传（home/homeVideo/category/
 *   detail/search/play/action），args 为字符串数组
 * - destroyJar(jarPath)：释放该 jar 的 loader 与 spider 实例
 * - proxy(jarPath, params)：用户 jar 内 `Proxy.proxy(params)` 静态方法
 */
interface IJarSpiderBridge {
    fun init(context: Context, optDir: String)

    fun loadJar(jarPath: String): Map<String, Any?>

    fun createSpider(
        jarPath: String,
        siteKey: String,
        api: String,
        ext: String,
    ): Map<String, Any?>

    fun call(
        jarPath: String,
        siteKey: String,
        method: String,
        args: List<String>,
    ): Map<String, Any?>

    fun destroyJar(jarPath: String)

    fun proxy(jarPath: String, params: Map<String, String>): Map<String, Any?>
}