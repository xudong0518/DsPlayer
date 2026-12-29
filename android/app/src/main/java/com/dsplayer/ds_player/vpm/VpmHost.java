/* VPM 宿主编排：Registry + Loader + 生命周期派发 + 日志/内容实例注册表。
 *
 * 职责边界（第一期）：
 * - 只主动加载声明 lifecycle 的启用模块；其余模块在打开页面时才 attach。
 * - 生命周期回调串行派发（全局锁），单模块异常隔离并自动停用该模块，
 *   不连累宿主与其他模块；仓库锁不跨模块代码执行（Registry 自带同步）。
 * - 内容实例（ModuleSource）落注册表并映射 DsPlayer 站源业务（第二期）：
 *   Dart 侧派生站源列表，spiderCall 经 engine().create() 的 Spider 执行。
 * - 退出清算走 shutdown()，由 PluginShutdown 在 MainActivity.onDestroy 调用。 */
package com.dsplayer.ds_player.vpm;

import android.app.Activity;
import android.app.Application;
import android.content.ComponentCallbacks2;
import android.content.Context;
import android.content.Intent;
import android.content.res.Configuration;
import android.content.pm.ShortcutInfo;
import android.content.pm.ShortcutManager;
import android.graphics.drawable.Icon;
import android.os.Build;
import android.os.Bundle;
import android.util.Log;
import com.fongmi.vodplus.module.ModuleEntry;
import com.fongmi.vodplus.module.CrawlerEngine;
import com.fongmi.vodplus.module.ModuleSource;
import com.fongmi.vodplus.module.PlaybackSession;
import com.fongmi.vodplus.module.SourceRequest;
import com.github.catvod.crawler.Spider;
import com.fongmi.vodplus.module.NativeLibraries;
import java.io.File;
import java.text.SimpleDateFormat;
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Date;
import java.util.Deque;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.HashMap;
import java.util.concurrent.ConcurrentHashMap;
import org.json.JSONArray;
import org.json.JSONObject;

public final class VpmHost {
    private static volatile VpmHost instance;

    /** 单模块日志环形缓冲上限。 */
    private static final int MAX_LOG_LINES = 200;

    private final Context appContext;
    private final VpmRegistry registry;
    private final Object lifecycleLock = new Object();
    private final Map<String, Runtime> runtimes = new ConcurrentHashMap<>();
    private final Map<String, Deque<String>> logs = new ConcurrentHashMap<>();
    private final Map<String, Map<String, ModuleSource>> sources = new ConcurrentHashMap<>();
    /** 站源 Spider 缓存（key=moduleId:instanceId），停用/卸载/清数据时销毁。 */
    private final Map<String, Spider> spiders = new ConcurrentHashMap<>();
    /** 播放会话缓存（key=moduleId:instanceId:itemId），STOP 后移除。 */
    private final Map<String, PlaybackSession> playbackSessions = new ConcurrentHashMap<>();
    private int startedActivities;
    private volatile boolean foreground;
    private boolean callbacksRegistered;
    private Application.ActivityLifecycleCallbacks activityCallbacks;
    private ComponentCallbacks2 componentCallbacks;
    private volatile boolean shutDown;

    /** 一个已加载（attach 完成）的模块实例及其运行状态。 */
    static final class Runtime {
        VpmRegistry.Record record;
        VpmManifest manifest;
        ModuleEntry entry;
        VpmEnvironment environment;
        VpmClassLoader classLoader;
        boolean ready;
        boolean enabledInProcess;
        String error = "";
    }

    /** install 结果：previousVersionCode=0 为首装；needsRestart 表示含原生库需重启生效。 */
    public static final class InstallOutcome {
        public final VpmRegistry.Record record;
        public final int previousVersionCode;
        public final boolean needsRestart;

        InstallOutcome(VpmRegistry.Record record, int previousVersionCode, boolean needsRestart) {
            this.record = record;
            this.previousVersionCode = previousVersionCode;
            this.needsRestart = needsRestart;
        }
    }

    private VpmHost(Context context) {
        appContext = context.getApplicationContext();
        registry = new VpmRegistry(appContext);
    }

    public static VpmHost init(Context context) {
        VpmHost host = instance;
        if (host == null) {
            synchronized (VpmHost.class) {
                host = instance;
                if (host == null) {
                    host = new VpmHost(context);
                    instance = host;
                }
            }
        }
        host.onInit();
        return host;
    }

    public static VpmHost get() {
        return instance;
    }

    public VpmRegistry registry() {
        return registry;
    }

    public Context appContext() {
        return appContext;
    }

