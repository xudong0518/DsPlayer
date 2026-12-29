import 'dart:io';

import 'package:ds_player/models/t4/t4.dart';
import 'package:ds_player/services/site/site_checker.dart' show isEngineBucket;
import 'package:flutter_test/flutter_test.dart';

/// 配置导入 → 站点构建 → spider 下载释放 → JarSpider 初始化（A/B/C/D）
/// 四条链路与官方 v1.4.3 的对齐契约。
///
/// v1.4.3 侧权威依据：`E:/trae/对方APP/decompiled/09-comparison/callchain-align-diff.md`，
/// 其中【权威】项来自反编译源码 `01-java-sources/.../JarSpiderHost.java`、
/// `01-java-sources/.../IJarSpiderBridge.java`、
/// `07-plugin-jar-1.2.0/jadx-sources/.../JarSpiderBridge.java`；
/// 【佐证】项来自 `06-dart-aot/libapp.so` 字符串池（AOT 无 Dart 源码，
/// 只证明能力存在，不据字符串复原实现）。本测试只锁死可复核的调用链事实，
/// 不依赖外部反编译存档路径。
String _src(String path) => File(path).readAsStringSync();

const _client = 'lib/services/jar_plugin/jar_spider_client.dart';
const _store = 'lib/services/jar_plugin/jar_store.dart';
const _siteService = 'lib/services/site/site_service.dart';
const _siteChecker = 'lib/services/site/site_checker.dart';
const _vod = 'lib/pages/vod/vod_controller.dart';
const _http = 'lib/http/init.dart';
const _t4 = 'lib/models/t4/t4.dart';
const _host =
    'android/app/src/main/kotlin/com/dsplayer/ds_player/jar_spider/JarSpiderHost.kt';

