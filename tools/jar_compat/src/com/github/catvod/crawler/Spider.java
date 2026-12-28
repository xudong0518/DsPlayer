package com.github.catvod.crawler;

import android.content.Context;

import java.lang.reflect.InvocationHandler;
import java.lang.reflect.Method;
import java.lang.reflect.Proxy;
import java.net.InetAddress;
import java.util.Arrays;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

import okhttp3.Dns;
import okhttp3.OkHttpClient;

/**
 * CatVod 爬虫基类兼容实现：市场 jar 插件（jar-1.x）的 classes.dex 与用户受保护 jar
 * 的外层/解密 dex 都只「引用」本类而不定义它，宿主 DsPlayer 原本缺这份基类，
 * 导致真实爬虫类（如 DMmodu）加载时 NoClassDefFoundError。
 *
 * 本类单独产出 `assets/jar_compat.dex`，运行时与解密 dex 拼进同一个 DexClassLoader：
 * 其父加载器链 = 外层 jar 加载器 → 市场插件加载器（内含 okhttp3/gson/zxing）→ 宿主，
 * 所以这里对 okhttp3 类型的引用能在运行时正常解析（不能放进宿主 APK dex——
 * 宿主 ClassLoader 看不见插件内的 okhttp3）。
 */
public class Spider {
    protected Context context;
    protected String extend;
    protected String siteKey;
    private static volatile OkHttpClient sharedClient;

    public void init(Context context) throws Exception {
        this.context = context;
    }

    public void init(Context context, String extend) throws Exception {
        this.extend = extend;
        init(context);
    }

    public String homeContent(boolean filter) throws Exception {
        return "";
    }

    public String homeVideoContent() throws Exception {
        return "";
    }

    public String categoryContent(String tid, String pg, boolean filter, HashMap<String, String> extend)
            throws Exception {
        return "";
    }

    public String detailContent(List<String> ids) throws Exception {
        return "";
    }

    public String searchContent(String key, boolean quick) throws Exception {
        return "";
    }

    public String searchContent(String key, boolean quick, String pg) throws Exception {
        return "";
    }

    public String playerContent(String flag, String id, List<String> vipFlags) throws Exception {
        return "";
    }

    public String liveContent(String url) throws Exception {
        return "";
    }

    public boolean manualVideoCheck() throws Exception {
        return false;
    }

    public boolean isVideoFormat(String url) throws Exception {
        return false;
    }

    public Object[] proxyLocal(Map<String, String> params) throws Exception {
        return null;
    }

    public String action(String action) throws Exception {
        return null;
    }

    public void destroy() throws Exception {
    }

    /** 共享 OkHttpClient（反射构造，兼容 okhttp 3/4 的 Builder 与无参构造差异） */
    public OkHttpClient client() {
        OkHttpClient c = sharedClient;
        if (c != null) return c;
        synchronized (Spider.class) {
            c = sharedClient;
            if (c == null) {
                c = newClient();
                sharedClient = c;
            }
            return c;
        }
    }

    private static OkHttpClient newClient() {
        try {
            Object builder = Class.forName("okhttp3.OkHttpClient$Builder")
                    .getDeclaredConstructor().newInstance();
            return (OkHttpClient) builder.getClass().getMethod("build").invoke(builder);
        } catch (Throwable ignored) {
        }
        try {
            return new OkHttpClient();
        } catch (Throwable ignored) {
        }
        return null;
    }

    /** 走系统 DNS 的 Dns 实例（优先用 okhttp 自带 Dns.SYSTEM，缺失时用动态代理兜底） */
    public Dns safeDns() {
        try {
            return Dns.SYSTEM;
        } catch (Throwable ignored) {
        }
        try {
            final Class<?> dnsClass = Dns.class;
            return (Dns) Proxy.newProxyInstance(
                    dnsClass.getClassLoader(),
                    new Class<?>[]{dnsClass},
                    new InvocationHandler() {
                        @Override
                        public Object invoke(Object proxy, Method method, Object[] args) throws Throwable {
                            String name = method.getName();
                            if ("lookup".equals(name) && args != null && args.length == 1
                                    && args[0] instanceof String) {
                                return Arrays.asList(InetAddress.getAllByName((String) args[0]));
                            }
                            if ("toString".equals(name)) return "DnsSystem";
                            if ("hashCode".equals(name)) return System.identityHashCode(proxy);
                            if ("equals".equals(name)) return proxy == args[0];
                            return null;
                        }
                    });
        } catch (Throwable ignored) {
            return null;
        }
    }

    public void log(String msg) {
        SpiderDebug.log(msg);
    }

    public void log(Throwable e) {
        SpiderDebug.log(e);
    }
}
