/* 模块任务作用域：属于本次启用周期，停用/卸载/换版后旧作用域与旧句柄失效。
 * 共享一个有界调度池；单模块待执行任务与周期下限有硬闸，防无限排队与高频空轮询。
 * 任务异常只记模块日志，不连累宿主与其他模块。 */
package com.dsplayer.ds_player.vpm;

import android.content.Context;
import android.net.ConnectivityManager;
import android.net.Network;
import android.net.NetworkCapabilities;
import android.net.NetworkRequest;
import com.fongmi.vodplus.module.ModuleTasks;
import java.util.ArrayList;
import java.util.List;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.Executors;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.ScheduledFuture;
import java.util.concurrent.TimeUnit;
import java.util.function.Consumer;

final class VpmTasks implements ModuleTasks {
    /** 全宿主共享调度池：模块任务以 IO/定时为主，4 线程足够且有界。 */
    private static final ScheduledExecutorService POOL =
            Executors.newScheduledThreadPool(4, runnable -> {
                Thread thread = new Thread(runnable, "vpm-tasks");
                thread.setDaemon(true);
                return thread;
            });
    /** 单模块同时存活句柄上限（协议：禁止一次排队数百个下载）。 */
    private static final int MAX_HANDLES = 64;
    /** 周期任务最小周期：低于此值钳制而非抛错，避免模块因宿主限额直接崩。 */
    private static final long MIN_PERIOD_MS = 1000;

    private final String moduleId;
    private final Context appContext;
    private final Consumer<String> logger;
    private final Set<TaskHandle> handles = ConcurrentHashMap.newKeySet();
    private volatile boolean active = true;

    VpmTasks(String moduleId, Context appContext, Consumer<String> logger) {
        this.moduleId = moduleId;
        this.appContext = appContext;
        this.logger = logger;
    }

    @Override
    public boolean isActive() {
        return active;
    }

    /** 停用/卸载/换版时调用：作用域失效，全部句柄取消（含网络订阅）。 */
    void invalidate() {
        active = false;
        cancelAll();
    }

    @Override
    public Handle schedule(Runnable action, long delay, TimeUnit unit) {
        checkUsable(action);
        TaskHandle handle = new TaskHandle();
        long delayMs = Math.max(0, unit.toMillis(delay));
        handle.future = POOL.schedule(() -> runGuarded(action, handle), delayMs, TimeUnit.MILLISECONDS);
        return register(handle);
    }

    @Override
    public Handle scheduleAtFixedRate(Runnable action, long delay, long period, TimeUnit unit) {
        checkUsable(action);
        if (period <= 0) throw new IllegalArgumentException("周期任务 period 必须为正");
        TaskHandle handle = new TaskHandle();
        long delayMs = Math.max(0, unit.toMillis(delay));
        long periodMs = Math.max(MIN_PERIOD_MS, unit.toMillis(period));
        // fixedDelay 保证同一任务不重叠、错过的周期合并（协议口径），
        // 与 fixedRate 的差别仅在长任务后的追赶行为，合并语义更符合协议。
        handle.future =
                POOL.scheduleWithFixedDelay(
                        () -> runGuarded(action, null), delayMs, periodMs, TimeUnit.MILLISECONDS);
        return register(handle);
    }

    @Override
    public Handle onNetworkChanged(Consumer<Boolean> listener) {
        checkUsable(listener);
        TaskHandle handle = new TaskHandle();
        handle.networkListener = listener;
        NetworkHub.subscribe(appContext, handle, logger);
        // 首次报告当前默认网络状态（后台线程，避免回调里做重活卡主线程）。
        POOL.execute(() -> {
            if (active && !handle.cancelled) {
                try {
                    listener.accept(NetworkHub.hasDefaultNetwork(appContext));
                } catch (Throwable e) {
                    logger.accept("网络监听回调异常：" + e);
                }
            }
        });
        return register(handle);
    }

    @Override
    public void cancelAll() {
        for (TaskHandle handle : new ArrayList<>(handles)) handle.cancel();
        handles.clear();
    }

