/* VPM 模块管理桥：MethodChannel com.dsplayer/vpm_plugin。
 *
 * 统一返回信封：成功 {ok:true, ...}，失败 {ok:false, errorKind, error}，
 * 不用 result.error（errorKind 词表与 Dart VpmErrorKind 对齐：
 * untrusted/signatureInvalid/signerMismatch/downgrade/sdkIncompatible/
 * abiIncompatible/invalidPackage/notFound/disabled/noPage/unknown）。
 * 方法：markReady / listModules / inspectPackage{path} /
 * install{path,trusted} / setEnabled{id,enabled} / uninstall{id} /
 * openPage{id,route?,instanceId?} / moduleLogs{id,limit?} /
 * setPinned{id,pinned} / clearData{id} / importConfig{id,path} /
 * assignConfig{id,content} / getConfig{id} /
 * setSensitiveGrant{id,grant,granted} / createShortcut{id} / openSource{id} /
 * spiderCall{id,instanceId,method,args} / playbackReport{...}（站源业务映射）。
 * 耗时操作在单线程后台执行器串行执行，回调切回主线程。
 * 外部 .vpm 打开（ImportGate）经 dispatchOpenedVpm 暂存，Dart markReady
 * 后以 invokeMethod("openedVpm", {name,path}) 补发，与 py 桥同款闭环。 */
package com.dsplayer.ds_player.vpm;

import android.app.Activity;
import android.os.Handler;
import android.os.Looper;
import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;
import java.io.File;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

public final class VpmHostBridge {
    public static final String CHANNEL = "com.dsplayer/vpm_plugin";

    private static final ExecutorService EXEC =
            Executors.newSingleThreadExecutor(runnable -> {
                Thread thread = new Thread(runnable, "vpm-bridge");
                thread.setDaemon(true);
                return thread;
            });
    private static final Handler MAIN = new Handler(Looper.getMainLooper());

    /** 站源调用线程池：Spider 业务调用可能等模块后端冷启动（秒级），
     *  不占管理通道单线程 EXEC，免装/卸/列表被站源调用堵住。 */
    private static final ExecutorService SPIDER_EXEC =
            Executors.newCachedThreadPool(runnable -> {
                Thread thread = new Thread(runnable, "vpm-spider");
                thread.setDaemon(true);
                return thread;
            });

    private static BinaryMessenger messenger;
    private static boolean dartReady;
    private static Map<String, Object> pendingOpened;
    private static Map<String, Object> pendingPlay;
    private static Map<String, Object> pendingDetail;

    private VpmHostBridge() {}

    public static void register(Activity activity, BinaryMessenger binaryMessenger) {
        messenger = binaryMessenger;
        VpmHost host = VpmHost.init(activity);
        new MethodChannel(binaryMessenger, CHANNEL)
                .setMethodCallHandler(
                        (call, result) -> {
                            if ("markReady".equals(call.method)) {
                                dartReady = true;
                                Map<String, Object> pending = pendingOpened;
                                pendingOpened = null;
                                if (pending != null) invokeOpened(pending);
                                Map<String, Object> play = pendingPlay;
                                pendingPlay = null;
                                if (play != null) invokeDart("playRequest", play);
                                Map<String, Object> detail = pendingDetail;
                                pendingDetail = null;
                                if (detail != null) invokeDart("openDetailRequest", detail);
                                result.success(ok());
                                return;
                            }
                            ExecutorService pool =
                                    "spiderCall".equals(call.method)
                                                    || "playbackReport".equals(call.method)
                                            ? SPIDER_EXEC
                                            : EXEC;
                            pool.execute(() -> {
                                Map<String, Object> response;
                                try {
                                    response = dispatch(host, call);
                                } catch (VpmException e) {
                                    response = error("module_error".equals(e.kind) ? "unknown" : e.kind, e.getMessage());
                                } catch (SecurityException e) {
                                    response = error("signatureInvalid", e.getMessage());
                                } catch (IllegalArgumentException e) {
                                    response = error("unknown", e.getMessage());
                                } catch (Exception e) {
                                    response = error("unknown", String.valueOf(e.getMessage()));
                                }
                                Map<String, Object> value = response;
                                MAIN.post(() -> result.success(value));
                            });
                        });
    }

    /** ImportGate 收到外部 .vpm：缓存文件路径交 Dart 走 inspect→信任确认→install。 */
    public static void dispatchOpenedVpm(String name, String path) {
        Map<String, Object> payload = new LinkedHashMap<>();
        payload.put("name", name);
        payload.put("path", path);
        MAIN.post(() -> {
            if (dartReady && messenger != null) invokeOpened(payload);
            else pendingOpened = payload;
        });
    }

