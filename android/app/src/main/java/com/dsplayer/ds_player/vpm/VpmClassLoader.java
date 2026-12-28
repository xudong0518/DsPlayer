/* 宿主契约共享类型，模块实现和私有依赖优先从自己的包加载。
 * 改写自 sample 的 ModuleClassLoader；与 sample 的差异：DsPlayer 宿主
 * 内部包 com.dsplayer.* 不共享给模块（模块只应链接 SDK/Spider 契约），
 * 其余共享规则一致。DexClassLoader 直接以安装目录的 module.vpm 为
 * dexPath（包根含 classes*.dex），原生库目录指向解包的 lib/<abi>。 */
package com.dsplayer.ds_player.vpm;

import dalvik.system.DexClassLoader;
import java.io.IOException;
import java.net.URL;
import java.util.Collections;
import java.util.Enumeration;
import java.util.LinkedHashSet;

final class VpmClassLoader extends DexClassLoader {
    private final boolean bundled;

    VpmClassLoader(String archive, String cache, String nativePath, ClassLoader parent,
            boolean bundled) {
        super(archive, cache, nativePath, parent);
        this.bundled = bundled;
    }

    @Override
    protected Class<?> loadClass(String name, boolean resolve) throws ClassNotFoundException {
        if (shared(name)) return super.loadClass(name, resolve);
        synchronized (this) {
            Class<?> value = findLoadedClass(name);
            if (value == null) {
                try {
                    value = findClass(name);
                } catch (ClassNotFoundException absent) {
                    value = super.loadClass(name, false);
                }
            }
            if (resolve) resolveClass(value);
            return value;
        }
    }

    @Override
    public URL getResource(String name) {
        URL local = findResource(name);
        return local == null ? super.getResource(name) : local;
    }

    @Override
    public Enumeration<URL> getResources(String name) throws IOException {
        LinkedHashSet<URL> urls = new LinkedHashSet<>(Collections.list(findResources(name)));
        // 私有 SPI 不能混用宿主的实现类，例如不同版本的协程调度器。
        if (!bundled || !name.startsWith("META-INF/services/") || urls.isEmpty())
            urls.addAll(Collections.list(getParent().getResources(name)));
        return Collections.enumeration(urls);
    }

    private boolean shared(String name) {
        // 独立运行库可以携带自己的 UI 框架。平台、宿主 SDK 和 Spider 接口始终保持同一类型身份。
        // 非 bundled 时 androidx/kotlin/okhttp/gson/material 优先宿主版本，宿主没有时
        // DexClassLoader.loadClass 会在父链未命中后回落模块自身 dex，不会直接失败。
        if (!bundled
                && (name.startsWith("androidx.")
                        || name.startsWith("kotlin.")
                        || name.startsWith("j$.")
                        || name.startsWith("okhttp3.")
                        || name.startsWith("okio.")
                        || name.startsWith("com.google.gson.")
                        || name.startsWith("com.google.android.material."))) return true;
        return name.startsWith("java.")
                || name.startsWith("javax.")
                || name.startsWith("android.")
                || name.startsWith("org.json.")
                || name.startsWith("com.fongmi.vodplus.module.")
                || name.startsWith("com.github.catvod.")
                || name.startsWith("com.fongmi.legado.LegadoInteraction")
                || name.equals("com.fongmi.legado.LegadoImageRequest");
    }
}
