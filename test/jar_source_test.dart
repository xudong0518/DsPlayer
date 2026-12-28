// ignore_for_file: cascade_invocations
import 'dart:convert' show utf8;
import 'dart:io' show File;

import 'package:ds_player/models/t4/t4.dart';
import 'package:ds_player/services/jar_plugin/jar_store.dart';
import 'package:ds_player/services/site/site_service.dart';
import 'package:ds_player/utils/path_utils.dart' show appSupportDirPath;
import 'package:ds_player/utils/site_backup.dart';
import 'package:ds_player/utils/storage.dart';
import 'package:ds_player/utils/storage_key.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/test_env.dart';

/// jar 爬虫源（TVBox csp 源）解析与加载回归：
/// - aowu 配置的 `csp_类名` 是反射哨兵，不能按配置地址归一成 `https://host/csp_*`，
///   否则会被 `_rebuildSites` 的 jar 校验整批过滤（88 源全灭实锤）
/// - 旧版本已污染落盘的 profileSites 读回时自愈还原哨兵
/// - spider 地址带 `;md5;<hash>`（甚至伪装成 `.png;md5;...`）需清洗后再下载缓存
void main() {
  setUpAll(() async {
    await initTestEnv();
  });

  setUp(() async {
    await GStorage.site.clear();
    await GStorage.setting.delete(SettingBoxKey.siteBackup);
    SiteBackup.discard();
    await SiteBackup.flush();
    try {
      final f = File('$appSupportDirPath/site_backup.json');
      if (f.existsSync()) f.deleteSync();
    } catch (_) {}
  });

  group('jar 源配置解析', () {
    test('csp_ 哨兵不按配置地址归一（aowu 风格配置）', () {
      const cfg = '''
{
  "spider": "https://cdn.example/spider.png;md5;3d645ecf0e8b21abf01c40f4f70d9df3",
  "sites": [
    {
      "key": "Douban",
      "name": "🔥┃豆瓣┃主线：http://嗷呜cc/tv",
      "type": 3,
      "api": "csp_DoubanAmns",
      "ext": "Douban"
    },
    {
      "key": "Hgdh",
      "name": "🔥┃短剧┃推荐",
      "type": 3,
      "api": "csp_HgdhAmns",
      "ext": {"a": 1}
    }
  ]
}
''';
      final list = SiteController.parseConfigSitesForTest(
        cfg,
        'https://9763.kstore.vip/aowu.json',
      );
      expect(list, isNotNull);
      expect(list!.length, 2);
      expect(list.every((s) => s.isJar), isTrue);
      expect(list[0].api, 'csp_DoubanAmns',
          reason: '反射哨兵不得被拼成 https://9763.kstore.vip/csp_DoubanAmns');
      expect(list[1].api, 'csp_HgdhAmns');
      expect(list[0].spider,
          'https://cdn.example/spider.png;md5;3d645ecf0e8b21abf01c40f4f70d9df3');
      expect(list[0].ext, 'Douban');
      expect(list[1].ext, '{"a":1}');
    });

    test('normalizeJarApi：哨兵原样 / 被污染 URL 还原 / 非哨兵原样', () {
      expect(SiteController.normalizeJarApi('csp_A'), 'csp_A');
      expect(SiteController.normalizeJarApi('  csp_B  '), 'csp_B');
      expect(
        SiteController.normalizeJarApi(
          'https://9763.kstore.vip/csp_DoubanAmns',
        ),
        'csp_DoubanAmns',
      );
      expect(
        SiteController.normalizeJarApi('https://h/csp_X?y=1'),
        'csp_X',
      );
      expect(
        SiteController.normalizeJarApi('https://h/path/other'),
        'https://h/path/other',
      );
      expect(SiteController.normalizeJarApi(''), '');
    });

    test('旧持久化被污染的 jar api 读取时自愈并重新进入片源', () async {
      final c = SiteController();
      c.onInit();
      c.profiles.add(
        SourceProfile(
          id: 'prof_a',
          name: '嗷呜',
          url: 'https://9763.kstore.vip/aowu.json',
        ),
      );
      GStorage.site.put('profileSites:prof_a', [
        T4Site(
          key: 'Douban',
          name: '🔥┃豆瓣┃主线：http://嗷呜cc/tv',
          api: 'https://9763.kstore.vip/csp_DoubanAmns',
          sourceType: 'jar',
          spider: 'https://cdn.example/spider.png;md5;abc',
          fromProfile: 'prof_a',
        ).toDbMap(),
        T4Site(
          key: 'Hgdh',
          name: '🔥┃短剧┃推荐',
          api: 'https://9763.kstore.vip/csp_HgdhAmns',
          sourceType: 'jar',
          spider: 'https://cdn.example/spider.png;md5;abc',
          fromProfile: 'prof_a',
        ).toDbMap(),
      ]);

      await c.activateProfile('prof_a');

      expect(c.sites.map((s) => s.key), containsAll(['Douban', 'Hgdh']));
      expect(
        c.sites.firstWhere((s) => s.key == 'Douban').api,
        'csp_DoubanAmns',
      );
      expect(c.activeProfile?.name, '嗷呜');
    });
  });

  group('JarStore.cleanSpiderUrl', () {
    test('剥离 ;md5; 校验段（含伪装 png 的 jar）', () {
      expect(
        JarStore.cleanSpiderUrl(
          'https://nos.netease.com/vcloud-statistic/nrtc/'
          'e9f0b09b-f21d-4da7-935d-5c23f864a50b.png;md5;3d645ecf',
        ),
        'https://nos.netease.com/vcloud-statistic/nrtc/'
        'e9f0b09b-f21d-4da7-935d-5c23f864a50b.png',
      );
      expect(
        JarStore.cleanSpiderUrl('https://x/a.jar;MD5;abc'),
        'https://x/a.jar',
      );
    });

    test('兼容 .jar; 历史形态与普通地址', () {
      expect(
        JarStore.cleanSpiderUrl('https://x/a.jar;md5;abc'),
        'https://x/a.jar',
      );
      expect(
        JarStore.cleanSpiderUrl('https://x/a.jar;foo=bar'),
        'https://x/a.jar',
      );
      expect(JarStore.cleanSpiderUrl('https://x/a.jar'), 'https://x/a.jar');
      expect(JarStore.cleanSpiderUrl('  '), '');
    });
  });

  group('JarStore.expectedMd5', () {
    test('解析 ;md5; 校验段（大小写/缺失/非法长度）', () {
      expect(
        JarStore.expectedMd5(
          'https://x/a.png;md5;3D645ECF0E8B21ABF01C40F4F70D9DF3',
        ),
        '3d645ecf0e8b21abf01c40f4f70d9df3',
      );
      expect(JarStore.expectedMd5('https://x/a.jar'), isNull);
      expect(JarStore.expectedMd5('https://x/a.jar;md5;abc'), isNull);
    });
  });

  group('JarStore.looksLikeJarOrDex', () {
    test('接受 ZIP/JAR 与裸 dex，拒绝 HTML 错误页与半包', () {
      expect(
        JarStore.looksLikeJarOrDex([0x50, 0x4B, 0x03, 0x04, 0x14, 0x00]),
        isTrue,
      );
      expect(
        JarStore.looksLikeJarOrDex([0x64, 0x65, 0x78, 0x0A, 0x00]),
        isTrue,
      );
      expect(JarStore.looksLikeJarOrDex(utf8.encode('<html>404</html>')), isFalse);
      expect(JarStore.looksLikeJarOrDex([0x50, 0x4B]), isFalse);
      expect(JarStore.looksLikeJarOrDex([]), isFalse);
    });
  });
}
