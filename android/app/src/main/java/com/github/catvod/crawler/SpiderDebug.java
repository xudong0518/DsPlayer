package com.github.catvod.crawler;

import android.util.Log;

/**
 * CatVod 调试日志类，按官方 v1.4.3 宿主 classes.dex 反编译结果补齐。
 *
 * 依据：E:/trae/对方APP/decompiled/01-java-sources/com/github/catvod/crawler/SpiderDebug.java
 * （public final，TAG = "JarSpider"）。用户 jar 内爬虫普遍调用 SpiderDebug.log，
 * 市场 jar 插件与用户 jar 均不定义此类，只能由宿主 dex 提供。
 */
public final class SpiderDebug {
    private static final String TAG = "JarSpider";

    private SpiderDebug() {
    }

    public static void log(String str) {
        if (str == null || str.isEmpty()) {
            return;
        }
        try {
            Log.d(TAG, str);
        } catch (Throwable unused) {
        }
    }

    public static void log(Throwable th) {
        if (th == null) {
            return;
        }
        try {
            Log.w(TAG, Log.getStackTraceString(th));
        } catch (Throwable unused) {
        }
    }
}
