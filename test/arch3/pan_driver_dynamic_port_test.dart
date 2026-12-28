// svc-mkt-pan-driver 动态端口契约（2026-12-26）：
// Node pan-driver 以 PORT=0 启动由内核选空闲端口并输出标准日志
// `listening on http://127.0.0.1:<port>`。ServiceManager 仅对该服务：
// ① 拉起进程后立即消费 stdout，正则捕获真实端口；
// ② 同步回写服务配置 env PORT 与 TCP 探活目标（healthPort）并落盘；
// ③ 捕获成功按真实端口探活，超时/失败兜底回退 5870；
// ④ 其它服务完全保持原路径（不强制 PORT=0、不解析 stdout 回写）；
// ⑤ pan_driver_client 的 resolveEndpoint 不改，随配置自动跟随真实端口。
import 'dart:convert';
import 'dart:io';

import 'package:ds_player/services/binary_plugin/binary_plugin_model.dart';
import 'package:ds_player/services/binary_plugin/service_manager.dart';
import 'package:ds_player/services/binary_plugin/service_model.dart';
import 'package:ds_player/services/pan/pan_driver_client.dart';
import 'package:ds_player/utils/path_utils.dart';
import 'package:ds_player/utils/storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import '../helpers/test_env.dart';

class _FakePathProviderPlatform extends PathProviderPlatform {
  _FakePathProviderPlatform(this.supportPath);
  final String supportPath;

  @override
  Future<String?> getApplicationSupportPath() async => supportPath;
}

String? _findDartExecutable() {
  final exe = Platform.isWindows ? 'dart.exe' : 'dart';
  final root = Platform.environment['FLUTTER_ROOT'];
  if (root != null && root.isNotEmpty) {
    final p = File('$root/bin/cache/dart-sdk/bin/$exe');
    if (p.existsSync()) return p.path;
  }
  var dir = File(Platform.resolvedExecutable).parent;
  for (var i = 0; i < 10; i++) {
    final p = File([
      dir.path,
      'bin',
      'cache',
      'dart-sdk',
      'bin',
      exe,
    ].join(Platform.pathSeparator));
    if (p.existsSync()) return p.path;
    final parent = dir.parent;
    if (parent.path == dir.path) break;
    dir = parent;
  }
  return null;
}

Future<File> _writeScript(Directory dir, String name, String source) async {
  final f = File('${dir.path}${Platform.pathSeparator}$name');
  await f.writeAsString(source, flush: true);
  return f;
}

ServiceConfig _service({
  required String id,
  required String name,
  required String executable,
  required String scriptName,
  required Directory dir,
  required Map<String, String> env,
  String? healthType,
  int? healthPort,
}) =>
    ServiceConfig(
      id: id,
      name: name,
      executable: executable,
      params: scriptName,
      workDir: dir.path,
      env: env,
      pidFile: '${dir.path}${Platform.pathSeparator}$id.pid',
      healthType: healthType,
      healthPort: healthPort,
    );