    private void onInit() {
        synchronized (lifecycleLock) {
            if (callbacksRegistered) return;
            shutDown = false;
            registerCallbacks();
            installNativeLibraryProvider();
        }
        // 冷启动主动加载声明 lifecycle 的启用模块（后台线程，不阻塞首帧）。
        new Thread(this::startEnabledLifecycleModules, "vpm-startup").start();
    }

    private void registerCallbacks() {
        Application app = (Application) appContext;
        activityCallbacks =
                new Application.ActivityLifecycleCallbacks() {
                    @Override
                    public void onActivityStarted(Activity activity) {
                        synchronized (lifecycleLock) {
                            if (++startedActivities == 1) {
                                foreground = true;
                                dispatchVisibility(true);
                            }
                        }
                    }

                    @Override
                    public void onActivityStopped(Activity activity) {
                        synchronized (lifecycleLock) {
                            if (--startedActivities <= 0) {
                                startedActivities = 0;
                                foreground = false;
                                dispatchVisibility(false);
                            }
                        }
                    }

                    @Override public void onActivityCreated(Activity a, Bundle b) {}
                    @Override public void onActivityResumed(Activity a) {}
                    @Override public void onActivityPaused(Activity a) {}
                    @Override public void onActivitySaveInstanceState(Activity a, Bundle b) {}
                    @Override public void onActivityDestroyed(Activity a) {}
                };
        app.registerActivityLifecycleCallbacks(activityCallbacks);
        componentCallbacks =
                new ComponentCallbacks2() {
                    @Override
                    public void onTrimMemory(int level) {
                        synchronized (lifecycleLock) {
                            for (Runtime runtime : runtimes.values())
                                if (runtime.ready && runtime.manifest.lifecycle)
                                    guard(runtime, () -> runtime.entry.onTrimMemory(level));
                        }
                    }

                    @Override public void onConfigurationChanged(Configuration c) {}
                    @Override public void onLowMemory() {}
                };
        app.registerComponentCallbacks(componentCallbacks);
        callbacksRegistered = true;
    }

    /** 前后台事件只派发给已就绪的 lifecycle 模块（lifecycle.visibility）。 */
    private void dispatchVisibility(boolean toForeground) {
        for (Runtime runtime : runtimes.values()) {
            if (!runtime.ready || !runtime.manifest.lifecycle) continue;
            guard(
                    runtime,
                    () -> {
                        if (toForeground) runtime.entry.onHostForeground();
                        else runtime.entry.onHostBackground();
                    });
        }
    }

    private void installNativeLibraryProvider() {
        NativeLibraries.install(
                new NativeLibraries.Provider() {
                    @Override
                    public boolean load(String name) throws Exception {
                        for (VpmRegistry.Record record : registry.list()) {
                            if (!record.enabled) continue;
                            File dir =
                                    new File(
                                            new File(registry.moduleDir(record), "lib"),
                                            VpmRegistry.processAbi());
                            for (String fileName :
                                    new String[] {"lib" + name + ".so", name + ".so"}) {
                                File so = new File(dir, fileName);
                                if (so.isFile()) {
                                    System.load(so.getAbsolutePath());
                                    return true;
                                }
                            }
                        }
                        return false;
                    }

                    @Override
                    public File asset(String name) throws Exception {
                        if (name == null || name.contains("..")) return null;
                        for (VpmRegistry.Record record : registry.list()) {
                            if (!record.enabled) continue;
                            File inAssets =
                                    new File(new File(registry.moduleDir(record), "assets"), name);
                            if (inAssets.isFile()) return inAssets;
                            File inRoot = new File(registry.moduleDir(record), name);
                            if (inRoot.isFile()) return inRoot;
                        }
                        return null;
                    }
                });
    }

    // ================= 安装 / 启停 / 卸载 =================

    public InstallOutcome installModule(File archive) throws Exception {
        VpmPackage pack;
        try {
            pack = new VpmPackage(archive);
        } catch (SecurityException e) {
            throw new VpmException("signatureInvalid", e.getMessage(), e);
        } catch (IllegalArgumentException e) {
            throw new VpmException("invalidPackage", e.getMessage(), e);
        } catch (Exception e) {
            // 缺三件套/manifest 解析失败/超限等包结构问题统一归 invalidPackage。
            throw new VpmException("invalidPackage", e.getMessage(), e);
        }
        synchronized (lifecycleLock) {
            Runtime old = runtimes.get(pack.manifest.id);
            boolean wasLoaded = old != null && old.entry != null;
            int[] previous = new int[1];
            VpmRegistry.Record record = registry.install(pack, previous);
            boolean needsRestart = wasLoaded && !pack.manifest.hotReloadable();
            if (wasLoaded) closeRuntimeLocked(pack.manifest.id, false);
            appendLog(
                    record.id,
                    (previous[0] == 0 ? "已安装 " : "已更新到 ")
                            + record.version
                            + "（" + record.versionCode + "）");
            if (record.enabled && record.lifecycle && !record.entry.isEmpty()) {
                if (needsRestart) {
                    appendLog(record.id, "含原生库/浏览器运行时，完整退出并重新打开 App 后生效");
                } else {
                    enableSequenceLocked(record, false);
                }
            }
            registry.cleanupStaleDirs();
            return new InstallOutcome(record, previous[0], needsRestart);
        }
    }

