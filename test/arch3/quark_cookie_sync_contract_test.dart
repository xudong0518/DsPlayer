// 夸克 cookie 同步 jar 登录门契约（网盘第三轮子任务 C，2026-12-29）。
// 背景：aowu jar Hgdh/Hggg playerContent 先读
// <getFilesDir>/aowu/quark.cookie，不含 __puus 就 toast
// 「请到配置中心登录夸夸云盘」返回；壳子夸克已登录仍被拦。
// 锁定：①提取只认含非空 __puus 的 cookie 串（多种凭据形态）；
// ②同步路径/内容/幂等（不一致才写）；③登出/失效清理、无账号
// 保留 jar 原生登录、无 __puus 不覆盖；④cookie 原文不进日志；
// ⑤三处时机钩子（PanStore 变更/启动/点集前）源码契约；
// ⑥方案 A 开关门控（2026-12-29 主人拍板）：夸克接管开关关=停
// 同步+删我们写的文件（marker 指纹/旧版内容比对判归属），
// jar 原生登录不误删，登出清理不受门控。
import 'dart:io' show Directory, File;

import 'package:ds_player/services/log/log_bus.dart';
import 'package:ds_player/services/log/log_settings.dart';
import 'package:ds_player/services/pan/pan_store.dart';
import 'package:ds_player/services/pan/quark_cookie_sync.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/test_env.dart';

String _src(String path) => File(path).readAsStringSync();

const _cookie = '__pus=pus-value; __puus=puus-secret-value; other=1';

PanAccount _account({
  Map<String, dynamic> auth = const {'cookies': _cookie},
  String cookie = '',
  bool invalid = false,
}) =>
    PanAccount(
      providerKey: 'quark',
      user: '测试账号',
      cookie: cookie,
      auth: auth,
      invalid: invalid,
    );

