/* 已安装模块注册表：filesDir/vpm/index.json 索引 + 按摘要命名的安装目录。
 *
 * 目录布局：
 *   vpm/index.json                     索引（原子写：临时文件 + rename）
 *   vpm/modules/<id>/<digest>/         解包载荷 + module.vpm + manifest.json（只读）
 *   vpm/modules/<id>/.staging-<digest> 安装暂存，成功后 rename 原子切换
 *   vpm/data/<id>/                     模块数据（卸载保留，协议口径）
 *   cacheDir/vpm/<id>/                 模块缓存
 *
 * 信任模型：首次安装记录 signer 指纹（TOFU）；同 ID 更新必须同 signer，
 * 或 publisherTransition 验签出的 previousSigner 等于已记录 signer；
 * versionCode 不得倒退。安装先在 staging 完成解包与只读策略，再 rename
 * 切换并更新索引，任一步失败保留旧版及其配置。 */
package com.dsplayer.ds_player.vpm;

import android.content.Context;
import android.os.Build;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import org.json.JSONArray;
import org.json.JSONObject;

public final class VpmRegistry {

    /** 索引中的一条已安装模块记录（清单字段为安装时快照，展示用）。 */
    public static final class Record {
        public String id;
        public String name;
        public String description;
        public String developer;
        public String website;
        public String version;
        public int versionCode;
        public int sdk;
        public int minSdk;
        public String abi;
        public String kind;
        public String entry;
        public boolean lifecycle;
        public boolean bundled;
        public String signer;
        public String digest;
        public boolean enabled;
        /** 卡片置顶（用户操作持久化，更新保留，卸载随记录删除）。 */
        public boolean pinned;
        /** 敏感能力授权：允许模块 normalizeConfig 接管已分配配置（默认关）。 */
        public boolean configTakeover;
        public long installedAt;
        public long updatedAt;
        /** 上次成功启用到的 versionCode（0=从未启用），决定 onInstall/onUpdate。 */
        public int lastEnabledVersionCode;

        JSONObject toJson() throws Exception {
            JSONObject o = new JSONObject();
            o.put("id", id);
            o.put("name", name);
            o.put("description", description);
            o.put("developer", developer);
            o.put("website", website);
            o.put("version", version);
            o.put("versionCode", versionCode);
            o.put("sdk", sdk);
            o.put("minSdk", minSdk);
            o.put("abi", abi);
            o.put("kind", kind);
            o.put("entry", entry);
            o.put("lifecycle", lifecycle);
            o.put("bundled", bundled);
            o.put("signer", signer);
            o.put("digest", digest);
            o.put("enabled", enabled);
            o.put("pinned", pinned);
            o.put("configTakeover", configTakeover);
            o.put("installedAt", installedAt);
            o.put("updatedAt", updatedAt);
            o.put("lastEnabledVersionCode", lastEnabledVersionCode);
            return o;
        }

        static Record fromJson(JSONObject o) {
            Record r = new Record();
            r.id = o.optString("id");
            r.name = o.optString("name");
            r.description = o.optString("description");
            r.developer = o.optString("developer");
            r.website = o.optString("website");
            r.version = o.optString("version");
            r.versionCode = o.optInt("versionCode");
            r.sdk = o.optInt("sdk");
            r.minSdk = o.optInt("minSdk");
            r.abi = o.optString("abi");
            r.kind = o.optString("kind");
            r.entry = o.optString("entry");
            r.lifecycle = o.optBoolean("lifecycle");
            r.bundled = o.optBoolean("bundled");
            r.signer = o.optString("signer");
            r.digest = o.optString("digest");
            r.enabled = o.optBoolean("enabled");
            r.pinned = o.optBoolean("pinned");
            r.configTakeover = o.optBoolean("configTakeover");
            r.installedAt = o.optLong("installedAt");
            r.updatedAt = o.optLong("updatedAt");
            r.lastEnabledVersionCode = o.optInt("lastEnabledVersionCode");
            return r;
        }
    }

    private final File root;
    private final File cacheRoot;
    private final Map<String, Record> records = new LinkedHashMap<>();
    private boolean loaded;

    public VpmRegistry(Context context) {
        root = new File(context.getFilesDir(), "vpm");
        cacheRoot = new File(context.getCacheDir(), "vpm");
    }

    public File root() {
        return root;
    }

    public File moduleDir(Record record) {
        return new File(new File(new File(root, "modules"), record.id), record.digest);
    }

