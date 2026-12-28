package com.github.catvod.crawler;

import android.content.Context;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

/**
 * CatVod 爬虫基类，按官方 v1.4.3 宿主 classes.dex 反编译结果补齐。
 *
 * 依据：E:/trae/对方APP/decompiled/01-java-sources/com/github/catvod/crawler/Spider.java
 * （r8-map-id-577ddd3a...，public abstract，flags 0x401 = PUBLIC|ABSTRACT）。
 * 用户 jar（含 aowu 加固壳）的 classes.dex 只「引用」本类而不定义它：
 * com.github.catvod.spider.AowuShinidie extends com.github.catvod.crawler.Spider，
 * 其 113 个 *Amns 子类又 extends AowuShinidie。ClassLoader 父链为
 * 业务 jar → 引擎插件 jar-1.2.0 classes.dex → 宿主，插件 dex 不含本类，
 * 因此必须由宿主 dex 提供，否则 createSpider 时 ClassNotFoundException。
 *
 * 严格对齐 v1.4.3：只保留反编译出的 14 个默认方法，不加入自研兼容方法
 * （那是 tools/jar_compat 的独立实现，不是 v1.4.3 反编译结果）；不依赖 okhttp3
 * （反编译里的 HttpUrl.FRAGMENT_ENCODE_SET 经插件 dex 的 okhttp3/HttpUrl.java:43
 * 确认值为 ""，故默认返回值直接写空串，语义逐字等价）。
 */
public abstract class Spider {
    public String siteKey;

    public String action(String str) {
        return null;
    }

    public String categoryContent(String str, String str2, boolean z, HashMap<String, String> map) {
        return "";
    }

    public String detailContent(List<String> list) {
        return "";
    }

    public String homeContent(boolean z) {
        return "";
    }

    public String homeVideoContent() {
        return "";
    }

    public void init(Context context, String str) {
        init(context);
    }

    public boolean isVideoFormat(String str) {
        return false;
    }

    public String liveContent(String str) {
        return "";
    }

    public boolean manualVideoCheck() {
        return false;
    }

    public String playerContent(String str, String str2, List<String> list) {
        return "";
    }

    public Object[] proxy(Map<String, String> map) {
        return null;
    }

    public String searchContent(String str, boolean z) {
        return "";
    }

    public String searchContent(String str, boolean z, String str2) {
        return "";
    }

    public void init(Context context) {
    }

    public void destroy() {
    }
}
