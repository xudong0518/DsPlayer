/* 模块包校验与私有目录解包，拒绝路径越界、重复条目及摘要不一致。
 * 改写自 sample 的 ModulePackage：验 manifest.json 原始字节的
 * SHA256withRSA 签名（signer.pub 为 Base64 的 X509 公钥）、files 逐文件
 * SHA-256、未签名文件拒绝；压缩包上限 512MiB、解包上限 1GiB。
 * 构造即完成全部校验，校验不过抛异常，调用方不得使用半成品。 */
package com.dsplayer.ds_player.vpm;

import android.util.Base64;
import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.security.KeyFactory;
import java.security.MessageDigest;
import java.security.Signature;
import java.security.spec.X509EncodedKeySpec;
import java.util.Enumeration;
import java.util.HashSet;
import java.util.Locale;
import java.util.Set;
import java.util.zip.ZipEntry;
import java.util.zip.ZipFile;

public final class VpmPackage {
    /** 压缩包上限 512MiB（协议口径）。 */
    public static final long MAX_ARCHIVE_BYTES = 512L * 1024 * 1024;
    /** 解包后有效载荷上限 1GiB（协议口径）。 */
    public static final long MAX_UNPACKED_BYTES = 1024L * 1024 * 1024;
    /** 条目数上限：防中央目录本身撑爆内存（正常模块远低于此）。 */
    private static final int MAX_ENTRIES = 20000;

    public final VpmManifest manifest;
    /** 发布者公钥 SHA-256 指纹（小写十六进制），TOFU 比对的身份。 */
    public final String signer;
    /** publisherTransition 验签通过时原发布者指纹，否则 null。 */
    public final String previousSigner;
    /** 整个 .vpm 文件的 SHA-256，安装目录按摘要命名。 */
    public final String digest;
    public final File archive;

    public VpmPackage(File archive) throws Exception {
        this.archive = archive;
        if (!archive.isFile() || archive.length() > MAX_ARCHIVE_BYTES)
            throw new IOException("模块包不可读或体积超过限制");
        digest = hash(archive);
        try (ZipFile zip = new ZipFile(archive)) {
            byte[] descriptor = read(zip, "manifest.json", 1024 * 1024);
            manifest = new VpmManifest(new String(descriptor, StandardCharsets.UTF_8));
            byte[] publicKey = Base64.decode(read(zip, "signer.pub", 16384), Base64.DEFAULT);
            Signature verifier = Signature.getInstance("SHA256withRSA");
            verifier.initVerify(
                    KeyFactory.getInstance("RSA").generatePublic(new X509EncodedKeySpec(publicKey)));
            verifier.update(descriptor);
            if (!verifier.verify(Base64.decode(read(zip, "signature.sig", 16384), Base64.DEFAULT)))
                throw new SecurityException("模块签名无效");
            signer = hex(MessageDigest.getInstance("SHA-256").digest(publicKey));
            previousSigner = verifyPublisherTransition(manifest, signer);
            Set<String> seen = new HashSet<>();
            long total = 0;
            int count = 0;
            Enumeration<? extends ZipEntry> entries = zip.entries();
            while (entries.hasMoreElements()) {
                ZipEntry item = entries.nextElement();
                String path = item.getName();
                if (item.isDirectory()) continue;
                if (++count > MAX_ENTRIES) throw new IOException("模块文件数量超过限制");
                checkPath(path);
                if (!seen.add(path)) throw new IOException("重复模块文件：" + path);
                if (path.equals("manifest.json")
                        || path.equals("signer.pub")
                        || path.equals("signature.sig")) continue;
                if (!manifest.files.containsKey(path))
                    throw new IOException("未签名模块文件：" + path);
                try (InputStream input = zip.getInputStream(item)) {
                    MessageDigest hash = MessageDigest.getInstance("SHA-256");
                    byte[] buffer = new byte[32768];
                    for (int n; (n = input.read(buffer)) != -1; ) {
                        if ((total += n) > MAX_UNPACKED_BYTES)
                            throw new IOException("模块解包体积超过限制");
                        hash.update(buffer, 0, n);
                    }
                    if (!hex(hash.digest()).equals(manifest.files.get(path)))
                        throw new SecurityException("模块文件校验失败：" + path);
                }
            }
            if (!seen.containsAll(manifest.files.keySet()))
                throw new IOException("模块文件不完整");
        }
    }

    /** 在新包验签后核验原发布者的单向授权。凭证只对指定模块和新公钥有效。 */
    private static String verifyPublisherTransition(VpmManifest manifest, String signer)
            throws Exception {
        if (!manifest.json.has("publisherTransition")) return null;
        org.json.JSONObject proof = manifest.json.getJSONObject("publisherTransition");
        return verifyPreviousSigner(
                manifest.id,
                signer,
                Base64.decode(proof.getString("publicKey"), Base64.DEFAULT),
                Base64.decode(proof.getString("signature"), Base64.DEFAULT));
    }

