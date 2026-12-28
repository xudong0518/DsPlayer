import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// `mkdir failed: <filesDir>/aowu` 调用链取证与 AowuTrace 临时诊断契约。
///
/// 权威依据：`E:/trae/对方APP/decompiled/09-comparison/aowu-filesdir-trace.md`。
/// 异常来自用户 jar 内部（aowu 加固壳 `l1l1I1l1l1l1Il1Il1.Callable.call()`，
/// `new File(Init.context().getFilesDir(), "aowu")` + `mkdirs()`），v1.4.3 宿主
/// dex 对 aowu / files_aowu / mkdir failed / app_aowu / MODE_PRIVATE 全部 0 命中，
/// 即宿主不提前创建该目录、不用 getDir("aowu")、无同名文件特殊处理；
/// 传给 jar 的 Context 是 `activity.applicationContext`（Application），
/// optDir 是 `codeCacheDir/jar_plugin`。本测试锁死「只加临时诊断、不新增兼容逻辑」。
///
/// 注意：Kotlin 字符串模板 `${...}` 在 Dart 里必须用 r'' 原始字符串，
/// 否则会被当插值并在 analyze 阶段报 Undefined name。
String _src(String path) => File(path).readAsStringSync();

const _host =
    'android/app/src/main/kotlin/com/dsplayer/ds_player/jar_spider/JarSpiderHost.kt';
const _manifest = 'android/app/src/main/AndroidManifest.xml';
const _client = 'lib/services/jar_plugin/jar_spider_client.dart';

