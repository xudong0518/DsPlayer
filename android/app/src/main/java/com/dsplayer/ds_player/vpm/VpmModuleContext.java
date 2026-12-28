/* 模块隔离 Context：文件、缓存、偏好、数据库按模块分开命名，
 * 目录隔离仅避免名字冲突——模块是受信任的同进程代码，不是安全沙箱。 */
package com.dsplayer.ds_player.vpm;

import android.content.Context;
import android.content.ContextWrapper;
import android.content.SharedPreferences;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileNotFoundException;
import java.io.FileOutputStream;

final class VpmModuleContext extends ContextWrapper {
    private final String moduleId;
    private final File dataDir;
    private final File cacheDir;
    private volatile ClassLoader classLoader;

    VpmModuleContext(Context base, String moduleId, File dataDir, File cacheDir) {
        super(base);
        this.moduleId = moduleId;
        this.dataDir = dataDir;
        this.cacheDir = cacheDir;
    }

    void setClassLoader(ClassLoader loader) {
        classLoader = loader;
    }

    @Override
    public ClassLoader getClassLoader() {
        ClassLoader loader = classLoader;
        return loader != null ? loader : super.getClassLoader();
    }

    @Override
    public File getFilesDir() {
        File dir = new File(dataDir, "files");
        dir.mkdirs();
        return dir;
    }

    @Override
    public File getCacheDir() {
        cacheDir.mkdirs();
        return cacheDir;
    }

    @Override
    public File getDir(String name, int mode) {
        File dir = new File(dataDir, "app_" + sanitize(name));
        dir.mkdirs();
        return dir;
    }

    @Override
    public SharedPreferences getSharedPreferences(String name, int mode) {
        // 偏好命名空间按模块隔离，同名偏好互不覆盖。
        return getBaseContext().getSharedPreferences("vpm." + moduleId + "." + name, mode);
    }

    @Override
    public File getDatabasePath(String name) {
        File dir = new File(dataDir, "databases");
        dir.mkdirs();
        return new File(dir, sanitize(name));
    }

    @Override
    public FileOutputStream openFileOutput(String name, int mode) throws FileNotFoundException {
        return new FileOutputStream(new File(getFilesDir(), sanitize(name)), mode == MODE_APPEND);
    }

    @Override
    public FileInputStream openFileInput(String name) throws FileNotFoundException {
        return new FileInputStream(new File(getFilesDir(), sanitize(name)));
    }

    @Override
    public boolean deleteFile(String name) {
        return new File(getFilesDir(), sanitize(name)).delete();
    }

    @Override
    public String[] fileList() {
        String[] names = getFilesDir().list();
        return names == null ? new String[0] : names;
    }

    private static String sanitize(String name) {
        // 只取末段，防模块用 ../ 把隔离目录当跳板写宿主文件（误写防护，非沙箱）。
        String value = name == null ? "" : name.replace('\\', '/');
        int slash = value.lastIndexOf('/');
        if (slash >= 0) value = value.substring(slash + 1);
        return value.isEmpty() || value.equals(".") || value.equals("..") ? "unnamed" : value;
    }
}
