package com.github.catvod.crawler;

import android.util.Log;

/**
 * CatVod 体系调试日志基类（用户 jar 内爬虫普遍调用 `SpiderDebug.log`）。
 * 市场 jar 插件与用户 jar 均不提供此类，由宿主兼容 dex 补齐。
 */
public class SpiderDebug {
    private static final String TAG = "SpiderDebug";

    public static void log(String msg) {
        try {
            Log.d(TAG, msg == null ? "null" : msg);
        } catch (Throwable ignored) {
        }
    }

    public static void log(Throwable t) {
        try {
            Log.e(TAG, String.valueOf(t), t);
        } catch (Throwable ignored) {
        }
    }
}
