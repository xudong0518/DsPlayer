import 'dart:async';
import 'dart:convert' show utf8;
import 'dart:io';

import 'package:crypto/crypto.dart' show md5, sha256;
import 'package:dio/dio.dart' show DioException, Options, ResponseType;
import 'package:path_provider/path_provider.dart';

import 'package:ds_player/http/init.dart' show T4Request;
import 'package:ds_player/models/t4/t4.dart';
import 'package:ds_player/services/plugin_center.dart';
import 'package:ds_player/utils/path_utils.dart' show appSupportDirPath;

/// JAR 爬虫引擎的用户 jar 管理（安装目录/下载缓存/地址归一）。
///
/// 插件本体（市场条目 `jar`）装在 `files/plugins/jar/`（dex + libs）；
/// 用户 jar（接口配置顶层 `spider`）按官方 v1.4.3 落到 `files/jar_cache/`，
/// 文件名为 `sha256(去 ;md5; 后的 spider URL)[:32] + ".jar"`。官方桥
/// `loadJar` 以 `<jarPath 父目录>/libs` 作为 native 库搜索路径，故缓存目录
/// 与 `files/jar_cache/libs` 天然对应，宿主侧无需另行配置。
abstract final class JarStore {
  /// 插件目录名（PluginIdentity.filesDir 同源）
  static const pluginDirName = 'jar';

  /// 用户 jar 缓存目录名（相对应用支持目录，对齐官方 v1.4.3）
  static const cacheDirName = 'jar_cache';

  static final _dexReg = RegExp(r'^classes\d*\.dex$');

  /// 插件是否已安装（任一 `classes*.dex` 存在即视为完整——插件包必带 dex）
  static Future<bool> isInstalled() async {
    final dir = await PluginCenter.filesPluginDir(plugin: pluginDirName);
    if (!dir.existsSync()) return false;
    return dir.listSync().any(
          (e) => e is File && _dexReg.hasMatch(e.path.split(Platform.pathSeparator).last),
        );
  }

  /// 用户 jar 地址归一为可读路径：
  /// - `file://` → 本地文件路径（不校验存在性，调用方读失败会明确报错）
  /// - 裸绝对路径 → 原样
  /// - http(s) → 下载到 `<appSupport>/jar_cache/<sha256(cleanUrl)[:32]>.jar` 并返回本地路径
  /// - 空/其它形态 → 抛 [JarSpiderException]（源配置缺 spider）
  /// 清洗 spider 地址：剥离 TVBox 约定的 `;md5;<hash>` 校验段（jar 地址常带
  /// 该后缀，且 aowu 等源把 dex/jar 伪装成 `.png;md5;...`），并兼容历史
  /// `xxx.jar;<其它后缀>` 形态，仅保留实际可下载地址。
  static String cleanSpiderUrl(String raw) {
    var s = raw.trim();
    final md5Idx = s.toLowerCase().indexOf(';md5;');
    if (md5Idx >= 0) s = s.substring(0, md5Idx);
    final jarIdx = s.toLowerCase().indexOf('.jar;');
    if (jarIdx >= 0) s = s.substring(0, jarIdx + 4);
    return s.trim();
  }

  /// 解析 TVBox 地址末尾的 `;md5;<hash>` 校验段（缺失时返回 null）
  static String? expectedMd5(String raw) {
    final m = RegExp(r';md5;([0-9a-fA-F]{32})', caseSensitive: false).firstMatch(raw);
    return m?.group(1)?.toLowerCase();
  }

  /// 缓存文件 MD5（读取失败返回 null）
  static String? _fileMd5(File f) {
    try {
      return md5.convert(f.readAsBytesSync()).toString();
    } catch (_) {
      return null;
    }
  }

  static Future<String> ensureJarPath(T4Site site) async {
    final raw = cleanSpiderUrl(site.spider);
    if (raw.isEmpty) {
      throw const JarSpiderException('该 jar 源未声明 spider（jar 包地址）');
    }
    if (raw.startsWith('file://')) {
      try {
        return Uri.parse(raw).toFilePath();
      } catch (_) {
        return raw.substring('file://'.length);
      }
    }
    if (raw.startsWith('/') || RegExp(r'^[A-Za-z]:[\\/]').hasMatch(raw)) {
      return raw;
    }
    if (!raw.startsWith('http://') && !raw.startsWith('https://')) {
      throw JarSpiderException('不支持的 spider 地址：$raw');
    }
    return _downloadCached(raw, expectedMd5(site.spider));
  }

  /// 下载缓存（并发去重 + 落盘原子写：先写 .tmp 再 rename，防半包被当缓存）
  static final Map<String, Future<String>> _inflight = {};
  static Future<String> _downloadCached(String url, String? md5Expected) {
    final running = _inflight[url];
    if (running != null) return running;
    final task = _download(url, md5Expected);
    _inflight[url] = task;
    return task.whenComplete(() => _inflight.remove(url));
  }

