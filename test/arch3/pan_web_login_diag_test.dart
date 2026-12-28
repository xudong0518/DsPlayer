// 网盘登录 WebView 跳转前诊断/时序/协议校验契约（2026-12-26）：
// ① 跳转前等待 stdout 端口捕获 + env.PORT/TCP 探活回写 + resolveEndpoint 就绪；
// ② 校验 http/https 协议与本地回环端口一致，不允许错配；
// ③ 识别是否误入兜底 5870 分支；
// ④ 日志脱敏，绝不打印 token / 密码等敏感参数值；
// ⑤ 网页登录页主帧/子资源加载错误分离，子资源错误不再误报「网页加载失败」。
import 'dart:io' show File;

import 'package:ds_player/services/binary_plugin/service_manager.dart';
import 'package:ds_player/services/pan/pan_login_diag.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/test_env.dart';

const _diag = 'lib/services/pan/pan_login_diag.dart';
const _sheet = 'lib/pages/settings/pan/pan_login_sheet.dart';
const _web = 'lib/pages/settings/pan/pan_web_login_page.dart';
const _bootstrap = 'lib/services/pan/pan_driver_bootstrap.dart';
const _manager = 'lib/services/binary_plugin/service_manager.dart';

PanDriverRuntimeState _state({
  bool installed = true,
  String status = 'running',
  int? capturedPort = 45678,
  String? portSource = ServiceManager.portSourceStdout,
  String? capturedScheme = 'http',
  String? envPortRaw = '45678',
  int? envPort = 45678,
  String? healthType = 'tcp',
  int? healthPort = 45678,
  String? endpointBaseUrl = 'http://127.0.0.1:45678',
  int? endpointPort = 45678,
  String? endpointScheme = 'http',
  bool hasToken = true,
}) =>
    PanDriverRuntimeState(
      installed: installed,
      status: status,
      capturedPort: capturedPort,
      portSource: portSource,
      capturedScheme: capturedScheme,
      envPortRaw: envPortRaw,
      envPort: envPort,
      healthType: healthType,
      healthPort: healthPort,
      endpointBaseUrl: endpointBaseUrl,
      endpointPort: endpointPort,
      endpointScheme: endpointScheme,
      hasToken: hasToken,
    );

