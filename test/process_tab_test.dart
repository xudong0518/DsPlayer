import 'dart:io';

import 'package:ds_player/pages/plugins/widgets/process_tab.dart';
import 'package:ds_player/services/binary_plugin/service_model.dart';
import 'package:flutter_test/flutter_test.dart';

/// 插件中心「进程」Tab 契约（2026-12-17 新增）。
///
/// 锁三件事：
/// 1. DrPyS 实体匹配口径（名称/实体 id/描述含 drpys，大小写不敏感）——
///    匹配不到时必须回落「已停止 + 未检测到配置」，不能渲染空白；
/// 2. 进程页展示的两个真源解析器（VmRSS / `/proc/net/tcp{,6}` LISTEN 表）
///    的输入输出，禁止「读不到就估一个数」；
/// 3. 四 tab 顺序与索引映射（进程插在服务与市场之间，TabController 长度
///    3→4 后 AppBar/FAB/UiActions 分支必须同步）——源码级对账，改漏即红。
void main() {
  String readRaw(String rel) => File(rel).readAsStringSync();

  ServiceConfig svc({
    required String id,
    required String name,
    String desc = '',
    int? port,
  }) =>
      ServiceConfig(
        id: id,
        name: name,
        executable: '__plugin:nodejs__/bin/node24-arm64',
        desc: desc,
        healthPort: port,
      );

  group('findDrpysService', () {
    test('按名称命中（大小写不敏感：drpys / DrPyS）', () {
      final list = [
        svc(id: 'a', name: 'T4-PHP', port: 19978),
        svc(id: 'b', name: 'DrPyS', port: 5757),
      ];
      expect(findDrpysService(list)?.id, 'b');
      expect(findDrpysService(list)?.resolvePort(), 5757);
    });

    test('名称不含但实体 id / 描述含 drpys 也命中（改名后仍跟得住）', () {
      expect(
        findDrpysService([svc(id: 'svc-preset-drpys', name: 'py 服务')])?.id,
        'svc-preset-drpys',
      );
      expect(
        findDrpysService([
          svc(id: 'x', name: 'py', desc: 'drpyS 源服务（Node.js 24）'),
        ])?.id,
        'x',
      );
    });

    test('无 DrPyS 实体返回 null（页面据此显示「已停止」而非空白）', () {
      expect(findDrpysService(const []), isNull);
      expect(findDrpysService([svc(id: 'a', name: 'T4-PHP')]), isNull);
    });
  });

  group('vmRssBytesOf', () {
    test('取 VmRSS 并换算为字节（kB × 1024）', () {
      const status = 'Name:\tds_player\n'
          'VmPeak:\t 2894300 kB\n'
          'VmRSS:\t  184320 kB\n'
          'Threads:\t29\n';
      expect(vmRssBytesOf(status), 184320 * 1024);
    });

    test('无 VmRSS 字段返回 null（不估算）', () {
      expect(vmRssBytesOf('Name:\tds_player\nThreads:\t29\n'), isNull);
      expect(vmRssBytesOf(''), isNull);
    });
  });

  group('listenPortsInTable', () {
    test('只统计 LISTEN（st=0A）端口并去重；十六进制解析', () {
      const table = '  sl  local_address rem_address   st tx_queue rx_queue\n'
          '   0: 00000000:1F9D 00000000:0000 0A 00000000:00000000 00:00000000\n'
          '   1: 0100007F:1F9D 00000000:0000 0A 00000000:00000000 00:00000000\n'
          '   2: 0100007F:16B5 00000000:0000 0A 00000000:00000000 00:00000000\n'
          '   3: 0100007F:1F9E 00000000:0000 01 00000000:00000000 00:00000000\n';
      // 8093(0x1F9D) 同端口两行去重；5813(0x16B5) 命中；行 3 非 LISTEN
      expect(listenPortsInTable(table), {8093, 5813});
      expect(listenPortsInTable(''), isEmpty);
    });
  });

  group('插件中心五 tab 结构', () {
    final page = readRaw('lib/pages/plugins/plugins_page.dart');
    final tab = readRaw('lib/pages/plugins/widgets/process_tab.dart');

    test('TabController 长度 5，初始 tab 钳位到 0..4', () {
      expect(page.contains('length: 5,'), isTrue);
      expect(page.contains('clamp(0, 4)'), isTrue,
          reason: '旧钳位 clamp(0, 3) 会把 4 号模块 tab 的路由参数截断');
      expect(page.contains('length: 4,'), isFalse);
    });

    test('TabBar 顺序：插件 / 服务 / 进程 / 市场 / 模块', () {
      final iPlug = page.indexOf("Tab(text: '插件')");
      final iSvc = page.indexOf("Tab(text: '服务')");
      final iProc = page.indexOf("Tab(text: '进程')");
      final iMarket = page.indexOf("Tab(text: '市场')");
      final iVpm = page.indexOf("Tab(text: '模块')");
      expect([iPlug, iSvc, iProc, iMarket, iVpm].every((i) => i >= 0), isTrue);
      expect(
        iPlug < iSvc && iSvc < iProc && iProc < iMarket && iMarket < iVpm,
        isTrue,
      );
    });

    test('TabBarView 五页顺序与 TabBar 对齐（进程页在服务与市场之间）', () {
      final iSvcView = page.indexOf('ServicesTab(focusServiceId: _focusSvcId)');
      final iProcView = page.indexOf('ProcessTab(');
      final iMarketView = page.indexOf('const MarketTab()');
      final iVpmView = page.indexOf('const VpmModulesTab()');
      expect(
        iSvcView >= 0 && iProcView >= 0 && iMarketView >= 0 && iVpmView >= 0,
        isTrue,
      );
      expect(
        iSvcView < iProcView && iProcView < iMarketView && iMarketView < iVpmView,
        isTrue,
      );
    });

    test('UiActions 索引映射与 AppBar/FAB 分支同步到 5 号位', () {
      expect(page.contains("'plugins.process': () => _tabController.animateTo(2)"),
          isTrue);
      expect(page.contains("'plugins.market': () => _tabController.animateTo(3)"),
          isTrue);
      expect(page.contains("'plugins.vpm': () => _tabController.animateTo(4)"),
          isTrue);
      // 市场仍有 FAB（添加市场）与 AppBar 刷新，且不再占用 2 号位
      expect(page.contains('tooltip: \'添加市场\''), isTrue);
      expect(RegExp(r'2 => FloatingActionButton').hasMatch(page), isFalse,
          reason: '2 号位已是进程页（无 FAB），添加市场 FAB 必须挂 3 号位');
    });

    test('进程页语义 id 齐备（真机禁坐标盲点）', () {
      for (final id in [
        'process.refresh',
        'process.cache.clear',
        'process.portcleanup',
        'process.qjs.toggle',
        'process.drpys.card',
      ]) {
        expect(tab.contains("'$id'"), isTrue, reason: '缺 UiActions id $id');
      }
    });

    test('主进程 RSS 来自 /proc 实读，读不到用 -（禁止估算常量）', () {
      expect(tab.contains("File('/proc/\$id/status')"), isTrue);
      expect(tab.contains('VmRSS:'), isTrue);
      expect(tab.contains('bytes == null ? \'-\''), isTrue);
    });
  });
}