  static Future<String> _download(String url, String? md5Expected) async {
    final dir = await _cacheDir();
    final name = cacheNameOf(url);
    final target = File('${dir.path}${Platform.pathSeparator}$name');
    if (target.existsSync() && target.lengthSync() > 0) {
      // 源地址带 `;md5;` 时校验已缓存文件：服务端内容更新/旧版本残留
      // （缺类或壳类改名）会表现为 DexClassLoader 找不到 *Amns，就地重下自愈
      if (md5Expected == null || _fileMd5(target) == md5Expected) {
        return target.path;
      }
      try {
        target.deleteSync();
      } catch (_) {}
    }
    T4Request.init();
    try {
      final res = await T4Request.dio.get<List<int>>(
        url,
        options: Options(responseType: ResponseType.bytes),
      );
      final bytes = res.data;
      if (bytes == null || bytes.isEmpty) {
        throw JarSpiderException('jar 下载失败（空响应）：$url');
      }
      // 部分 CDN 对失效地址返回 200 + HTML 错误页；若直接落盘当 jar 交给
      // DexClassLoader，轻则难读的解析错误、重则触发宿主加固逻辑异常退出。
      if (!looksLikeJarOrDex(bytes)) {
        throw JarSpiderException('jar 下载内容无效（非 jar/dex 文件）：$url');
      }
      // 状态机：校验下载内容（大小 + ZIP/dex 头 + 有 ;md5; 时的校验值），
      // 通过后先写 .tmp，回读复核落盘完整，最后才原子重命名为正式 jar。
      // 文件尚未落盘时不返回路径，调用方不会触发 createSpider/Init.init。
      if (md5Expected != null && md5.convert(bytes).toString() != md5Expected) {
        throw JarSpiderException('jar 下载内容校验失败（md5 不符）：$url');
      }
      try {
        target.deleteSync();
      } catch (_) {}
      final tmp = File('${target.path}.tmp');
      if (tmp.existsSync()) {
        try {
          tmp.deleteSync();
        } catch (_) {}
      }
      tmp.writeAsBytesSync(bytes, flush: true);
      final landed = tmp.readAsBytesSync();
      if (landed.length != bytes.length || !looksLikeJarOrDex(landed)) {
        try {
          tmp.deleteSync();
        } catch (_) {}
        throw JarSpiderException('jar 落盘校验失败（未完成写入）：$url');
      }
      tmp.renameSync(target.path);
      return target.path;
    } on DioException catch (e) {
      throw JarSpiderException('jar 下载失败：${e.message ?? e}');
    }
  }

  /// 判断下载内容是否为合法 jar（ZIP: `PK\x03\x04`）或裸 dex（`dex\n`）。
  static bool looksLikeJarOrDex(List<int> bytes) {
    if (bytes.length < 4) return false;
    if (bytes[0] == 0x50 &&
        bytes[1] == 0x4B &&
        bytes[2] == 0x03 &&
        bytes[3] == 0x04) {
      return true;
    }
    return bytes[0] == 0x64 &&
        bytes[1] == 0x65 &&
        bytes[2] == 0x78 &&
        bytes[3] == 0x0A;
  }

  /// 业务 jar 是否已完成「下载 → .tmp → 校验 → 原子重命名」并可交给
  /// DexClassLoader：存在、非空、且 ZIP/dex 头合法。只读判据，供状态与
  /// 契约测试复用（原生侧 JarReadiness.looksLoadable 用同一规则）。
  static bool isJarReady(String path) {
    try {
      final f = File(path);
      if (!f.existsSync() || f.lengthSync() <= 4) return false;
      final r = f.openSync();
      try {
        return looksLikeJarOrDex(r.readSync(4));
      } finally {
        r.closeSync();
      }
    } catch (_) {
      return false;
    }
  }

  /// 官方 v1.4.3 业务 jar 缓存文件名：`sha256(cleanSpiderUrl)[:32] + ".jar"`。
  /// 依据官方成功日志 `files/jar_cache/1ac19c560dafabf0773c0eb59557e442.jar`：
  /// `sha256("https://nos.netease.com/vcloud-statistic/nrtc/`
  /// `e9f0b09b-f21d-4da7-935d-5c23f864a50b.png")[:32]` 恰为该值。
  /// 哈希只取清理后的 URL（剥离 `;md5;<hash>` 校验段），保证同一 spider
  /// 无论是否带校验段都命中同一缓存。
  static String cacheNameOf(String raw) {
    final clean = cleanSpiderUrl(raw);
    return '${sha256.convert(utf8.encode(clean)).toString().substring(0, 32)}.jar';
  }

  /// 清理下载缓存（换源/卸载插件后调用；不影响插件本体）
  static Future<void> clearCache() async {
    final dir = await _cacheDir();
    try {
      dir.deleteSync(recursive: true);
    } catch (_) {}
  }

  /// 业务 jar 缓存目录：`<appSupport>/jar_cache`（官方 v1.4.3 的
  /// `files/jar_cache`）。走 `appSupportDirPath` 而非直调 path_provider：
  /// main 启动统一赋值，单测可注入临时目录。
  static Future<Directory> _cacheDir() async {
    final dir = Directory(
      '$appSupportDirPath${Platform.pathSeparator}$cacheDirName',
    );
    return dir..createSync(recursive: true);
  }

  /// 应用支持目录（诊断展示用）
  static Future<String> supportPath() async =>
      (await getApplicationSupportDirectory()).path;
}

/// jar 源执行异常（文案直接进 toast/错误卡）
class JarSpiderException implements Exception {
  final String message;

  /// 原生/协议错误码（BRIDGE_NOT_LOADED / NOT_INSTALLED / JAR_BRIDGE_ERR 等），
  /// 用于上层区分「插件未就绪」与「普通调用失败」
  final String? code;
  const JarSpiderException(this.message, {this.code});

  @override
  String toString() => message;
}