    public File archiveFile(Record record) {
        return new File(moduleDir(record), "module.vpm");
    }

    public File dataDir(String id) {
        File dir = new File(new File(root, "data"), id);
        dir.mkdirs();
        return dir;
    }

    /** 已分配配置目录：与 data 分离，清除数据不删配置，卸载才删。 */
    public File configDir(String id) {
        File dir = new File(new File(root, "config"), id);
        dir.mkdirs();
        return dir;
    }

    public File assignedConfigFile(String id) {
        return new File(configDir(id), "assigned.json");
    }

    public File cacheDir(String id) {
        File dir = new File(cacheRoot, id);
        dir.mkdirs();
        return dir;
    }

    /** 当前进程 ABI：32 位进程跑在 64 位设备上时只接受 32 位/any 包。 */
    public static String processAbi() {
        String[] abis =
                android.os.Process.is64Bit()
                        ? Build.SUPPORTED_64_BIT_ABIS
                        : Build.SUPPORTED_32_BIT_ABIS;
        return abis.length > 0 ? abis[0] : Build.SUPPORTED_ABIS[0];
    }

    public static boolean abiCompatible(String abi) {
        return "any".equals(abi) || processAbi().equals(abi);
    }

    public synchronized List<Record> list() throws Exception {
        ensureLoaded();
        List<Record> out = new ArrayList<>(records.values());
        out.sort((a, b) -> {
            if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
            return Long.compare(a.installedAt, b.installedAt);
        });
        return out;
    }

    public synchronized Record get(String id) throws Exception {
        ensureLoaded();
        return records.get(id);
    }

    private void ensureLoaded() throws Exception {
        if (loaded) return;
        loaded = true;
        File index = new File(root, "index.json");
        if (!index.isFile()) return;
        String text = new String(readAll(index), StandardCharsets.UTF_8);
        JSONArray array = new JSONObject(text).optJSONArray("modules");
        if (array == null) return;
        for (int i = 0; i < array.length(); i++) {
            Record record = Record.fromJson(array.getJSONObject(i));
            // 索引与磁盘不一致（目录被清/摘要目录缺失）时不展示幽灵模块。
            if (!record.id.isEmpty() && archiveFile(record).isFile())
                records.put(record.id, record);
        }
        cleanupStale();
    }

    /** 清理上次安装中断留下的 staging 与已被替换的旧摘要目录（尽力而为）。 */
    private void cleanupStale() {
        File modules = new File(root, "modules");
        File[] ids = modules.listFiles();
        if (ids == null) return;
        for (File idDir : ids) {
            Record current = records.get(idDir.getName());
            File[] children = idDir.listFiles();
            if (children == null) continue;
            for (File child : children) {
                if (current != null && child.getName().equals(current.digest)) continue;
                // 运行中实例可能仍映射旧 dex/so：删除失败就留到下次启动再清。
                deleteTree(child);
            }
        }
    }

    private synchronized void save() throws Exception {
        root.mkdirs();
        JSONArray array = new JSONArray();
        for (Record record : records.values()) array.put(record.toJson());
        JSONObject index = new JSONObject();
        index.put("modules", array);
        File tmp = new File(root, "index.json.tmp");
        try (FileOutputStream output = new FileOutputStream(tmp)) {
            output.write(index.toString().getBytes(StandardCharsets.UTF_8));
            output.getFD().sync();
        }
        File target = new File(root, "index.json");
        if (!tmp.renameTo(target)) {
            // 个别文件系统 rename 不能覆盖：先删后改，窗口极小且旧索引可重建展示。
            target.delete();
            if (!tmp.renameTo(target)) throw new IOException("无法保存模块索引");
        }
    }