    private static void invokeOpened(Map<String, Object> payload) {
        invokeDart("openedVpm", payload);
    }

    private static void invokeDart(String method, Map<String, Object> payload) {
        new MethodChannel(messenger, CHANNEL).invokeMethod(method, payload);
    }

    /** 模块页 host.play：转发 Dart 进宿主详情播放（dlv:// 集串由
     *  站源 Spider playerContent 解析，http 直链直播）。Dart 未就绪暂存。 */
    public static void dispatchPlay(String moduleId, String instanceId,
            String url, String title) {
        Map<String, Object> payload = new LinkedHashMap<>();
        payload.put("moduleId", moduleId);
        payload.put("instanceId", instanceId);
        payload.put("url", url);
        payload.put("title", title);
        MAIN.post(() -> {
            if (dartReady && messenger != null) invokeDart("playRequest", payload);
            else pendingPlay = payload;
        });
    }

    /** 模块页 host.openDetail：转发 Dart 按站源 key 进原生详情链。 */
    public static void dispatchOpenDetail(String moduleId, String instanceId,
            String sourceKey, String mediaId, String title, String poster) {
        Map<String, Object> payload = new LinkedHashMap<>();
        payload.put("moduleId", moduleId);
        payload.put("instanceId", instanceId);
        payload.put("sourceKey", sourceKey);
        payload.put("mediaId", mediaId);
        payload.put("title", title);
        payload.put("poster", poster);
        MAIN.post(() -> {
            if (dartReady && messenger != null) invokeDart("openDetailRequest", payload);
            else pendingDetail = payload;
        });
    }

    private static Map<String, Object> dispatch(VpmHost host, MethodCall call)
            throws Exception {
        switch (call.method) {
            case "listModules":
                return listModules(host);
            case "inspectPackage":
                return inspectPackage(host, stringArg(call, "path"));
            case "install":
                return install(host, call);
            case "setEnabled":
                return setEnabled(host, call);
            case "uninstall":
                return uninstall(host, stringArg(call, "id"));
            case "openPage":
                return openPage(host, call);
            case "moduleLogs":
                return moduleLogs(host, call);
            case "setPinned":
                return setPinned(host, call);
            case "clearData":
                return clearData(host, call);
            case "importConfig":
                return importConfig(host, call);
            case "assignConfig":
                return assignConfig(host, call);
            case "getConfig":
                return getConfig(host, call);
            case "setSensitiveGrant":
                return setSensitiveGrant(host, call);
            case "createShortcut":
                return createShortcut(host, call);
            case "openSource":
                return openSource(host, call);
            case "spiderCall":
                return spiderCall(host, call);
            case "playbackReport":
                return playbackReport(host, call);
            default:
                return error("unknown", "未知方法：" + call.method);
        }
    }

    private static Map<String, Object> listModules(VpmHost host) throws Exception {
        List<Map<String, Object>> modules = new ArrayList<>();
        for (VpmRegistry.Record record : host.registry().list())
            modules.add(moduleMap(host, record));
        Map<String, Object> response = ok();
        response.put("modules", modules);
        response.put("processAbi", VpmRegistry.processAbi());
        response.put("sdkMin", com.fongmi.vodplus.module.ModuleEntry.MIN_SUPPORTED_VERSION);
        response.put("sdkMax", com.fongmi.vodplus.module.ModuleEntry.API_VERSION);
        return response;
    }

