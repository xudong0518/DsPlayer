import 'dart:io' show File;

import 'package:flutter_test/flutter_test.dart';

/// 按 Koreplay `feat/arm64-seed-core`（WHALEFALL.md、CapabilityBootstrap.java、
/// MobileApp.kt、RestoreRestartActivity.java）的修复方式落地的启动期同步准备契约。
///
/// 可迁移的模式：宿主在业务代码之前同步等待插件/运行环境准备完成
/// （attachBaseContext → CapabilityBootstrap.install → Future.get → installed=true）、
/// 只读完整性复核（loadCache/verifyEntries）、失败降级不阻塞启动、
/// 固定 catalog 准备顺序、就绪边沿清缓存重初始化。
/// 不可照搬：koreplugin 加密 seed 包、签名验签、独立 :restore_restart 进程、
/// 自定义 Application —— 本工程按 v1.4.3 对齐且不恢复旧隔离架构。
String _src(String path) => File(path).readAsStringSync();

const _prepare =
    'android/app/src/main/kotlin/com/dsplayer/ds_player/jar_spider/JarStartupPrepare.kt';
const _host =
    'android/app/src/main/kotlin/com/dsplayer/ds_player/jar_spider/JarSpiderHost.kt';
const _safety =
    'android/app/src/main/kotlin/com/dsplayer/ds_player/jar_spider/JarChannelSafety.kt';
const _main =
    'android/app/src/main/kotlin/com/dsplayer/ds_player/MainActivity.kt';

