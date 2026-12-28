/* 模块独立页容器：独立 taskAffinity（Manifest 注册），渲染
 * ModulePage.createView。主题在 Manifest 挂 Material3（宿主 NormalTheme
 * 非 Material，ModuleUi 控件需要 Material 主题），页面销毁时清理
 * PageHost 会话（请求回调、安全区监听、系统栏恢复）。 */
package com.dsplayer.ds_player.vpm;

import android.app.Activity;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.graphics.Rect;
import android.os.Build;
import android.os.Bundle;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.view.WindowInsets;
import android.widget.LinearLayout;
import android.widget.TextView;
import androidx.core.view.WindowCompat;
import com.fongmi.vodplus.module.ExternalResult;
import com.fongmi.vodplus.module.ModulePage;
import com.fongmi.vodplus.module.ModuleUi;
import com.fongmi.vodplus.module.PageProvider;
import java.util.HashMap;
import java.util.Map;
import java.util.function.Consumer;

public final class VpmModulePageActivity extends Activity {
    public static final String EXTRA_MODULE_ID = "vpm.moduleId";
    public static final String EXTRA_ROUTE = "vpm.route";
    public static final String EXTRA_INSTANCE_ID = "vpm.instanceId";

    private static final int REQUEST_BASE = 0x7600;

    private ModulePage page;
    private VpmPageHost pageHost;
    private LinearLayout toolbarActions;
    private boolean shown;
    private boolean destroyed;
    private int nextRequestCode = REQUEST_BASE;
    private final Map<Integer, Consumer<ExternalResult>> launchCallbacks = new HashMap<>();
    private final Map<Integer, Consumer<Map<String, Boolean>>> permissionCallbacks =
            new HashMap<>();
    private final Map<Integer, String[]> permissionNames = new HashMap<>();

    @Override
    protected void onCreate(Bundle state) {
        super.onCreate(state);
        String moduleId = getIntent().getStringExtra(EXTRA_MODULE_ID);
        String route = getIntent().getStringExtra(EXTRA_ROUTE);
        String instanceId = getIntent().getStringExtra(EXTRA_INSTANCE_ID);
        TextView loading = new TextView(this);
        loading.setText("正在加载模块…");
        loading.setGravity(Gravity.CENTER);
        setContentView(loading);
        // 入口加载含验签与类加载，放后台线程；页面创建回主线程。
        new Thread(
                        () -> {
                            try {
                                VpmHost host = VpmHost.init(this);
                                VpmHost.Runtime runtime = host.ensureEntryForPage(moduleId);
                                runOnUiThread(() -> render(runtime, route, instanceId, state));
                            } catch (Throwable e) {
                                runOnUiThread(() -> failed(e));
                            }
                        },
                        "vpm-page-load")
                .start();
    }

    private void render(VpmHost.Runtime runtime, String route, String instanceId, Bundle state) {
        if (destroyed || isFinishing()) return;
        try {
            PageProvider provider = runtime.entry.pages();
            if (provider == null) {
                failed(new IllegalStateException("该模块没有独立页面"));
                return;
            }
            String target = route == null || route.isEmpty() ? provider.settingsRoute() : route;
            page = provider.create(target, instanceId == null ? "" : instanceId);
            if (page == null) {
                failed(new IllegalStateException("模块未提供页面路由：" + target));
                return;
            }
            pageHost = new VpmPageHost(this, runtime, instanceId);
            View content = page.createView(pageHost, state);
            if (content == null) {
                failed(new IllegalStateException("模块页面返回了空视图"));
                return;
            }
            LinearLayout root = new LinearLayout(this);
            root.setOrientation(LinearLayout.VERTICAL);
            if (page.showHostToolbar()) root.addView(buildToolbar(runtime));
            root.addView(
                    content,
                    new LinearLayout.LayoutParams(
                            ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f));
            setContentView(root);
            applyEdgeToEdge(root);
            if (hasWindowFocus()) show();
        } catch (Throwable e) {
            failed(e);
        }
    }

