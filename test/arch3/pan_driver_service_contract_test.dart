// 市场网盘驱动服务探活修复契约（2026-12-24 用户实机日志）：
// pan-driver 的 server.json 声明 env（PORT=5870 + PAN_DRIVER_DATA），旧安装端
// 解析 manifest 时丢弃 env → 服务读 process.env.PORT 缺省 0 随机端口 45481，
// 宿主固定探活 5870 六轮 no → unhealthy。本契约锁四层防线：
// ① installServerPackage 消费 manifest.env（新装）；
// ② 存量服务更新时仅补齐 manifest 缺省 env（不覆盖用户已设值）；
// ③ ServiceManager.ensureLoaded 对存量 svc-mkt-pan-driver 迁移补 env；
// ④ ServiceLaunchPlan 缺 PORT 时以探活端口兜底注入（旧配置运行时自救）。
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart' as archive;
import 'package:ds_player/services/binary_plugin/binary_plugin_model.dart';
import 'package:ds_player/services/binary_plugin/service_manager.dart';
import 'package:ds_player/services/binary_plugin/service_model.dart';
import 'package:ds_player/services/plugin_market/market_manager.dart';
import 'package:ds_player/services/plugin_market/market_model.dart';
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

List<int> _zip(Map<String, List<int>> files) {
  final a = archive.Archive();
  for (final e in files.entries) {
    a.addFile(archive.ArchiveFile(e.key, e.value.length, e.value));
  }
  return archive.ZipEncoder().encode(a);
}

const _manifestJson = '''
{
  "workDir": "pan-driver",
  "entry": "index.js",
  "port": 5870,
  "runtime": "node",
  "autoStart": true,
  "env": {
    "PAN_DRIVER_DATA": "__filesDir__/pan-driver",
    "PORT": "5870"
  }
}''';

MarketEntry _entry() => const MarketEntry(
      id: 'pan-driver',
      name: '网盘驱动服务',
      version: '1.0.1',
      type: kMarketTypeServer,
      url: 'packages/pan-driver-1.0.1.zip',
    );