    /** 只读验包预览：不落盘，供信任确认弹窗展示名称/版本/能力/指纹与冲突状态。 */
    private static Map<String, Object> inspectPackage(VpmHost host, String path)
            throws Exception {
        File file = requireFile(path);
        VpmPackage pack;
        try {
            pack = new VpmPackage(file);
        } catch (SecurityException e) {
            throw new VpmException("signatureInvalid", e.getMessage(), e);
        } catch (IllegalArgumentException e) {
            throw new VpmException("invalidPackage", e.getMessage(), e);
        } catch (Exception e) {
            throw new VpmException("invalidPackage", e.getMessage(), e);
        }
        VpmManifest manifest = pack.manifest;
        VpmRegistry.Record installed = host.registry().get(manifest.id);
        Map<String, Object> response = ok();
        response.put("module", manifestMap(manifest, pack));
        response.put("path", path);
        response.put("fileSize", file.length());
        response.put("firstInstall", installed == null);
        response.put("isFirstInstall", installed == null);
        response.put(
                "installedFingerprint", installed == null ? "" : installed.signer);
        response.put("installedVersion", installed == null ? null : installed.version);
        response.put(
                "installedVersionCode", installed == null ? null : installed.versionCode);
        response.put("downgrade", installed != null && manifest.versionCode < installed.versionCode);
        response.put(
                "isDowngrade", installed != null && manifest.versionCode < installed.versionCode);
        response.put(
                "signerChanged",
                installed != null
                        && !installed.signer.equals(pack.signer)
                        && !(pack.previousSigner != null
                                && pack.previousSigner.equals(installed.signer)));
        response.put(
                "transitionValid",
                installed != null
                        && pack.previousSigner != null
                        && pack.previousSigner.equals(installed.signer));
        response.put("abiCompatible", VpmRegistry.abiCompatible(manifest.abi));
        response.put("sdkSupported", manifest.supportedSdk());
        response.put("processAbi", VpmRegistry.processAbi());
        return response;
    }

    private static Map<String, Object> install(VpmHost host, MethodCall call) throws Exception {
        String path = stringArg(call, "path");
        Boolean trusted = call.argument("trusted");
        if (!Boolean.TRUE.equals(trusted))
            throw new VpmException("untrusted", "安装前必须经用户确认信任（trusted=true）");
        File file = requireFile(path);
        VpmHost.InstallOutcome outcome = host.installModule(file);
        Map<String, Object> response = ok();
        response.put("module", moduleMap(host, outcome.record));
        response.put("updated", outcome.previousVersionCode > 0);
        response.put("previousVersionCode", outcome.previousVersionCode);
        response.put("needsRestart", outcome.needsRestart);
        return response;
    }

    private static Map<String, Object> setEnabled(VpmHost host, MethodCall call)
            throws Exception {
        String id = stringArg(call, "id");
        Boolean enabled = call.argument("enabled");
        if (enabled == null) throw new VpmException("unknown", "缺少 enabled");
        VpmRegistry.Record record = host.setEnabled(id, enabled);
        Map<String, Object> response = ok();
        response.put("module", moduleMap(host, record));
        return response;
    }

    private static Map<String, Object> uninstall(VpmHost host, String id) throws Exception {
        host.uninstall(id);
        Map<String, Object> response = ok();
        response.put("id", id);
        response.put("dataRetained", true);
        return response;
    }

    private static Map<String, Object> openPage(VpmHost host, MethodCall call) throws Exception {
        String id = stringArg(call, "id");
        VpmRegistry.Record record = host.registry().get(id);
        if (record == null) throw new VpmException("notFound", "模块未安装：" + id);
        if (!record.enabled) throw new VpmException("disabled", "模块已停用：" + record.name);
        if (record.entry.isEmpty())
            throw new VpmException("noPage", "该模块没有代码入口，无法打开页面");
        String route = call.argument("route");
        String instanceId = call.argument("instanceId");
        MAIN.post(() -> host.openPage(id, route, instanceId));
        return ok();
    }

    private static Map<String, Object> moduleLogs(VpmHost host, MethodCall call)
            throws Exception {
        String id = stringArg(call, "id");
        if (host.registry().get(id) == null)
            throw new VpmException("notFound", "模块未安装：" + id);
        Number limit = call.argument("limit");
        Map<String, Object> response = ok();
        response.put("id", id);
        response.put("logs", host.logsOf(id, limit == null ? 200 : limit.intValue()));
        return response;
    }

    private static Map<String, Object> setPinned(VpmHost host, MethodCall call)
            throws Exception {
        String id = stringArg(call, "id");
        Boolean pinned = call.argument("pinned");
        if (pinned == null) throw new VpmException("unknown", "缺少 pinned");
        Map<String, Object> response = ok();
        response.put("module", moduleMap(host, host.registry().setPinned(id, pinned)));
        return response;
    }

    private static Map<String, Object> clearData(VpmHost host, MethodCall call)
            throws Exception {
        String id = stringArg(call, "id");
        host.clearData(id);
        Map<String, Object> response = ok();
        response.put("id", id);
        return response;
    }

    private static Map<String, Object> importConfig(VpmHost host, MethodCall call)
            throws Exception {
        String id = stringArg(call, "id");
        File file = requireFile(stringArg(call, "path"));
        String text = new String(java.nio.file.Files.readAllBytes(file.toPath()),
                java.nio.charset.StandardCharsets.UTF_8);
        host.registry().writeAssignedConfig(id, text);
        host.appendLog(id, "已导入配置文件 " + file.getName());
        return configResponse(host, id);
    }