    private void checkUsable(Object action) {
        if (!active)
            throw new IllegalStateException(
                    "模块 " + moduleId + " 的任务作用域已失效，请在重新启用后重新调用 env.tasks()");
        if (action == null) throw new NullPointerException("任务不能为空");
        if (handles.size() >= MAX_HANDLES)
            throw new IllegalStateException("模块 " + moduleId + " 待执行任务超过上限 " + MAX_HANDLES);
    }

    private Handle register(TaskHandle handle) {
        handles.add(handle);
        if (!active) handle.cancel();
        return handle;
    }

    private void runGuarded(Runnable action, TaskHandle once) {
        try {
            if (active) action.run();
        } catch (Throwable e) {
            // 模块任务异常隔离：只记日志，不取消周期任务、不连累宿主。
            logger.accept("后台任务异常：" + e);
        } finally {
            if (once != null) handles.remove(once);
        }
    }

    private final class TaskHandle implements Handle {
        volatile ScheduledFuture<?> future;
        volatile Consumer<Boolean> networkListener;
        volatile boolean cancelled;

        @Override
        public void cancel() {
            cancelled = true;
            ScheduledFuture<?> value = future;
            // 协作式中断：正在跑的任务靠 isActive/中断标志自行收尾。
            if (value != null) value.cancel(true);
            if (networkListener != null) NetworkHub.unsubscribe(this);
            handles.remove(this);
        }
    }

    /** 全宿主共用一个默认网络回调，最后一名订阅者退出后注销系统监听。 */
    private static final class NetworkHub {
        private static final Set<TaskHandle> SUBSCRIBERS = ConcurrentHashMap.newKeySet();
        private static ConnectivityManager.NetworkCallback callback;
        private static ConnectivityManager manager;
        private static Boolean lastAvailable;

        static synchronized void subscribe(
                Context context, TaskHandle handle, Consumer<String> logger) {
            SUBSCRIBERS.add(handle);
            if (callback != null) return;
            manager =
                    (ConnectivityManager) context.getSystemService(Context.CONNECTIVITY_SERVICE);
            if (manager == null) return;
            callback =
                    new ConnectivityManager.NetworkCallback() {
                        @Override
                        public void onAvailable(Network network) {
                            dispatch(true, logger);
                        }

                        @Override
                        public void onLost(Network network) {
                            dispatch(hasDefaultNetwork(context), logger);
                        }
                    };
            try {
                // registerDefaultNetworkCallback 需 API 24，宿主 minSdk=24 恰好满足。
                manager.registerDefaultNetworkCallback(callback);
            } catch (RuntimeException e) {
                logger.accept("注册网络监听失败：" + e);
                callback = null;
                manager = null;
            }
        }

        static synchronized void unsubscribe(TaskHandle handle) {
            SUBSCRIBERS.remove(handle);
            if (!SUBSCRIBERS.isEmpty() || callback == null) return;
            // 最后一名订阅者退出后注销系统监听（协议口径）。
            if (manager != null) {
                try {
                    manager.unregisterNetworkCallback(callback);
                } catch (RuntimeException ignored) {
                    // 已被系统注销时忽略，下次订阅重新注册。
                }
            }
            callback = null;
            manager = null;
            lastAvailable = null;
        }

        private static void dispatch(boolean available, Consumer<String> logger) {
            List<TaskHandle> targets;
            synchronized (NetworkHub.class) {
                if (lastAvailable != null && lastAvailable == available) return;
                lastAvailable = available;
                targets = new ArrayList<>(SUBSCRIBERS);
            }
            for (TaskHandle handle : targets) {
                Consumer<Boolean> listener = handle.networkListener;
                if (listener == null || handle.cancelled) continue;
                POOL.execute(() -> {
                    try {
                        if (!handle.cancelled) listener.accept(available);
                    } catch (Throwable e) {
                        logger.accept("网络监听回调异常：" + e);
                    }
                });
            }
        }

        static boolean hasDefaultNetwork(Context context) {
            ConnectivityManager manager =
                    (ConnectivityManager) context.getSystemService(Context.CONNECTIVITY_SERVICE);
            if (manager == null) return false;
            Network network = manager.getActiveNetwork();
            if (network == null) return false;
            NetworkCapabilities caps = manager.getNetworkCapabilities(network);
            return caps != null && caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET);
        }
    }
}