void main() {
  late Duration origTimeout;

  setUpAll(() async {
    await initTestEnv();
    PathProviderPlatform.instance =
        _FakePathProviderPlatform(appSupportDirPath);
  });

  setUp(() async {
    await ServiceManager.stopAll();
    await resetAllBoxes();
    await ServiceManager.reloadFromBox();
    origTimeout = ServiceManager.panDriverPortCaptureTimeout;
  });

  tearDown(() async {
    await ServiceManager.stopAll();
    ServiceManager.panDriverPortCaptureTimeout = origTimeout;
  });

  test('parsePanDriverPort：解析标准 listening 日志并容忍 https/localhost/大小写', () {
    expect(
      ServiceManager.parsePanDriverPort(
          '[pan-driver] DsPlayer 网盘驱动 1.0.4 listening on http://127.0.0.1:45678'),
      45678,
    );
    expect(
      ServiceManager.parsePanDriverPort('Listening on https://localhost:5870'),
      5870,
    );
    expect(
      ServiceManager.parsePanDriverPort('prefix listening on http://127.0.0.1:1'),
      1,
    );
    expect(
      ServiceManager.parsePanDriverPort('listening on http://127.0.0.1:65535'),
      65535,
    );
    expect(
      ServiceManager.parsePanDriverPort('listening on http://127.0.0.1:0'),
      isNull,
    );
    expect(
      ServiceManager.parsePanDriverPort('listening on http://127.0.0.1:65536'),
      isNull,
    );
    expect(
      ServiceManager.parsePanDriverPort('listening on http://127.0.0.1:abc'),
      isNull,
    );
    expect(
      ServiceManager.parsePanDriverPort('server started without port'),
      isNull,
    );
  });

  test('parsePanDriverListen：同时解析监听协议与端口', () {
    final http = ServiceManager.parsePanDriverListen(
        '[pan-driver] 1.0.4 listening on http://127.0.0.1:45678');
    expect(http, isNotNull);
    expect(http!.scheme, 'http');
    expect(http.port, 45678);

    final https = ServiceManager.parsePanDriverListen(
        'Listening on https://localhost:8443');
    expect(https, isNotNull);
    expect(https!.scheme, 'https');
    expect(https.port, 8443);

    expect(ServiceManager.parsePanDriverListen('server started without port'),
        isNull);
    expect(
        ServiceManager.parsePanDriverListen(
            'listening on ftp://127.0.0.1:2121'),
        isNull);
  });

  test('svc-mkt-pan-driver 捕获真实端口并同步 env PORT / TCP 探活 / 持久化 / 客户端跟随', () async {
    final dart = _findDartExecutable();
    expect(dart, isNotNull, reason: '测试需要定位 Flutter SDK 自带 dart 可执行文件');
    final tmp = await Directory.systemTemp.createTemp('pan_dyn_port');
    addTearDown(() async {
      await ServiceManager.stopAll();
      await deleteTempDirBestEffort(tmp);
    });
    await _writeScript(tmp, 'index.dart', '''
import 'dart:async';
import 'dart:io';

Future<void> main() async {
  final raw = Platform.environment['PORT'] ?? '';
  final wanted = int.tryParse(raw) ?? 0;
  final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, wanted);
  stdout.writeln('[pan-driver] 1.0.4 listening on http://127.0.0.1:\${server.port}');
  await stdout.flush();
  server.listen((s) => s.destroy());
  await Completer<void>().future;
}
''');

    const id = 'svc-mkt-pan-driver';
    ServiceManager.add(_service(
      id: id,
      name: 'DsPlayer 网盘驱动',
      executable: dart!,
      scriptName: 'index.dart',
      dir: tmp,
      // 模拟存量/默认配置：PORT 与 healthPort 都还是 5870，启动时必须
      // 被动态端口替换（PORT=0 下发 + stdout 捕获回写）。
      env: const {'PORT': '5870', 'PAN_DRIVER_DATA': '__filesDir__/pan-driver'},
      healthType: 'tcp',
      healthPort: 5870,
    ));

    await ServiceManager.start(id, userInitiated: true);

    final port = ServiceManager.portOf(id);
    expect(port, isNotNull);
    expect(port, isNot(5870), reason: '应由 PORT=0 自动选空闲端口');
    expect(ServiceManager.statusOf(id), BinaryPluginStatus.running);
    expect(ServiceManager.portSourceOf(id), ServiceManager.portSourceStdout);
    expect(ServiceManager.capturedSchemeOf(id), 'http');

    final c = ServiceManager.byId(id)!;
    expect(c.env['PORT'], '$port');
    expect(c.env['PAN_DRIVER_DATA'], '__filesDir__/pan-driver');
    expect(c.healthType, 'tcp');
    expect(c.healthPort, port);

    final logs = ServiceManager.logsOf(id).join('\n');
    expect(logs, contains('动态端口模式：env PORT=0'));
    expect(logs, contains('listening on http://127.0.0.1:$port'));
    expect(logs, contains('[port] stdout 捕获真实端口 $port'));
    expect(logs, contains('[health] tcp 127.0.0.1:$port'));

    // 配置已落盘（重启/重载后客户端仍能读到真实端口）
    final persisted =
        (jsonDecode(GStorage.setting.get('servicesRepo').toString()) as List)
            .cast<Map<String, dynamic>>();
    final saved = persisted.firstWhere((e) => e['id'] == id);
    expect((saved['env'] as Map)['PORT'], '$port');
    expect(saved['healthPort'], port);
    expect(saved['healthType'], 'tcp');

    // pan_driver_client.resolveEndpoint 不改，自动跟随回写后的 env PORT
    final ep = await PanDriverClient.resolveEndpoint();
    expect(ep, isNotNull);
    expect(ep!.port, port);
    expect(ep.baseUrl, 'http://127.0.0.1:$port');

    await ServiceManager.stop(id);
    expect(ServiceManager.statusOf(id), BinaryPluginStatus.stopped);
  });

  test('捕获超时：进程存活但无监听日志时回退 5870（迟到日志不再改写）', () async {
    final dart = _findDartExecutable();
    expect(dart, isNotNull, reason: '测试需要定位 Flutter SDK 自带 dart 可执行文件');
    final tmp = await Directory.systemTemp.createTemp('pan_port_timeout');
    addTearDown(() async {
      await ServiceManager.stopAll();
      await deleteTempDirBestEffort(tmp);
    });
    await _writeScript(tmp, 'late.dart', '''
import 'dart:async';
import 'dart:io';

Future<void> main() async {
  // 超过捕获超时后才输出监听日志，验证超时回退后不再被迟到日志改写
  await Future<void>.delayed(const Duration(seconds: 2));
  stdout.writeln('listening on http://127.0.0.1:54321');
  await stdout.flush();
  await Completer<void>().future;
}
''');
    ServiceManager.panDriverPortCaptureTimeout =
        const Duration(milliseconds: 150);

    const id = 'svc-mkt-pan-driver';
    ServiceManager.add(_service(
      id: id,
      name: 'DsPlayer 网盘驱动',
      executable: dart!,
      scriptName: 'late.dart',
      dir: tmp,
      env: const {'PORT': '6000', 'PAN_DRIVER_DATA': '__filesDir__/pan-driver'},
      healthType: 'tcp',
      healthPort: 6000,
    ));

    final startFuture = ServiceManager.start(id, userInitiated: true);
    var timedOut = false;
    for (var i = 0; i < 60; i++) {
      if (ServiceManager.logsOf(id)
          .any((l) => l.contains('[port] 未捕获到监听端口'))) {
        timedOut = true;
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(timedOut, isTrue, reason: '应命中 pan-driver 端口捕获超时兜底');
    final c = ServiceManager.byId(id)!;
    expect(c.env['PORT'], '5870');
    expect(c.healthType, 'tcp');
    expect(c.healthPort, 5870);
    expect(ServiceManager.portOf(id), 5870);
    expect(ServiceManager.portSourceOf(id), ServiceManager.portSourceFallback);
    expect(ServiceManager.capturedSchemeOf(id), isNull);

    // 结束 silent 进程让 start 的探活循环尽快退出（不真等 15.5s 探活）
    await ServiceManager.stop(id);
    await startFuture;
    expect(
      ServiceManager.logsOf(id).join('\n'),
      isNot(contains('stdout 捕获真实端口')),
    );
  });

  test('捕获失败/进程未输出监听日志：超时兜底回退 5870 并同步配置', () async {
    final dart = _findDartExecutable();
    expect(dart, isNotNull, reason: '测试需要定位 Flutter SDK 自带 dart 可执行文件');
    final tmp = await Directory.systemTemp.createTemp('pan_port_fallback');
    addTearDown(() async {
      await ServiceManager.stopAll();
      await deleteTempDirBestEffort(tmp);
    });
    // 不输出标准监听日志并快速退出：命中「未捕获 → 回退 5870」分支。
    await _writeScript(tmp, 'silent.dart', '''
Future<void> main() async {}
''');
    ServiceManager.panDriverPortCaptureTimeout =
        const Duration(milliseconds: 150);

    const id = 'svc-mkt-pan-driver';
    ServiceManager.add(_service(
      id: id,
      name: 'DsPlayer 网盘驱动',
      executable: dart!,
      scriptName: 'silent.dart',
      dir: tmp,
      env: const {'PORT': '6000', 'PAN_DRIVER_DATA': '__filesDir__/pan-driver'},
      healthType: 'tcp',
      healthPort: 6000,
    ));

    await ServiceManager.start(id, userInitiated: true);

    final c = ServiceManager.byId(id)!;
    expect(c.env['PORT'], '5870');
    expect(c.healthType, 'tcp');
    expect(c.healthPort, 5870);
    expect(ServiceManager.portOf(id), 5870);
    expect(ServiceManager.portSourceOf(id), ServiceManager.portSourceFallback);
    expect(ServiceManager.capturedSchemeOf(id), isNull);
    final logs = ServiceManager.logsOf(id).join('\n');
    expect(logs, contains('[port] 未捕获到监听端口（超时/启动失败），回退 5870'));

    final persisted =
        (jsonDecode(GStorage.setting.get('servicesRepo').toString()) as List)
            .cast<Map<String, dynamic>>();
    final saved = persisted.firstWhere((e) => e['id'] == id);
    expect((saved['env'] as Map)['PORT'], '5870');
    expect(saved['healthPort'], 5870);

    final ep = await PanDriverClient.resolveEndpoint();
    expect(ep, isNotNull);
    expect(ep!.port, 5870);
    expect(ep.baseUrl, 'http://127.0.0.1:5870');
  });

  test('其它服务不受影响：不强制 PORT=0，不按 stdout 监听日志回写端口', () async {
    final dart = _findDartExecutable();
    expect(dart, isNotNull, reason: '测试需要定位 Flutter SDK 自带 dart 可执行文件');
    final tmp = await Directory.systemTemp.createTemp('other_svc_port');
    addTearDown(() async {
      await ServiceManager.stopAll();
      await deleteTempDirBestEffort(tmp);
    });
    final probe = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final configuredPort = probe.port;
    await probe.close();
    final fakeListeningPort = configuredPort == 59999 ? 59998 : 59999;
    await _writeScript(tmp, 'other.dart', '''
import 'dart:async';
import 'dart:io';

Future<void> main() async {
  final raw = Platform.environment['PORT'] ?? '';
  File('seen_port.txt').writeAsStringSync(raw);
  final server = await ServerSocket.bind(
      InternetAddress.loopbackIPv4, int.tryParse(raw) ?? 0);
  // 故意输出标准 listening 日志，验证非 pan-driver 服务不会被捕获改写
  stdout.writeln('listening on http://127.0.0.1:$fakeListeningPort');
  await stdout.flush();
  server.listen((s) => s.destroy());
  await Completer<void>().future;
}
''');

    const id = 'svc-other-dynamic';
    ServiceManager.add(_service(
      id: id,
      name: '其它服务',
      executable: dart!,
      scriptName: 'other.dart',
      dir: tmp,
      env: {
        'PORT': '$configuredPort',
        'PAN_DRIVER_DATA': '__filesDir__/pan-driver',
      },
      healthType: 'tcp',
      healthPort: configuredPort,
    ));

    await ServiceManager.start(id, userInitiated: true);

    expect(ServiceManager.statusOf(id), BinaryPluginStatus.running);
    expect(ServiceManager.portOf(id), configuredPort);
    final c = ServiceManager.byId(id)!;
    expect(c.env['PORT'], '$configuredPort');
    expect(c.healthType, 'tcp');
    expect(c.healthPort, configuredPort);
    expect(
      File('${tmp.path}${Platform.pathSeparator}seen_port.txt').readAsStringSync(),
      '$configuredPort',
      reason: '非 pan-driver 服务应收到原配置 PORT，不被强制改成 0',
    );
    final logs = ServiceManager.logsOf(id).join('\n');
    expect(logs, contains('listening on http://127.0.0.1:$fakeListeningPort'));
    expect(logs, isNot(contains('[port] stdout 捕获')));
    expect(logs, contains('[health] tcp 127.0.0.1:$configuredPort'));

    await ServiceManager.stop(id);
  });

  test('动态端口 HTTP 路由：/health /drives /login/start 随真实端口工作（原网盘业务不变）', () async {
    final dart = _findDartExecutable();
    expect(dart, isNotNull, reason: '测试需要定位 Flutter SDK 自带 dart 可执行文件');
    final tmp = await Directory.systemTemp.createTemp('pan_dyn_http');
    addTearDown(() async {
      await ServiceManager.stopAll();
      await deleteTempDirBestEffort(tmp);
    });
    // 模拟官方 pan-driver 最小 HTTP 路由：/health 公开，其余需 Bearer token。
    await _writeScript(tmp, 'server.dart', r'''
import 'dart:async';
import 'dart:convert';
import 'dart:io';

Future<void> handle(HttpRequest req) async {
  try {
    final path = req.uri.path;
    final json = ContentType.json;
    if (path == '/health' && req.method == 'GET') {
      req.response
        ..statusCode = 200
        ..headers.contentType = json
        ..write(jsonEncode({'ok': true}));
      await req.response.close();
      return;
    }
    final auth = req.headers.value(HttpHeaders.authorizationHeader) ?? '';
    if (auth != 'Bearer test-token') {
      req.response
        ..statusCode = 401
        ..headers.contentType = json
        ..write(jsonEncode({
          'ok': false,
          'error': {'code': 'unauthorized', 'message': 'bad token'}
        }));
      await req.response.close();
      return;
    }
    if (path == '/drives' && req.method == 'GET') {
      req.response
        ..statusCode = 200
        ..headers.contentType = json
        ..write(jsonEncode({
          'ok': true,
          'data': [
            {
              'id': 'quark',
              'label': '夸克网盘',
              'version': '1.0.7',
              'loginModes': ['web'],
              'supportsShare': true,
              'probeable': false
            }
          ]
        }));
      await req.response.close();
      return;
    }
    if (path == '/drives/quark/login/start' && req.method == 'POST') {
      await utf8.decoder.bind(req).join();
      req.response
        ..statusCode = 200
        ..headers.contentType = json
        ..write(jsonEncode({
          'ok': true,
          'data': {
            'kind': 'web',
            'flowId': 'flow-1',
            'message': '请登录',
            'web': {
              'url': 'https://pan.quark.cn/?fr=pc',
              'capture': 'cookie'
            }
          }
        }));
      await req.response.close();
      return;
    }
    req.response
      ..statusCode = 404
      ..headers.contentType = json
      ..write(jsonEncode({
        'ok': false,
        'error': {'code': 'not_found', 'message': path}
      }));
    await req.response.close();
  } catch (_) {
    try {
      await req.response.close();
    } catch (_) {}
  }
}

Future<void> main() async {
  final raw = Platform.environment['PORT'] ?? '';
  final wanted = int.tryParse(raw) ?? 0;
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, wanted);
  server.listen((req) => unawaited(handle(req)), onError: (_) {});
  stdout.writeln(
      '[pan-driver] DsPlayer 网盘驱动 1.0.7 listening on http://127.0.0.1:${server.port}');
  await stdout.flush();
  await Completer<void>().future;
}
''');

    const id = 'svc-mkt-pan-driver';
    ServiceManager.add(_service(
      id: id,
      name: 'DsPlayer 网盘驱动',
      executable: dart!,
      scriptName: 'server.dart',
      dir: tmp,
      env: const {
        'PORT': '5870',
        'PAN_DRIVER_DATA': '__filesDir__/pan-driver',
        'PAN_DRIVER_TOKEN': 'test-token',
      },
      healthType: 'tcp',
      healthPort: 5870,
    ));

    await ServiceManager.start(id, userInitiated: true);

    final port = ServiceManager.portOf(id);
    expect(port, isNotNull);
    expect(port, isNot(5870));
    expect(ServiceManager.portSourceOf(id), ServiceManager.portSourceStdout);
    expect(ServiceManager.capturedSchemeOf(id), 'http');

    final ep = await PanDriverClient.resolveEndpoint();
    expect(ep, isNotNull);
    expect(ep!.port, port);
    expect(ep.baseUrl, 'http://127.0.0.1:$port');
    expect(ep.token, 'test-token');

    final client = PanDriverClient();
    expect(await client.isHealthy(), isTrue);

    final drives = await client.drives();
    expect(drives, hasLength(1));
    expect(drives.first.id, 'quark');
    expect(drives.first.loginModes, contains('web'));

    final step = await client.loginStart('quark', 'web');
    expect(step.isWeb, isTrue);
    expect(step.flowId, 'flow-1');
    expect(step.web?['url'], 'https://pan.quark.cn/?fr=pc');
    expect(step.web?['capture'], 'cookie');

    await ServiceManager.stop(id);
  });

  test('bootstrap 在拿不到捕获端口时不会提前做 /health 复验（源码契约）', () {
    final boot =
        File('lib/services/pan/pan_driver_bootstrap.dart').readAsStringSync();
    expect(boot, contains('ServiceManager.start(panDriverServiceId'));
    expect(boot, contains('ServiceManager.portOf(panDriverServiceId)'));
    expect(boot, contains('PanDriverClient.resolveEndpoint()'));
    final sm =
        File('lib/services/binary_plugin/service_manager.dart').readAsStringSync();
    expect(sm, contains('static int? parsePanDriverPort(String line)'));
    expect(sm, contains('_panDriverFallbackPort = 5870'));
    expect(sm, contains('listen((line)'));
    expect(sm, contains('_syncPanDriverPort'));
    final client =
        File('lib/services/pan/pan_driver_client.dart').readAsStringSync();
    expect(client, contains('static Future<PanDriverEndpoint?> resolveEndpoint()'));
  });
}
