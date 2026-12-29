import 'dart:convert' show utf8;
import 'dart:io';

import 'package:archive/archive.dart' as archive;
import 'package:ds_player/services/plugin_center.dart';
import 'package:ds_player/services/vpm_plugin/vpm_plugin_manager.dart';
import 'package:flutter_test/flutter_test.dart';

/// VPM 模块宿主第一期契约测试：包身份判据（vpmPack 优先于 dexPack）、
/// model 解析、Android 桥通道契约（方法名/入参/返回字段/异常归一）。
/// 通道经 VpmPluginManager.debugInvokerOverride 注入 mock，不依赖真机。

List<int> _zip(Map<String, List<int>> files) {
  final a = archive.Archive();
  for (final e in files.entries) {
    a.addFile(archive.ArchiveFile(e.key, e.value.length, e.value));
  }
  return archive.ZipEncoder().encode(a);
}

const _vpmEntries = {
  'manifest.json': [1],
  'signature.sig': [2],
  'signer.pub': [3],
};

void main() {
  group('isVpmPackEntries 三件套判据', () {
    test('根三件套齐全判 vpm（含额外 dex/so 条目不影响）', () {
      expect(
        PluginCenter.isVpmPackEntries([
          'manifest.json',
          'signature.sig',
          'signer.pub',
          'classes.dex',
          'lib/arm64-v8a/libx.so',
        ]),
        isTrue,
      );
    });

    test('缺任一件不判 vpm（备份包只有 manifest.json 不误判）', () {
      expect(PluginCenter.isVpmPackEntries(['manifest.json']), isFalse);
      expect(
        PluginCenter.isVpmPackEntries(['manifest.json', 'signature.sig']),
        isFalse,
      );
      expect(
        PluginCenter.isVpmPackEntries(['manifest.json', 'signer.pub']),
        isFalse,
      );
      expect(
        PluginCenter.isVpmPackEntries(['signature.sig', 'signer.pub']),
        isFalse,
      );
      expect(PluginCenter.isVpmPackEntries(const []), isFalse);
    });

    test('子目录内同名文件不算；反斜杠与 ./ 前缀归一', () {
      expect(
        PluginCenter.isVpmPackEntries([
          'assets/manifest.json',
          'assets/signature.sig',
          'assets/signer.pub',
        ]),
        isFalse,
      );
      expect(
        PluginCenter.isVpmPackEntries([
          './manifest.json',
          'signature.sig',
          'signer.pub',
        ]),
        isTrue,
      );
    });
  });

  group('inspectImport vpmPack 路由', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('vpm_inspect'));
    tearDown(() {
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });

    Future<PluginImportInspect?> inspect(Map<String, List<int>> files) {
      final f = File('${tmp.path}/p.vpm')..writeAsBytesSync(_zip(files));
      return PluginCenter.inspectImport(f.path);
    }

    test('三件套 + 根 classes.dex → vpmPack 优先于 dexPack（防装进 jar 目录）',
        () async {
      final r = await inspect({
        ..._vpmEntries,
        'classes.dex': [4],
        'lib/arm64-v8a/libquickjs.so': [5],
      });
      expect(r!.kind, PluginImportKind.vpmPack);
      expect(r.meta.kind, 'vpm');
      expect(r.soTarget, isNull);
    });

    test('缺 signer.pub + 根 classes.dex → 回落 dexPack，不判 vpm', () async {
      final r = await inspect({
        'manifest.json': [1],
        'signature.sig': [2],
        'classes.dex': [4],
      });
      expect(r!.kind, PluginImportKind.dexPack);
    });

    test('只有 manifest.json（备份包形态）不判 vpm', () async {
      final r = await inspect({
        'manifest.json': utf8.encode('{"app":"dsplayer"}'),
      });
      expect(r?.kind, isNot(PluginImportKind.vpmPack));
    });

    test('installFromFile 直调 vpm 包明确拒绝（防自动化/市场链绕过信任）',
        () async {
      final f = File('${tmp.path}/p.vpm')
        ..writeAsBytesSync(_zip({..._vpmEntries, 'classes.dex': [4]}));
      await expectLater(
        PluginCenter.installFromFile(f.path),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('VPM 模块包'),
          ),
        ),
      );
    });
  });

  group('model 解析', () {
    test('VpmModuleInfo 全字段 + 类型容错（字符串数字/布尔/能力串）', () {
      final m = VpmModuleInfo.fromMap({
        'id': 'com.example.mod',
        'name': '示例模块',
        'version': '1.2.0',
        'versionCode': '12',
        'developer': '某开发者',
        'description': '做点什么',
        'fingerprint': 'AA:BB:CC',
        'enabled': 0,
        'hasPage': 'true',
        'sdk': 5,
        'abi': 'arm64-v8a',
        'kind': 'content',
        'capabilities': 'page, content',
      })!;
      expect(m.id, 'com.example.mod');
      expect(m.displayName, '示例模块');
      expect(m.versionLabel, '1.2.0 (12)');
      expect(m.enabled, isFalse);
      expect(m.hasPage, isTrue);
      expect(m.sdk, 5);
      expect(m.capabilities, ['page', 'content']);
      expect(m.actionSuffix, 'com.example.mod');
      expect(m.copyWith(enabled: true).enabled, isTrue);
    });

    test('缺省值与 id 缺失：enabled 缺省 true、name 回退 id、无 id 返回 null', () {
      final m = VpmModuleInfo.fromMap({'id': 'a/b c'})!;
      expect(m.enabled, isTrue);
      expect(m.hasPage, isFalse);
      expect(m.displayName, 'a/b c');
      expect(m.actionSuffix, 'a_b_c'); // 非法字符归一，UiActions id 合法
      expect(VpmModuleInfo.fromMap({'name': 'x'}), isNull);
      expect(VpmModuleInfo.fromMap(null), isNull);
    });

    test('fromJsonString 走 JsonUtils（容错解析）', () {
      final m = VpmModuleInfo.fromJsonString(
        "{id:'com.example.m', version:'2.0', versionCode:20}",
      )!;
      expect(m.id, 'com.example.m');
      expect(m.versionCode, 20);
      expect(VpmModuleInfo.fromJsonString('不是 json'), isNull);
    });

    test('VpmInspectResult 平铺与嵌套 module 两种形态都认', () {
      final flat = VpmInspectResult.fromMap({
        'id': 'com.example.m',
        'name': '模块',
        'version': '2.0',
        'versionCode': 20,
        'fingerprint': 'FF:EE',
        'isFirstInstall': true,
        'isDowngrade': false,
        'signerChanged': false,
      })!;
      expect(flat.isFirstInstall, isTrue);
      expect(flat.module.fingerprint, 'FF:EE');

      final nested = VpmInspectResult.fromMap({
        'module': {'id': 'com.example.m', 'version': '1.0', 'versionCode': 10},
        'isFirstInstall': false,
        'isDowngrade': true,
        'signerChanged': true,
        'installedVersion': '2.0',
        'installedVersionCode': 20,
        'installedFingerprint': 'AA:BB',
      })!;
      expect(nested.isDowngrade, isTrue);
      expect(nested.signerChanged, isTrue);
      expect(nested.installedVersion, '2.0');
      expect(nested.installedFingerprint, 'AA:BB');
      expect(VpmInspectResult.fromMap({'ok': true}), isNull);
    });

    test('errorKind 中文映射：降级/换钥/不支持平台明确提示', () {
      expect(
        VpmErrorKind.describe(VpmErrorKind.downgrade),
        contains('降级'),
      );
      expect(
        VpmErrorKind.describe(VpmErrorKind.signerMismatch),
        contains('换钥'),
      );
      expect(
        VpmErrorKind.describe(VpmErrorKind.unsupportedPlatform),
        'VPM 模块仅 Android 支持',
      );
      const r = VpmResult<void>.failure(
        errorKind: VpmErrorKind.downgrade,
        error: 'versionCode 10 < 20',
      );
      expect(r.displayError, contains('降级'));
      expect(r.displayError, contains('versionCode 10 < 20'));
    });
  });

  group('桥通道契约（mock invoker）', () {
    late List<(String, Map<String, Object?>)> calls;

    setUp(() {
      VpmPluginManager.debugReset();
      VpmPluginManager.debugSupportedOverride = true;
      calls = [];
    });
    tearDown(VpmPluginManager.debugReset);

    void mock(Map<String, Object?> Function(String, Map<String, Object?>) fn) {
      VpmPluginManager.debugInvokerOverride = (method, args) async {
        calls.add((method, args));
        return fn(method, args);
      };
    }

    test('通道名与方法清单钉死', () {
      expect(VpmBridgeContract.channelName, 'com.dsplayer/vpm_plugin');
      expect(VpmBridgeContract.methods, [
        'listModules',
        'inspectPackage',
        'install',
        'setEnabled',
        'uninstall',
        'openPage',
        'moduleLogs',
        'setPinned',
        'clearData',
        'importConfig',
        'assignConfig',
        'getConfig',
        'setSensitiveGrant',
        'createShortcut',
        'openSource',
        'spiderCall',
        'playbackReport',
      ]);
    });

    test('listModules 解析 modules 并广播到 ValueNotifier', () async {
      mock((method, args) => {
            'ok': true,
            'modules': [
              {'id': 'com.example.a', 'name': '甲', 'enabled': true},
              {'id': 'com.example.b', 'name': '乙', 'enabled': false},
              {'name': '无 id 应被过滤'},
            ],
          });
      final r = await VpmPluginManager.listModules();
      expect(r.ok, isTrue);
      expect(r.value!.map((m) => m.id), ['com.example.a', 'com.example.b']);
      expect(VpmPluginManager.modules.value.length, 2);
      expect(VpmPluginManager.lastError.value, isNull);
      expect(calls.single.$1, 'listModules');
    });

    test('inspect/install 入参契约：path 与 trusted 原样透传', () async {
      mock((method, args) {
        if (method == 'inspectPackage') {
          return {
            'ok': true,
            'id': 'com.example.a',
            'name': '甲',
            'version': '1.0',
            'versionCode': 1,
            'developer': '开发者',
            'fingerprint': 'AA:BB',
            'isFirstInstall': true,
          };
        }
        if (method == 'install') {
          return {
            'ok': true,
            'module': {'id': 'com.example.a', 'name': '甲'},
          };
        }
        return {'ok': true, 'modules': []}; // install 后刷新
      });
      final inspect = await VpmPluginManager.inspectPackage('/tmp/a.vpm');
      expect(inspect.ok, isTrue);
      expect(inspect.value!.isFirstInstall, isTrue);
      expect(calls.first.$2, {'path': '/tmp/a.vpm'});

      final installed =
          await VpmPluginManager.install('/tmp/a.vpm', trusted: true);
      expect(installed.ok, isTrue);
      expect(installed.value!.id, 'com.example.a');
      final installCall = calls.firstWhere((c) => c.$1 == 'install');
      expect(installCall.$2, {'path': '/tmp/a.vpm', 'trusted': true});
    });

    test('setEnabled/uninstall/openPage/moduleLogs 入参契约', () async {
      mock((method, args) {
        if (method == 'moduleLogs') {
          return {
            'ok': true,
            'logs': [
              '纯文本行',
              {'time': '12:00:00', 'level': 'I', 'message': '结构化行'},
            ],
          };
        }
        return {'ok': true, 'modules': []};
      });
      await VpmPluginManager.setEnabled('com.example.a', enabled: false);
      await VpmPluginManager.uninstall('com.example.a');
      await VpmPluginManager.openPage('com.example.a');
      await VpmPluginManager.openPage('com.example.a', route: '/home');
      final logs = await VpmPluginManager.moduleLogs('com.example.a');
      expect(logs.value, ['纯文本行', '12:00:00 [I] 结构化行']);

      Map<String, Object?> argsOf(String method, [int nth = 0]) =>
          calls.where((c) => c.$1 == method).elementAt(nth).$2;
      expect(argsOf('setEnabled'), {'id': 'com.example.a', 'enabled': false});
      expect(argsOf('uninstall'), {'id': 'com.example.a'});
      expect(argsOf('openPage'), {'id': 'com.example.a'}); // route 缺省不传
      expect(
        argsOf('openPage', 1),
        {'id': 'com.example.a', 'route': '/home'},
      );
      expect(argsOf('moduleLogs'), {'id': 'com.example.a'});
    });

    test('原生 ok=false：errorKind/error 原样归一，不抛穿 UI', () async {
      mock((method, args) => {
            'ok': false,
            'errorKind': 'signerMismatch',
            'error': 'fingerprint changed',
          });
      final r = await VpmPluginManager.install('/tmp/a.vpm', trusted: true);
      expect(r.ok, isFalse);
      expect(r.errorKind, VpmErrorKind.signerMismatch);
      expect(r.displayError, contains('换钥'));
      expect(VpmPluginManager.lastError.value, contains('换钥'));
    });

    test('通道异常与返回形态异常归一为 channelUnavailable', () async {
      VpmPluginManager.debugInvokerOverride =
          (method, args) async => throw Exception('no channel');
      final r1 = await VpmPluginManager.listModules();
      expect(r1.ok, isFalse);
      expect(r1.errorKind, VpmErrorKind.channelUnavailable);

      VpmPluginManager.debugInvokerOverride = (method, args) async => 'junk';
      final r2 = await VpmPluginManager.listModules();
      expect(r2.ok, isFalse);
      expect(r2.errorKind, VpmErrorKind.channelUnavailable);

      // listModules 缺 modules 列表同样归一（不伪装成 0 个模块）
      mock((method, args) => {'ok': true});
      final r3 = await VpmPluginManager.listModules();
      expect(r3.ok, isFalse);
      expect(r3.errorKind, VpmErrorKind.channelUnavailable);
    });

    test('非 Android 平台诚实不支持：不调通道、errorKind 明确', () async {
      VpmPluginManager.debugSupportedOverride = false;
      var invoked = false;
      VpmPluginManager.debugInvokerOverride = (method, args) async {
        invoked = true;
        return {'ok': true, 'modules': []};
      };
      final r = await VpmPluginManager.listModules();
      expect(r.ok, isFalse);
      expect(r.errorKind, VpmErrorKind.unsupportedPlatform);
      expect(r.displayError, contains('仅 Android 支持'));
      expect(invoked, isFalse);
    });
  });
}
