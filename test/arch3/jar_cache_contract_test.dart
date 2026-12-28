import 'dart:convert' show utf8;
import 'dart:io' show ContentType, Directory, File, HttpServer, Platform;

import 'package:crypto/crypto.dart' show md5, sha256;
import 'package:ds_player/models/t4/t4.dart';
import 'package:ds_player/services/jar_plugin/jar_store.dart';
import 'package:ds_player/utils/path_utils.dart' show appSupportDirPath;
import 'package:flutter_test/flutter_test.dart';

import '../helpers/test_env.dart';

/// 官方 v1.4.3 业务 jar 缓存链路契约。
///
/// 权威依据（本地反编译存档，测试本身不读外部路径）：
/// - 官方成功日志 official-all.txt:2651 / 2664 / 2673：
///   `files/jar_cache/1ac19c560dafabf0773c0eb59557e442.jar`、
///   `library_path=.../files/jar_cache/libs`、`loadJar ok path=...`
/// - `07-plugin-jar-1.2.0/jadx-sources/.../JarSpiderBridge.java:70`：
///   `new DexClassLoader(jarPath, optDir, new File(file.getParentFile(), "libs"), ...)`
///
/// 测试只锁死本工程内可复核的事实：命名规则、缓存目录、libs 推导、
/// 缓存命中行为，以及宿主侧不硬编码业务 jar 路径、不处理壳资源文件。
const _officialUrl = 'https://nos.netease.com/vcloud-statistic/nrtc/'
    'e9f0b09b-f21d-4da7-935d-5c23f864a50b.png';
const _officialMd5 = '3d645ecf0e8b21abf01c40f4f70d9df3';
const _officialHash = '1ac19c560dafabf0773c0eb59557e442';

String _src(String path) => File(path).readAsStringSync();

String get _sep => Platform.pathSeparator;

String get _cacheDirPath => '$appSupportDirPath$_sep${JarStore.cacheDirName}';

late HttpServer _server;
late String _base;
var _hits = 0;