void main() {
  setUpAll(() async {
    await initTestEnv();
    PathProviderPlatform.instance =
        _FakePathProviderPlatform(appSupportDirPath);
  });

  setUp(() async {
    await resetAllBoxes();
    await ServiceManager.reloadFromBox();
  });

  test('安装服务包消费 server.json env：PORT 与 PAN_DRIVER_DATA 落进服务配置', () async {
    final tmp = await Directory.systemTemp.createTemp('pan_svc_install');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final zip = File('${tmp.path}/pan-driver-1.0.1.zip')
      ..writeAsBytesSync(_zip({
        'server.json': utf8.encode(_manifestJson),
        'pan-driver/index.js': utf8.encode('console.log("listening");'),
      }));

    await MarketManager.installServerPackage(_entry(), zip.path);

    final c = ServiceManager.byId('svc-mkt-pan-driver');
    expect(c, isNotNull);
    expect(c!.name, '网盘驱动服务');
    expect(
      c.executable,
      endsWith(BinaryPluginInfo.platformKey() == 'win32'
          ? 'node.exe'
          : 'node24-arm64'),
    );
    expect(c.params, endsWith('pan-driver/index.js'));
    expect(c.env, {
      'PAN_DRIVER_DATA': '__filesDir__/pan-driver',
      'PORT': '5870',
    });
    expect(c.healthType, 'tcp');
    expect(c.healthPort, 5870);
    expect(c.autoStart, isTrue);

    final serverRoot = '$appSupportDirPath/sdcard/dsplayer/server/node';
    expect(File('$serverRoot/pan-driver/index.js').existsSync(), isTrue);
    expect(File('$serverRoot/server.json').existsSync(), isFalse);

    // 启动计划展开占位符 + PORT 实际下发
    final plan = ServiceLaunchPlan.build(
      c,
      await ServiceManager.resolveRoots(),
      installedPlugins: const {'nodejs', 'nodejs-win'},
    );
    expect(plan.env['PORT'], '5870');
    expect(plan.env['PAN_DRIVER_DATA'], '$appSupportDirPath/pan-driver');
    expect(plan.port, 5870);
  });

  test('已存在服务重装/更新：只补齐 manifest 缺失 env，不覆盖用户已设值', () async {
    ServiceManager.add(
      const ServiceConfig(
        id: 'svc-mkt-pan-driver',
        name: '我的网盘驱动',
        executable: '__plugin:nodejs__/bin/node24-arm64',
        params: '__sdcard__dsplayer/server/node/pan-driver/index.js',
        workDir: '__sdcard__dsplayer/server/node/pan-driver',
        env: {'PORT': '6000', 'USER_KEEP': '1'},
        pidFile: '__filesDir__/services/svc-mkt-pan-driver.pid',
        autoStart: true,
        healthType: 'tcp',
        healthPort: 5870,
      ),
    );
    final tmp = await Directory.systemTemp.createTemp('pan_svc_merge');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final zip = File('${tmp.path}/p.zip')
      ..writeAsBytesSync(_zip({
        'server.json': utf8.encode(_manifestJson),
        'pan-driver/index.js': utf8.encode('x'),
      }));

    await MarketManager.installServerPackage(_entry(), zip.path);

    final c = ServiceManager.byId('svc-mkt-pan-driver')!;
    // 用户编辑保留
    expect(c.name, '我的网盘驱动');
    expect(c.env['PORT'], '6000');
    expect(c.env['USER_KEEP'], '1');
    // 缺失键补齐
    expect(c.env['PAN_DRIVER_DATA'], '__filesDir__/pan-driver');
  });

  test('存量 svc-mkt-pan-driver 加载迁移补齐 env（无需重装）', () async {
    const legacy = ServiceConfig(
      id: 'svc-mkt-pan-driver',
      name: 'DsPlayer 网盘驱动',
      executable: '__plugin:nodejs__/bin/node24-arm64',
      params: '__sdcard__dsplayer/server/node/pan-driver/index.js',
      workDir: '__sdcard__dsplayer/server/node/pan-driver',
      env: {},
      pidFile: '__filesDir__/services/svc-mkt-pan-driver.pid',
      autoStart: true,
      healthType: 'tcp',
      healthPort: 5870,
    );
    await GStorage.setting.put(
      'servicesRepo',
      const JsonEncoder().convert([legacy.toJson()]),
    );
    await ServiceManager.reloadFromBox();

    final c = ServiceManager.byId('svc-mkt-pan-driver')!;
    expect(c.env['PORT'], '5870');
    expect(c.env['PAN_DRIVER_DATA'], '__filesDir__/pan-driver');
    expect(c.healthPort, 5870);

    // 迁移结果已落盘（重载后仍保留）
    await ServiceManager.reloadFromBox();
    expect(ServiceManager.byId('svc-mkt-pan-driver')!.env['PORT'], '5870');
  });

  test('ServiceLaunchPlan：缺 PORT 时按探活端口兜底注入，显式 PORT 不覆盖', () {
    const roots = PlaceholderRoots(
      sdcard: '/storage/emulated/0/',
      filesDir: '/data/user/0/com.dsplayer.ds_player/files',
      pluginsRoot: '/data/user/0/com.dsplayer.ds_player/files/plugins',
      pkg: 'com.dsplayer.ds_player',
    );
    const legacy = ServiceConfig(
      id: 'x',
      name: 'x',
      executable: 'node',
      params: 'index.js',
      healthType: 'tcp',
      healthPort: 5870,
    );
    final plan = ServiceLaunchPlan.build(
      legacy,
      roots,
      installedPlugins: const {},
    );
    expect(plan.env['PORT'], '5870');

    const explicit = ServiceConfig(
      id: 'x',
      name: 'x',
      executable: 'node',
      params: 'index.js',
      env: {'PORT': '6001'},
      healthType: 'tcp',
      healthPort: 5870,
    );
    expect(
      ServiceLaunchPlan.build(explicit, roots, installedPlugins: const {})
          .env['PORT'],
      '6001',
    );

    const noPort = ServiceConfig(
      id: 'x',
      name: 'x',
      executable: 'node',
      params: 'index.js',
    );
    expect(
      ServiceLaunchPlan.build(noPort, roots, installedPlugins: const {})
          .env
          .containsKey('PORT'),
      isFalse,
    );
  });
}
