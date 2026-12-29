import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 官方 v1.4.3（`E:/trae/对方APP/decompiled/01-java-sources/com/dsplayer/
/// ds_player/jar_spider/JarSpiderHost.java`）与本项目 jar 引擎宿主的逐项对齐契约。
///
/// v1.4.3 侧事实：
/// - `register(activity, messenger)`：MethodChannel("com.dsplayer/jar_spider")
///   存入 static channel；handler 丢 `Executors.newCachedThreadPool()`，
///   `handle` 在后台线程执行、结果经 `mainHandler.post` 回主线程。
/// - `ensureBridge(activity, dir, apk)`：`activity.codeCacheDir/jar_plugin`
///   作 optDir 与 init 第二参数；非 apk 形态按段号数值排序 `classes*.dex`、
///   绝对路径用 `:` 拼接、libPath=`<dir>/libs`；apk 形态过插件签名信任后取
///   sourceDir / nativeLibraryDir；DexClassLoader 加载
///   `com.dsplayer.plugin.jar.JarSpiderBridge` 并
///   `init(activity.getApplicationContext(), optDir)`。
/// - handle 只分派 load / call / proxy / loadJar / release / destroyJar /
///   createSpider；桥未加载统一 `failNotLoaded()`；未知方法返回 null；
///   异常统一 `result.error("JAR_BRIDGE_ERR", SimpleName: message, null)`。
String _src(String path) => File(path).readAsStringSync();

const _hostPath =
    'android/app/src/main/kotlin/com/dsplayer/ds_player/jar_spider/JarSpiderHost.kt';
const _bridgePath =
    'android/app/src/main/kotlin/com/dsplayer/ds_player/jar_spider/IJarSpiderBridge.kt';