void main() {
  setUpAll(() async {
    await initTestEnv();
    _server = await HttpServer.bind('127.0.0.1', 0);
    _server.listen((req) async {
      _hits++;
      req.response.headers.contentType =
          ContentType('application', 'octet-stream');
      req.response.write('PK\x03\x04fake-jar');
      await req.response.close();
    });
    _base = 'http://127.0.0.1:${_server.port}';
  });
  tearDownAll(() => _server.close());
  setUp(() => _hits = 0);

  group('官方命名规则：哈希只取清理后的 URL', () {
    test('黄金值：sha256(cleanSpiderUrl)[:32] = 1ac19c560dafabf0773c0eb59557e442',
        () {
      final clean = JarStore.cleanSpiderUrl('$_officialUrl;md5;$_officialMd5');
      expect(clean, _officialUrl);
      expect(
        sha256.convert(utf8.encode(clean)).toString().substring(0, 32),
        _officialHash,
      );
      expect(JarStore.cacheNameOf('$_officialUrl;md5;$_officialMd5'),
          '$_officialHash.jar');
    });

    test('带 ;md5; / .jar; 后缀与清理后 URL 命中同一缓存名', () {
      expect(JarStore.cacheNameOf('$_officialUrl;md5;$_officialMd5'),
          JarStore.cacheNameOf(_officialUrl));
      expect(JarStore.cacheNameOf('https://x/a.jar;MD5;abc'),
          JarStore.cacheNameOf('https://x/a.jar'));
      expect(JarStore.cacheNameOf('https://x/a.jar;foo=bar'),
          JarStore.cacheNameOf('https://x/a.jar'));
      // 校验值不参与文件名：同一 URL 换 md5 段仍命中同一缓存
      expect(JarStore.cacheNameOf('https://x/b.png;md5;abc'),
          JarStore.cacheNameOf('https://x/b.png;md5;def'));
    });

    test('文件名恒为 32 位小写 hex + .jar', () {
      final name = JarStore.cacheNameOf('https://x/b.png;md5;abc');
      expect(name.length, 36);
      expect(RegExp(r'^[0-9a-f]{32}\.jar$').hasMatch(name), isTrue);
    });
  });

  group('缓存路径：files/jar_cache/<32位hash>.jar', () {
    test('目录常量为 jar_cache，路径落在 appSupport 下', () {
      expect(JarStore.cacheDirName, 'jar_cache');
      final jarPath =
          '$_cacheDirPath$_sep${JarStore.cacheNameOf(_officialUrl)}';
      expect(jarPath,
          endsWith('$_sep${JarStore.cacheDirName}$_sep$_officialHash.jar'));
      expect(File(jarPath).parent.path,
          endsWith('$_sep${JarStore.cacheDirName}'));
    });

    test('libs = jar 父目录/libs，与官方 library_path 一致', () {
      final jarPath = '$_cacheDirPath$_sep$_officialHash.jar';
      final libs = '${File(jarPath).parent.path}${_sep}libs';
      expect(libs,
          endsWith('$_sep${JarStore.cacheDirName}${_sep}libs'));
      expect(libs, isNot(contains('plugins')));
      expect(libs, isNot(contains('jars')));
    });
  });

  group('缓存命中行为：命中不重复下载，未命中才下载一次', () {
    test('预置缓存 + 带 ;md5; 校验值时零网络请求', () async {
      const body = 'PK\x03\x04fake-jar';
      final url = '$_base/spider.png';
      final spider = '$url;md5;${md5.convert(utf8.encode(body))}';
      final site = T4Site(
        key: 'MyConfig',
        name: '配置',
        api: 'csp_AAConfigAmns',
        sourceType: 'jar',
        spider: spider,
      );
      final dir = Directory(_cacheDirPath)..createSync(recursive: true);
      final cached = File('${dir.path}$_sep${JarStore.cacheNameOf(url)}')
        ..writeAsBytesSync(utf8.encode(body), flush: true);

      final p = await JarStore.ensureJarPath(site);
      expect(p, cached.path);
      expect(_hits, 0, reason: '缓存命中不应发起下载');
      expect(cached.readAsBytesSync(), utf8.encode(body));
    });

    test('缓存未命中时下载一次、原子写且无 .tmp 残留', () async {
      final url = '$_base/fresh.png';
      final site = T4Site(
        key: 'MyConfig',
        name: '配置',
        api: 'csp_AAConfigAmns',
        sourceType: 'jar',
        spider: url,
      );
      final dir = Directory(_cacheDirPath)..createSync(recursive: true);
      final target = File('${dir.path}$_sep${JarStore.cacheNameOf(url)}');
      if (target.existsSync()) target.deleteSync();
      if (File('${target.path}.tmp').existsSync()) {
        File('${target.path}.tmp').deleteSync();
      }

      final p = await JarStore.ensureJarPath(site);
      expect(p, target.path);
      expect(_hits, 1);
      expect(target.existsSync(), isTrue);
      expect(JarStore.looksLikeJarOrDex(target.readAsBytesSync()), isTrue);
      expect(File('${target.path}.tmp').existsSync(), isFalse);
      // 第二次命中缓存，不再请求
      final p2 = await JarStore.ensureJarPath(site);
      expect(p2, target.path);
      expect(_hits, 1);
    });
  });

  group('源码契约：桥 libs 推导 / 宿主不处理壳资源文件', () {
    test('jar_store 用 sha256[:32] 与 jar_cache，无 sha1/jars 旧方案', () {
      final s = _src('lib/services/jar_plugin/jar_store.dart');
      expect(s, contains('static const cacheDirName = \'jar_cache\';'));
      expect(s, contains('sha256.convert(utf8.encode(clean))'));
      expect(s, contains('substring(0, 32)'));
      expect(s, contains('static String cacheNameOf(String raw)'));
      expect(s, contains('final clean = cleanSpiderUrl(raw);'));
      expect(s, isNot(contains('sha1')));
      expect(s, isNot(contains('_jarsDirName')));
      expect(s, isNot(contains('plugins/jar/jars')));
    });

    test('宿主 libPath 只服务插件 dex，且无壳资源文件操作', () {
      final h = _src(
        'android/app/src/main/kotlin/com/dsplayer/ds_player/jar_spider/'
        'JarSpiderHost.kt',
      );
      expect(h, contains('libPath = File(dir, "libs").absolutePath'));
      expect(h,
          contains('DexClassLoader(dexPath, optDir, libPath, parentLoader)'));
      for (final x in [
        'woshinidie',
        'jar_cache/libs',
        'jars/libs',
        'renameTo',
        'deleteRecursively',
      ]) {
        expect(h, isNot(contains(x)), reason: '宿主不应含 $x');
      }
    });
  });
}
