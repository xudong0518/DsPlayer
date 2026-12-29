// JLPlay-market vpm 应用接入契约（2026-12-29）。
// 背景：主人要求插件中心市场 tab 在「应用」后加「vpm应用」类目，
// 接入 hjdhnx/JLPlay-market 的 catalog.json（entries/kind/versions
// schema 与官方 market.json 不兼容，适配层只收 kind=vpm）。
// 锁定：①catalog 适配解析（版本/架构选择、id 前缀、字段映射）；
// ②kind=plugin 不收；③类目归属 vpm；④已装匹配按 moduleId；
// ⑤seed/下载校验/信任流分发源码契约。
import 'dart:io' show File;

import 'package:ds_player/services/plugin_market/market_manager.dart';
import 'package:ds_player/services/plugin_market/market_model.dart';
import 'package:flutter_test/flutter_test.dart';

String _src(String path) => File(path).readAsStringSync();

const _catalog = '''
{
  "schemaVersion": 1,
  "name": "鲸落影视 JLPlay 插件市场",
  "description": "d",
  "updatedAt": "2026-12-29T08:17:55Z",
  "entries": [
    {
      "id": "ijk", "name": "IJK 播放器", "kind": "plugin",
      "description": "koreplugin 本体包",
      "versions": [{"version": "1.0.40", "abi": "arm64-v8a",
        "url": "https://example.com/ijk.koreplugin", "size": 1,
        "sha256": "aa"}]
    },
    {
      "id": "duojudrama", "name": "多聚短剧", "kind": "vpm",
      "moduleId": "org.jmwpower.duojudrama",
      "description": "短剧聚推与剧场",
      "icon": "./icons/duojudrama.png",
      "versions": [
        {"version": "0.1.37", "abi": "arm64-v8a",
         "url": "https://example.com/duojudrama-v0.1.37-arm64-v8a.vpm",
         "size": 100, "sha256": "bb", "notes": "旧版"},
        {"version": "0.1.38", "abi": "arm64-v8a",
         "url": "https://example.com/duojudrama-v0.1.38-arm64-v8a.vpm",
         "size": 5445134, "sha256": "70671747", "notes": "新版"}
      ]
    },
    {
      "id": "jingyu", "name": "鲸语", "kind": "vpm",
      "moduleId": "io.github.hjdhnx.jingyu",
      "description": "小游戏",
      "versions": [
        {"version": "2.0.8", "abi": "any",
         "url": "https://example.com/jingyu-v2.0.8-any.vpm",
         "size": 3219673, "sha256": "6679ff"}
      ]
    }
  ]
}
''';

