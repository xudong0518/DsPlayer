import 'dart:convert' show utf8;
import 'dart:io' show Directory, File, Platform;

import 'package:ds_player/services/jar_plugin/jar_store.dart';
import 'package:ds_player/utils/path_utils.dart' show appSupportDirPath;
import 'package:flutter_test/flutter_test.dart';

import '../helpers/test_env.dart';

/// 首次启动初始化竞态与 Flutter `Invalid argument(s): string is not
/// well-formed UTF-16` 异常的防回归契约。
///
/// 权威依据（官方 v1.4.3 反编译存档，测试本身不读外部路径）：
/// - `07-plugin-jar-1.2.0/.../JarSpiderBridge.java`：createSpider 在
///   loaders 未命中时自调 loadJar → invokeJarInit 反射 Init.init(Context) →
///   loadClass + invokeInit；失败由 failOf 返回 errorKind/error/stack 原样字符串。
/// - `08-config-aowu/.../Init.java` 与 `merge/.../l1l1I1l1l1l1Il1Il1.java`：
///   壳在 `<filesDir>/aowu` 下先写 `<name>.jar.tmp`、校验 md5、删旧、
///   renameTo 成正式 jar；资源未落盘时 AowuShinidie.init 命中 null Spider。
///
/// 本测试只读本仓源码 + 临时目录行为，不依赖外部反编译存档路径。
String _src(String path) => File(path).readAsStringSync();

const _host =
    'android/app/src/main/kotlin/com/dsplayer/ds_player/jar_spider/JarSpiderHost.kt';
const _safety =
    'android/app/src/main/kotlin/com/dsplayer/ds_player/jar_spider/JarChannelSafety.kt';
const _client = 'lib/services/jar_plugin/jar_spider_client.dart';
const _store = 'lib/services/jar_plugin/jar_store.dart';