    public VpmRegistry.Record setEnabled(String id, boolean enabled) throws Exception {
        synchronized (lifecycleLock) {
            registry.setEnabled(id, enabled);
            VpmRegistry.Record record = registry.get(id);
            if (enabled) {
                if (record.lifecycle && !record.entry.isEmpty()) {
                    enableSequenceLocked(record, false);
                } else {
                    Runtime runtime = runtimes.get(id);
                    if (runtime != null) freshTaskScope(runtime);
                }
                appendLog(id, "已启用");
            } else {
                disableRuntimeLocked(id);
                appendLog(id, "已停用");
            }
            return registry.get(id);
        }
    }

    public void uninstall(String id) throws Exception {
        synchronized (lifecycleLock) {
            VpmRegistry.Record record = registry.get(id);
            if (record == null) throw new VpmException("notFound", "模块未安装：" + id);
            // 未驻留的 lifecycle 模块也加载一次走 onUninstall，失败不阻断卸载。
            if (!runtimes.containsKey(id) && record.lifecycle && !record.entry.isEmpty()) {
                try {
                    ensureLoadedLocked(record);
                } catch (Exception e) {
                    appendLog(id, "卸载前加载失败，跳过 onUninstall：" + e.getMessage());
                }
            }
            closeRuntimeLocked(id, true);
            registry.uninstall(id);
            sources.remove(id);
            destroySpiders(id);
            appendLog(id, "已卸载（模块数据保留）");
        }
    }

    /** 清除数据：先关运行实例防文件占用，保留安装/配置/授权/置顶。 */
    public void clearData(String id) throws Exception {
        synchronized (lifecycleLock) {
            VpmRegistry.Record record = registry.get(id);
            if (record == null) throw new VpmException("notFound", "模块未安装：" + id);
            closeRuntimeLocked(id, false);
            sources.remove(id);
            destroySpiders(id);
            registry.clearData(id);
            appendLog(id, "已清除模块数据与缓存（配置保留）");
        }
    }

    /**
     * 配置接管闸门：敏感能力授权默认关。未授权拒绝并记日志，返回 null
     * 让宿主保留原流程；已授权才把已分配配置交给模块 engine.normalizeConfig。
     * 当前尚无站源业务调用方（第二期映射时接入），闸门先行落地防绕过。
     */
    public String normalizeAssignedConfig(String id, String sourceUrl) throws Exception {
        synchronized (lifecycleLock) {
            VpmRegistry.Record record = registry.get(id);
            if (record == null) throw new VpmException("notFound", "模块未安装：" + id);
            if (!record.configTakeover) {
                appendLog(id, "拒绝配置接管：敏感能力未授权（安装不等于授权）");
                return null;
            }
            String assigned = registry.readAssignedConfig(id);
            if (assigned == null) {
                appendLog(id, "配置接管已授权但尚未分配配置");
                return null;
            }
            Runtime runtime = ensureLoadedLocked(record);
            com.fongmi.vodplus.module.CrawlerEngine engine = runtime.entry.engine();
            if (engine == null) {
                appendLog(id, "模块未提供 CrawlerEngine，配置接管无从执行");
                return null;
            }
            String normalized = engine.normalizeConfig(assigned, sourceUrl);
            appendLog(id, normalized == null ? "模块未接管已分配配置" : "模块已接管已分配配置");
            return normalized;
        }
    }

