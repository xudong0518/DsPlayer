// jar 源 action 通道与 v1.4.3 宿主对齐契约。
//
// 本测试锁定宿主侧的通道事实：只有 `call` 正向返回数据，没有反向 UI 桥；
// 并锁定「:jar 隔离链路与本轮额外兼容设计（守卫/签名拦截/2525 探测/诊断留痕）
// 已整体删除，只保留 v1.4.3 主进程直连」。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String _src(String path) => File(path).readAsStringSync();

void main() {
  group('jar action 通道契约：主进程直连，只有正向返回数据，没有反向 UI 桥', () {
    test('IJarSpiderBridge 六方法不含任何反向 UI 接口', () {
      final s = _src(
          'android/app/src/main/kotlin/com/dsplayer/ds_player/jar_spider/IJarSpiderBridge.kt');
      for (final m in [
        'fun init(',
        'fun loadJar(',
        'fun createSpider(',
        'fun call(',
        'fun destroyJar(',
        'fun proxy(',
      ]) {
        expect(s, contains(m), reason: '桥契约方法 $m 缺失');
      }
      for (final m in [
        'openWebView',
        'openLogin',
        'showDialog',
        'pushPage',
        'openUrl',
        'requestPermission',
        'getCookie',
        'getConfigDir',
      ]) {
        expect(s, isNot(contains(m)),
            reason: '$m 若出现在桥契约，说明宿主已实现反向 UI 能力');
      }
    });

    test('IJarEngine AIDL 与 :jar 隔离进程源码均已删除', () {
      expect(
          File('android/app/src/main/aidl/com/dsplayer/ds_player/jar_spider/IJarEngine.aidl')
              .existsSync(),
          isFalse);
      expect(
          File('android/app/src/main/kotlin/com/dsplayer/ds_player/jar_spider/JarEngineCore.kt')
              .existsSync(),
          isFalse);
      expect(
          File('android/app/src/main/kotlin/com/dsplayer/ds_player/jar_spider/JarInitCompat.kt')
              .existsSync(),
          isFalse);
      final host = _src(
          'android/app/src/main/kotlin/com/dsplayer/ds_player/jar_spider/JarSpiderHost.kt');
      expect(host, isNot(contains('IJarEngine')));
      expect(host, isNot(contains('JarEngineService')));
      expect(host, contains('bridge?.call('));
    });

    test('Spider 基类 action 是单参且默认 return null', () {
      final s = _src('tools/jar_compat/src/com/github/catvod/crawler/Spider.java');
      expect(s, contains('public String action(String action)'));
      expect(s, contains('return null;'));
    });

    test('JarSpiderClient.action 只发 [action]，字符串回退原文', () {
      final s = _src('lib/services/jar_plugin/jar_spider_client.dart');
      expect(s, contains('Future<dynamic> action(String action) async'));
      expect(s, contains("final data = await _call('action', [action]);"));
      expect(s, contains('if (data == null || data.isEmpty) return null;'));
      // 普通字符串不得被 JsonUtils.parse 的 null 吞掉
      expect(s, contains('final parsed = JsonUtils.parse(data);'));
      expect(s, contains('return parsed ?? sanitizeLoneSurrogates(data);'));
      expect(s, isNot(contains('_logActionDiag')));
      expect(s, isNot(contains('2525')));
    });

    test('call 请求只带 v1.4.3 handle 读取的 key', () {
      final s = _src('lib/services/jar_plugin/jar_spider_client.dart');
      expect(s, contains("'method': method,"));
      expect(s, contains("'args': [for (final a in args) sanitizeLoneSurrogates(a)],"));
      expect(s, contains("'siteKey': sanitizeLoneSurrogates(site.key),"));
      expect(s, contains('Future<String?> _call(String method, List<String> args)'));
      expect(s, isNot(contains("'spider': site.spider")));
      expect(s, isNot(contains("'value': value")));
      final host = _src(
          'android/app/src/main/kotlin/com/dsplayer/ds_player/jar_spider/JarSpiderHost.kt');
      expect(host, isNot(contains('patchInit')));
      expect(host, isNot(contains('PROTECTED_JAR_SIGNATURE')));
    });

    test('T4Client 对 isJar 只传动作名', () {
      final s = _src('lib/services/t4/t4_client.dart');
      expect(s, contains('if (site.isJar) return jar.action(action);'));
    });
  });

  group('额外兼容设计已删除（对齐 v1.4.3，不做双保险）', () {
    final dart = _src('lib/services/jar_plugin/jar_spider_client.dart');
    final host = _src(
        'android/app/src/main/kotlin/com/dsplayer/ds_player/jar_spider/JarSpiderHost.kt');

    test('无诊断阶段 / 本地服务探测 / 签名拦截', () {
      for (final stage in [
        "'入参'",
        "'桥调用'",
        "'源端原始返回'",
        "'2525接口探测'",
        "'本地服务健康'",
        'PROTECTED_JAR_SIGNATURE',
        'classifyActionText',
        'HttpClient',
        'Socket.connect',
        'LogBus',
        'NOT_INSTALLED',
      ]) {
        expect(dart, isNot(contains(stage)), reason: 'Dart 侧仍残留 $stage');
      }
      for (final s in [
        'JarGuard',
        'PROTECTED_JAR_SIGNATURE',
        'appendProgress',
        'jar_progress.log',
        'NOT_INSTALLED',
        '"status" ->',
      ]) {
        expect(host, isNot(contains(s)), reason: '宿主仍残留 $s');
      }
    });

    test('守卫/隔离相关文件与资源不存在', () {
      for (final p in [
        'android/app/src/main/kotlin/com/dsplayer/ds_player/jar_spider/JarGuard.kt',
        'android/app/src/main/assets/jar_guard/woshinidie.jar',
        'android/app/src/main/assets/jar_compat.dex',
        'test/arch3/jar_guard_contract_test.dart',
      ]) {
        expect(File(p).existsSync(), isFalse, reason: '仍残留 $p');
      }
    });
  });
}
