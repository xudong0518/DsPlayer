/* 模块独立页的 PageHost 最小可用实现。
 *
 * 第一期真做：context/environment/message/back/style/openPage/openSheet
 * （面板降级为独立页，呈现差异见报告）、dialog/choose/actions、launch/
 * permissions（回调绑定页面存活期）、request（后台执行+主线程回调+
 * 销毁丢弃）、image（HTTP/文件图加载）、widgets、工具栏操作区、
 * edgeToEdge 安全区、systemBars。
 * 第二期已接：openDetail/play/openContent 转发 Dart 宿主详情播放。
 * 仍未接（抛 UnsupportedOperationException 或返回 false，且
 * supports() 不声明）：
 * vpn、slots、navigation、events listen、catalog 相关 showDialog/
 * showCategories/showFilters、桌面快捷方式。 */
package com.dsplayer.ds_player.vpm;

import androidx.appcompat.app.AlertDialog;
import android.content.Context;
import android.content.Intent;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.graphics.Rect;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.view.View;
import android.view.Window;
import android.view.WindowManager;
import android.widget.ImageView;
import android.widget.Toast;
import com.fongmi.vodplus.module.ExternalResult;
import com.fongmi.vodplus.module.ModuleEnvironment;
import com.fongmi.vodplus.module.PageHost;
import com.fongmi.vodplus.module.PageWidgets;
import com.fongmi.vodplus.module.VpnControl;
import java.io.File;
import java.io.FileInputStream;
import java.io.InputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.concurrent.Callable;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.function.Consumer;

final class VpmPageHost implements PageHost {
    private static final ExecutorService IO =
            Executors.newCachedThreadPool(runnable -> {
                Thread thread = new Thread(runnable, "vpm-page-io");
                thread.setDaemon(true);
                return thread;
            });

    private final VpmModulePageActivity activity;
    private final VpmHost.Runtime runtime;
    private final String instanceId;
    private final Handler main = new Handler(Looper.getMainLooper());
    private final List<Consumer<Rect>> insetsListeners = new ArrayList<>();
    private volatile boolean alive = true;
    private Rect insets = new Rect();
    private int savedStatusBarColor;
    private int savedNavigationBarColor;
    private boolean systemBarsTouched;

    VpmPageHost(VpmModulePageActivity activity, VpmHost.Runtime runtime, String instanceId) {
        this.activity = activity;
        this.runtime = runtime;
        this.instanceId = instanceId == null ? "" : instanceId;
        Window window = activity.getWindow();
        savedStatusBarColor = window.getStatusBarColor();
        savedNavigationBarColor = window.getNavigationBarColor();
    }

    /** 页面销毁：丢弃未完成请求回调、清安全区监听、恢复系统栏。 */
    void destroy() {
        alive = false;
        insetsListeners.clear();
        if (systemBarsTouched) {
            Window window = activity.getWindow();
            window.setStatusBarColor(savedStatusBarColor);
            window.setNavigationBarColor(savedNavigationBarColor);
            systemBarsTouched = false;
        }
    }

    boolean isAlive() {
        return alive;
    }

    void updateInsets(Rect value) {
        insets = new Rect(value);
        for (Consumer<Rect> listener : new ArrayList<>(insetsListeners)) {
            try {
                listener.accept(new Rect(insets));
            } catch (Throwable e) {
                runtime.environment.log(runtime.record.id, "安全区回调异常：" + e);
            }
        }
    }

    @Override
    public Context context() {
        // Activity 已挂 Material3 主题，ModuleUi 控件可直接用此 Context 创建。
        return activity;
    }

    @Override
    public ModuleEnvironment environment() {
        return runtime.environment;
    }

    @Override
    public String instanceId() {
        return instanceId;
    }

    @Override
    public Rect safeInsets() {
        return new Rect(insets);
    }

    @Override
    public AutoCloseable onSafeInsetsChanged(Consumer<Rect> listener) {
        insetsListeners.add(listener);
        listener.accept(new Rect(insets));
        return () -> insetsListeners.remove(listener);
    }

    @Override
    public boolean setToolbarActions(View actions) {
        return activity.setToolbarActions(actions);
    }