    /** 桌面快捷方式：ShortcutManager 动态/固定快捷方式指向模块页面 trampoline。 */
    public boolean createShortcut(String id) throws Exception {
        VpmRegistry.Record record = registry.get(id);
        if (record == null) throw new VpmException("notFound", "模块未安装：" + id);
        if (Build.VERSION.SDK_INT < 25)
            throw new VpmException("unknown", "当前系统版本不支持桌面快捷方式");
        ShortcutManager manager = appContext.getSystemService(ShortcutManager.class);
        if (manager == null || !manager.isRequestPinShortcutSupported())
            throw new VpmException("unknown", "当前桌面不支持添加快捷方式");
        Intent intent = new Intent(appContext, VpmShortcutActivity.class);
        intent.setAction(Intent.ACTION_VIEW);
        intent.putExtra(VpmModulePageActivity.EXTRA_MODULE_ID, id);
        ShortcutInfo info = new ShortcutInfo.Builder(appContext, "vpm-" + id)
                .setShortLabel(record.name.isEmpty() ? id : record.name)
                .setLongLabel(record.name.isEmpty() ? id : record.name)
                .setIcon(Icon.createWithResource(appContext, appContext.getApplicationInfo().icon))
                .setIntent(intent)
                .build();
        boolean requested = manager.requestPinShortcut(info, null);
        appendLog(id, requested ? "已请求添加桌面快捷方式" : "桌面快捷方式请求被拒绝");
        return requested;
    }

    private void startEnabledLifecycleModules() {
        try {
            for (VpmRegistry.Record record : registry.list()) {
                if (!record.enabled || !record.lifecycle || record.entry.isEmpty()) continue;
                synchronized (lifecycleLock) {
                    try {
                        enableSequenceLocked(record, true);
                    } catch (Exception e) {
                        // 单模块启动失败已在 enableSequence 内自动停用并记日志。
                        Log.w("VpmHost", "模块启动失败 " + record.id + "：" + e.getMessage());
                    }
                }
            }
        } catch (Exception e) {
            Log.w("VpmHost", "读取模块索引失败：" + e.getMessage());
        }
    }

    /**
     * 启用序列：attach →（onInstall | onUpdate）→ onEnable → onHostReady。
     * 冷启动同版本只 attach+onHostReady（onEnable 不重复）；任一步异常
     * 自动停用该模块并抛 VpmException(module_error)。
     */
    private void enableSequenceLocked(VpmRegistry.Record record, boolean coldStart)
            throws Exception {
        Runtime runtime = ensureLoadedLocked(record);
        if (runtime.ready) return;
        freshTaskScope(runtime);
        try {
            int last = record.lastEnabledVersionCode;
            if (last == 0) {
                runtime.entry.onInstall();
                runtime.entry.onEnable();
            } else if (last != record.versionCode) {
                runtime.entry.onUpdate(last);
                if (!coldStart) runtime.entry.onEnable();
            } else if (!coldStart) {
                runtime.entry.onEnable();
            }
            runtime.entry.onHostReady();
        } catch (Throwable e) {
            runtime.ready = false;
            runtime.enabledInProcess = false;
            runtime.error = String.valueOf(e);
            invalidateTasks(runtime);
            sources.remove(record.id);
                destroySpiders(record.id);
            appendLog(record.id, "启用失败，已自动停用：" + e);
            try {
                registry.setEnabled(record.id, false);
            } catch (Exception ignored) {
                // 索引写失败时内存状态仍为未就绪，下次启动会再试并再失败，不假装成功。
            }
            throw new VpmException("module_error", "模块启用失败：" + e.getMessage(), e);
        }
        runtime.ready = true;
        runtime.enabledInProcess = true;
        runtime.error = "";
        registry.markEnabledVersion(record.id, record.versionCode);
        if (foreground) guard(runtime, () -> runtime.entry.onHostForeground());
    }

    private void disableRuntimeLocked(String id) {
        Runtime runtime = runtimes.get(id);
        // 先使旧任务/会话失效，再派发 onDisable（协议顺序）。
        if (runtime != null) invalidateTasks(runtime);
        sources.remove(id);
            destroySpiders(id);
        if (runtime == null) return;
        if (runtime.manifest.lifecycle && runtime.enabledInProcess)
            guard(runtime, () -> runtime.entry.onDisable());
        runtime.ready = false;
        runtime.enabledInProcess = false;
    }

    /** 关闭实例：停用语义 + 可选 onUninstall + close，丢弃类加载器引用。 */
    private void closeRuntimeLocked(String id, boolean uninstall) {
        Runtime runtime = runtimes.get(id);
        if (runtime == null) return;
        disableRuntimeLocked(id);
        if (uninstall && runtime.manifest.lifecycle)
            guard(runtime, () -> runtime.entry.onUninstall());
        guard(runtime, () -> runtime.entry.close());
        runtimes.remove(id);
    }

    // ================= 加载 =================