    private static Map<String, Object> assignConfig(VpmHost host, MethodCall call)
            throws Exception {
        String id = stringArg(call, "id");
        String content = call.argument("content");
        host.registry().writeAssignedConfig(id, content);
        host.appendLog(id, "已分配配置（" + content.length() + " 字符）");
        return configResponse(host, id);
    }

    private static Map<String, Object> getConfig(VpmHost host, MethodCall call)
            throws Exception {
        return configResponse(host, stringArg(call, "id"));
    }

    private static Map<String, Object> configResponse(VpmHost host, String id)
            throws Exception {
        String content = host.registry().readAssignedConfig(id);
        File file = host.registry().assignedConfigFile(id);
        Map<String, Object> response = ok();
        response.put("id", id);
        response.put("hasConfig", content != null);
        response.put("content", content == null ? "" : content);
        response.put("updatedAt", file.isFile() ? file.lastModified() : 0L);
        return response;
    }

    private static Map<String, Object> setSensitiveGrant(VpmHost host, MethodCall call)
            throws Exception {
        String id = stringArg(call, "id");
        String grant = stringArg(call, "grant");
        Boolean granted = call.argument("granted");
        if (granted == null) throw new VpmException("unknown", "缺少 granted");
        if (!"configTakeover".equals(grant))
            throw new VpmException("unknown", "未知敏感能力：" + grant);
        VpmRegistry.Record record = host.registry().setConfigTakeover(id, granted);
        host.appendLog(id, granted ? "已授权敏感能力：配置接管" : "已撤销敏感能力：配置接管");
        Map<String, Object> response = ok();
        response.put("module", moduleMap(host, record));
        return response;
    }

    private static Map<String, Object> createShortcut(VpmHost host, MethodCall call)
            throws Exception {
        String id = stringArg(call, "id");
        Map<String, Object> response = ok();
        response.put("requested", host.createShortcut(id));
        return response;
    }

    /**
     * 打开站源（第二期业务映射已接入）：回 mapped=true 与站源清单，
     * Dart 侧据此注入点播列表并跳转选中；未注册回 noSource。
     */
    private static Map<String, Object> openSource(VpmHost host, MethodCall call)
            throws Exception {
        String id = stringArg(call, "id");
        VpmRegistry.Record record = host.registry().get(id);
        if (record == null) throw new VpmException("notFound", "模块未安装：" + id);
        if (!record.enabled) throw new VpmException("disabled", "模块已停用：" + record.name);
        java.util.List<com.fongmi.vodplus.module.ModuleSource> sources = host.sourcesOf(id);
        if (sources.isEmpty())
            throw new VpmException("noSource",
                    "该模块尚未注册站源（需先打开模块页面完成注册，或模块本身不提供站源）");
        Map<String, Object> response = ok();
        response.put("mapped", true);
        List<Map<String, Object>> list = new ArrayList<>();
        for (com.fongmi.vodplus.module.ModuleSource source : sources) {
            Map<String, Object> item = new LinkedHashMap<>();
            item.put("instanceId", source.instanceId);
            item.put("name", source.name);
            item.put("api", source.api);
            item.put("extension", source.extension);
            list.add(item);
        }
        response.put("sources", list);
        response.put("message", "站源已注册");
        return response;
    }

    private static Map<String, Object> spiderCall(VpmHost host, MethodCall call)
            throws Exception {
        String id = stringArg(call, "id");
        String instanceId = stringArg(call, "instanceId");
        String method = stringArg(call, "method");
        List<String> args = new ArrayList<>();
        Object rawArgs = call.argument("args");
        if (rawArgs instanceof List) {
            for (Object item : (List<?>) rawArgs)
                args.add(item == null ? "" : String.valueOf(item));
        }
        Map<String, Object> response = ok();
        response.put("data", host.spiderCall(id, instanceId, method, args));
        return response;
    }

    private static Map<String, Object> playbackReport(VpmHost host, MethodCall call)
            throws Exception {
        String id = stringArg(call, "id");
        String instanceId = stringArg(call, "instanceId");
        Object position = call.argument("positionMs");
        long positionMs = position instanceof Number ? ((Number) position).longValue() : 0L;
        Object paused = call.argument("paused");
        host.playbackReport(
                id,
                instanceId,
                call.argument("itemId") == null ? "" : String.valueOf(call.argument("itemId")),
                call.argument("reference") == null
                        ? ""
                        : String.valueOf(call.argument("reference")),
                call.argument("event") == null ? "" : String.valueOf(call.argument("event")),
                positionMs,
                Boolean.TRUE.equals(paused));
        return ok();
    }