    @Override
    public void openPage(String route, String instance) {
        Intent intent = new Intent(activity, VpmModulePageActivity.class);
        intent.putExtra(VpmModulePageActivity.EXTRA_MODULE_ID, runtime.record.id);
        intent.putExtra(VpmModulePageActivity.EXTRA_ROUTE, route == null ? "" : route);
        intent.putExtra(
                VpmModulePageActivity.EXTRA_INSTANCE_ID, instance == null ? "" : instance);
        activity.startActivity(intent);
    }

    @Override
    public void openSheet(String route, String instance) {
        // 第一期无底部面板容器：降级为独立页打开同一路由（功能可用、呈现不同），
        // 第二期接面板容器后改回真面板；不因此声明任何 sheet 能力。
        runtime.environment.log(runtime.record.id, "openSheet 降级为独立页：" + route);
        openPage(route, instance);
    }

    @Override
    public void back() {
        activity.finish();
    }

    @Override
    public void openDetail(String sourceKey, String mediaId, String title, String poster) {
        if (mediaId == null || mediaId.isEmpty()) {
            message("打开详情失败：媒体 id 为空");
            return;
        }
        VpmHostBridge.dispatchOpenDetail(runtime.record.id, instanceId,
                sourceKey == null ? "" : sourceKey, mediaId,
                title == null ? "" : title, poster == null ? "" : poster);
        bringHostToFront();
    }

    @Override
    public void openContent(org.json.JSONObject item) {
        if (item == null) {
            message("打开详情失败：内容为空");
            return;
        }
        openDetail(item.optString("site"), item.optString("id"),
                item.optString("title"), item.optString("poster"));
    }

    @Override
    public void play(String url, String title) {
        // 真机实证旧版抛 UnsupportedOperationException 被模块吞掉，
        // 选集点了没反应。现转发 Dart 宿主播放，失败给可见提示。
        if (url == null || url.isEmpty()) {
            message("播放失败：播放地址为空");
            return;
        }
        VpmHostBridge.dispatchPlay(runtime.record.id, instanceId, url,
                title == null ? "" : title);
        bringHostToFront();
    }

    /** 把宿主主任务拉到前台（模块页独立 taskAffinity，保留不销毁，
     *  返回键/最近任务可回模块页继续选集）。 */
    private void bringHostToFront() {
        try {
            Intent intent = new Intent();
            intent.setClassName(activity.getPackageName(),
                    "com.dsplayer.ds_player.MainActivity");
            intent.addFlags(Intent.FLAG_ACTIVITY_REORDER_TO_FRONT
                    | Intent.FLAG_ACTIVITY_NEW_TASK);
            activity.startActivity(intent);
        } catch (Throwable e) {
            runtime.environment.log(runtime.record.id, "拉起宿主前台失败：" + e);
            message("已请求宿主播放，请切回 DsPlayer 主界面");
        }
    }

    @Override
    public void message(String message) {
        main.post(() -> {
            if (alive) Toast.makeText(activity, message, Toast.LENGTH_SHORT).show();
        });
    }

    @Override
    public void image(String url, ImageView target) {
        if (url == null || url.isEmpty() || target == null) return;
        IO.execute(() -> {
            Bitmap bitmap = null;
            try {
                bitmap = loadBitmap(url);
            } catch (Throwable e) {
                runtime.environment.log(runtime.record.id, "图片加载失败 " + url + "：" + e);
            }
            Bitmap result = bitmap;
            main.post(() -> {
                // 目标已被回收/页面已销毁时不回写，避免串图与泄漏。
                if (alive && result != null && target.isAttachedToWindow())
                    target.setImageBitmap(result);
            });
        });
    }

    private Bitmap loadBitmap(String url) throws Exception {
        byte[] bytes;
        if (url.startsWith("http://") || url.startsWith("https://")) {
            HttpURLConnection connection = (HttpURLConnection) new URL(url).openConnection();
            try {
                connection.setConnectTimeout(10000);
                connection.setReadTimeout(20000);
                connection.setRequestProperty("User-Agent", "DsPlayer-VPM");
                try (InputStream input = connection.getInputStream()) {
                    bytes = readCapped(input, 8 * 1024 * 1024);
                }
            } finally {
                connection.disconnect();
            }
        } else {
            String path = url.startsWith("file://") ? url.substring("file://".length()) : url;
            try (InputStream input = new FileInputStream(new File(path))) {
                bytes = readCapped(input, 8 * 1024 * 1024);
            }
        }
        BitmapFactory.Options bounds = new BitmapFactory.Options();
        bounds.inJustDecodeBounds = true;
        BitmapFactory.decodeByteArray(bytes, 0, bytes.length, bounds);
        BitmapFactory.Options options = new BitmapFactory.Options();
        options.inSampleSize = 1;
        while (bounds.outWidth / options.inSampleSize > 1024
                || bounds.outHeight / options.inSampleSize > 1024) options.inSampleSize *= 2;
        return BitmapFactory.decodeByteArray(bytes, 0, bytes.length, options);
    }