    /**
     * 安装/更新一个已验签的包。调用方（桥）已确认用户信任（trusted=true）；
     * 本方法仍做 SDK/ABI/降级/换钥硬校验，任一不过抛 VpmException 且不落盘。
     * 返回新记录；previousVersionCode 为 0 表示首装。
     */
    public synchronized Record install(VpmPackage pack, int[] previousVersionCode)
            throws Exception {
        ensureLoaded();
        VpmManifest manifest = pack.manifest;
        if (!manifest.supportedSdk())
            throw new VpmException(
                    "sdkIncompatible",
                    "模块需要 SDK "
                            + manifest.sdk
                            + "，当前宿主支持 SDK "
                            + com.fongmi.vodplus.module.ModuleEntry.MIN_SUPPORTED_VERSION
                            + " 至 "
                            + com.fongmi.vodplus.module.ModuleEntry.API_VERSION);
        if (!abiCompatible(manifest.abi))
            throw new VpmException(
                    "abiIncompatible",
                    "模块架构 " + manifest.abi + " 与当前进程 " + processAbi() + " 不匹配");
        Record old = records.get(manifest.id);
        if (old != null) {
            if (manifest.versionCode < old.versionCode)
                throw new VpmException(
                        "downgrade",
                        "拒绝降级：已安装 " + old.version + "（" + old.versionCode + "），新包 "
                                + manifest.version + "（" + manifest.versionCode + "）");
            boolean sameSigner = old.signer.equals(pack.signer);
            boolean transition =
                    pack.previousSigner != null && pack.previousSigner.equals(old.signer);
            if (!sameSigner && !transition)
                throw new VpmException(
                        "signerMismatch", "发布者签名与已安装版本不一致，且无有效的发布者迁移凭证");
        }
        previousVersionCode[0] = old == null ? 0 : old.versionCode;

        File idDir = new File(new File(root, "modules"), manifest.id);
        idDir.mkdirs();
        File target = new File(idDir, pack.digest);
        if (!archiveFileOf(target).isFile()) {
            // 上次安装中断可能留下无 module.vpm 的半成品目录，先清掉再切换。
            if (target.exists()) deleteTree(target);
            File staging = new File(idDir, ".staging-" + pack.digest);
            deleteTree(staging);
            try {
                pack.extract(staging);
                copyArchive(pack.archive, new File(staging, "module.vpm"));
                applyReadOnly(staging);
                if (!staging.renameTo(target))
                    throw new IOException("无法切换模块目录");
            } catch (Exception e) {
                // 失败保留旧版：staging 清掉，索引未动。
                deleteTree(staging);
                throw e;
            }
        }
        Record record = new Record();
        record.id = manifest.id;
        record.name = manifest.name;
        record.description = manifest.description;
        record.developer = manifest.developer;
        record.website = manifest.website == null ? "" : manifest.website.toString();
        record.version = manifest.version;
        record.versionCode = manifest.versionCode;
        record.sdk = manifest.sdk;
        record.minSdk = manifest.minSdk;
        record.abi = manifest.abi;
        record.kind = manifest.kind;
        record.entry = manifest.entry;
        record.lifecycle = manifest.lifecycle;
        record.bundled = manifest.bundled;
        record.signer = pack.signer;
        record.digest = pack.digest;
        // 首装默认启用（用户已在信任确认中同意安装）；更新保留原启用状态。
        record.enabled = old == null || old.enabled;
        record.pinned = old != null && old.pinned;
        record.configTakeover = old != null && old.configTakeover;
        record.installedAt = old == null ? System.currentTimeMillis() : old.installedAt;
        record.updatedAt = System.currentTimeMillis();
        record.lastEnabledVersionCode = old == null ? 0 : old.lastEnabledVersionCode;
        records.put(record.id, record);
        try {
            save();
        } catch (Exception e) {
            if (old == null) records.remove(record.id);
            else records.put(old.id, old);
            throw e;
        }
        // 旧摘要目录延迟清理：运行中实例可能仍映射其中 dex/so，
        // 由 VpmHost 在旧实例 close 后调用 cleanupStaleDirs，或下次启动清。
        return record;
    }

    private static File archiveFileOf(File moduleDir) {
        return new File(moduleDir, "module.vpm");
    }

    private static void copyArchive(File from, File to) throws IOException {
        try (FileInputStream input = new FileInputStream(from);
                FileOutputStream output = new FileOutputStream(to)) {
            // 动态代码源文件写入前标只读（同 extract 的 dex 策略）。
            to.setReadOnly();
            byte[] buffer = new byte[65536];
            for (int n; (n = input.read(buffer)) != -1; ) output.write(buffer, 0, n);
            output.getFD().sync();
        }
    }

    /** 只读目录策略：载荷文件与目录一律去写权限，防模块自改已验签内容。 */
    static void applyReadOnly(File file) {
        File[] children = file.listFiles();
        if (children != null) for (File child : children) applyReadOnly(child);
        file.setWritable(false, false);
    }

    static void deleteTree(File file) {
        if (file == null || !file.exists()) return;
        // 只读策略下先恢复写权限再删。
        file.setWritable(true, false);
        File[] children = file.listFiles();
        if (children != null) for (File child : children) deleteTree(child);
        file.delete();
    }

