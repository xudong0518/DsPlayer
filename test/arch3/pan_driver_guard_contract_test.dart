// 网盘驱动「随时打开软件，随时能进」前台看护契约（2026-12-25）：
// 服务可用性不能再只靠冷启动 autoStartAll 一次 + 进页被动自愈，
// 必须有回前台复验、前台周期看护、客户端传输失败自动重试三层。
import 'dart:io' show File;

import 'package:ds_player/services/pan/pan_driver_guard.dart';
import 'package:flutter_test/flutter_test.dart';

const _guard = 'lib/services/pan/pan_driver_guard.dart';
const _bootstrap = 'lib/services/pan/pan_driver_bootstrap.dart';
const _client = 'lib/services/pan/pan_driver_client.dart';
const _main = 'lib/main.dart';
const _tab = 'lib/pages/settings/pan/pan_builtin_tab.dart';
const _sheet = 'lib/pages/settings/pan/pan_login_sheet.dart';

void main() {
  test('看护常量：20s 周期、3s 节流、45s 自愈上限', () {
    expect(PanDriverGuard.checkInterval, const Duration(seconds: 20));
    expect(PanDriverGuard.minCheckGap, const Duration(seconds: 3));
    expect(PanDriverGuard.ensureTimeout, const Duration(seconds: 45));
    expect(PanDriverGuard.installed, isFalse,
        reason: '契约测试不启动真实定时器');
  });

  test('guard：回前台钩子、前台周期看护、单飞自愈、冷启动首检', () {
    final s = File(_guard).readAsStringSync();
    expect(s.contains('static void install()'), isTrue);
    expect(s.contains('static void onResume()'), isTrue);
    expect(s.contains('static void onPause()'), isTrue);
    expect(s.contains('Timer.periodic(checkInterval'), isTrue);
    expect(s.contains("Timer(const Duration(seconds: 4)"), isTrue);
    expect(s.contains('static Future<bool>? _inflight'), isTrue);
    expect(s.contains('Future<bool> ensureReady({bool force = false})'), isTrue);
    expect(s.contains('PanDriverBootstrap.ensure()'), isTrue);
    expect(s.contains('PanDriverBootstrap.isServiceReady()'), isTrue);
    expect(s.contains('_foreground'), isTrue);
    // 健康时绝不重启服务：服务端 flows 是内存 Map，重启即 flow_expired
    expect(s.contains('if (await isReady()) return true;'), isTrue);
    expect(s.contains('if (await isReady()) return;'), isTrue);
  });

  test('主入口：install + onResume/onPause 生命周期挂载', () {
    final s = File(_main).readAsStringSync();
    expect(s.contains("import 'package:ds_player/services/pan/pan_driver_guard.dart';"),
        isTrue);
    expect(s.contains('PanDriverGuard.install();'), isTrue);
    expect(s.contains('PanDriverGuard.onResume();'), isTrue);
    expect(s.contains('PanDriverGuard.onPause();'), isTrue);
    final resume = s.substring(s.indexOf('onResume: () {'));
    expect(resume.substring(0, 300).contains('PanDriverGuard.onResume();'), isTrue);
  });

  test('就绪口径统一：/health + token 双检，不信任 statusOf', () {
    final b = File(_bootstrap).readAsStringSync();
    expect(b.contains('static Future<bool> isServiceReady()'), isTrue);
    expect(b.contains('PanDriverClient.instance.isHealthy()'), isTrue);
    expect(b.contains('PanDriverClient.resolveEndpoint()'), isTrue);
    expect(b.contains('if (await isServiceReady())'), isTrue);
    expect(b.contains('ready = await isServiceReady();'), isTrue);

    final g = File(_guard).readAsStringSync();
    expect(g.contains('static Future<bool> isReady() =>'), isTrue);
    // statusOf / adoptOrphans 的假 running 一律不进判定（只做文本说明，不调用）
    expect(g.contains('ServiceManager.statusOf('), isFalse);
    expect(b.contains('st != BinaryPluginStatus.running'), isFalse);
  });

  test('客户端：传输失败触发自愈并自动重试一次', () {
    final s = File(_client).readAsStringSync();
    expect(s.contains('static Future<void> Function()? onTransportFailure;'), isTrue);
    expect(s.contains('static bool _retryable(PanDriverException e)'), isTrue);
    expect(s.contains("e.code == 'connect_failed'"), isTrue);
    expect(s.contains("e.code == 'service_missing'"), isTrue);
    expect(s.contains("e.code == 'token_missing'"), isTrue);
    expect(s.contains('Future<dynamic> _requestOnce('), isTrue);
    expect(s.contains('await hook().timeout('), isTrue);
    // 只重试一次，避免失败请求无限放大
    expect('_requestOnce(method, path'.allMatches(s).length, 2);

    final g = File(_guard).readAsStringSync();
    expect(g.contains('PanDriverClient.onTransportFailure = () async {'), isTrue);
    // 回调体内必须 await 自愈完成，不能 unawaited 让重试继续撞死端口
    final cb = g.substring(g.indexOf('onTransportFailure = ()'),
        g.indexOf('Timer.periodic(checkInterval'));
    expect(cb.contains('await ensureReady();'), isTrue);
    expect(cb.contains('unawaited('), isFalse);
  });

  test('卸载网盘驱动服务后：看护不自动装回，管理页只剩自建网盘', () {
    final g = File(_guard).readAsStringSync();
    // ensureReady 与周期看护都必须先挡「服务未注册」，否则
    // PanDriverBootstrap.ensure() 未确认下载时只返回 needRuntime
    expect(g.contains('if (!await PanDriverBootstrap.isInstalled())'), isTrue);
    expect(g.contains('_doEnsure()'), isTrue);

    final m = File('lib/pages/settings/pan_manage_page.dart').readAsStringSync();
    expect(m.contains('PanDriverBootstrap.isInstalled'), isTrue);
    expect(m.contains('driverInstalledCheck'), isTrue);
    expect(m.contains('TabController(\n        length: length,'), isTrue);
    expect(m.contains('bottom: hasBuiltin'), isTrue);
    expect(m.contains(': const PageFirstFocus(child: _SelfBuiltTab()),'), isTrue);
    expect(m.contains('didChangeAppLifecycleState'), isTrue);
    // 未安装时绝不构建内置页（避免未确认就触发市场安装提示）
    expect(m.contains('body: hasBuiltin'), isTrue);
  });

  test('网盘入口：管理页与登录弹窗都走真实就绪口径', () {
    final t = File(_tab).readAsStringSync();
    expect(t.contains('PanDriverGuard.isReady()'), isTrue);
    expect(t.contains('PanDriverGuard.ensureReady(force: true)'), isTrue);
    // 旧逻辑只在 stopped/crashed 才 start，假 running 永久不重启
    expect(t.contains('st == BinaryPluginStatus.stopped'), isFalse);
    expect(t.contains('binary_plugin_model.dart'), isFalse);

    final d = File(_sheet).readAsStringSync();
    expect(d.contains('PanDriverGuard.ensureReady(force: true)'), isTrue);
    expect(d.contains('PanDriverBootstrap.ensure('), isTrue);
  });
}