    /** 页面打开前确保入口已 attach（非 lifecycle 模块在此首次加载）。 */
    public Runtime ensureEntryForPage(String id) throws Exception {
        synchronized (lifecycleLock) {
            VpmRegistry.Record record = registry.get(id);
            if (record == null) throw new VpmException("notFound", "模块未安装：" + id);
            if (!record.enabled) throw new VpmException("disabled", "模块已停用：" + record.name);
            if (record.entry.isEmpty())
                throw new VpmException("noPage", "该模块没有代码入口，无法打开页面");
            Runtime runtime = ensureLoadedLocked(record);
            if (record.lifecycle && !runtime.ready) enableSequenceLocked(record, false);
            return runtime;
        }
    }

    private Runtime ensureLoadedLocked(VpmRegistry.Record record) throws Exception {
        Runtime existing = runtimes.get(record.id);
        if (existing != null && existing.record.digest.equals(record.digest)) {
            existing.record = record;
            return existing;
        }
        if (existing != null) closeRuntimeLocked(record.id, false);
        if (record.entry.isEmpty())
            throw new VpmException("noPage", "该模块没有代码入口");
        // 加载前对安装包做完整复验（签名+逐文件摘要），防安装目录被篡改后直接执行。
        VpmPackage pack;
        try {
            pack = new VpmPackage(registry.archiveFile(record));
        } catch (Exception e) {
            throw new VpmException("signatureInvalid", "已安装模块包复验失败：" + e.getMessage(), e);
        }
        if (!pack.digest.equals(record.digest) || !pack.manifest.id.equals(record.id))
            throw new VpmException("signatureInvalid", "已安装模块包与索引不一致");
        File moduleDir = registry.moduleDir(record);
        File optDir =
                new File(
                        new File(appContext.getCodeCacheDir(), "vpm"),
                        record.id + "-" + record.digest.substring(0, Math.min(12, record.digest.length())));
        optDir.mkdirs();
        File nativeDir = new File(new File(moduleDir, "lib"), VpmRegistry.processAbi());
        VpmClassLoader loader =
                new VpmClassLoader(
                        registry.archiveFile(record).getAbsolutePath(),
                        optDir.getAbsolutePath(),
                        nativeDir.isDirectory() ? nativeDir.getAbsolutePath() : null,
                        VpmHost.class.getClassLoader(),
                        record.bundled);
        ModuleEntry entry;
        try {
            Class<?> type = loader.loadClass(record.entry);
            entry = (ModuleEntry) type.getDeclaredConstructor().newInstance();
        } catch (Throwable e) {
            throw new VpmException("module_error", "模块入口加载失败：" + e, e);
        }
        VpmModuleContext context =
                new VpmModuleContext(
                        appContext, record.id, registry.dataDir(record.id), registry.cacheDir(record.id));
        context.setClassLoader(loader);
        VpmEnvironment environment = new VpmEnvironment(this, record, moduleDir, context);
        Runtime runtime = new Runtime();
        runtime.record = record;
        runtime.manifest = pack.manifest;
        runtime.entry = entry;
        runtime.environment = environment;
        runtime.classLoader = loader;
        environment.setTasks(newTaskScope(record.id));
        if (!record.enabled) environment.currentTasks().invalidate();
        try {
            entry.attach(environment);
        } catch (Throwable e) {
            environment.currentTasks().invalidate();
            appendLog(record.id, "attach 失败：" + e);
            throw new VpmException("module_error", "模块 attach 失败：" + e.getMessage(), e);
        }
        runtimes.put(record.id, runtime);
        appendLog(record.id, "入口已加载 " + record.entry);
        return runtime;
    }

    private VpmTasks newTaskScope(String id) {
        return new VpmTasks(id, appContext, message -> appendLog(id, message));
    }

    private void freshTaskScope(Runtime runtime) {
        VpmTasks current = runtime.environment.currentTasks();
        if (current == null || !current.isActive())
            runtime.environment.setTasks(newTaskScope(runtime.record.id));
    }

    private void invalidateTasks(Runtime runtime) {
        VpmTasks current = runtime.environment.currentTasks();
        if (current != null) current.invalidate();
    }

    private interface GuardedAction {
        void run() throws Exception;
    }

    /** 生命周期回调异常隔离：记日志与错误状态，不向上抛、不连累其他模块。 */
    private void guard(Runtime runtime, GuardedAction action) {
        try {
            action.run();
        } catch (Throwable e) {
            runtime.error = String.valueOf(e);
            appendLog(runtime.record.id, "生命周期回调异常：" + e);
        }
    }

    // ================= 页面 / 注册表 / 日志 =================

