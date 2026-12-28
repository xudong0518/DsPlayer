import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 宿主提供 Gson / okhttp / ZXing 的对齐契约（官方 v1.4.3 方式）。
///
/// 权威依据：
/// - E:/trae/对方APP/decompiled/02-dex/classes.dex 的 class_defs：官方宿主定义
///   217 个 com.google.gson.*、317 个 okhttp3.*、107 个 okio.* 类（含 Gson、
///   Request$Builder、OkHttpClient），版本串 "okhttp/4.12.0"；gson 类集与
///   gson-2.10.1.jar 的 218 类减去 multi-release module-info 完全一致。
/// - E:/trae/对方APP/decompiled/07-plugin-jar-1.2.0/classes.dex 含 291 个
///   com.google.zxing.* 类（EncodeHintType / MultiFormatWriter / qrcode /
///   oned / pdf417 / client.result …），与 core-3.5.3.jar 的 291 类逐类完全
///   一致（差集 0）；宿主 dex 里 zxing 为 0，故官方由引擎插件 dex 提供。
/// - E:/trae/对方APP/decompiled/07-plugin-jar-1.2.0/jadx-sources/
///   com/dsplayer/plugin/jar/JarSpiderBridge.java：loadJar 用
///   new DexClassLoader(jarPath, optDir, new File(file.getParentFile(), "libs"),
///   getClass().getClassLoader())，invokeJarInit 只反射 Init.init(Context)，
///   **全文无 setContextClassLoader**；createSpider 亦无。
/// - E:/trae/对方APP/decompiled/08-config-aowu/spider-jadx-sources/
///   com/github/catvod/spider/NativeAmns.java 与 Init.java：getLoader 是 native
///   方法，Init.init 把 Application Context 传入，壳以 cache/awdatabase.db 建
///   DexClassLoader（线程池 Executors 中执行 merge.* 业务类）。
/// - E:/trae/对方APP/official-utf8.txt 2666/2670：官方同样出现 pool-7-thread-1
///   与 caller=.../cache/awdatabase.db，却不崩 ⇒ 差异只在宿主是否打包 Gson。
///
/// 本测试只读本仓源码，不依赖外部反编译存档路径。
String _src(String path) => File(path).readAsStringSync();

void main() {
  const gradlePath = 'android/app/build.gradle.kts';
  const proguardPath = 'android/app/proguard-rules.pro';
  const hostPath =
      'android/app/src/main/kotlin/com/dsplayer/ds_player/jar_spider/JarSpiderHost.kt';

  group('宿主打包 Gson（按 v1.4.3 父链末端，非崩溃处 catch）', () {
    test('build.gradle.kts 声明 gson 2.10.1 / okhttp 4.12.0 / zxing 3.5.3 唯一版本', () {
      final s = _src(gradlePath);
      expect(s, contains('dependencies {'));
      expect(s, contains('implementation("com.google.code.gson:gson:2.10.1")'));
      expect(s, contains('implementation("com.squareup.okhttp3:okhttp:4.12.0")'));
      expect(s, contains('implementation("com.google.zxing:core:3.5.3")'));
      for (final wrong in [
        'gson:2.8.6',
        'gson:2.8.9',
        'gson:2.11.0',
        'okhttp:3.',
        'okhttp:4.9.',
        'okhttp:4.11.',
        'zxing:core:3.3',
        'zxing:core:3.4',
        'zxing:android-core',
        'zxing:android-integration',
      ]) {
        expect(s, isNot(contains(wrong)));
      }
    });

    test('proguard 保留 gson/okhttp3/okio/zxing，防 release R8 full 裁剪', () {
      final p = _src(proguardPath);
      expect(p, contains('-keep class com.google.gson.** { *; }'));
      expect(p, contains('-dontwarn com.google.gson.**'));
      expect(p, contains('-keep class okhttp3.** { *; }'));
      expect(p, contains('-keep class okio.** { *; }'));
      expect(p, contains('-keep class com.google.zxing.** { *; }'));
      expect(p, contains('-dontwarn com.google.zxing.**'));
    });

    test('ZXing 版本依据：类集对齐官方引擎插件 dex 的 291 类', () {
      final p = _src(proguardPath);
      expect(p, contains('core-3.5.3.jar'));
      expect(p, contains('291 个'));
      expect(p, contains('EncodeHintType'));
      expect(p, contains('cache/awdatabase.db'));
    });

    test('宿主只声明经官方定案的依赖，不预置壳资源', () {
      final s = _src(gradlePath);
      for (final bad in ['jar_compat.dex', 'woshinidie']) {
        expect(s, isNot(contains(bad)));
      }
    });
  });

  group('ClassLoader 上下文按官方时序：不自行设置 CCL、不硬编码壳路径', () {
    test('宿主 JarSpiderHost 不设置线程上下文 ClassLoader', () {
      final s = _src(hostPath);
      for (final bad in [
        'setContextClassLoader',
        'getContextClassLoader',
        'Thread.currentThread()',
      ]) {
        expect(s, isNot(contains(bad)));
      }
    });

    test('宿主不处理 woshinidie / 不硬编码业务 jar 的 libs 目录', () {
      final s = _src(hostPath);
      for (final bad in [
        'woshinidie',
        'renameTo',
        'jar_cache/libs',
        'jars/libs',
      ]) {
        expect(s, isNot(contains(bad)));
      }
    });
  });
}