    // ================= 序列化 =================

    private static Map<String, Object> moduleMap(VpmHost host, VpmRegistry.Record record) {
        Map<String, Object> map = new LinkedHashMap<>();
        map.put("id", record.id);
        map.put("name", record.name);
        map.put("description", record.description);
        map.put("developer", record.developer);
        map.put("website", record.website.isEmpty() ? null : record.website);
        map.put("version", record.version);
        map.put("versionCode", record.versionCode);
        map.put("sdk", record.sdk);
        map.put("minSdk", record.minSdk);
        map.put("abi", record.abi);
        map.put("kind", record.kind);
        map.put("kinds", splitKinds(record.kind));
        map.put("entry", record.entry);
        map.put("lifecycle", record.lifecycle);
        map.put("enabled", record.enabled);
        map.put("pinned", record.pinned);
        map.put("configTakeover", record.configTakeover);
        java.io.File assigned = host.registry().assignedConfigFile(record.id);
        map.put("hasAssignedConfig", assigned.isFile());
        map.put("configUpdatedAt", assigned.isFile() ? assigned.lastModified() : 0L);
        map.put("signer", record.signer);
        map.put("fingerprint", record.signer);
        map.put("capabilities", splitKinds(record.kind));
        map.put("signerShort", shortFingerprint(record.signer));
        map.put("digest", record.digest);
        map.put("installedAt", record.installedAt);
        map.put("updatedAt", record.updatedAt);
        map.putAll(host.runtimeInfo(record));
        List<Map<String, Object>> sources = new ArrayList<>();
        for (com.fongmi.vodplus.module.ModuleSource source : host.sourcesOf(record.id)) {
            Map<String, Object> item = new LinkedHashMap<>();
            item.put("instanceId", source.instanceId);
            item.put("name", source.name);
            item.put("api", source.api);
            item.put("extension", source.extension);
            sources.add(item);
        }
        map.put("sources", sources);
        return map;
    }

    private static Map<String, Object> manifestMap(VpmManifest manifest, VpmPackage pack) {
        Map<String, Object> map = new LinkedHashMap<>();
        map.put("id", manifest.id);
        map.put("name", manifest.name);
        map.put("description", manifest.description);
        map.put("developer", manifest.developer);
        map.put("website", manifest.website == null ? null : manifest.website.toString());
        map.put("version", manifest.version);
        map.put("versionCode", manifest.versionCode);
        map.put("sdk", manifest.sdk);
        map.put("minSdk", manifest.minSdk);
        map.put("abi", manifest.abi);
        map.put("kind", manifest.kind);
        map.put("kinds", manifest.kinds());
        map.put("entry", manifest.entry);
        map.put("lifecycle", manifest.lifecycle);
        map.put("signer", pack.signer);
        map.put("fingerprint", pack.signer);
        map.put("capabilities", manifest.kinds());
        map.put("hasPage", !manifest.entry.isEmpty());
        map.put("enabled", true);
        map.put("signerShort", shortFingerprint(pack.signer));
        map.put("digest", pack.digest);
        return map;
    }

    private static List<String> splitKinds(String kind) {
        List<String> out = new ArrayList<>();
        for (String part : kind.split(",")) {
            String value = part.trim();
            if (!value.isEmpty()) out.add(value);
        }
        return out;
    }

    private static String shortFingerprint(String signer) {
        if (signer == null || signer.length() < 16) return signer;
        return signer.substring(0, 8) + "…" + signer.substring(signer.length() - 8);
    }

    private static File requireFile(String path) throws VpmException {
        if (path == null || path.isEmpty())
            throw new VpmException("unknown", "缺少 path");
        File file = new File(path);
        if (!file.isFile()) throw new VpmException("notFound", "文件不存在：" + path);
        return file;
    }

    private static String stringArg(MethodCall call, String name) throws VpmException {
        String value = call.argument(name);
        if (value == null || value.isEmpty())
            throw new VpmException("unknown", "缺少 " + name);
        return value;
    }

    private static Map<String, Object> ok() {
        Map<String, Object> map = new LinkedHashMap<>();
        map.put("ok", true);
        return map;
    }

    private static Map<String, Object> error(String kind, String message) {
        Map<String, Object> map = new LinkedHashMap<>();
        map.put("ok", false);
        map.put("errorKind", kind);
        map.put("error", message == null ? kind : message);
        return map;
    }
}