void main() {
  setUpAll(initTestEnv);

  group('原生状态机只读判据（不得用于拦截 createSpider/call）', () {
    test('状态机文件存在，三态由文件系统只读推导', () {
      final s = _src(_safety);
      expect(File(_safety).existsSync(), isTrue);
      expect(s, contains('enum class State { JAR_MISSING, PREPARING, READY }'));
      expect(s, contains('fun stateOf(ctx: Context, jarPath: String): State'));
      expect(s, contains('if (!looksLoadable(File(jarPath))) return State.JAR_MISSING'));
      expect(s, contains('if (!shell.isDirectory) return State.READY'));
      expect(s, contains('if (names.any { it.endsWith(".tmp") }) return State.PREPARING'));
      expect(s, contains('if (names.none { it.endsWith(".jar") }) return State.PREPARING'));
      // 纯只读：无创建/删除/重命名/写入
      for (final bad in ['mkdirs(', 'renameTo(', '.delete()', 'deleteRecursively']) {
        expect(s, isNot(contains(bad)), reason: '状态机不应写文件：$bad');
      }
    });

    test('looksLoadable 校验已落盘、大小与 ZIP/dex 头', () {
      final s = _src(_safety);
      expect(s, contains('fun looksLoadable(f: File): Boolean'));
      expect(s, contains('if (!f.isFile || f.length() <= 4) return false'));
      expect(s, contains('val h = ByteArray(4)'));
      expect(s, contains('0x50.toByte() && h[1] == 0x4B.toByte()'));
      expect(s, contains('0x64.toByte() && h[1] == 0x65.toByte()'));
    });

    test('notReady 返回可识别 JAR_NOT_READY（code/message + 既有错误字段）', () {
      final s = _src(_safety);
      expect(s, contains('fun notReady(): Map<String, Any?> = mapOf('));
      expect(s, contains('"ok" to false'));
      expect(s, contains('"code" to "JAR_NOT_READY"'));
      expect(s, contains('"message" to "jar 正在准备，请稍后重试"'));
      expect(s, contains('"errorKind" to "JAR_NOT_READY"'));
      expect(s, contains('"error" to "jar 正在准备，请稍后重试"'));
    });

    test('宿主把五个桥分支全程串行化，但不拦截官方链路', () {
      final h = _src(_host);
      expect('JarReadiness.withInitLock(jarPath) {'.allMatches(h).length, 5);
      expect(h, contains('bridge?.createSpider('));
      expect(h, contains('bridge?.call('));
      expect(h, contains('bridge?.proxy('));
      expect(h, contains('bridge?.loadJar(jarPath)'));
      expect(h, contains('bridge?.destroyJar(jarPath)'));
      // 永久 RESOURCE_PENDING 死锁根因：宿主凭文件系统状态前置拦截，
      // 反而拦住了「壳资源下载」的唯一触发点 createSpider → loadJar → Init.init。
      for (final bad in [
        'guardReady(',
        'beforeDispatch(',
        'JarReadiness.stateOf(',
        'JarReadiness.shouldGuide(',
        'JarReadiness.resourcePending()',
        'JarReadiness.notReady()',
        'JarReadiness.markPending(jarPath)',
        'return@withInitLock',
      ]) {
        expect(h, isNot(contains(bad)), reason: '宿主不应拦截/重建官方链路：$bad');
      }
    });

    test('宿主不硬编码壳资源文件，不主动 destroyJar+loadJar 重建桥', () {
      final h = _src(_host);
      expect(h, contains('不得恢复主动重初始化引导'));
      expect(h, contains('.awenso'));
      for (final bad in [
        'woshinidie',
        'renameTo',
        'jar_cache/libs',
        'jars/libs',
        'getDir(',
      ]) {
        expect(h, isNot(contains(bad)), reason: '宿主不应含 $bad');
      }
    });
  });

  group('原生统一返回出口的 UTF-16 清洗', () {
    test('result.success 走 sanitizeForChannel(handle(...))', () {
      final h = _src(_host);
      expect(h, contains('val out = sanitizeForChannel(handle(activity, call))'));
      expect(h, contains('mainHandler.post { result.success(out) }'));
    });

    test('异常 message 与 error code 都走 cleanUtf16', () {
      final h = _src(_host);
      expect(h, contains('cleanUtf16("JAR_BRIDGE_ERR")'));
      expect(h, contains(r'cleanUtf16("${t.javaClass.simpleName}: ${t.message ?: ""}")'));
    });

    test('cleanUtf16 丢弃孤立高/低代理、保留合法代理对，递归 Map/List', () {
      final s = _src(_safety);
      expect(s, contains('internal fun sanitizeForChannel(value: Any?): Any?'));
      expect(s, contains('is String -> cleanUtf16(value)'));
      expect(s, contains('is Map<*, *> ->'));
      expect(s, contains('is Iterable<*> -> value.map { sanitizeForChannel(it) }'));
      expect(s, contains('is Array<*> -> value.map { sanitizeForChannel(it) }'));
      expect(s, contains('internal fun cleanUtf16(s: String): String'));
      expect(s, contains('c.isHighSurrogate()'));
      expect(s, contains('c.isLowSurrogate()'));
      expect(s, contains('val orphanHigh = c.isHighSurrogate()'));
      expect(s, contains('val orphanLow = c.isLowSurrogate()'));
      // 合法 high+low 成对 append，孤立代理不 append
      expect(s, contains('sb.append(c).append(s[i + 1])'));
    });
  });

  group('Dart 侧识别 JAR_NOT_READY 后有限重试', () {
    test('识别 code/message，有限次数且带延迟，不无限轮询', () {
      final s = _src(_client);
      expect(s, contains("code == 'JAR_NOT_READY'"));
      expect(s, contains('static const _notReadyMaxAttempts = 4;'));
      expect(s, contains('static const _notReadyDelay = Duration(milliseconds: 800);'));
      expect(s, contains('notReadyAttempts < _notReadyMaxAttempts'));
      expect(s, contains('await Future<void>.delayed(_notReadyDelay);'));
      expect(s, contains("final code = map['code']?.toString() ?? kind;"));
    });

    test('耗尽后抛「引擎加载中」可识别异常，不把失败结果当数据渲染', () {
      final s = _src(_client);
      expect(s, contains("'引擎加载中（jar 未就绪），请稍后重试'"));
      expect(s, contains("code: 'JAR_NOT_READY'"));
      expect(s, contains('if (map[\'ok\'] != true)'));
      expect(s, contains('return map[\'data\'];'));
      expect(s, contains('throw JarSpiderException(msg, code: kind.isEmpty ? null : kind);'));
    });

    test('成功路径不变：_ensure 仍缓存 jarPath 并置 _prepared', () {
      final s = _src(_client);
      expect(s, contains("_callRaw('createSpider', {"));
      expect(s, contains('_jarPath = jarPath;'));
      expect(s, contains('_prepared = true;'));
      expect(s, isNot(contains("_callRaw('loadJar'")));
    });
  });

  group('JarStore 下载 → 校验 → .tmp → 原子重命名状态机', () {
    test('下载内容 md5 校验、.tmp 清理、回读大小与头、最后 rename', () {
      final s = _src(_store);
      expect(s, contains('md5.convert(bytes).toString() != md5Expected'));
      expect(s, contains(r"final tmp = File('${target.path}.tmp');"));
      expect(s, contains('tmp.writeAsBytesSync(bytes, flush: true);'));
      expect(s, contains('landed.length != bytes.length || !looksLikeJarOrDex(landed)'));
      expect(s, contains('tmp.renameSync(target.path);'));
      expect(s, contains('renameSync(target.path)'));
    });

    test('isJarReady 行为：不存在 / 半包 / 合法 jar', () {
      final dir = Directory(
        '$appSupportDirPath${Platform.pathSeparator}jar_ready_probe',
      )..createSync(recursive: true);
      final f = File('${dir.path}${Platform.pathSeparator}x.jar');
      if (f.existsSync()) f.deleteSync();
      expect(JarStore.isJarReady(f.path), isFalse, reason: '文件不存在');
      f.writeAsBytesSync(const [0x50, 0x4B], flush: true);
      expect(JarStore.isJarReady(f.path), isFalse, reason: '半包（长度不足）');
      f.writeAsBytesSync(const [0x50, 0x4B, 0x03, 0x04, 0x01], flush: true);
      expect(JarStore.isJarReady(f.path), isTrue, reason: 'ZIP 头且长度合法');
      f.writeAsBytesSync(const [0x64, 0x65, 0x78, 0x0A, 0x01], flush: true);
      expect(JarStore.isJarReady(f.path), isTrue, reason: '裸 dex 头');
      f.writeAsBytesSync(utf8.encode('not-a-jar'), flush: true);
      expect(JarStore.isJarReady(f.path), isFalse, reason: '头非法');
    });
  });

  // ============================================================
  // 本轮：woshinidie 资源就绪 / AowuShinidie 缓存恢复（日志 19:49:58~19:50:30）
  //
  // 权威依据（官方 v1.4.3 反编译存档）：
  // - Init.java：Init.init 只把 aowunnn.amns 流交给 native getLoader，得到
  //   cache/awdatabase.db 的 DexClassLoader 即返回，不等 woshinidie 资源；
  // - AowuShinidie.java：final Spider 字段在构造时 Init.getSpider(...) 取值，
  //   资源未就绪时恒 null，invokeInit 调 spider.init 即 NullPointerException；
  // - merge/.../l1l1I1l1l1l1Il1Il1.java：单线程池 + submit(Callable).get(30s)
  //   内写 <name>.jar.tmp → md5 校验 → renameTo 正式 jar，异常被吞成 null；
  // - JarSpiderBridge.java：destroyJar 清 loaders/spiders/proxyMethods，
  //   loadJar 幂等且内部 invokeJarInit 反射 Init.init。
  // ============================================================
  group('壳资源就绪判据（存在性 / 大小 / ZIP 完整性）', () {
    test('stateOf 在正式 jar 名之外增加 ZIP 完整性校验', () {
      final s = _src(_safety);
      expect(s, contains('if (!shellResourceReady(ctx)) return State.PREPARING'));
      expect(s, contains('fun shellResourceReady(ctx: Context): Boolean'));
      expect(s, contains('fun zipIntact(f: File): Boolean'));
      expect(s, contains('private const val ZIP_MIN_SIZE = 1024L'));
      expect(s, contains('if (names.any { it.endsWith(".tmp") }) return false'));
      expect(s, contains('ZipFile(f).use { zf ->'));
      expect(s, contains('if (!looksLoadable(f)) return false'));
      expect(s, contains('entries.nextElement().isDirectory'));
    });

    test('优先校验壳动态资源 jar，缺失则不误判为就绪', () {
      final s = _src(_safety);
      expect(s, contains('private const val SHELL_JAR = "woshinidie.jar"'));
      expect(s, contains('val main = File(shell, SHELL_JAR)'));
      expect(s, contains('if (main.exists()) return zipIntact(main)'));
      expect(s, contains('return jars.any { zipIntact(File(shell, it)) }'));
    });
  });

  group('资源状态机返回码与失败缓存恢复', () {
    test('RESOURCE_PENDING / INIT_FAILED 均为可识别可重试结果', () {
      final s = _src(_safety);
      expect(s, contains('fun resourcePending(): Map<String, Any?> = mapOf('));
      expect(s, contains('"code" to "RESOURCE_PENDING"'));
      expect(s, contains('"message" to "引擎资源准备中，请稍后重试"'));
      expect(s, contains('fun initFailed(): Map<String, Any?> = mapOf('));
      expect(s, contains('"code" to "INIT_FAILED"'));
      expect(s, contains('"message" to "引擎初始化失败，正在重试"'));
    });

    test('checkCreateSpiderResult 识别 null Spider / 资源缺失并登记 pending', () {
      final s = _src(_safety);
      expect(s, contains('fun checkCreateSpiderResult(jarPath: String, out: Map<String, Any?>): Map<String, Any?>'));
      expect(s, contains('kind == "NullPointerException"'));
      expect(s, contains('kind == "FileNotFoundException"'));
      expect(s, contains('err.contains("Spider.init")'));
      expect(s, contains('err.contains("null object reference")'));
      expect(s, contains('stack.contains("AowuShinidie")'));
      expect(s, contains('markPending(jarPath)'));
      expect(s, contains('return initFailed()'));
      expect(s, contains('if (!initFailure) return out'));
    });

    test('shouldGuide 记账仍保留，但宿主不得消费它重建桥', () {
      final s = _src(_safety);
      expect(s, contains('fun shouldGuide(jarPath: String): Boolean = pending.remove(jarPath) && guided.add(jarPath)'));
      expect(s, contains('fun markPending(jarPath: String)'));
      expect(s, contains('fun markReady(jarPath: String)'));
      final h = _src(_host);
      expect(h, isNot(contains('JarReadiness.shouldGuide(')));
    });
  });

  group('同一 jar 初始化串行锁', () {
    test('withInitLock 用可重入 synchronized 包住全部桥调用', () {
      final s = _src(_safety);
      expect(s, contains('inline fun <T> withInitLock(jarPath: String, block: () -> T): T'));
      expect(s, contains('synchronized(lockFor(jarPath), block)'));
      expect(s, contains('private val locks = ConcurrentHashMap<String, Any>()'));
      final h = _src(_host);
      expect('JarReadiness.withInitLock(jarPath) {'.allMatches(h).length, 5);
    });
  });

  group('宿主：失败只由桥结果 + Dart 重试自愈（不得主动重初始化）', () {
    test('createSpider 结果走 checkCreateSpiderResult，宿主不重建桥', () {
      final h = _src(_host);
      expect(h, contains('JarReadiness.checkCreateSpiderResult(jarPath, it)'));
      expect(h, contains('不得恢复主动重初始化引导'));
      // 第二个 DexClassLoader 会与既有壳实例争用 cache 随机名临时 so
      expect(h, contains('.awenso'));
      expect(h, isNot(contains('JarReadiness.shouldGuide(')));
      expect(h, isNot(contains('JarReadiness.stateOf(')));
      expect(h, isNot(contains('JarReadiness.resourcePending()')));
    });

    test('防回归：注释锁定官方 Init.init/loadJar/createSpider 触发时序', () {
      final h = _src(_host);
      expect(h, contains('jar Init.init ok'));
      expect(h, contains('loadJar'));
      expect(h, contains('createSpider ok'));
      expect(h, contains('永久 RESOURCE_PENDING 死锁'));
    });

    test('宿主仍无壳资源文件操作 / CCL / 旧架构符号', () {
      final h = _src(_host);
      for (final bad in [
        'woshinidie',
        'renameTo(',
        '.delete()',
        'getDir(',
        'setContextClassLoader',
        'newSingleThreadExecutor',
        'JarGuard',
      ]) {
        expect(h, isNot(contains(bad)), reason: '宿主不应含 $bad');
      }
    });
  });

  group('Dart 侧 RESOURCE_PENDING / INIT_FAILED 有限重试', () {
    test('三个可重试码统一走有限次带延迟重试，不无限轮询', () {
      final s = _src(_client);
      expect(s, contains('static const _retryableCodes = <String>{'));
      for (final code in ["'JAR_NOT_READY'", "'RESOURCE_PENDING'", "'INIT_FAILED'"]) {
        expect(s, contains(code));
      }
      expect(s, contains("code == 'JAR_NOT_READY' || _retryableCodes.contains(code)"));
      expect(s, contains('notReadyAttempts < _notReadyMaxAttempts'));
      expect(s, contains('await Future<void>.delayed(_notReadyDelay);'));
    });

    test('资源码耗尽后显示「引擎资源准备中」并保留可重试 code', () {
      final s = _src(_client);
      expect(s, contains("'引擎资源准备中（未就绪），请稍后重试'"));
      expect(s, contains('code: code,'));
      // 文案含「未就绪」→ 基座 isBootTransient 触发冷启动自愈退避
      expect(s, contains('未就绪'));
    });

    test('成功路径与既有错误映射不回退', () {
      final s = _src(_client);
      expect(s, contains("if (map['ok'] != true)"));
      expect(s, contains("return map['data'];"));
      expect(s, contains('throw JarSpiderException(msg, code: kind.isEmpty ? null : kind);'));
      expect(s, contains("_callRaw('createSpider', {"));
      expect(s, contains('_prepared = true;'));
    });
  });
}
