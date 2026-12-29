/* 模块运行环境与公共服务（ModuleEnvironment + HostServices）。
 *
 * supports() 只声明真实现的能力：
 *   lifecycle / lifecycle.visibility / tasks / network.events /
 *   page.toolbar / page.edgeToEdge（第一期）
 *   catalog / detail.* / player.*（第二期站源业务映射：注册站源进
 *   点播列表，detail/player 经 Spider detailContent/playerContent，
 *   playback 会话上报经 CrawlerEngine.playback；catalog() 目录查询
 *   走已注册站源，历史/收藏/直播未开放明确抛异常）
 * 未接入的 slots、content.handlers、vpn.restore、dialogs、fonts、
 * settings、config、navigation、home、events、skin.exclusive、
 * ui.bundled、ui.themeColors 等一律不声明。 */
package com.dsplayer.ds_player.vpm;

import android.content.Context;
import com.fongmi.vodplus.module.HostServices;
import com.fongmi.vodplus.module.ModuleEnvironment;
import com.fongmi.vodplus.module.ModuleSource;
import com.fongmi.vodplus.module.ModuleTasks;
import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.util.Map;

final class VpmEnvironment implements ModuleEnvironment, HostServices {
    /** 单次 request 响应体上限，防模块被超大响应撑爆内存。 */
    private static final int MAX_RESPONSE_BYTES = 16 * 1024 * 1024;

    private final VpmHost host;
    private final VpmRegistry.Record record;
    private final File moduleDir;
    private final VpmModuleContext context;
    private volatile VpmTasks tasks;

    VpmEnvironment(VpmHost host, VpmRegistry.Record record, File moduleDir,
            VpmModuleContext context) {
        this.host = host;
        this.record = record;
        this.moduleDir = moduleDir;
        this.context = context;
    }

    void setTasks(VpmTasks value) {
        tasks = value;
    }

    VpmTasks currentTasks() {
        return tasks;
    }

    @Override
    public String moduleId() {
        return record.id;
    }

    @Override
    public String abi() {
        return VpmRegistry.processAbi();
    }

    @Override
    public Context context() {
        return context;
    }

    @Override
    public File assetsDirectory() {
        return new File(moduleDir, "assets");
    }

    @Override
    public File nativeDirectory() {
        return new File(new File(moduleDir, "lib"), abi());
    }

    @Override
    public File dataDirectory() {
        return host.registry().dataDir(record.id);
    }

    @Override
    public File archive() {
        return new File(moduleDir, "module.vpm");
    }

    @Override
    public HostServices host() {
        return this;
    }

    @Override
    public boolean supports(String capability) {
        if (capability == null) return false;
        if (capability.startsWith("detail.") || capability.startsWith("player."))
            return true;
        switch (capability) {
            case "lifecycle":
            case "lifecycle.visibility":
            case "tasks":
            case "network.events":
            case "page.toolbar":
            case "page.edgeToEdge":
            case "catalog":
            case "detail":
            case "player":
                return true;
            default:
                return false;
        }
    }

    @Override
    public com.fongmi.vodplus.module.catalog.CatalogHost catalog() {
        return host.catalogHost(record.id);
    }

    @Override
    public ModuleTasks tasks() {
        VpmTasks value = tasks;
        if (value == null)
            throw new UnsupportedOperationException("模块尚未启用，无可用任务作用域");
        return value;
    }

    // settings()/config()/fonts()/vpn()/proxy() 保持 SDK 默认：
    // 抛 UnsupportedOperationException，未接入不声明。

    @Override
    public void log(String moduleId, String message) {
        host.appendLog(record.id, message == null ? "" : message);
    }

    /**
     * 同步 HTTP 请求（调用方应在后台线程）。HttpURLConnection 实现，
     * 连接 15s / 读取 30s 超时，响应上限 16MiB；HTTP 错误状态抛
     * IOException 并带状态码与响应片段，不把错误页当成功结果返回。
     */
    @Override
    public String request(String method, String url, Map<String, String> headers, String body)
            throws Exception {
        HttpURLConnection connection = (HttpURLConnection) new URL(url).openConnection();
        try {
            connection.setRequestMethod(method == null || method.isEmpty() ? "GET" : method);
            connection.setConnectTimeout(15000);
            connection.setReadTimeout(30000);
            connection.setInstanceFollowRedirects(true);
            if (headers != null)
                for (Map.Entry<String, String> header : headers.entrySet())
                    if (header.getKey() != null && header.getValue() != null)
                        connection.setRequestProperty(header.getKey(), header.getValue());
            if (body != null && !body.isEmpty()) {
                byte[] payload = body.getBytes(StandardCharsets.UTF_8);
                connection.setDoOutput(true);
                connection.setFixedLengthStreamingMode(payload.length);
                try (OutputStream output = connection.getOutputStream()) {
                    output.write(payload);
                }
            }
            int code = connection.getResponseCode();
            InputStream stream =
                    code >= 400 ? connection.getErrorStream() : connection.getInputStream();
            String text = stream == null ? "" : readText(stream);
            if (code >= 400)
                throw new IOException(
                        "HTTP " + code + (text.isEmpty() ? "" : "：" + abbreviate(text)));
            return text;
        } finally {
            connection.disconnect();
        }
    }

    private static String readText(InputStream stream) throws IOException {
        try (InputStream input = stream;
                ByteArrayOutputStream output = new ByteArrayOutputStream()) {
            byte[] buffer = new byte[16384];
            for (int n; (n = input.read(buffer)) != -1; ) {
                if (output.size() + n > MAX_RESPONSE_BYTES)
                    throw new IOException("响应体超过 " + (MAX_RESPONSE_BYTES / 1024 / 1024) + "MiB 上限");
                output.write(buffer, 0, n);
            }
            return new String(output.toByteArray(), StandardCharsets.UTF_8);
        }
    }

    private static String abbreviate(String text) {
        return text.length() <= 200 ? text : text.substring(0, 200) + "…";
    }

    /**
     * 内容实例落宿主注册表（listModules 可见、停用/卸载自动撤销），
     * Dart 侧派生进点播站源列表（第二期业务映射），spiderCall 执行。
     */
    @Override
    public void registerSource(ModuleSource source) {
        if (source == null) throw new NullPointerException("source 不能为空");
        host.registerSource(record.id, source);
    }

    @Override
    public void removeSource(String moduleId, String instanceId) {
        host.removeSource(record.id, instanceId);
    }

    @Override
    public void showModulePage(String moduleId, String route, String instanceId) {
        // 只允许打开自己的页面，防模块借宿主入口冒充其他模块。
        if (!record.id.equals(moduleId))
            throw new SecurityException("模块只能打开自己的页面");
        host.openPage(record.id, route, instanceId);
    }
}