void main() {
  group('JLPlay catalog 适配解析', () {
    test('只收 kind=vpm，kind=plugin 不进列表', () {
      final idx = MarketIndex.parse(_catalog, processAbi: 'arm64-v8a');
      expect(idx, isNotNull);
      expect(idx!.name, '鲸落影视 JLPlay 插件市场');
      expect(idx.plugins, hasLength(2));
      expect(idx.plugins.every((e) => e.isVpm), isTrue);
    });

    test('字段映射：id 前缀/moduleId/sha256/icon 去 ./ /类目 vpm', () {
      final idx = MarketIndex.parse(_catalog, processAbi: 'arm64-v8a')!;
      final e = idx.plugins.firstWhere((x) => x.name == '多聚短剧');
      expect(e.id, 'vpm:duojudrama');
      expect(e.moduleId, 'org.jmwpower.duojudrama');
      expect(e.version, '0.1.38'); // 多版本取最高
      expect(e.sha256, '70671747');
      expect(e.icon, 'icons/duojudrama.png');
      expect(e.desc, '短剧聚推与剧场');
      expect(e.changelog, '新版');
      expect(e.type, kMarketTypeVpm);
      expect(e.category, kMarketCategoryVpm);
      expect(e.displayCategory, kMarketCategoryVpm);
      expect(e.isVpmCategory, isTrue);
      expect(e.isEnvCategory, isFalse);
      expect(e.isAppCategory, isFalse);
      expect(e.abis, ['arm64-v8a']);
      expect(e.platforms, ['android']);
    });

    test('abi=any 不限架构；架构不匹配条目带 abis 声明可被过滤', () {
      final idx = MarketIndex.parse(_catalog, processAbi: 'armeabi-v7a')!;
      final any = idx.plugins.firstWhere((x) => x.name == '鲸语');
      expect(any.abis, isEmpty);
      expect(any.abiBlockedOn('armeabi-v7a'), isFalse);
      final arm = idx.plugins.firstWhere((x) => x.name == '多聚短剧');
      // 无匹配版本仍出条目（最高版），由架构过滤隐藏/置灰
      expect(arm.version, '0.1.38');
      expect(arm.abiBlockedOn('armeabi-v7a'), isTrue);
      expect(
        marketEntryVisible(arm, installed: false, abiBlocked: true),
        isFalse,
      );
    });

    test('官方 market.json schema 不受影响', () {
      final idx = MarketIndex.parse(
        '{"name":"官方","plugins":[{"id":"a","name":"A","version":"1.0",'
        '"type":"import","url":"a.zip","category":"app"}]}',
      )!;
      expect(idx.plugins, hasLength(1));
      expect(idx.plugins.single.isVpm, isFalse);
      expect(idx.plugins.single.displayCategory, kMarketCategoryApp);
    });

    test('type/category=vpm 直写解析（自建市场可用）', () {
      final e = MarketEntry.parse({
        'id': 'x',
        'name': 'X',
        'version': '1.0',
        'type': 'vpm',
        'url': 'x.vpm',
        'category': 'vpm',
        'moduleId': 'org.example.x',
        'sha256': 'abc',
      })!;
      expect(e.isVpm, isTrue);
      expect(e.isVpmCategory, isTrue);
      expect(e.moduleId, 'org.example.x');
      expect(e.sha256, 'abc');
    });
  });

  group('已装匹配按 moduleId', () {
    test('命中返回已装版本，未声明/未命中不误报', () {
      const modules = [('org.jmwpower.duojudrama', '0.1.38')];
      expect(
        matchVpmModule(
            moduleId: 'org.jmwpower.duojudrama', modules: modules),
        '0.1.38',
      );
      expect(matchVpmModule(moduleId: 'org.other', modules: modules), isNull);
      expect(matchVpmModule(moduleId: null, modules: modules), isNull);
      expect(matchVpmModule(moduleId: '', modules: modules), isNull);
    });
  });

  group('源码契约：seed / 下载校验 / 信任流', () {
    test('内置 vpm 市场源常量与一次性 seed', () {
      expect(
        MarketManager.vpmMarketUrl,
        'https://raw.githubusercontent.com/hjdhnx/JLPlay-market/main/market/catalog.json',
      );
      final src = _src('lib/services/plugin_market/market_manager.dart');
      expect(src, contains('vpmMarketSeeded'));
      expect(src, contains('downloadVpmPackage'));
      expect(src, contains('sha256 不符'));
      // install 直调拒绝 vpm（防绕过首装信任确认）
      expect(src, contains('vpm 模块需经信任确认安装'));
    });

    test('市场 tab：vpm应用 chip 在应用之后 + 信任流分发', () {
      final src = _src('lib/pages/plugins/widgets/market_tab.dart');
      final appAt = src.indexOf("catChip('app', '应用', appCount)");
      final vpmAt = src.indexOf("catChip('vpm', 'vpm应用', vpmCount)");
      expect(appAt, greaterThanOrEqualTo(0));
      expect(vpmAt, greaterThan(appAt));
      expect(src, contains('importVpmPackage(context, path)'));
      expect(src, contains('downloadVpmPackage'));
    });
  });
}