    public void openPage(String id, String route, String instanceId) {
        Intent intent = new Intent(appContext, VpmModulePageActivity.class);
        intent.putExtra(VpmModulePageActivity.EXTRA_MODULE_ID, id);
        intent.putExtra(VpmModulePageActivity.EXTRA_ROUTE, route == null ? "" : route);
        intent.putExtra(
                VpmModulePageActivity.EXTRA_INSTANCE_ID, instanceId == null ? "" : instanceId);
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
        appContext.startActivity(intent);
    }

    void registerSource(String moduleId, ModuleSource source) {
        sources.computeIfAbsent(moduleId, key -> new ConcurrentHashMap<>())
                .put(source.instanceId, source);
        appendLog(moduleId, "注册内容实例 " + source.instanceId + "（" + source.name + "）");
    }

    void removeSource(String moduleId, String instanceId) {
        Map<String, ModuleSource> map = sources.get(moduleId);
        if (map != null) map.remove(instanceId);
    }

    public List<ModuleSource> sourcesOf(String moduleId) {
        Map<String, ModuleSource> map = sources.get(moduleId);
        return map == null ? new ArrayList<>() : new ArrayList<>(map.values());
    }

    // ================= 站源业务映射（第二期） =================

    private void destroySpiders(String moduleId) {
        for (String key : new ArrayList<>(spiders.keySet())) {
            if (key.startsWith(moduleId + ":")) {
                Spider spider = spiders.remove(key);
                if (spider != null) {
                    try { spider.destroy(); } catch (Throwable ignored) {}
                }
            }
        }
        for (String key : new ArrayList<>(playbackSessions.keySet()))
            if (key.startsWith(moduleId + ":")) playbackSessions.remove(key);
    }

    private void destroyAllSpiders() {
        for (Spider spider : spiders.values()) {
            try { spider.destroy(); } catch (Throwable ignored) {}
        }
        spiders.clear();
        playbackSessions.clear();
    }

    /** 取（或建）站源 Spider：确保模块已加载启用、站源已注册、engine 可用。
     *  建 Spider 在 lifecycleLock 内，业务调用在锁外（调用方线程池）。 */
    private Spider spiderFor(String id, String instanceId) throws Exception {
        String cacheKey = id + ":" + instanceId;
        Spider cached = spiders.get(cacheKey);
        if (cached != null) return cached;
        synchronized (lifecycleLock) {
            cached = spiders.get(cacheKey);
            if (cached != null) return cached;
            VpmRegistry.Record record = registry.get(id);
            if (record == null) throw new VpmException("notFound", "模块未安装：" + id);
            if (!record.enabled) throw new VpmException("disabled", "模块已停用：" + record.name);
            Runtime runtime = ensureLoadedLocked(record);
            if (record.lifecycle && !runtime.ready) enableSequenceLocked(record, false);
            ModuleSource source = null;
            for (ModuleSource candidate : sourcesOf(id))
                if (candidate.instanceId.equals(instanceId)) source = candidate;
            if (source == null)
                throw new VpmException("noSource", "该模块尚未注册站源实例：" + instanceId);
            CrawlerEngine engine = runtime.entry.engine();
            if (engine == null)
                throw new VpmException("noSource", "模块未提供 CrawlerEngine 站源引擎");
            SourceRequest request = new SourceRequest(
                    "module:" + id + ":" + instanceId, source.api, source.extension, "", "");
            if (!engine.supports(request))
                throw new VpmException("noSource", "模块引擎不支持该站源：" + source.api);
            Spider spider = engine.create(request);
            if (spider == null)
                throw new VpmException("noSource", "模块引擎未创建站源 Spider");
            spider.siteKey = request.key;
            spider.init(appContext, source.extension);
            spiders.put(cacheKey, spider);
            appendLog(id, "站源 Spider 已创建 " + instanceId);
            return spider;
        }
    }