void main() {
  group('A 配置导入：下载 / 编码 / 字段解析', () {
    test('HTTP 链：dio + 3xx 跟随 + gzip/br + utf8 容错，无 URL 二次解码', () {
      final h = _src(_http);
      expect(h, contains("'user-agent': 'DsPlayer/0.1'"));
      expect(h, contains("'accept-encoding': 'br,gzip'"));
      expect(h, contains('autoUncompress = false'));
      expect(h, contains('status >= 200 && status < 400'));
      expect(h, contains('responseDecoder: _decodeBody'));
      expect(h, contains('allowMalformed: true'));
      expect(h, contains('_readLocalIfFileUrl'));
      expect(h, isNot(contains('Uri.decodeFull')));
      expect(h, isNot(contains('Uri.decodeComponent')));
      final r = _src('lib/http/retry_interceptor.dart');
      expect(r, contains("'location'"));
      expect(r, contains('RedirectRecord'));
    });

    test('configMapOf → _parseConfigMap：顶层 spider 原样存 site.spider', () {
      final s = _src(_siteService);
      expect(s, contains("json['sites'] is! List"));
      expect(s, contains("final spiderRaw = json['spider']?.toString().trim() ?? ''"));
      expect(s, contains('normalizeRelativeUrl(spiderRaw, [configUrl])'));
      expect(s, contains('..spider = jarUrl'));
      expect(s, contains('static Map<String, dynamic>? configMapOf(dynamic data)'));
      expect(s, contains('JsonUtils.parse(data)'));
      // 解析期不建 Spider
      expect(s, isNot(contains("invokeMethod('loadJar'")));
      expect(s, isNot(contains("invokeMethod('createSpider'")));
    });

    test('jar 源判定与 api/ext 归一：csp_ 哨兵不走 URL resolve', () {
      final s = _src(_siteService);
      expect(s, contains("api.trim().startsWith('csp_')"));
      expect(s, contains('normalizeJarApi(site.api)'));
      expect(s, contains('static String normalizeJarApi(String raw)'));
      expect(s, contains("rawExt.startsWith('./') || rawExt.startsWith('../')"));
      expect(s, contains("sourceType = 'jar'"));
      final t = _src(_t4);
      // UTF-16 消毒口径：Map 走 JsonUtils.encode（内含消毒），字符串走 _clean
      expect(t, contains('ext: ext is Map ? JsonUtils.encode(ext) : _clean(ext),'));
      expect(t, contains("bool get isJar => sourceType == 'jar';"));
      expect(t, contains("'api': api"));
      expect(t, contains("'ext': ext"));
      expect(t, contains("if (spider.isNotEmpty) 'spider': spider"));
      expect(t, isNot(contains('Uri.decodeFull')));
    });
  });

  group('B 站点列表构建：惰性初始化 / 串行桶', () {
    test('_rebuildSites 只重建列表，不初始化 Spider', () {
      final s = _src(_siteService);
      expect(s, contains('void _rebuildSites()'));
      expect(s, contains('sites.value = merged'));
      expect(s, isNot(contains('createSpider(')));
      expect(s, isNot(contains('loadJar(')));
      expect(s, isNot(contains('client.home()')));
    });

    test('点播刷新只对当前源 home()；refreshActiveWithLocal 不初始化 jar', () {
      final v = _src(_vod);
      expect(v, contains('final res = await client.home();'));
      expect(v, contains('if (seq != _siteSeq) return;'));
      final s = _src(_siteService);
      expect(s, contains('Future<int> refreshActiveWithLocal()'));
      expect(s, contains('syncPyLocalSources(force: true)'));
      expect(s, isNot(contains('createSpider(')));
    });

    test('jar 源归引擎串行桶（不再落 HTTP 并发窗口）', () {
      final s = _src(_siteChecker);
      expect(s, contains('s.isPy || s.isQjs || s.isDrpy3 || s.isJar'));
      expect(s, contains('final jarSites = [for (final s in engineSites) if (s.isJar) s];'));
      expect(s, contains('engineLoop(jarSites)'));
      // engineLoop 默认 parallel=1 → jar 源串行，不并发 createSpider
      expect(s, contains('Future<void> engineLoop(List<T4Site> sites, {int parallel = 1})'));
    });

    test('isEngineBucket 行为：jar=true / t4=false', () {
      expect(
        isEngineBucket(T4Site(key: 'k', name: 'n', api: 'csp_X', sourceType: 'jar')),
        isTrue,
      );
      expect(
        isEngineBucket(T4Site(key: 'k', name: 'n', api: 'https://a/b.php')),
        isFalse,
      );
      expect(
        isEngineBucket(T4Site(key: 'k', name: 'n', api: 'x', sourceType: 'cms0')),
        isFalse,
      );
    });
  });

  group('C spider 下载与释放：缓存 / md5 / 原子写 / 无解密拆分', () {
    test('cleanSpiderUrl / expectedMd5 / 原子 rename / 并发去重', () {
      final s = _src(_store);
      expect(s, contains("';md5;'"));
      expect(s, contains("'.jar;'"));
      expect(s, contains("caseSensitive: false"));
      expect(s, contains(';md5;'));
      expect(s, contains('final Map<String, Future<String>> _inflight = {};'));
      expect(s, contains('.tmp'));
      expect(s, contains('writeAsBytesSync(bytes, flush: true)'));
      expect(s, contains('renameSync(target.path)'));
      expect(s, contains('looksLikeJarOrDex(bytes)'));
      expect(s, contains('static const cacheDirName = \'jar_cache\';'));
      expect(s, contains('static String cacheNameOf(String raw)'));
      expect(s, contains('sha256.convert(utf8.encode(clean))'));
      expect(s, isNot(contains('sha1')));
      expect(s, contains('_fileMd5(target) == md5Expected'));
      expect(s, contains('ResponseType.bytes'));
    });

    test('Dart 侧不做解密/拆分/权限设置（解密在 jar 内部 Init/NativeAmns）', () {
      final s = _src(_store);
      for (final x in [
        'AES',
        'Cipher',
        'decrypt',
        'chmod',
        'Process.run',
        'writeAsStringSync',
        'classes.dex',
        '.so',
      ]) {
        expect(s, isNot(contains(x)), reason: 'jar_store 不应含 $x');
      }
    });
  });

  group('D JarSpider 初始化：v1.4.3 桥契约 / 参数 / 异常转换', () {
    test('_ensure 不再显式 loadJar，只发 createSpider（桥内部自动 loadJar）', () {
      final s = _src(_client);
      expect(s, isNot(contains("_callRaw('loadJar'")),
          reason: 'v1.4.3 JarSpiderBridge.createSpider 在 loaders 未命中时自动 loadJar');
      expect(s, contains("_callRaw('createSpider', {"));
      expect(s, contains("'jarPath': jarPath"));
      expect(s, contains("'siteKey': site.key"));
      expect(s, contains("'api': site.api"));
      expect(s, contains("'ext': site.ext"));
      expect(s, contains('_jarPath = jarPath;'));
      expect(s, contains('_prepared = true;'));
    });

    test('_callRaw 不再每次 ensureJarPath，复用 _ensure 缓存的 jarPath', () {
      final s = _src(_client);
      expect(s, isNot(contains('_jarPath ?? await JarStore.ensureJarPath(site)')));
      expect(s, contains('final jarPath = _jarPath;'));
      expect(s, contains('JAR 引擎尚未准备就绪（缺少 jarPath）'));
      // ensureJarPath 只在 _ensure 出现一次
      expect('ensureJarPath(site)'.allMatches(s).length, 1);
    });

    test('call 参数 key 与 v1.4.3 handle 读取一致', () {
      final s = _src(_client);
      expect(s, contains("_callRaw('call', {"));
      expect(s, contains("'method': method"));
      expect(s, contains("'args': [for (final a in args) sanitizeLoneSurrogates(a)],"));
      expect(s, contains("'siteKey': site.key"));
      for (final x in [
        "'api': site.api",
        "'spider': site.spider",
        "'value': value",
        "'params': site",
      ]) {
        // createSpider 的 'api': site.api 是合法 key，单独排除
        if (x == "'api': site.api") continue;
        expect(s, isNot(contains(x)), reason: 'call 请求不应携带 $x');
      }
      expect(s, contains("MethodChannel('com.dsplayer/jar_spider')"));
    });

    test('宿主 Kotlin 的 createSpider 参数顺序与桥接口一致', () {
      final h = _src(_host);
      // createSpider 分支为块结构（AowuTrace 临时诊断在该分支前打印状态），
      // 桥调用包在 withInitLock 内（同一 jarPath 的桥操作全程串行）
      expect(h, contains('"createSpider" -> {'));
      expect(h, contains('bridge?.createSpider('));
      expect(h, contains('JarReadiness.withInitLock(jarPath) {'));
      expect(h, contains('call.argument<String>("jarPath") ?: ""'));
      expect(h, contains('call.argument<String>("siteKey") ?: ""'));
      expect(h, contains('call.argument<String>("api") ?: ""'));
      expect(h, contains('call.argument<String>("ext") ?: ""'));
      expect(h, contains('File(activity.codeCacheDir, "jar_plugin")'));
      expect(h, contains('inst.init(activity.applicationContext, optDir)'));
    });

    test('异常被转换为站点错误，不吞不裸抛平台异常', () {
      final s = _src(_client);
      expect(s, contains("if (map['ok'] != true)"));
      expect(s, contains('throw JarSpiderException(msg, code: kind.isEmpty ? null : kind);'));
      expect(s, contains('on PlatformException catch (e)'));
      expect(s, contains('on TimeoutException'));
      expect(s, contains('on MissingPluginException'));
      expect(s, contains("'JAR_BRIDGE_ERR'"));
      expect(s, contains('static Object? _decodeResponse(Object resp)'));
      expect(s, contains("code: 'JAR_BAD_RESPONSE'"));
    });
  });

  group('本轮改动防回归', () {
    test('三处调用链收敛同时成立', () {
      final c = _src(_client);
      final s = _src(_siteChecker);
      expect(c, isNot(contains("_callRaw('loadJar'")));
      expect(c, contains('final jarPath = _jarPath;'));
      expect(s, contains('engineLoop(jarSites)'));
      // 未复活旧方案
      for (final x in [
        'JarGuard',
        'PROTECTED_JAR_SIGNATURE',
        'jar_engine_guard',
        'direct_mode',
        'IJarEngine',
        'NOT_INSTALLED',
        '_probeLocalServicePaths',
      ]) {
        expect(c, isNot(contains(x)), reason: 'Dart 客户端残留旧方案 $x');
      }
    });
  });
}