void main() {
  group('JarSpiderHost 逐分派对齐 v1.4.3', () {
    final host = _src(_hostPath);
    final bridge = _src(_bridgePath);

    test('IJarSpiderBridge 六方法契约与 v1.4.3 一致', () {
      expect(bridge, contains('fun init(context: Context, optDir: String)'));
      expect(bridge, contains('fun loadJar(jarPath: String): Map<String, Any?>'));
      expect(bridge, contains('fun createSpider('));
      expect(bridge, contains('fun call('));
      expect(bridge, contains('fun destroyJar(jarPath: String)'));
      expect(bridge, contains('fun proxy('));
      for (final m in [
        'openWebView',
        'openLogin',
        'showDialog',
        'pushPage',
        'openUrl',
      ]) {
        expect(bridge, isNot(contains(m)));
      }
    });

    test('register：通道名/静态 channel/后台线程池/主线程回 result', () {
      expect(host, contains('private const val CHANNEL = "com.dsplayer/jar_spider"'));
      expect(host, contains('fun register(activity: Activity, messenger: BinaryMessenger)'));
      expect(host, contains('MethodChannel(messenger, CHANNEL)'));
      expect(host, contains('private var channel: MethodChannel?'));
      expect(host, contains('Executors.newCachedThreadPool()'));
      expect(host, contains('Handler(Looper.getMainLooper())'));
      expect(host, contains('mainHandler.post { result.success(out) }'));
      expect(host, contains('"JAR_BRIDGE_ERR"'));
      expect(host, isNot(contains('bindService')));
      expect(host, isNot(contains('ServiceConnection')));
    });

    test('load → ensureBridge：codeCacheDir/jar_plugin + classes*.dex 排序 + libs',
        () {
      expect(host, contains('private fun ensureBridge(activity: Activity, dir: String, apk: Boolean)'));
      expect(host, contains('File(activity.codeCacheDir, "jar_plugin")'));
      expect(host, contains('private val dexName = Regex('));
      expect(host, contains('dexName.matches(f.name)'));
      expect(host, contains('dexes.joinToString(":")'));
      expect(host, contains('File(dir, "libs").absolutePath'));
      expect(host, contains('"com.dsplayer.plugin.jar.JarSpiderBridge"'));
      expect(host, contains('DexClassLoader(dexPath, optDir, libPath, parentLoader)'));
      expect(host, contains('JarSpiderHost::class.java.classLoader'));
      expect(host, contains('PluginTrust.isTrusted(activity, APK_PACKAGE)'));
      expect(host, contains('inst.init(activity.applicationContext, optDir)'));
    });

    test('handle 七分支与 v1.4.3 switch 一一对应', () {
      for (final op in [
        '"load" ->',
        '"call" ->',
        '"proxy" ->',
        '"loadJar" ->',
        '"release" ->',
        '"destroyJar" ->',
        '"createSpider" ->',
      ]) {
        expect(host, contains(op), reason: '缺少 v1.4.3 分支 $op');
      }
      expect(host, contains('bridge?.call('));
      expect(host, contains('bridge?.loadJar('));
      expect(host, contains('bridge?.createSpider('));
      expect(host, contains('bridge?.proxy('));
      expect(host, contains('bridge?.destroyJar('));
      expect(host, contains('private fun failNotLoaded()'));
      expect(host, contains('"BRIDGE_NOT_LOADED"'));
      expect(host, contains('Log.d(TAG, "unknown method: '));
      expect(host, contains('fun release()'));
    });

    test('参数 key 与 v1.4.3 handle 读取一致', () {
      for (final k in [
        'argument<String>("dir")',
        'argument<Boolean>("apk")',
        'argument<String>("jarPath")',
        'argument<String>("siteKey")',
        'argument<String>("method")',
        'argument<String>("api")',
        'argument<String>("ext")',
        'argument<List<String>>("args")',
        'argument<Map<String, String>>("params")',
      ]) {
        expect(host, contains('call.$k'), reason: '缺少参数 key $k');
      }
    });

    test('无 v1.4.3 之外的分支/守卫/兼容逻辑/补丁层（AowuTrace 仅临时打印）', () {
      for (final s in [
        '"status" ->',
        'NotInstalledException',
        'NOT_INSTALLED',
        'JarGuard',
        'PROTECTED_JAR_SIGNATURE',
        'appendProgress',
        'jar_progress.log',
        'Log.getStackTraceString',
        'appContext',
        '@Synchronized',
        '@Volatile',
        'newSingleThreadExecutor',
        'IJarEngine',
        'direct_mode',
        'directMode',
        'strategyIndex',
        'patchInit',
        'jarOptDir',
        'compatTrail',
        'JAR_ENGINE_CRASHED',
      ]) {
        expect(host, isNot(contains(s)), reason: '宿主残留非 v1.4.3 符号：$s');
      }
      // 本轮 AowuTrace 为纯状态打印：无目录创建修复、无删除/重命名/降级
      expect(host, contains('private const val TRACE = "AowuTrace"'));
      expect(host, isNot(contains('getDir(')));
      expect(host, isNot(contains('renameTo(')));
      expect(host, isNot(contains('.delete()')));
    });
  });

  group(':jar 隔离链路与本轮额外兼容设计均已删除', () {
    test('隔离进程/补丁/AIDL/守卫/自定义 Application 文件不存在', () {
      for (final p in [
        'android/app/src/main/kotlin/com/dsplayer/ds_player/jar_spider/JarEngineCore.kt',
        'android/app/src/main/kotlin/com/dsplayer/ds_player/jar_spider/JarInitCompat.kt',
        'android/app/src/main/kotlin/com/dsplayer/ds_player/jar_spider/JarEngineService.kt',
        'android/app/src/main/kotlin/com/dsplayer/ds_player/jar_spider/JarGuard.kt',
        'android/app/src/main/kotlin/com/dsplayer/ds_player/DsPlayerApplication.kt',
        'android/app/src/main/kotlin/com/dsplayer/ds_player/WebViewProcessIsolation.kt',
        'android/app/src/main/aidl/com/dsplayer/ds_player/jar_spider/IJarEngine.aidl',
        'android/app/src/main/assets/jar_guard/woshinidie.jar',
        'android/app/src/main/assets/jar_compat.dex',
        'lib/services/jar_plugin/jar_engine_guard.dart',
        'test/jar_engine_guard_test.dart',
        'test/arch3/jar_guard_contract_test.dart',
      ]) {
        expect(File(p).existsSync(), isFalse, reason: '仍残留 $p');
      }
    });

    test('Manifest 对齐 v1.4.3 的 Application / Service 声明', () {
      final m = _src('android/app/src/main/AndroidManifest.xml');
      expect(m, contains('android:name="android.app.Application"'));
      expect(m, contains('android:foregroundServiceType="specialUse"'));
      expect(m, isNot(contains('android:process=":jar"')));
      expect(m, isNot(contains('.jar_spider.JarEngineService')));
      expect(m, contains('.qjs.QjsEngineService'));
      expect(m, contains('android.permission.INTERNET'));
      expect(m, contains('.MainActivity'));
    });

    test('PluginShutdown 走 release，不再 stopService/bindService', () {
      final s = _src(
          'android/app/src/main/kotlin/com/dsplayer/ds_player/PluginShutdown.kt');
      expect(s, contains('JarSpiderHost.release()'));
      expect(s, isNot(contains('JarSpiderHost.shutdown')));
    });

    test('Dart 客户端无守卫/帧协议/诊断探测/多余参数 key', () {
      final s = _src('lib/services/jar_plugin/jar_spider_client.dart');
      for (final x in [
        'JarEngineGuard',
        'NO_SPIDER',
        '_crashMessage',
        'JAR_ENGINE_CRASHED',
        'NOT_INSTALLED',
        'PROTECTED_JAR_SIGNATURE',
        '_logActionDiag',
        '_logLocalServiceHealth',
        '_probeLocalServicePaths',
        'classifyActionText',
        '2525',
        '5870',
        "'spider': site.spider",
        "'value': value",
        'invalidateCache',
      ]) {
        expect(s, isNot(contains(x)), reason: 'Dart 侧仍残留 $x');
      }
      expect(s, contains("MethodChannel('com.dsplayer/jar_spider')"));
      expect(s, contains("await _invokeNative('load', {'dir': dir, 'apk': false});"));
      expect(s, contains('return parsed ?? sanitizeLoneSurrogates(data);'));
      expect(s, contains('static Object? _decodeResponse(Object resp)'));
    });
  });
}