    private View buildToolbar(VpmHost.Runtime runtime) {
        LinearLayout bar = new LinearLayout(this);
        bar.setOrientation(LinearLayout.HORIZONTAL);
        bar.setGravity(Gravity.CENTER_VERTICAL);
        int padding = ModuleUi.dp(this, 8);
        bar.setPadding(padding, padding, padding, padding);
        TextView back = ModuleUi.label(this, "‹", com.fongmi.vodplus.module.PageWidgets.Text.TITLE);
        back.setText("‹");
        back.setPadding(ModuleUi.dp(this, 12), 0, ModuleUi.dp(this, 12), 0);
        back.setOnClickListener(view -> onBackPressed());
        bar.addView(back);
        String title = page.title();
        if (title == null || title.isEmpty()) title = runtime.record.name;
        TextView label =
                ModuleUi.label(this, title, com.fongmi.vodplus.module.PageWidgets.Text.HEADING);
        label.setText(title);
        bar.addView(
                label,
                new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f));
        toolbarActions = new LinearLayout(this);
        toolbarActions.setOrientation(LinearLayout.HORIZONTAL);
        bar.addView(toolbarActions);
        return bar;
    }

    /** PageHost.setToolbarActions 落点：无工具栏时返回 false，模块自绘操作区。 */
    boolean setToolbarActions(View actions) {
        if (toolbarActions == null || actions == null) return false;
        if (actions.getParent() instanceof ViewGroup)
            ((ViewGroup) actions.getParent()).removeView(actions);
        toolbarActions.removeAllViews();
        toolbarActions.addView(actions);
        return true;
    }

    /**
     * edgeToEdge 页内容延伸到系统栏下，安全区经 PageHost 报告；
     * 普通页宿主管理安全布局，safeInsets 恒为零避免重复留白。
     */
    private void applyEdgeToEdge(View root) {
        boolean edge = page.edgeToEdge();
        WindowCompat.setDecorFitsSystemWindows(getWindow(), !edge);
        if (!edge) {
            pageHost.updateInsets(new Rect());
            return;
        }
        root.setOnApplyWindowInsetsListener(
                (view, insets) -> {
                    Rect safe = new Rect();
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                        android.graphics.Insets bars =
                                insets.getInsets(
                                        WindowInsets.Type.systemBars()
                                                | WindowInsets.Type.displayCutout()
                                                | WindowInsets.Type.ime());
                        safe.set(bars.left, bars.top, bars.right, bars.bottom);
                    } else {
                        safe.set(
                                insets.getSystemWindowInsetLeft(),
                                insets.getSystemWindowInsetTop(),
                                insets.getSystemWindowInsetRight(),
                                insets.getSystemWindowInsetBottom());
                    }
                    // 显示宿主工具栏时顶部高度已由工具栏消化，不再重复报告。
                    if (page.showHostToolbar()) safe.top = 0;
                    pageHost.updateInsets(safe);
                    return insets;
                });
        root.requestApplyInsets();
    }

    private void failed(Throwable error) {
        if (destroyed) return;
        TextView view = new TextView(this);
        view.setText("模块页面打开失败\n" + error.getMessage());
        view.setGravity(Gravity.CENTER);
        int padding = ModuleUi.dp(this, 24);
        view.setPadding(padding, padding, padding, padding);
        setContentView(view);
    }

    private void show() {
        if (page != null && !shown) {
            shown = true;
            try {
                page.onVisible();
            } catch (Throwable ignored) {
                // 页面回调异常不连累宿主，模块日志在入口侧记录。
            }
        }
    }

    @Override
    protected void onResume() {
        super.onResume();
        show();
    }

    @Override
    public void onWindowFocusChanged(boolean focus) {
        super.onWindowFocusChanged(focus);
        if (focus) show();
    }

    @Override
    protected void onPause() {
        if (page != null && shown) {
            shown = false;
            try {
                page.onHidden();
            } catch (Throwable ignored) {
            }
        }
        super.onPause();
    }

    @Override
    protected void onSaveInstanceState(Bundle state) {
        if (page != null) {
            try {
                page.saveState(state);
            } catch (Throwable ignored) {
            }
        }
        super.onSaveInstanceState(state);
    }

    @Override
    public void onBackPressed() {
        boolean handled = false;
        if (page != null) {
            try {
                handled = page.onBack();
            } catch (Throwable ignored) {
            }
        }
        if (!handled) finish();
    }

    @Override
    protected void onDestroy() {
        destroyed = true;
        if (page != null) {
            try {
                page.destroy();
            } catch (Throwable ignored) {
            }
            page = null;
        }
        if (pageHost != null) {
            pageHost.destroy();
            pageHost = null;
        }
        launchCallbacks.clear();
        permissionCallbacks.clear();
        permissionNames.clear();
        super.onDestroy();
    }

    // ================= PageHost launch / permissions 落点 =================

    void launchForModule(Intent intent, Consumer<ExternalResult> result) {
        int code = nextRequestCode++;
        if (result != null) launchCallbacks.put(code, result);
        startActivityForResult(intent, code);
    }

    void permissionsForModule(String[] permissions, Consumer<Map<String, Boolean>> result) {
        int code = nextRequestCode++;
        if (result != null) {
            permissionCallbacks.put(code, result);
            permissionNames.put(code, permissions);
        }
        requestPermissions(permissions, code);
    }

    @Override
    protected void onActivityResult(int requestCode, int resultCode, Intent data) {
        super.onActivityResult(requestCode, resultCode, data);
        Consumer<ExternalResult> callback = launchCallbacks.remove(requestCode);
        if (callback != null && !destroyed)
            callback.accept(new ExternalResult(resultCode, data));
    }

    @Override
    public void onRequestPermissionsResult(
            int requestCode, String[] permissions, int[] grantResults) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults);
        Consumer<Map<String, Boolean>> callback = permissionCallbacks.remove(requestCode);
        String[] names = permissionNames.remove(requestCode);
        if (callback == null || destroyed) return;
        Map<String, Boolean> result = new HashMap<>();
        String[] keys = names != null ? names : permissions;
        for (int i = 0; i < keys.length; i++)
            result.put(
                    keys[i],
                    i < grantResults.length
                            && grantResults[i] == PackageManager.PERMISSION_GRANTED);
        callback.accept(result);
    }
}
