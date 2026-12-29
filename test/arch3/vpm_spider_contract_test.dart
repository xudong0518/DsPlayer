import 'dart:io';

import 'package:ds_player/models/t4/t4.dart';
import 'package:ds_player/services/site/site_service.dart' show vpmSitesOf;
import 'package:ds_player/services/vpm_plugin/vpm_import_check.dart';
import 'package:ds_player/services/vpm_plugin/vpm_plugin_manager.dart';
import 'package:flutter_test/flutter_test.dart';

/// VPM 站源业务映射（第二期）契约：导入扩展名/abi 校验、站源派生
/// 映射与撤销、T4Site vpm 判定、通道 spiderCall 入参、T4Client 分流
/// 调用链（源码文本钉死，仿 jar_callchain 范式）。

String _src(String path) => File(path).readAsStringSync();

void main() {
  group('P0 导入校验', () {
    test('扩展名判定：vpm/zip 放行，其余拒绝', () {
      expect(isVpmImportablePath('/sdcard/多聚短剧.vpm'), isTrue);
      expect(isVpmImportablePath('/sdcard/a.ZIP'), isTrue);
      expect(isVpmImportablePath('/sdcard/a.apk'), isFalse);
      expect(isVpmImportablePath('/sdcard/noext'), isFalse);
      expect(importExtensionOf(r'C:\x\a.Vpm'), 'vpm');
    });

    test('abi 匹配：单值/多值/any/空串/未知进程', () {
      expect(vpmAbiMatches('arm64-v8a', 'arm64-v8a'), isTrue);
      expect(vpmAbiMatches('arm64-v8a', 'x86_64'), isFalse);
      expect(vpmAbiMatches('arm64-v8a, x86_64', 'x86_64'), isTrue);
      expect(vpmAbiMatches('any', 'x86_64'), isTrue);
      expect(vpmAbiMatches('', 'x86_64'), isTrue);
      expect(vpmAbiMatches('arm64-v8a', null), isTrue);
    });

    test('选择器不再用 custom 扩展名过滤（MIME 置灰坑）', () {
      final flow = _src('lib/pages/plugins/widgets/vpm_import_flow.dart');
      expect(flow, contains('FileType.any'));
      expect(flow, isNot(contains("allowedExtensions: ['vpm'")));
      final page = _src('lib/pages/plugins/plugins_page.dart');
      expect(page, isNot(contains("'apk', 'zip', 'json', 'vpm'")));
    });
  });

  group('P1 站源映射', () {
    VpmModuleInfo module({required bool enabled}) => VpmModuleInfo(
          id: 'org.jmwpower.duojudrama',
          name: '多聚短剧',
          enabled: enabled,
          sources: const [
            VpmSourceInfo(
              moduleId: 'org.jmwpower.duojudrama',
              instanceId: 'main',
              name: '多聚短剧',
              api: 'duojudrama://main',
            ),
          ],
        );

    test('启用模块派生 vpm 站源，key/api/ext 口径稳定', () {
      final sites = vpmSitesOf([module(enabled: true)]);
      expect(sites, hasLength(1));
      final site = sites.single;
      expect(site.key, 'module:org.jmwpower.duojudrama:main');
      expect(site.api, 'duojudrama://main');
      expect(site.sourceType, 'vpm');
      expect(site.isVpm, isTrue);
      expect(site.vpmModuleId, 'org.jmwpower.duojudrama');
      expect(site.vpmInstanceId, 'main');
      expect(site.usesHttpApi, isFalse);
      expect(site.tvboxType, 3);
      expect(site.canSearch, isTrue);
    });

    test('停用模块站源撤销（派生为空）', () {
      expect(vpmSitesOf([module(enabled: false)]), isEmpty);
      expect(vpmSitesOf(const []), isEmpty);
    });

    test('模块更新同 key 热替换 api', () {
      final updated = const VpmModuleInfo(
        id: 'org.jmwpower.duojudrama',
        enabled: true,
        sources: const [
          VpmSourceInfo(
            moduleId: 'org.jmwpower.duojudrama',
            instanceId: 'main',
            name: '多聚短剧',
            api: 'duojudrama://main2',
          ),
        ],
      );
      final site = vpmSitesOf([updated]).single;
      expect(site.key, 'module:org.jmwpower.duojudrama:main');
      expect(site.api, 'duojudrama://main2');
    });

    test('model 解析 sources 全字段', () {
      final info = VpmModuleInfo.fromMap({
        'id': 'org.jmwpower.duojudrama',
        'enabled': true,
        'sources': [
          {
            'instanceId': 'main',
            'name': '多聚短剧',
            'api': 'duojudrama://main',
            'extension': '',
          },
          {'name': '无 instanceId 应过滤'},
        ],
      })!;
      expect(info.sources, hasLength(1));
      expect(info.sources.single.key, 'module:org.jmwpower.duojudrama:main');
      expect(info.sourceNames, ['多聚短剧']);
    });
  });

  group('P1/P2 通道与分流', () {
    setUp(() {
      VpmPluginManager.debugReset();
      VpmPluginManager.debugSupportedOverride = true;
    });
    tearDown(VpmPluginManager.debugReset);

    test('spiderCall 入参与 data 原文回传', () async {
      Map<String, Object?>? seen;
      VpmPluginManager.debugInvokerOverride = (method, args) async {
        seen = {'channelMethod': method, ...args};
        return {'ok': true, 'data': '{"list":[]}'};
      };
      final r = await VpmPluginManager.spiderCall(
        id: 'org.jmwpower.duojudrama',
        instanceId: 'main',
        method: 'home',
        args: const ['1'],
      );
      expect(r.ok, isTrue);
      expect(r.value, '{"list":[]}');
      expect(seen?['channelMethod'], 'spiderCall');
      expect(seen?['method'], 'home');
      expect(seen?['instanceId'], 'main');
      expect(seen?['args'], ['1']);
    });

    test('T4Client 六方法均有 isVpm 分流', () {
      final client = _src('lib/services/t4/t4_client.dart');
      for (final call in [
        'vpm.home()',
        'vpm.category(',
        'vpm.detail(',
        'vpm.search(',
        'vpm.playRaw(',
        'vpm.action(',
      ]) {
        expect(client, contains(call), reason: call);
      }
    });

    test('打开站源跳点播页选中站源', () {
      final tab = _src('lib/pages/plugins/widgets/vpm_modules_tab.dart');
      expect(tab, contains('openSourceSites'));
      expect(tab, contains("switchToId('nav.vod')"));
      expect(tab, contains('setCurrent(site)'));
    });

    test('原生侧 mapped=true 且 supports 声明 catalog/detail/player', () {
      final bridge = _src(
        'android/app/src/main/java/com/dsplayer/ds_player/vpm/VpmHostBridge.java',
      );
      expect(bridge, contains('response.put("mapped", true)'));
      expect(bridge, contains('case "spiderCall"'));
      expect(bridge, contains('case "playbackReport"'));
      final env = _src(
        'android/app/src/main/java/com/dsplayer/ds_player/vpm/VpmEnvironment.java',
      );
      expect(env, contains('case "catalog"'));
      expect(env, contains('startsWith("detail.")'));
      expect(env, contains('startsWith("player.")'));
    });
  });

  group('T4Site vpm 序列化往返', () {
    test('toDbMap/fromDbMap 保留 sourceType 与 key', () {
      final site = T4Site(
        key: 'module:org.jmwpower.duojudrama:main',
        name: '多聚短剧',
        api: 'duojudrama://main',
        sourceType: 'vpm',
      );
      final back = T4Site.fromDbMap(site.toDbMap());
      expect(back.isVpm, isTrue);
      expect(back.key, site.key);
      expect(back.api, site.api);
    });
  });

  group('真机修复：打开站源与模块页播放', () {
    test('打开站源退回壳再切点播且必有 toast', () {
      final tab = _src('lib/pages/plugins/widgets/vpm_modules_tab.dart');
      expect(tab, contains('Get.until((route) => route.isFirst)'));
      expect(tab, contains('已切换到站源'));
      expect(tab, contains('打开站源失败'));
    });

    test('host.play/openDetail 不再抛未实现，转发 Dart', () {
      final host = _src(
        'android/app/src/main/java/com/dsplayer/ds_player/vpm/VpmPageHost.java',
      );
      expect(host, contains('dispatchPlay'));
      expect(host, contains('dispatchOpenDetail'));
      expect(host, isNot(contains('throw unsupported("播放业务映射")')));
      expect(host, isNot(contains('throw unsupported("详情页业务映射")')));
      final bridge = _src(
        'android/app/src/main/java/com/dsplayer/ds_player/vpm/VpmHostBridge.java',
      );
      expect(bridge, contains('"playRequest"'));
      expect(bridge, contains('"openDetailRequest"'));
      final incoming = _src('lib/services/vpm_plugin/vpm_incoming_service.dart');
      expect(incoming, contains('VpmBridgeContract.playRequest'));
      expect(incoming, contains('VpmBridgeContract.openDetailRequest'));
      expect(incoming, contains('presetEpisodes: true'));
    });
  });
}