    public synchronized void setEnabled(String id, boolean enabled) throws Exception {
        ensureLoaded();
        Record record = records.get(id);
        if (record == null) throw new VpmException("notFound", "模块未安装：" + id);
        record.enabled = enabled;
        save();
    }

    public synchronized void markEnabledVersion(String id, int versionCode) throws Exception {
        ensureLoaded();
        Record record = records.get(id);
        if (record == null) return;
        record.lastEnabledVersionCode = versionCode;
        save();
    }

    public synchronized Record setPinned(String id, boolean pinned) throws Exception {
        ensureLoaded();
        Record record = records.get(id);
        if (record == null) throw new VpmException("notFound", "模块未安装：" + id);
        record.pinned = pinned;
        save();
        return record;
    }

    public synchronized Record setConfigTakeover(String id, boolean granted) throws Exception {
        ensureLoaded();
        Record record = records.get(id);
        if (record == null) throw new VpmException("notFound", "模块未安装：" + id);
        record.configTakeover = granted;
        save();
        return record;
    }

    /** 清除模块数据与缓存内容，保留安装、配置、置顶与授权。 */
    public synchronized void clearData(String id) throws Exception {
        ensureLoaded();
        if (!records.containsKey(id)) throw new VpmException("notFound", "模块未安装：" + id);
        deleteChildren(new File(new File(root, "data"), id));
        deleteChildren(new File(cacheRoot, id));
    }

    private static void deleteChildren(File dir) {
        File[] children = dir.listFiles();
        if (children != null) for (File child : children) deleteTree(child);
    }

    /** 写入已分配配置：必须是合法 JSON，限 5MiB，原子替换。 */
    public synchronized File writeAssignedConfig(String id, String text) throws Exception {
        ensureLoaded();
        if (!records.containsKey(id)) throw new VpmException("notFound", "模块未安装：" + id);
        if (text == null || text.trim().isEmpty())
            throw new VpmException("invalidPackage", "配置内容为空");
        byte[] bytes = text.getBytes(StandardCharsets.UTF_8);
        if (bytes.length > 5 * 1024 * 1024)
            throw new VpmException("invalidPackage", "配置文件超过 5MiB 上限");
        try {
            new org.json.JSONTokener(text).nextValue();
        } catch (Exception e) {
            throw new VpmException("invalidPackage", "配置不是合法 JSON：" + e.getMessage(), e);
        }
        File target = assignedConfigFile(id);
        File tmp = new File(target.getParentFile(), "assigned.json.tmp");
        try (FileOutputStream output = new FileOutputStream(tmp)) {
            output.write(bytes);
            output.getFD().sync();
        }
        if (!tmp.renameTo(target)) {
            target.delete();
            if (!tmp.renameTo(target)) throw new IOException("无法保存已分配配置");
        }
        return target;
    }

    public synchronized String readAssignedConfig(String id) throws Exception {
        ensureLoaded();
        if (!records.containsKey(id)) throw new VpmException("notFound", "模块未安装：" + id);
        File file = assignedConfigFile(id);
        if (!file.isFile()) return null;
        return new String(readAll(file), StandardCharsets.UTF_8);
    }

    /** 卸载：删索引、安装目录与已分配配置，保留 data 目录（协议口径）。 */
    public synchronized void uninstall(String id) throws Exception {
        ensureLoaded();
        Record record = records.remove(id);
        if (record == null) throw new VpmException("notFound", "模块未安装：" + id);
        try {
            save();
        } catch (Exception e) {
            records.put(id, record);
            throw e;
        }
        deleteTree(new File(new File(root, "modules"), id));
        deleteTree(new File(cacheRoot, id));
        deleteTree(new File(new File(root, "config"), id));
    }

    /** 旧实例 close 后清掉非当前摘要目录（更新残留）。 */
    public synchronized void cleanupStaleDirs() {
        try {
            ensureLoaded();
        } catch (Exception ignored) {
            return;
        }
        cleanupStale();
    }

    private static byte[] readAll(File file) throws IOException {
        try (FileInputStream input = new FileInputStream(file)) {
            java.io.ByteArrayOutputStream output = new java.io.ByteArrayOutputStream();
            byte[] buffer = new byte[8192];
            for (int n; (n = input.read(buffer)) != -1; ) output.write(buffer, 0, n);
            return output.toByteArray();
        }
    }
}
