import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// v1.4.3 宿主 classes.dex 反编译内置的 CatVod 爬虫基类对齐契约。
///
/// 权威依据：E:/trae/对方APP/decompiled/01-java-sources/com/github/catvod/crawler/
/// Spider.java 与 SpiderDebug.java；类归属证据见
/// E:/trae/对方APP/decompiled/09-comparison/catvod-spider-base-and-woshinidie-jar.md
/// （宿主 dex class_defs 解析：v1.4.3 宿主定义 Spider/SpiderDebug，aowu 业务壳
/// 定义 AowuShinidie 但仅引用 Spider，引擎插件 dex 两者皆无）。
/// 本测试只读本仓源码，不依赖外部反编译存档路径。
String _src(String path) => File(path).readAsStringSync();

void main() {
  const spiderPath =
      'android/app/src/main/java/com/github/catvod/crawler/Spider.java';
  const debugPath =
      'android/app/src/main/java/com/github/catvod/crawler/SpiderDebug.java';

  group('宿主补齐 CatVod 基类（v1.4.3 宿主 dex 内置）', () {
    test('两份源码存在且包名与 v1.4.3 一致', () {
      expect(File(spiderPath).existsSync(), isTrue);
      expect(File(debugPath).existsSync(), isTrue);
      expect(_src(spiderPath), contains('package com.github.catvod.crawler;'));
      expect(_src(debugPath), contains('package com.github.catvod.crawler;'));
    });

    test('Spider 是 public abstract、含 siteKey，与反编译 flags 0x401 一致', () {
      final s = _src(spiderPath);
      expect(s, contains('public abstract class Spider'));
      expect(s, contains('public String siteKey;'));
    });

    test('Spider 14 个默认方法签名逐项对齐 v1.4.3 反编译', () {
      final s = _src(spiderPath);
      for (final sig in [
        'public String action(String str)',
        'public String categoryContent(String str, String str2, boolean z, HashMap<String, String> map)',
        'public String detailContent(List<String> list)',
        'public String homeContent(boolean z)',
        'public String homeVideoContent()',
        'public void init(Context context, String str)',
        'public boolean isVideoFormat(String str)',
        'public String liveContent(String str)',
        'public boolean manualVideoCheck()',
        'public String playerContent(String str, String str2, List<String> list)',
        'public Object[] proxy(Map<String, String> map)',
        'public String searchContent(String str, boolean z)',
        'public String searchContent(String str, boolean z, String str2)',
        'public void init(Context context)',
        'public void destroy()',
      ]) {
        expect(s, contains(sig), reason: '缺 v1.4.3 方法签名：$sig');
      }
      expect(s, contains('init(context);'));
    });

    test('默认返回值对齐（FRAGMENT_ENCODE_SET 经反编译确认为空串）', () {
      final s = _src(spiderPath);
      // 返回空串的方法共 8 个，返回 null 2 个，返回 false 2 个
      expect('return "";'.allMatches(s).length, 8);
      expect('return null;'.allMatches(s).length, 2);
      expect('return false;'.allMatches(s).length, 2);
    });

    test('严格对齐 v1.4.3：不自研兼容方法、不引 okhttp3', () {
      final s = _src(spiderPath);
      for (final extra in [
        'public OkHttpClient client(',
        'public Dns safeDns(',
        'public Object[] proxyLocal(',
        'import okhttp3',
        'OkHttpClient',
        'InvocationHandler',
      ]) {
        expect(s, isNot(contains(extra)), reason: '不得引入非 v1.4.3 逻辑：$extra');
      }
    });

    test('SpiderDebug 逐字对齐（final / 私有构造 / TAG=JarSpider / Log）', () {
      final s = _src(debugPath);
      expect(s, contains('public final class SpiderDebug'));
      expect(s, contains('private static final String TAG = "JarSpider"'));
      expect(s, contains('private SpiderDebug()'));
      expect(s, contains('Log.d(TAG, str)'));
      expect(s, contains('Log.w(TAG, Log.getStackTraceString(th))'));
      expect(s, contains('str == null || str.isEmpty()'));
      expect(s, contains('if (th == null)'));
    });

    test('proguard 保留基类，防 release R8 full 裁剪', () {
      final p = _src('android/app/proguard-rules.pro');
      expect(p, contains('-keep class com.github.catvod.crawler.** { *; }'));
    });
  });

  group('不复活旧方案 / 不引入额外兼容设计', () {
    test('新增源码无隔离链路、无签名拦截符号', () {
      for (final p in [spiderPath, debugPath]) {
        final s = _src(p);
        for (final bad in [
          'JarEngineService',
          'IJarEngine',
          'direct_mode',
          'JarGuard',
          'PROTECTED_JAR_SIGNATURE',
          'getDir("aowu"',
          'woshinidie',
          'renameTo',
          'AowuTrace',
        ]) {
          expect(s, isNot(contains(bad)), reason: '$p 含非 v1.4.3 符号：$bad');
        }
      }
    });

    test('v1.4.3 assets 形态保持：jar_compat.dex 与 guard jar 均不存在', () {
      for (final p in [
        'android/app/src/main/assets/jar_compat.dex',
        'android/app/src/main/assets/jar_guard/woshinidie.jar',
      ]) {
        expect(File(p).existsSync(), isFalse, reason: '仍残留 $p');
      }
    });

    test('tools/jar_compat 独立兼容实现未被改动或恢复', () {
      final s = _src('tools/jar_compat/src/com/github/catvod/crawler/Spider.java');
      expect(s, contains('public class Spider'));
      expect(s, contains('public String action(String action)'));
    });
  });
}
