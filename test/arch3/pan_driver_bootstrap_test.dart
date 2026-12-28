// 网盘驱动「打不开登录页」根因修复契约（2026-12-25，2026-12-28 对齐
// 1.4.3 外置）：服务未安装时所有登录方式都拿不到 pan-driver 的
// login/start 步骤。驱动包不随 APK 内置，由 PanDriverBootstrap 经用户
// 确认后从官方市场安装 + 运行时下载 + 启动探活自愈。
import 'dart:io' show File;

import 'package:ds_player/services/pan/pan_driver_bootstrap.dart';
import 'package:ds_player/services/pan/pan_driver_client.dart';
import 'package:ds_player/services/plugin_market/market_manager.dart';
import 'package:flutter_test/flutter_test.dart';

const _bootstrapPath = 'lib/services/pan/pan_driver_bootstrap.dart';
const _dialogPath = 'lib/pages/settings/pan/pan_login_sheet.dart';
const _tabPath = 'lib/pages/settings/pan/pan_builtin_tab.dart';
const _webPath = 'lib/pages/settings/pan/pan_web_login_page.dart';

void main() {
  test('驱动包不内置：无资产登记，市场条目 id 对齐', () {
    expect(File('assets/pan/pan-driver-1.0.4.zip').existsSync(), isFalse,
        reason: '驱动包已外置，不应再随包分发');
    expect(
        File('pubspec.yaml').readAsStringSync().contains('- path: assets/pan/'),
        isFalse);
    expect(PanDriverBootstrap.marketEntryId, 'pan-driver');
    final s = File(_bootstrapPath).readAsStringSync();
    expect(s.contains('builtinAsset'), isFalse);
    expect(s.contains('rootBundle'), isFalse);
  });

  test('服务 id 与市场同款 serverServiceId 对齐，避免两套配置口径', () {
    expect(MarketManager.serverServiceId('pan-driver'), panDriverServiceId);
    expect(PanDriverBootstrap.runtimeId,
        isIn(['nodejs', 'nodejs-arm32', 'nodejs-win']));
  });

  test('自愈链路：市场安装需确认 → 运行时需确认 → 启动 → /health 复验', () {
    final s = File(_bootstrapPath).readAsStringSync();
    expect(s.contains('_installFromMarket(marketEntryId)'), isTrue);
    expect(s.contains('MarketManager.install('), isTrue);
    expect(s.contains('ServiceManager.start(panDriverServiceId'), isTrue);
    expect(s.contains('PanDriverClient.instance.isHealthy()'), isTrue);
    expect(s.contains('allowRuntimeDownload'), isTrue);
    expect(s.contains('MarketManager.refreshAll()'), isTrue);
    expect(s.contains('installedPluginNames()'), isTrue);
    // 驱动包与 31MB 运行时不得静默下载：默认 false，UI 点击后才 true
    expect(s.contains('bool allowRuntimeDownload = false'), isTrue);
    expect(s.contains('PanDriverBootstrapStatus.needRuntime'), isTrue);
    // 未确认时服务未注册也只返回 needRuntime，不触发市场下载
    final gate = s.indexOf('if (!allowRuntimeDownload)');
    final install = s.indexOf('_installFromMarket(marketEntryId)');
    expect(gate, greaterThanOrEqualTo(0));
    expect(gate, lessThan(install));
  });

  test('弹窗与网盘管理页给出可操作「一键修复」出口', () {
    final d = File(_dialogPath).readAsStringSync();
    expect(d.contains('PanDriverBootstrap.ensure('), isTrue);
    expect(d.contains('_ensureDriverForStart()'), isTrue);
    expect(d.contains("ValueKey('pan_login_fix_driver')"), isTrue);
    expect(d.contains("'pan.login.fixdriver'"), isTrue);
    expect(d.contains('一键安装并启动'), isTrue);

    final t = File(_tabPath).readAsStringSync();
    expect(t.contains('PanDriverBootstrap.ensure('), isTrue);
    expect(t.contains("ValueKey('pan_builtin_fix_driver')"), isTrue);
    expect(t.contains('一键修复网盘驱动'), isTrue);
  });

  test('网页登录：新导航重启看门狗，不留空白屏', () {
    final s = File(_webPath).readAsStringSync();
    final block = s.substring(s.indexOf('onLoadStart:'), s.indexOf('onLoadStop:'));
    expect(block.contains('_startWatchdog()'), isTrue);
    expect(block.contains('_watchdog?.cancel()'), isFalse);
  });

  test('再次打开 App 的服务状态自愈：强制重启 + 整链超时 + 令牌复验', () {
    final s = File(_bootstrapPath).readAsStringSync();
    expect(s.contains('static const Duration ensureTimeout'), isTrue);
    // 冷启动 adoptOrphans 会收养出「假 running」句柄（只有 pid 没有 proc），
    // /health 已失败却见 running 就跳过 start 是「点网页登录没反应」的根因
    expect(s.contains('st != BinaryPluginStatus.running'), isFalse);
    expect(s.contains('ServiceManager.stop(panDriverServiceId)'), isTrue);
    expect(s.contains('ServiceManager.start(panDriverServiceId'), isTrue);
    expect(s.contains('PanDriverClient.resolveEndpoint()'), isTrue);
    expect(s.contains('_running = null;'), isTrue);
    expect(s.contains('work().timeout('), isTrue);

    // 登录弹窗：任何异常/超时都归还 busy，杜绝所有按钮永久失效
    final d = File(_dialogPath).readAsStringSync();
    expect(d.contains('if (mounted) setState(() => _busy = false);'), isTrue);
    expect(d.contains('} finally {'), isTrue);

    // 网页登录页：服务重启导致 flow_expired 时重发 loginStart 并重载
    final w = File(_webPath).readAsStringSync();
    expect(w.contains("e.code == 'flow_expired'"), isTrue);
    expect(w.contains('unawaited(_restartFlow());'), isTrue);
    expect(w.contains("_lastAutoSig = '';"), isTrue);
    expect(w.contains('await _navigate();'), isTrue);
  });

  test('结果状态语义：ready 可登录，needRuntime 需确认下载', () {
    const ready = PanDriverBootstrapResult(
        PanDriverBootstrapStatus.ready, '网盘驱动已就绪');
    const need = PanDriverBootstrapResult(
        PanDriverBootstrapStatus.needRuntime, '需要运行时');
    expect(ready.ok, isTrue);
    expect(ready.needRuntime, isFalse);
    expect(need.ok, isFalse);
    expect(need.needRuntime, isTrue);
  });
}