    /** 站源六方法调用（与 jar 桥 method/args 同构）。后端冷启动等待
     *  由 Spider 内部处理，宿主以 Dart 侧 60s 超时兜底；本方法在
     *  桥的站源线程池执行，不阻塞管理通道。 */
    public String spiderCall(String id, String instanceId, String method, List<String> args)
            throws Exception {
        Spider spider = spiderFor(id, instanceId);
        switch (method) {
            case "home":
                return spider.homeContent(!args.isEmpty() && "1".equals(args.get(0)));
            case "homeVideo":
                return spider.homeVideoContent();
            case "category": {
                HashMap<String, String> extend = new HashMap<>();
                if (args.size() > 3 && !args.get(3).isEmpty()) {
                    JSONObject parsed = new JSONObject(args.get(3));
                    java.util.Iterator<String> keys = parsed.keys();
                    while (keys.hasNext()) {
                        String k = keys.next();
                        extend.put(k, parsed.optString(k));
                    }
                }
                return spider.categoryContent(
                        arg(args, 0), arg(args, 1), !"false".equals(arg(args, 2)), extend);
            }
            case "detail": {
                List<String> ids = new ArrayList<>();
                if (!args.isEmpty()) ids.add(args.get(0));
                return spider.detailContent(ids);
            }
            case "search":
                return spider.searchContent(arg(args, 0), false, arg(args, 1));
            case "play":
                return spider.playerContent(arg(args, 0), arg(args, 1), new ArrayList<>());
            case "action":
                return spider.action(arg(args, 0));
            default:
                throw new VpmException("unknown", "未知站源方法：" + method);
        }
    }

    private static String arg(List<String> args, int index) {
        return index < args.size() && args.get(index) != null ? args.get(index) : "";
    }

    /** 播放会话上报：首报建会话（engine.playback），STOP 后移除。 */
    public void playbackReport(String id, String instanceId, String itemId,
            String reference, String event, long positionMs, boolean paused) throws Exception {
        String cacheKey = id + ":" + instanceId + ":" + itemId;
        PlaybackSession session = playbackSessions.get(cacheKey);
        if (session == null) {
            synchronized (lifecycleLock) {
                VpmRegistry.Record record = registry.get(id);
                if (record == null || !record.enabled) return;
                Runtime runtime = ensureLoadedLocked(record);
                CrawlerEngine engine = runtime.entry.engine();
                if (engine == null) return;
                session = engine.playback(instanceId, itemId, reference);
                if (session == null) return;
                playbackSessions.put(cacheKey, session);
            }
        }
        PlaybackSession.Event parsed;
        try {
            parsed = PlaybackSession.Event.valueOf(event);
        } catch (IllegalArgumentException e) {
            return;
        }
        session.report(parsed, positionMs, paused);
        if (parsed == PlaybackSession.Event.STOP) playbackSessions.remove(cacheKey);
    }

    /** CatalogHost 入口（supports catalog）：站源目录查询走已注册
     *  VPM 站源的 Spider；历史/收藏/直播宿主未开放给模块，明确抛
     *  UnsupportedOperationException，不假装空数据。 */
    public com.fongmi.vodplus.module.catalog.CatalogHost catalogHost(String moduleId) {
        return new com.fongmi.vodplus.module.catalog.CatalogHost() {
            private ModuleSource find(String siteKey) throws Exception {
                for (VpmRegistry.Record record : registry.list())
                    for (ModuleSource source : sourcesOf(record.id))
                        if (("module:" + record.id + ":" + source.instanceId).equals(siteKey))
                            return source;
                throw new VpmException("noSource", "站源不存在：" + siteKey);
            }

            private JSONObject callJson(String site, String method, List<String> args)
                    throws Exception {
                ModuleSource source = find(site);
                String data = spiderCall(source.moduleId, source.instanceId, method, args);
                return data == null || data.isEmpty() ? new JSONObject() : new JSONObject(data);
            }

            @Override public String currentSite() {
                List<ModuleSource> own = sourcesOf(moduleId);
                return own.isEmpty() ? "" : "module:" + moduleId + ":" + own.get(0).instanceId;
            }

            @Override public JSONArray sites() throws Exception {
                JSONArray out = new JSONArray();
                for (VpmRegistry.Record record : registry.list())
                    for (ModuleSource source : sourcesOf(record.id)) {
                        JSONObject item = new JSONObject();
                        item.put("key", "module:" + record.id + ":" + source.instanceId);
                        item.put("name", source.name);
                        item.put("api", source.api);
                        item.put("type", "vpm");
                        out.put(item);
                    }
                return out;
            }

            @Override public JSONObject home(String site) throws Exception {
                return callJson(site, "home", java.util.Collections.singletonList("1"));
            }

            @Override public JSONObject category(String site, String typeId, int page,
                    Map<String, String> filters) throws Exception {
                JSONObject ext = new JSONObject();
                if (filters != null)
                    for (Map.Entry<String, String> e : filters.entrySet())
                        ext.put(e.getKey(), e.getValue());
                return callJson(site, "category", java.util.Arrays.asList(
                        typeId, String.valueOf(page), "true", ext.toString()));
            }

            @Override public JSONObject search(String site, String keyword, int page)
                    throws Exception {
                return callJson(site, "search",
                        java.util.Arrays.asList(keyword, String.valueOf(page)));
            }

            @Override public JSONObject detail(String site, String mediaId) throws Exception {
                return callJson(site, "detail", java.util.Collections.singletonList(mediaId));
            }

            @Override public JSONObject recommend(String site, String mediaId, int page) {
                return new JSONObject();
            }

            @Override public JSONArray history(int limit) {
                throw new UnsupportedOperationException("宿主未向模块开放历史");
            }

            @Override public JSONArray favorites(int limit) {
                throw new UnsupportedOperationException("宿主未向模块开放收藏");
            }

            @Override public void removeHistory(String key) {
                throw new UnsupportedOperationException("宿主未向模块开放历史");
            }

            @Override public boolean isFavorite(String site, String mediaId) {
                throw new UnsupportedOperationException("宿主未向模块开放收藏");
            }

            @Override public void addFavorite(String site, String mediaId, String title,
                    String poster) {
                throw new UnsupportedOperationException("宿主未向模块开放收藏");
            }

            @Override public void deleteFavorite(String site, String mediaId) {
                throw new UnsupportedOperationException("宿主未向模块开放收藏");
            }

            @Override public void removeFavorite(String key) {
                throw new UnsupportedOperationException("宿主未向模块开放收藏");
            }

            @Override public JSONArray liveGroups() {
                throw new UnsupportedOperationException("宿主未向模块开放直播");
            }

            @Override public JSONArray programs(String group, String channel) {
                throw new UnsupportedOperationException("宿主未向模块开放直播");
            }

            @Override public JSONArray liveLines() {
                throw new UnsupportedOperationException("宿主未向模块开放直播");
            }
        };
    }