void main() {
  group('启动期运行环境同步准备（Koreplay install 时序映射）', () {
    test('JarStartupPrepare.kt 存在且为只读准备，不写任何文件', () {
      expect(File(_prepare).existsSync(), isTrue);
      final s = _src(_prepare);
      expect(s, contains('internal object JarStartupPrepare'));
      expect(s, contains('fun prepare(ctx: Context): Report'));
      expect(s, contains('fun isPrepared(): Boolean = prepared'));
      expect(s, contains('fun report(): Report? = last'));
      expect(s, contains('fun degrade(t: Throwable)'));
      expect(s, contains('prepared = true'));
      expect(s, contains('last = r'));
      for (final bad in [
        'mkdirs(',
        'renameTo(',
        '.delete()',
        'deleteRecursively',
        'writeBytes(',
        'FileOutputStream',
        'createTempFile',
      ]) {
        expect(s, isNot(contains(bad)), reason: '启动期准备不应写文件：$bad');
      }
    });

    test('environmentOrder 固定 8 项 catalog 顺序（每次启动一致）', () {
      final s = _src(_prepare);
      expect(s, contains('val environmentOrder: List<String> = listOf('));
      for (final id in [
        '"flutter_engine"',
        '"qjs"',
        '"python"',
        '"path_picker"',
        '"media3_kernel"',
        '"jar_engine"',
        '"jar_user_cache"',
        '"jar_shell_resource"',
      ]) {
        expect(s, contains(id), reason: '缺少运行环境 $id');
      }
      final order = ['flutter_engine', 'qjs', 'python', 'path_picker',
        'media3_kernel', 'jar_engine', 'jar_user_cache', 'jar_shell_resource'];
      var prev = -1;
      for (final id in order) {
        final i = s.indexOf('"$id"');
        expect(i, greaterThan(prev), reason: '$id 顺序错位');
        prev = i;
      }
      expect(s, contains('environmentOrder.joinToString(" -> ")'));
    });

    test('prepare 只读复核缓存与壳资源，复用 JarReadiness 完整性判据', () {
      final s = _src(_prepare);
      expect(s, contains('private const val CACHE_DIR = "jar_cache"'));
      expect(s, contains('File(appCtx.filesDir, CACHE_DIR)'));
      expect(s, contains('JarReadiness.zipIntact(f)'));
      expect(s, contains('JarReadiness.shellResourceReady(appCtx)'));
      expect(s, contains('SystemClock.elapsedRealtime()'));
      expect(s, contains('data class Report('));
      for (final f in [
        'cacheDirExists',
        'cachedJars',
        'intactJars',
        'staleTemps',
        'shellResourceReady',
        'elapsedMs',
      ]) {
        expect(s, contains(f), reason: 'Report 缺字段 $f');
      }
    });

    test('失败降级只清就绪登记，不抛不阻塞冷启动', () {
      final s = _src(_prepare);
      expect(s, contains('prepared = false'));
      expect(s, contains('last = null'));
      expect(s, contains('Log.w(TAG, "startup prepare degraded:'));
      expect(s, isNot(contains('throw ')), reason: 'degrade 不应抛异常');
    });
  });

  group('宿主在业务代码之前同步等待准备完成', () {
    test('MainActivity.configureFlutterEngine 早期同步 prepare，失败降级', () {
      final s = _src(_main);
      expect(s, contains('import com.dsplayer.ds_player.jar_spider.JarStartupPrepare'));
      final cfg = s.indexOf('override fun configureFlutterEngine(');
      expect(cfg, greaterThan(0));
      final prep = s.indexOf('JarStartupPrepare.prepare(this)', cfg);
      expect(prep, greaterThan(cfg));
      // 准备必须发生在所有桥注册之前（对齐 attachBaseContext → install 时序）
      for (final reg in [
        'qjsEngineBridge.attach(',
        'PyPluginBridge.register(',
        'PathPickerBridge.register(',
        'KernelBridgeHost.register(',
        'JarSpiderHost.register(',
      ]) {
        final i = s.indexOf(reg, cfg);
        expect(i, greaterThan(0), reason: '未找到注册 $reg');
        expect(prep, lessThan(i), reason: 'prepare 必须早于 $reg');
      }
      expect(s, contains('runCatching { JarStartupPrepare.prepare(this) }'));
      expect(s, contains('.onFailure { JarStartupPrepare.degrade(it) }'));
    });

    test('JarSpiderHost.register 幂等兜底，不阻塞 channel 注册', () {
      final s = _src(_host);
      expect(s, contains('if (!JarStartupPrepare.isPrepared())'));
      expect(s, contains('runCatching { JarStartupPrepare.prepare(activity) }'));
      expect(s, contains('.onFailure { JarStartupPrepare.degrade(it) }'));
      final reg = s.indexOf('fun register(activity: Activity');
      final ch = s.indexOf('val ch = MethodChannel(messenger, CHANNEL)', reg);
      expect(s.indexOf('if (!JarStartupPrepare.isPrepared())', reg), lessThan(ch));
    });

    test('启动期准备只作只读登记，不作为分派拦截条件', () {
      final s = _src(_host);
      // register 的幂等兜底保留
      expect(s, contains('if (!JarStartupPrepare.isPrepared())'));
      // 五个桥分支全程串行；失败只由桥结果转换 + Flutter 有限重试自愈，
      // 宿主不再主动 destroyJar+loadJar 重建桥（双壳实例争用临时 so）
      expect('JarReadiness.withInitLock(jarPath) {'.allMatches(s).length, 5);
      expect(s, contains('JarReadiness.checkCreateSpiderResult(jarPath, it)'));
      expect(s, contains('不得恢复主动重初始化引导'));
      expect(s, isNot(contains('beforeDispatch(')));
      expect(s, isNot(contains('JarReadiness.shouldGuide(')));
      expect(s, isNot(contains('return@withInitLock JarReadiness.resourcePending()')));
      expect(s, isNot(contains('guardReady(')));
    });
  });

  group('既有对齐与防回归不回退', () {
    test('状态机仍纯只读，UTF-16 清洗出口保留', () {
      final s = _src(_safety);
      for (final bad in ['mkdirs(', 'renameTo(', '.delete()', 'deleteRecursively']) {
        expect(s, isNot(contains(bad)), reason: '状态机不应写文件：$bad');
      }
      expect(s, contains('internal fun sanitizeForChannel(value: Any?): Any?'));
      expect(s, contains('internal fun cleanUtf16(s: String): String'));
      expect(s, contains('fun zipIntact(f: File): Boolean'));
      expect(s, contains('inline fun <T> withInitLock(jarPath: String, block: () -> T): T'));
      expect(s, contains('"code" to "JAR_NOT_READY"'));
      expect(s, contains('"code" to "RESOURCE_PENDING"'));
      expect(s, contains('"code" to "INIT_FAILED"'));
      final h = _src(_host);
      expect(h, contains('val out = sanitizeForChannel(handle(activity, call))'));
      expect(h, contains('cleanUtf16("JAR_BRIDGE_ERR")'));
    });

    test('宿主无禁用符号，不引入独立进程/自定义 Application', () {
      final h = _src(_host);
      for (final bad in [
        'woshinidie',
        'renameTo',
        'jar_cache/libs',
        'jars/libs',
        'getDir(',
        'newSingleThreadExecutor',
        '@Synchronized',
        '@Volatile',
        'appContext',
        'direct_mode',
      ]) {
        expect(h, isNot(contains(bad)), reason: '宿主残留禁用符号：$bad');
      }
      // 不恢复旧隔离架构
      for (final p in [
        'android/app/src/main/kotlin/com/dsplayer/ds_player/DsPlayerApplication.kt',
        'android/app/src/main/kotlin/com/dsplayer/ds_player/jar_spider/JarEngineService.kt',
        'android/app/src/main/kotlin/com/dsplayer/ds_player/jar_spider/JarGuard.kt',
        'android/app/src/main/assets/jar_compat.dex',
      ]) {
        expect(File(p).existsSync(), isFalse, reason: '不应恢复 $p');
      }
    });
  });
}