void main() {
  setUpAll(() async {
    await initTestEnv();
  });

  group('提取：只认含非空 __puus 的 cookie 串', () {
    test('pan-driver 网页登录形态 credentials.cookies', () {
      expect(QuarkCookieSync.extractQuarkCookie(_account()), _cookie);
    });

    test('嵌套字段 / 旧骨架 cookie 字段 / Cookie: 前缀', () {
      expect(
        QuarkCookieSync.extractQuarkCookie(_account(auth: {
          'primary': {'cookie': _cookie},
        })),
        _cookie,
      );
      expect(
        QuarkCookieSync.extractQuarkCookie(
            _account(auth: const {}, cookie: 'Cookie: $_cookie')),
        _cookie,
      );
    });

    test('cookie 名→值 Map 与 name/value List 形态拼串', () {
      expect(
        QuarkCookieSync.extractQuarkCookie(_account(auth: {
          '__pus': 'a',
          '__puus': 'b',
        })),
        '__pus=a; __puus=b',
      );
      expect(
        QuarkCookieSync.extractQuarkCookie(_account(auth: {
          'list': [
            {'name': '__pus', 'value': 'a'},
            {'name': '__puus', 'value': 'b'},
          ],
        })),
        '__pus=a; __puus=b',
      );
    });

    test('无 __puus / 空值 / 仅子串出现 一律提取不到', () {
      expect(
        QuarkCookieSync.extractQuarkCookie(
            _account(auth: const {'cookies': '__pus=a; stoken=b'})),
        isNull,
      );
      expect(
        QuarkCookieSync.extractQuarkCookie(
            _account(auth: const {'cookies': '__pus=a; __puus='})),
        isNull,
      );
      expect(QuarkCookieSync.hasPuus('x=__puus; __pus=a'), isFalse);
      expect(QuarkCookieSync.extractQuarkCookie(null), isNull);
    });
  });

  group('同步：路径/内容/幂等/清理', () {
    late Directory base;
    late File target;

    setUp(() async {
      base = await Directory.systemTemp.createTemp('quark_sync_test');
      target = File('${base.path}/${QuarkCookieSync.relativePath}');
    });
    tearDown(() async {
      if (await base.exists()) await base.delete(recursive: true);
    });

    test('已登录写入 <base>/aowu/quark.cookie 纯 cookie 串，重复同步幂等',
        () async {
      expect(QuarkCookieSync.relativePath, 'aowu/quark.cookie');
      expect(
        await QuarkCookieSync.sync(account: _account(), baseDir: base),
        QuarkCookieSyncResult.written,
      );
      expect(await target.readAsString(), _cookie);
      expect(
        await QuarkCookieSync.sync(account: _account(), baseDir: base),
        QuarkCookieSyncResult.unchanged,
      );
      // 内容不一致（换账号/刷新）才重写
      const next = '__pus=c; __puus=d';
      expect(
        await QuarkCookieSync.sync(
          account: _account(auth: const {'cookies': next}),
          baseDir: base,
        ),
        QuarkCookieSyncResult.written,
      );
      expect(await target.readAsString(), next);
    });

    test('失效清理文件；登出（无账号+clear）清理；无账号默认保留 jar 原生',
        () async {
      await QuarkCookieSync.sync(account: _account(), baseDir: base);
      expect(await target.exists(), isTrue);
      expect(
        await QuarkCookieSync.sync(
            account: _account(invalid: true), baseDir: base),
        QuarkCookieSyncResult.cleared,
      );
      expect(await target.exists(), isFalse);

      await QuarkCookieSync.sync(account: _account(), baseDir: base);
      // 启动/点集兜底的无账号同步不删（jar 配置中心原生登录）
      expect(
        await QuarkCookieSync.sync(account: null, baseDir: base),
        QuarkCookieSyncResult.keptNoAccount,
      );
      expect(await target.exists(), isTrue);
      // 壳子登出动作才清理
      expect(
        await QuarkCookieSync.sync(
            account: null, baseDir: base, clearWhenNoAccount: true),
        QuarkCookieSyncResult.cleared,
      );
      expect(await target.exists(), isFalse);
    });

    test('已登录但凭据无 __puus：不写、不覆盖已有文件', () async {
      await target.parent.create(recursive: true);
      await target.writeAsString('__pus=jar; __puus=jar-native');
      expect(
        await QuarkCookieSync.sync(
          account: _account(auth: const {'cookies': '__pus=a; stoken=b'}),
          baseDir: base,
        ),
        QuarkCookieSyncResult.noPuus,
      );
      expect(await target.readAsString(), '__pus=jar; __puus=jar-native');
    });

    test('cookie 原文不进日志（诊断行只记结果形态）', () async {
      LogSettings.setEnabled(true);
      LogBus.instance
        ..collectPaused = false
        ..clear();
      addTearDown(() {
        LogBus.instance.clear();
        LogSettings.setEnabled(false);
      });
      await QuarkCookieSync.sync(account: _account(), baseDir: base);
      await QuarkCookieSync.sync(
          account: _account(invalid: true), baseDir: base);
      final text = LogBus.instance
          .snapshot()
          .map((r) => '${r.message} ${r.detail ?? ''}')
          .join('\n');
      expect(text.contains('puus-secret-value'), isFalse);
      expect(text.contains('pus-value'), isFalse);
    });
  });


  group('方案A：接管开关门控同步', () {
    late Directory base;
    late File target;
    late File marker;

    setUp(() async {
      base = await Directory.systemTemp.createTemp('quark_switch_test');
      target = File('${base.path}/${QuarkCookieSync.relativePath}');
      marker = File('${base.path}/${QuarkCookieSync.markerRelativePath}');
    });
    tearDown(() async {
      if (await base.exists()) await base.delete(recursive: true);
    });

    test('开关关不写；无文件时跳过', () async {
      expect(
        await QuarkCookieSync.sync(
            account: _account(), baseDir: base, takeoverOn: false),
        QuarkCookieSyncResult.skippedTakeoverOff,
      );
      expect(await target.exists(), isFalse);
    });

    test('开时写+落 marker 指纹（不含原文）；关时删文件与 marker', () async {
      expect(
        await QuarkCookieSync.sync(
            account: _account(), baseDir: base, takeoverOn: true),
        QuarkCookieSyncResult.written,
      );
      expect(await marker.exists(), isTrue);
      final markerText = await marker.readAsString();
      expect(markerText.startsWith('sha256:'), isTrue);
      expect(markerText.contains('puus-secret-value'), isFalse);

      expect(
        await QuarkCookieSync.sync(
            account: _account(), baseDir: base, takeoverOn: false),
        QuarkCookieSyncResult.cleared,
      );
      expect(await target.exists(), isFalse);
      expect(await marker.exists(), isFalse);

      // 再开恢复写入（关→开立即同步的同一路径）
      expect(
        await QuarkCookieSync.sync(
            account: _account(), baseDir: base, takeoverOn: true),
        QuarkCookieSyncResult.written,
      );
      expect(await target.readAsString(), _cookie);
    });

    test('旧版无 marker 文件：内容与壳子 cookie 一致认领删除', () async {
      await target.parent.create(recursive: true);
      await target.writeAsString(_cookie);
      expect(
        await QuarkCookieSync.sync(
            account: _account(), baseDir: base, takeoverOn: false),
        QuarkCookieSyncResult.cleared,
      );
      expect(await target.exists(), isFalse);
    });

    test('旧版无 marker 文件：开时幂等认领补 marker，之后关可删', () async {
      await target.parent.create(recursive: true);
      await target.writeAsString(_cookie);
      expect(
        await QuarkCookieSync.sync(
            account: _account(), baseDir: base, takeoverOn: true),
        QuarkCookieSyncResult.unchanged,
      );
      expect(await marker.exists(), isTrue);
      expect(
        await QuarkCookieSync.sync(
            account: null, baseDir: base, takeoverOn: false),
        QuarkCookieSyncResult.cleared,
      );
      expect(await target.exists(), isFalse);
    });

    test('jar 原生登录（内容不同、无 marker）关时不误删', () async {
      await target.parent.create(recursive: true);
      await target.writeAsString('__pus=jar; __puus=jar-native');
      expect(
        await QuarkCookieSync.sync(
            account: _account(), baseDir: base, takeoverOn: false),
        QuarkCookieSyncResult.keptNativeLogin,
      );
      expect(await target.readAsString(), '__pus=jar; __puus=jar-native');
    });

    test('登出清理不受开关门控：关时登出照删文件与 marker', () async {
      await QuarkCookieSync.sync(
          account: _account(), baseDir: base, takeoverOn: true);
      expect(
        await QuarkCookieSync.sync(
          account: null,
          baseDir: base,
          clearWhenNoAccount: true,
          takeoverOn: false,
        ),
        QuarkCookieSyncResult.cleared,
      );
      expect(await target.exists(), isFalse);
      expect(await marker.exists(), isFalse);
    });

    test('开关关跳过/删除各记一行 pan 日志且不含 cookie 原文', () async {
      LogSettings.setEnabled(true);
      LogBus.instance
        ..collectPaused = false
        ..clear();
      addTearDown(() {
        LogBus.instance.clear();
        LogSettings.setEnabled(false);
      });
      await QuarkCookieSync.sync(
          account: _account(), baseDir: base, takeoverOn: false);
      await QuarkCookieSync.sync(
          account: _account(), baseDir: base, takeoverOn: true);
      await QuarkCookieSync.sync(
          account: _account(), baseDir: base, takeoverOn: false);
      final text = LogBus.instance
          .snapshot()
          .map((r) => '${r.message} ${r.detail ?? ''}')
          .join('\n');
      expect(text.contains('夸克接管开关已关闭，跳过 cookie 同步'), isTrue);
      expect(text.contains('夸克接管开关已关闭，已删除同步的'), isTrue);
      expect(text.contains('puus-secret-value'), isFalse);
    });
  });

  group('时机钩子源码契约', () {
    test('PanStore 变更汇口 + 启动 + 点集前兜底三处都在', () {
      final store = _src('lib/services/pan/pan_store.dart');
      expect(store.contains('QuarkCookieSync.sync(account: account)'),
          isTrue);
      expect(store.contains('clearWhenNoAccount: true'), isTrue);
      expect(
        _src('lib/main.dart')
            .contains('unawaited(QuarkCookieSync.syncFromStore());'),
        isTrue,
      );
      expect(
        _src('lib/services/t4/play_resolver.dart')
            .contains('await QuarkCookieSync.syncFromStore();'),
        isTrue,
      );
      // 方案 A：接管开关切换（含一键全开/全关）触发同步门控，
      // 同步内部现读夸克接管开关
      expect(store.contains('unawaited(QuarkCookieSync.syncFromStore());'),
          isTrue);
      expect(
        _src('lib/services/pan/quark_cookie_sync.dart')
            .contains("PanStore.instance.rawTakeover('quark')"),
        isTrue,
      );
    });

    test('同步模块不把 cookie 插值进日志、不读 jar 凭据文件内容外传', () {
      final s = _src('lib/services/pan/quark_cookie_sync.dart');
      // 诊断行均为固定文案：不得出现 cookie 变量插值
      expect(s.contains(r'${cookie}'), isFalse);
      expect(s.contains(r'$cookie'), isFalse);
      // 只写 quark.cookie，不碰 quark.auth（jar 默认/用户自设）
      expect(s.contains("'aowu/quark.cookie'"), isTrue);
      expect(s.contains('quark.auth\''), isFalse);
    });
  });
}