void main() {
  setUpAll(() async {
    await initTestEnv();
  });

  test('validatePanWebUrl：仅允许 http/https，本地回环端口/协议必须与驱动一致', () {
    final ext = validatePanWebUrl('https://pan.quark.cn/?fr=pc');
    expect(ext.ok, isTrue);
    expect(ext.scheme, 'https');
    expect(ext.host, 'pan.quark.cn');
    expect(ext.port, 443);
    expect(ext.loopback, isFalse);
    expect(ext.reason, isEmpty);

    // 外网地址不受驱动本地端口/协议约束
    final extWithDriver =
        validatePanWebUrl('https://pan.baidu.com/s/1', driverPort: 5870);
    expect(extWithDriver.ok, isTrue);

    // 本地回环：端口与协议都匹配才放行
    final loopOk = validatePanWebUrl(
      'http://127.0.0.1:45678/login',
      driverPort: 45678,
      driverScheme: 'http',
    );
    expect(loopOk.ok, isTrue);
    expect(loopOk.loopback, isTrue);
    expect(loopOk.port, 45678);
    expect(
      validatePanWebUrl(
        'http://localhost:45678/login',
        driverPort: 45678,
        driverScheme: 'http',
      ).ok,
      isTrue,
    );

    // 旧端口的兜底地址（5870）不得放行到动态端口驱动
    final mismatch = validatePanWebUrl(
      'http://localhost:5870/login',
      driverPort: 45678,
      driverScheme: 'http',
    );
    expect(mismatch.ok, isFalse);
    expect(mismatch.reason, contains('5870'));
    expect(mismatch.reason, contains('45678'));
    expect(mismatch.reason, contains('不一致'));

    // 协议错配（http ↔ https）拒绝
    final protocolMismatch = validatePanWebUrl(
      'https://127.0.0.1:45678/login',
      driverPort: 45678,
      driverScheme: 'http',
    );
    expect(protocolMismatch.ok, isFalse);
    expect(protocolMismatch.reason, contains('协议'));
    expect(protocolMismatch.reason, contains('不匹配'));

    // 非 http/https 协议一律拒绝
    for (final raw in [
      '',
      '   ',
      'javascript:alert(1)',
      'file:///sdcard/login.html',
      'ftp://127.0.0.1/login',
      'https://',
    ]) {
      final r = validatePanWebUrl(raw);
      expect(r.ok, isFalse, reason: '应拒绝地址：$raw');
      expect(r.reason, isNotEmpty);
    }
  });

  test('sanitizeUrlForLog：普通登录 URL 保留，敏感 query 值 / userinfo 脱敏', () {
    expect(
      sanitizeUrlForLog('https://pan.quark.cn/?fr=pc'),
      'https://pan.quark.cn/?fr=pc',
    );
    final masked = sanitizeUrlForLog(
      'https://pan.baidu.com/login?token=abc123&password=p%40ss&code=xyz'
      '&keep=1&access_token=refresh999',
    );
    expect(masked, isNot(contains('abc123')));
    expect(masked, isNot(contains('p%40ss')));
    expect(masked, isNot(contains('xyz')));
    expect(masked, isNot(contains('refresh999')));
    expect(masked, contains('token=***'));
    expect(masked, contains('password=***'));
    expect(masked, contains('code=***'));
    expect(masked, contains('access_token=***'));
    expect(masked, contains('keep=1'));

    final userinfo =
        sanitizeUrlForLog('https://user:secret@pan.example.com/?pwd=123456');
    expect(userinfo, isNot(contains('secret')));
    expect(userinfo, isNot(contains('123456')));
    expect(userinfo, contains('https://***@pan.example.com/?pwd=***'));
  });

  test('evaluatePanDriverReadiness：配置写入/端口/协议/令牌一致性', () {
    final ok = evaluatePanDriverReadiness(_state());
    expect(ok.ok, isTrue);
    expect(ok.error, isEmpty);
    expect(ok.portConsistent, isTrue);
    expect(ok.protocolMatch, isTrue);
    expect(ok.fallbackDetected, isFalse);
    expect(ok.driverPort, 45678);
    expect(ok.driverScheme, 'http');

    // 端口捕获尚未完成（timing 修复前 WebView 抢跑的场景）
    final notCaptured = evaluatePanDriverReadiness(
      _state(capturedPort: null, portSource: null, capturedScheme: null),
    );
    expect(notCaptured.ok, isFalse);
    expect(notCaptured.error, contains('尚未捕获'));
    expect(notCaptured.error, contains('端口捕获尚未完成'));

    // env.PORT 仍是旧端口 5870
    final envStale = evaluatePanDriverReadiness(
      _state(envPortRaw: '5870', envPort: 5870),
    );
    expect(envStale.ok, isFalse);
    expect(envStale.portConsistent, isFalse);
    expect(envStale.error, contains('env.PORT=5870'));
    expect(envStale.error, contains('45678'));

    // TCP 健康检查目标未跟随真实端口
    final healthStale = evaluatePanDriverReadiness(
      _state(healthPort: 5870),
    );
    expect(healthStale.ok, isFalse);
    expect(healthStale.error, contains('TCP 探活配置'));
    final healthTypeWrong = evaluatePanDriverReadiness(
      _state(healthType: 'http'),
    );
    expect(healthTypeWrong.ok, isFalse);
    expect(healthTypeWrong.error, contains('TCP 探活配置'));

    // resolveEndpoint 仍是旧端口
    final endpointStale = evaluatePanDriverReadiness(
      _state(
        endpointBaseUrl: 'http://127.0.0.1:5870',
        endpointPort: 5870,
      ),
    );
    expect(endpointStale.ok, isFalse);
    expect(endpointStale.portConsistent, isFalse);
    expect(endpointStale.error, contains('resolveEndpoint 端口 5870'));

    // 监听协议与客户端端点协议错配
    final protocolWrong = evaluatePanDriverReadiness(
      _state(capturedScheme: 'https', endpointScheme: 'http'),
    );
    expect(protocolWrong.ok, isFalse);
    expect(protocolWrong.protocolMatch, isFalse);
    expect(protocolWrong.error, contains('协议'));

    // 令牌未落盘
    final noToken = evaluatePanDriverReadiness(_state(hasToken: false));
    expect(noToken.ok, isFalse);
    expect(noToken.error, contains('令牌'));

    // 服务未运行 / 未安装
    final stopped = evaluatePanDriverReadiness(_state(status: 'stopped'));
    expect(stopped.ok, isFalse);
    expect(stopped.error, contains('未运行'));
    final missing = evaluatePanDriverReadiness(_state(installed: false));
    expect(missing.ok, isFalse);
    expect(missing.error, contains('未安装'));

    // 兜底 5870 分支：若配置/探活/端点全部一致则放行，但必须显式标记
    final fallback = evaluatePanDriverReadiness(_state(
      capturedPort: 5870,
      portSource: ServiceManager.portSourceFallback,
      capturedScheme: null,
      envPortRaw: '5870',
      envPort: 5870,
      healthPort: 5870,
      endpointBaseUrl: 'http://127.0.0.1:5870',
      endpointPort: 5870,
    ));
    expect(fallback.ok, isTrue);
    expect(fallback.fallbackDetected, isTrue);
  });

  test('ensurePanWebLoginReady：等待端口捕获+配置写入完成后再放行（修复时序）', () async {
    final stale = _state(
      capturedPort: null,
      portSource: null,
      capturedScheme: null,
      envPortRaw: '5870',
      envPort: 5870,
      healthPort: 5870,
      endpointBaseUrl: 'http://127.0.0.1:5870',
      endpointPort: 5870,
    );
    final valid = _state();
    var reads = 0;
    final report = await ensurePanWebLoginReady(
      rawUrl: 'https://pan.quark.cn/?fr=pc',
      waitTimeout: const Duration(milliseconds: 800),
      stateReader: () async {
        reads++;
        return reads <= 2 ? stale : valid;
      },
      healthChecker: () async => true,
      stage: '测试跳转前',
    );
    expect(reads, greaterThanOrEqualTo(3));
    expect(report.ok, isTrue, reason: report.error);
    expect(report.healthy, isTrue);
    expect(report.driverPort, 45678);
    expect(report.state.capturedPort, 45678);
    expect(report.state.envPort, 45678);
    expect(report.state.portSource, ServiceManager.portSourceStdout);
    expect(report.readiness.portConsistent, isTrue);
    expect(report.readiness.protocolMatch, isTrue);
    expect(report.url.ok, isTrue);
  });

  test('ensurePanWebLoginReady：超时仍未就绪则失败且不通过健康检查放行', () async {
    var healthCalls = 0;
    final report = await ensurePanWebLoginReady(
      rawUrl: 'https://pan.quark.cn/?fr=pc',
      waitTimeout: const Duration(milliseconds: 150),
      stateReader: () async => _state(
        capturedPort: null,
        portSource: null,
        capturedScheme: null,
        endpointBaseUrl: 'http://127.0.0.1:5870',
        endpointPort: 5870,
      ),
      healthChecker: () async {
        healthCalls++;
        return true;
      },
      stage: '测试超时前',
    );
    expect(report.ok, isFalse);
    expect(report.healthy, isFalse);
    expect(report.error, contains('尚未捕获'));
    expect(healthCalls, 0, reason: '端口未捕获时不得用 /health 放行');
  });

  test('ensurePanWebLoginReady：健康检查失败 / URL 端口协议错配 / 非法 URL 均拒绝', () async {
    // /health 不通过
    final unhealthy = await ensurePanWebLoginReady(
      rawUrl: 'https://pan.quark.cn/?fr=pc',
      waitTimeout: const Duration(milliseconds: 50),
      stateReader: () async => _state(),
      healthChecker: () async => false,
      stage: '测试健康前',
    );
    expect(unhealthy.ok, isFalse);
    expect(unhealthy.healthy, isFalse);
    expect(unhealthy.error, contains('健康检查未通过'));

    // 本地地址端口与捕获端口不一致
    var healthCalls = 0;
    final portMismatch = await ensurePanWebLoginReady(
      rawUrl: 'http://127.0.0.1:5870/login',
      waitTimeout: const Duration(milliseconds: 50),
      stateReader: () async => _state(),
      healthChecker: () async {
        healthCalls++;
        return true;
      },
      stage: '测试端口前',
    );
    expect(portMismatch.ok, isFalse);
    expect(portMismatch.url.ok, isFalse);
    expect(portMismatch.error, contains('不一致'));
    expect(healthCalls, 0);

    // 基础 URL 非法：不等待、不做健康检查
    var reads = 0;
    final badUrl = await ensurePanWebLoginReady(
      rawUrl: 'javascript:alert(1)',
      waitTimeout: const Duration(milliseconds: 500),
      stateReader: () async {
        reads++;
        return _state();
      },
      healthChecker: () async {
        healthCalls++;
        return true;
      },
      stage: '测试非法地址前',
    );
    expect(badUrl.ok, isFalse);
    expect(badUrl.url.ok, isFalse);
    expect(badUrl.error, contains('协议'));
    expect(reads, 1, reason: 'URL 非法不应轮询等待端口');
    expect(healthCalls, 0);
  });

  test('源码契约：跳转前打印四要素 + 时序门控 + 协议校验 + 主/子帧错误分离', () {
    final sheet = File(_sheet).readAsStringSync();
    expect(sheet, contains('await ensurePanWebLoginReady('));
    expect(sheet, contains('登录跳转前'));
    expect(sheet, contains('登录路由正常：'));

    final web = File(_web).readAsStringSync();
    expect(web, contains('validatePanWebUrl('));
    expect(web, contains('WebView完整加载URL='));
    expect(web, contains('ensurePanWebLoginReady('));
    expect(web, contains('onReceivedError main=\$isMain'));
    expect(web, contains('if (!isMain) return;'));
    expect(web, contains('sanitizeUrlForLog('));
    expect(web, contains('_preflightError'));
    expect(web, contains('c.loadUrl(urlRequest:'));

    final diag = File(_diag).readAsStringSync();
    expect(diag, contains('捕获端口='));
    expect(diag, contains('写入env.PORT='));
    expect(diag, contains('resolveEndpoint baseUrl='));
    expect(diag, contains('hasToken='));
    expect(diag, isNot(contains('Bearer')));
    expect(diag, contains('回退5870='));
    expect(diag, contains('兜底 5870 分支'));

    final boot = File(_bootstrap).readAsStringSync();
    expect(boot, contains('st == BinaryPluginStatus.starting'));
    expect(boot, contains('mayStillCapturing'));

    final sm = File(_manager).readAsStringSync();
    expect(sm, contains('portSourceOf'));
    expect(sm, contains('capturedSchemeOf'));
    expect(sm, contains('parsePanDriverListen'));
  });
}