    static String verifyPreviousSigner(String id, String signer, byte[] previous, byte[] signature)
            throws Exception {
        Signature verifier = Signature.getInstance("SHA256withRSA");
        verifier.initVerify(
                KeyFactory.getInstance("RSA").generatePublic(new X509EncodedKeySpec(previous)));
        String binding = "VodPlus VPM publisher v1\n" + id + "\n" + signer;
        verifier.update(binding.getBytes(StandardCharsets.UTF_8));
        if (!verifier.verify(signature)) throw new SecurityException("模块发布者迁移凭证无效");
        return hex(MessageDigest.getInstance("SHA-256").digest(previous));
    }

    /** 仅预览已验签的本地图片，不在安装确认前访问外部图标地址。 */
    public byte[] previewIcon() {
        String icon = manifest.icon;
        if (!icon.startsWith("assets/") || !manifest.files.containsKey(icon)) return null;
        try (ZipFile zip = new ZipFile(archive)) {
            return read(zip, icon, 2 * 1024 * 1024);
        } catch (IOException ignored) {
            return null;
        }
    }

    /**
     * 解包有效载荷到目标目录（staging 用）。动态代码文件写入前即标只读，
     * 兼容较高 targetSdk 的动态代码加载规则；其余文件的只读策略由
     * Registry 在原子切换前统一应用。
     */
    public void extract(File directory) throws Exception {
        if (!directory.mkdirs() && !directory.isDirectory())
            throw new IOException("无法建立模块目录");
        String root = directory.getCanonicalPath();
        try (ZipFile zip = new ZipFile(archive)) {
            for (String path : manifest.files.keySet()) {
                File file = new File(directory, path).getCanonicalFile();
                if (!file.getPath().startsWith(root + File.separator))
                    throw new IOException("模块路径越界");
                File parent = file.getParentFile();
                if (parent != null && !parent.mkdirs() && !parent.isDirectory())
                    throw new IOException("模块目录不可写");
                ZipEntry entry = zip.getEntry(path);
                if (entry == null) throw new IOException("模块文件不完整：" + path);
                try (InputStream input = zip.getInputStream(entry);
                        FileOutputStream output = new FileOutputStream(file)) {
                    if (path.endsWith(".dex")
                            || path.endsWith(".so")
                            || path.endsWith(".jar")
                            || path.endsWith(".apk")) file.setReadOnly();
                    byte[] buffer = new byte[32768];
                    for (int n; (n = input.read(buffer)) != -1; ) output.write(buffer, 0, n);
                }
            }
            // manifest 原文随装保留，便于排查与离线核对（身份判定仍以验签为准）。
            File manifestFile = new File(directory, "manifest.json");
            try (InputStream input = zip.getInputStream(zip.getEntry("manifest.json"));
                    FileOutputStream output = new FileOutputStream(manifestFile)) {
                byte[] buffer = new byte[8192];
                for (int n; (n = input.read(buffer)) != -1; ) output.write(buffer, 0, n);
            }
            manifestFile.setReadOnly();
        }
    }

    static void checkPath(String path) throws IOException {
        if (path.isEmpty()
                || path.startsWith("/")
                || path.contains("\\")
                || path.indexOf(':') >= 0
                || path.indexOf('\0') >= 0) throw new IOException("模块路径无效");
        for (String part : path.split("/", -1))
            if (part.isEmpty() || part.equals("..") || part.equals("."))
                throw new IOException("模块路径越界");
    }

    private static byte[] read(ZipFile zip, String name, int limit) throws IOException {
        ZipEntry item = zip.getEntry(name);
        if (item == null || item.getSize() > limit) throw new IOException("模块缺少 " + name);
        try (InputStream input = zip.getInputStream(item);
                ByteArrayOutputStream output = new ByteArrayOutputStream()) {
            byte[] buffer = new byte[8192];
            for (int n; (n = input.read(buffer)) != -1; ) {
                if (output.size() + n > limit) throw new IOException("模块元信息过大");
                output.write(buffer, 0, n);
            }
            return output.toByteArray();
        }
    }

    public static String hash(File file) throws Exception {
        MessageDigest digest = MessageDigest.getInstance("SHA-256");
        try (InputStream input = new FileInputStream(file)) {
            byte[] buffer = new byte[32768];
            for (int n; (n = input.read(buffer)) != -1; ) digest.update(buffer, 0, n);
        }
        return hex(digest.digest());
    }

    static String hex(byte[] bytes) {
        StringBuilder result = new StringBuilder();
        for (byte value : bytes) result.append(String.format(Locale.ROOT, "%02x", value & 255));
        return result.toString();
    }
}