    public void appendLog(String moduleId, String message) {
        Deque<String> deque = logs.computeIfAbsent(moduleId, key -> new ArrayDeque<>());
        String line =
                new SimpleDateFormat("HH:mm:ss", Locale.ROOT).format(new Date()) + " " + message;
        synchronized (deque) {
            deque.addLast(line);
            while (deque.size() > MAX_LOG_LINES) deque.removeFirst();
        }
        Log.i("Vpm/" + moduleId, message);
    }

    public List<String> logsOf(String moduleId, int limit) {
        Deque<String> deque = logs.get(moduleId);
        if (deque == null) return new ArrayList<>();
        List<String> all;
        synchronized (deque) {
            all = new ArrayList<>(deque);
        }
        if (limit > 0 && all.size() > limit)
            return new ArrayList<>(all.subList(all.size() - limit, all.size()));
        return all;
    }

    /**
     * 桥展示用运行状态：loaded/ready/error/hasPage。hasPage 未加载时按
     * 「有代码入口」预判（真值以加载后 pages()!=null 为准，打开失败会
     * 在页面容器明确报错，不假装成功）。
     */
    public Map<String, Object> runtimeInfo(VpmRegistry.Record record) {
        Map<String, Object> info = new LinkedHashMap<>();
        Runtime runtime = runtimes.get(record.id);
        info.put("loaded", runtime != null);
        info.put("ready", runtime != null && runtime.ready);
        info.put("error", runtime == null ? "" : runtime.error);
        if (runtime == null) {
            info.put("hasPage", !record.entry.isEmpty());
        } else {
            boolean hasPage;
            try {
                hasPage = runtime.entry.pages() != null;
            } catch (Throwable e) {
                hasPage = false;
            }
            info.put("hasPage", hasPage);
        }
        return info;
    }

    // ================= 退出清算 =================

    /**
     * 退出清算（PluginShutdown 调用）：失效全部任务、派发 onDisable/close。
     * 模块 close 可能阻塞，整体限时 1.5s，超时放弃等待不拖住退出。
     */
    public void shutdown() {
        if (shutDown) return;
        shutDown = true;
        Thread worker =
                new Thread(
                        () -> {
                            synchronized (lifecycleLock) {
                                for (String id : new ArrayList<>(runtimes.keySet()))
                                    closeRuntimeLocked(id, false);
                                sources.clear();
                                destroyAllSpiders();
                                Application app = (Application) appContext;
                                if (activityCallbacks != null)
                                    app.unregisterActivityLifecycleCallbacks(activityCallbacks);
                                if (componentCallbacks != null)
                                    app.unregisterComponentCallbacks(componentCallbacks);
                                activityCallbacks = null;
                                componentCallbacks = null;
                                startedActivities = 0;
                                foreground = false;
                                callbacksRegistered = false;
                            }
                        },
                        "vpm-shutdown");
        worker.start();
        try {
            worker.join(1500);
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
        }
    }
}