void main() {
  group('AowuTrace 临时诊断覆盖（用户第一部分要求）', () {
    final host = _src(_host);

    test('统一 tag = AowuTrace，且不引入第二个诊断 tag', () {
      expect(host, contains('private const val TRACE = "AowuTrace"'));
      expect(host, contains('Log.i(TRACE,'));
      expect(host, isNot(contains('Log.i("Aowu')));
      expect(host, isNot(contains('Log.d("Aowu')));
    });

    test('打印 context.filesDir / cacheDir / codeCacheDir / optDir / jar_plugin', () {
      expect(host, contains('filesDir='));
      expect(host, contains('cacheDir='));
      expect(host, contains('codeCacheDir='));
      expect(host, contains(r'optDir=${opt.absolutePath}'));
      expect(host, contains(r'optExists=${opt.exists()}'));
      expect(host, contains('File(codeCache, "jar_plugin")'));
      expect(host, contains('File(activity.codeCacheDir, "jar_plugin")'));
    });

    test('打印 aowu 的 exists/isDirectory/isFile/canRead/canWrite 与父目录 files', () {
      expect(host, contains('val aowu = File(files, "aowu")'));
      expect(host, contains(r'exists=${aowu.exists()}'));
      expect(host, contains(r'isDirectory=${aowu.isDirectory}'));
      expect(host, contains(r'isFile=${aowu.isFile}'));
      expect(host, contains(r'canRead=${aowu.canRead()}'));
      expect(host, contains(r'canWrite=${aowu.canWrite()}'));
      expect(host, contains(r'files(parent) exists=${files.exists()}'));
      expect(host, contains(r'canExecute=${files.canExecute()}'));
    });

    test('aowu 是文件时打印长度/权限/修改时间/是否可重命名，且不实际重命名', () {
      expect(host, contains('if (aowu.isFile)'));
      expect(host, contains(r'aowu IS FILE length=${aowu.length()}'));
      expect(host, contains(r'lastModified=${aowu.lastModified()}'));
      expect(host, contains('perm(r/w/x)'));
      expect(host, contains('renameFeasible='));
      expect(host, isNot(contains('renameTo(')));
      expect(host, isNot(contains('.delete()')));
    });

    test('打印 mkdirs() 返回值与失败后的真实状态，且只在诊断探测中执行', () {
      expect(host, contains('if (probeMkdir && !aowu.exists())'));
      expect(host, contains('val made = aowu.mkdirs()'));
      expect(host, contains(r'aowu.mkdirs()=$made after:'));
      expect(host, contains(r'parentExists=${files.exists()}'));
      expect(host, contains(r'parentCanWrite=${files.canWrite()}'));
      // 除诊断探测外，宿主只按 v1.4.3 创建 codeCacheDir/jar_plugin
      expect(host, contains('.apply { mkdirs() }'));
      // 4 处：v1.4.3 的 jar_plugin 创建 + 探测调用 + 探测返回值日志 + 失败状态键
      expect('mkdirs()'.allMatches(host).length, lessThanOrEqualTo(4));
    });

    test('init / createSpider / call / loadJar / ensureBridge 关键节点均打印参数', () {
      for (final node in [
        'register',
        'load',
        'ensureBridge',
        'loadJar',
        'createSpider',
        'call',
      ]) {
        expect(host, contains('traceAowuDir(activity, "$node"'),
            reason: '缺少 $node 节点目录诊断');
      }
      for (final node in ['call', 'createSpider', 'loadJar', 'load']) {
        expect(host, contains('traceArgs("$node", call)'),
            reason: '缺少 $node 节点参数诊断');
      }
      expect(host, contains(r'argsType=${args?.javaClass?.name}'));
      expect(host, contains('[init] arg0='));
      expect(host, contains(r'arg1=$optDir(String)'));
      expect(host, contains(r'dexPath=$dexPath libPath=$libPath'));
    });
  });

  group('v1.4.3 宿主链路未被诊断日志改动', () {
    final host = _src(_host);

    test('7 个 handle 分支与异常契约保持', () {
      for (final m in [
        '"load" ->',
        '"call" ->',
        '"proxy" ->',
        '"loadJar" ->',
        '"release" ->',
        '"destroyJar" ->',
        '"createSpider" ->',
      ]) {
        expect(host, contains(m), reason: '缺少 v1.4.3 分支 $m');
      }
      expect(host, contains('"JAR_BRIDGE_ERR"'));
      expect(host, contains('private fun failNotLoaded()'));
      expect(host, contains('Executors.newCachedThreadPool()'));
      expect(host, contains('mainHandler.post { result.success(out) }'));
      expect(host, contains('MethodChannel(messenger, CHANNEL)'));
    });

    test('ensureBridge 的目录拼接、DexClassLoader 与 init 实参与 v1.4.3 一致', () {
      expect(host, contains('val parentLoader = JarSpiderHost::class.java.classLoader'));
      expect(host, contains('DexClassLoader(dexPath, optDir, libPath, parentLoader)'));
      expect(host, contains('inst.init(activity.applicationContext, optDir)'));
      expect(host, contains('joinToString(":")'));
      expect(host, contains('File(dir, "libs").absolutePath'));
      expect(host, contains('info.nativeLibraryDir ?: ""'));
    });

    test('未新增兼容设计：无 getDir/签名拦截/守卫/删除目录/新增分支', () {
      expect(host, isNot(contains('getDir(')));
      expect(host, isNot(contains('PROTECTED_JAR_SIGNATURE')));
      expect(host, isNot(contains('JarGuard')));
      expect(host, isNot(contains('"status" ->')));
      expect(host, isNot(contains('NOT_INSTALLED')));
      expect(host, contains('PluginTrust.isTrusted(activity, APK_PACKAGE)'));
    });

    test('Manifest 无 :jar 进程、Application 为 android.app.Application', () {
      final manifest = _src(_manifest);
      expect(manifest, contains('android:name="android.app.Application"'));
      expect(manifest, isNot(contains('android:process=":jar"')));
      expect(manifest, isNot(contains('JarEngineService')));
    });

    test('Dart 侧无签名拦截软失败文案', () {
      final client = _src(_client);
      expect(client, isNot(contains('PROTECTED_JAR_SIGNATURE')));
      expect(client, isNot(contains('JarGuard')));
      expect(client, contains('com.dsplayer/jar_spider'));
    });
  });
}