    private static byte[] readCapped(InputStream input, int cap) throws Exception {
        java.io.ByteArrayOutputStream output = new java.io.ByteArrayOutputStream();
        byte[] buffer = new byte[16384];
        for (int n; (n = input.read(buffer)) != -1; ) {
            if (output.size() + n > cap) throw new IllegalStateException("图片超过大小上限");
            output.write(buffer, 0, n);
        }
        return output.toByteArray();
    }

    @Override
    public void style(View view) {
        // 页面 Context 已是宿主 Material3 主题，控件创建即带主题；
        // 第一期不做影视＋式的逐控件重染色（ui.themeColors 未声明）。
    }

    @Override
    public PageWidgets widgets() {
        return new VpmPageWidgets(activity, this);
    }

    @Override
    public VpnControl vpn() {
        throw unsupported("VPN");
    }

    @Override
    public void launch(Intent intent, Consumer<ExternalResult> result) {
        activity.launchForModule(intent, result);
    }

    @Override
    public void permissions(String[] permissions, Consumer<Map<String, Boolean>> result) {
        activity.permissionsForModule(permissions, result);
    }

    @Override
    public boolean systemBars(int status, int navigation, boolean darkIcons) {
        if (!alive) return false;
        Window window = activity.getWindow();
        window.setStatusBarColor(status);
        window.setNavigationBarColor(navigation);
        int flags = window.getDecorView().getSystemUiVisibility();
        if (darkIcons) flags |= View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR;
        else flags &= ~View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR;
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            if (darkIcons) flags |= View.SYSTEM_UI_FLAG_LIGHT_NAVIGATION_BAR;
            else flags &= ~View.SYSTEM_UI_FLAG_LIGHT_NAVIGATION_BAR;
        }
        window.getDecorView().setSystemUiVisibility(flags);
        window.addFlags(WindowManager.LayoutParams.FLAG_DRAWS_SYSTEM_BAR_BACKGROUNDS);
        systemBarsTouched = true;
        return true;
    }

    @Override
    public void dialog(String title, View content, String action, Runnable confirm) {
        main.post(() -> {
            if (!alive || activity.isFinishing()) return;
            AlertDialog.Builder builder = new AlertDialog.Builder(activity);
            if (title != null && !title.isEmpty()) builder.setTitle(title);
            if (content != null) builder.setView(content);
            if (confirm != null) {
                builder.setPositiveButton(
                        action == null || action.isEmpty() ? "确定" : action,
                        (dialog, which) -> confirm.run());
                builder.setNegativeButton("取消", null);
            } else {
                builder.setPositiveButton("关闭", null);
            }
            builder.show();
        });
    }

    @Override
    public void choose(String title, String[] items, java.util.function.IntConsumer result) {
        main.post(() -> {
            if (!alive || activity.isFinishing()) return;
            new AlertDialog.Builder(activity)
                    .setTitle(title)
                    .setItems(items, (dialog, which) -> {
                        if (result != null) result.accept(which);
                    })
                    .show();
        });
    }

    @Override
    public <T> void request(Callable<T> action, Consumer<T> success, Consumer<Throwable> failure) {
        IO.execute(() -> {
            try {
                T value = action.call();
                main.post(() -> {
                    if (alive && success != null) success.accept(value);
                });
            } catch (Throwable e) {
                main.post(() -> {
                    if (alive && failure != null) failure.accept(e);
                });
            }
        });
    }

    private UnsupportedOperationException unsupported(String feature) {
        return new UnsupportedOperationException("DsPlayer 第一期未接入" + feature + "（第二期）");
    }
}
