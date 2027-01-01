// 日志优化 4 项（2026-12-30 主人真机 v1.3.51 日志审计拍板）：
// ①Web 源空 home 跳过自愈/补拉 ②jar home 缓存 TTL 5 分钟
// ③SVC 行降 W 级+剥 ANSI+完整 id ④t4 成功日志降 D 级（慢 W/失败 E 不变）。
import 'dart:io' show File;

import 'package:ds_player/models/t4/t4.dart';
import 'package:ds_player/services/jar_plugin/jar_spider_client.dart'
    show JarHomeCache;
import 'package:ds_player/services/log/log_bus.dart';
import 'package:ds_player/services/log/log_level.dart';
import 'package:ds_player/services/t4/t4_client.dart';
import 'package:flutter_test/flutter_test.dart';

String src(String path) => File(path).readAsStringSync();

void main() {
  group('JarHomeCache', () {
    final site = T4Site(
      key: 'jar1',
      name: '玩偶',
      api: 'csp_X',
      ext: 'e',
      sourceType: 'jar',
      spider: 'https://x/jar.jar',
    );
    final t0 = DateTime(2026, 12, 30, 14, 38);

    setUp(JarHomeCache.clearForTest);

    test('TTL 内命中、过期失效、显式失效清源', () {
      JarHomeCache.put(
        site,
        (
          classes: [T4Category(typeId: '1', name: '电影')],
          filters: const {},
          list: <T4Vod>[],
        ),
        now: t0,
      );
      final hit = JarHomeCache.get(site, now: t0.add(const Duration(minutes: 4)));
      expect(hit?.classes.single.name, '电影');
      expect(
        JarHomeCache.get(site, now: t0.add(const Duration(minutes: 5))),
        isNull,
      );
      JarHomeCache.put(
        site,
        (
          classes: [T4Category(typeId: '1', name: '电影')],
          filters: const {},
          list: <T4Vod>[],
        ),
        now: t0,
      );
      JarHomeCache.invalidate(site.key);
      expect(JarHomeCache.get(site, now: t0), isNull);
    });

    test('空结果不缓存（冷启动自愈不被空缓存固化）', () {
      JarHomeCache.put(
        site,
        (classes: <T4Category>[], filters: const {}, list: <T4Vod>[]),
        now: t0,
      );
      expect(JarHomeCache.get(site, now: t0), isNull);
    });

    test('命中返回拷贝，调用方 clear 不污染缓存', () {
      JarHomeCache.put(
        site,
        (
          classes: [T4Category(typeId: '1', name: '电影')],
          filters: const {},
          list: <T4Vod>[],
        ),
        now: t0,
      );
      JarHomeCache.get(site, now: t0)!.classes.clear();
      expect(JarHomeCache.get(site, now: t0)!.classes, hasLength(1));
    });

    test('同 key 改 ext/spider 不命中旧结果', () {
      JarHomeCache.put(
        site,
        (
          classes: [T4Category(typeId: '1', name: '电影')],
          filters: const {},
          list: <T4Vod>[],
        ),
        now: t0,
      );
      final changed = T4Site(
        key: 'jar1',
        name: '玩偶',
        api: 'csp_X',
        ext: 'other',
        sourceType: 'jar',
        spider: 'https://x/jar.jar',
      );
      expect(JarHomeCache.get(changed, now: t0), isNull);
    });
  });

  group('SVC 日志', () {
    test('stripAnsi 剥色码', () {
      expect(LogBus.stripAnsi('\x1B[31m失败\x1B[0m'), '失败');
      expect(LogBus.stripAnsi('无色码'), '无色码');
    });

    test('SVC 前缀归一 svc tag 且 body 保留完整 id', () {
      final (tag, body) =
          LogBus.normalizePrefix('[SVC:svc-mkt-live-iptv] 抓取模块 大连 失败');
      expect(tag, 'svc');
      expect(body, contains('[SVC:svc-mkt-live-iptv]'));
    });

    test('抓取失败封顶 W，spawn 失败/异常退出保留 E', () {
      expect(
        LogBus.svcCappedLevel('svc', '抓取模块 大连 失败', LogLevel.error),
        LogLevel.warn,
      );
      expect(
        LogBus.svcCappedLevel('svc', '[error] spawn failed: x', LogLevel.error),
        LogLevel.error,
      );
      expect(
        LogBus.svcCappedLevel('svc', '[proc] exited (1)', LogLevel.error),
        LogLevel.error,
      );
      expect(
        LogBus.svcCappedLevel('svc', '[proc] exited (0)', LogLevel.error),
        LogLevel.warn,
      );
      // 非 SVC 不封顶
      expect(
        LogBus.svcCappedLevel('app', '失败', LogLevel.error),
        LogLevel.error,
      );
    });
  });

  test('t4 成功级别：快 D、慢（>5s）W', () {
    expect(T4Client.timedSuccessLevel(27), LogLevel.debug);
    expect(T4Client.timedSuccessLevel(5000), LogLevel.debug);
    expect(T4Client.timedSuccessLevel(6384), LogLevel.warn);
  });

  test('源码契约：Web 门+完整 id+版本 1.3.62', () {
    final home = src('lib/pages/home/home_controller.dart');
    expect(home, contains('homeSite?.isWeb'));
    expect(home, contains('JarHomeCache.invalidate'));
    final vod = src('lib/pages/vod/vod_controller.dart');
    expect(vod, contains('currentSite?.isWeb'));
    expect(vod, contains('JarHomeCache.invalidate'));
    final svc = src('lib/services/binary_plugin/service_manager.dart');
    expect(svc, contains("debugPrint('[SVC:\${h.id}] \$clean')"));
    expect(svc, isNot(contains('h.id.substring(0, h.id.length < 8')));
    final pubspec = src('pubspec.yaml');
    expect(pubspec, contains('version: 1.3.68+196'));
    expect(pubspec, contains('- path: docs/changelog/v1.3.62.md'));
    expect(src('docs/changelog/v1.3.62.md'), contains('v1.3.62'));
    expect(src('docs/changelog/README.md'), contains('[v1.3.62]'));
    expect(src('docs/README.md'), contains('v1.3.62.md'));
  });
}
