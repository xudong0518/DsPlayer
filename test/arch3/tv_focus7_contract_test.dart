// TV 全局左移失效治理（2026-12-29 真机 #12）：分类 chips 音乐左移
// 不行、插件卡卸载左移不到切换内核/置顶、模块卡查看日志右移不到
// 导入配置/导入配置左移不到。共同机制：无 onDirection 的普通项走
// SDK 几何遍历，候选含保活页（IndexedStack 非激活页）重叠节点、
// 方向不对称；插件中心行分组 first-fit 异高混排分组错位。
// 改对称最近邻几何（DsDirectionalGeometry）：左右同行逐格、上下
// 相邻行对位、不可见候选过滤。本文件 Widget 实跑三场景 + 源码契约。
import 'dart:io' show File;

import 'package:ds_player/pages/common/focus/ds_focus_box.dart';
import 'package:ds_player/pages/common/focus/page_first_focus.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/test_env.dart';

String src(String path) => File(path).readAsStringSync();

void main() {
  setUpAll(initTestEnv);
  setUp(() => resetBoxes(const ['setting']));

  Widget box(FocusNode node, String label, double w) => DsFocusBox(
        focusNode: node,
        onActivate: () {},
        child: SizedBox(width: w, height: 36, child: Text(label)),
      );

  testWidgets('分类 chips：保活页重叠节点不截胡，音乐左逐格回推荐', (t) async {
    final nodes = <String, FocusNode>{
      for (final k in ['rail', 'c0', 'c1', 'c2', 'ghost0', 'ghost1', 'ghost2'])
        k: FocusNode(debugLabel: k),
    };
    addTearDown(() {
      for (final n in nodes.values) {
        n.dispose();
      }
    });
    Widget chipRow(String prefix) => Row(
          children: [
            box(nodes['${prefix}0']!, '推荐', 70),
            box(nodes['${prefix}1']!, '历史', 70),
            box(nodes['${prefix}2']!, '音乐', 70),
          ],
        );
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Row(
            children: [
              box(nodes['rail']!, '点播', 60),
              Expanded(
                child: IndexedStack(
                  index: 1,
                  children: [
                    // 保活非激活页：同位置重叠 chips（SDK 几何截胡源）
                    chipRow('ghost'),
                    chipRow('c'),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await t.pump();
    nodes['c2']!.requestFocus();
    await t.pump();
    Future<void> key(LogicalKeyboardKey k) async {
      await t.sendKeyEvent(k);
      await t.pump();
    }

    await key(LogicalKeyboardKey.arrowLeft);
    expect(nodes['c1']!.hasFocus, isTrue, reason: '音乐左移逐格到历史');
    await key(LogicalKeyboardKey.arrowLeft);
    expect(nodes['c0']!.hasFocus, isTrue, reason: '历史左移逐格到推荐');
    await key(LogicalKeyboardKey.arrowRight);
    expect(nodes['c1']!.hasFocus, isTrue, reason: '右移对称逐格');
    await key(LogicalKeyboardKey.arrowLeft);
    await key(LogicalKeyboardKey.arrowLeft);
    expect(nodes['rail']!.hasFocus, isTrue, reason: '首 chip 再左跨栏回导航');
  });

  testWidgets('插件/模块卡按钮行：卸载左逐格、查看日志与导入配置互移', (t) async {
    final nodes = <String, FocusNode>{
      for (final k in [
        'sw', 'pin', 'kernel', 'uninstall',
        'log', 'import', 'assign', 'desktop', 'clear', 'auth',
      ])
        k: FocusNode(debugLabel: k),
    };
    addTearDown(() {
      for (final n in nodes.values) {
        n.dispose();
      }
    });
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PageFirstFocus(
            escapeToOutside: true,
            child: ListView(
              children: [
                // 卡片开关行（右端单项，异高混排）
                Row(children: [const Spacer(), box(nodes['sw']!, '开关', 56)]),
                const SizedBox(height: 60),
                // 插件卡按钮行：置顶/切换内核 ... 卸载（右端）
                Row(
                  children: [
                    box(nodes['pin']!, '置顶', 90),
                    box(nodes['kernel']!, '切换内核', 110),
                    const Spacer(),
                    box(nodes['uninstall']!, '卸载', 90),
                  ],
                ),
                const SizedBox(height: 40),
                // 模块卡按钮行 Wrap 两行
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    box(nodes['log']!, '查看日志', 110),
                    box(nodes['import']!, '导入配置', 110),
                    box(nodes['assign']!, '分配配置', 110),
                    box(nodes['desktop']!, '添加到桌面', 130),
                    box(nodes['clear']!, '清除数据', 110),
                    box(nodes['auth']!, '敏感能力授权', 140),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await t.pump();
    Future<void> key(LogicalKeyboardKey k) async {
      await t.sendKeyEvent(k);
      await t.pump();
    }

    nodes['uninstall']!.requestFocus();
    await t.pump();
    await key(LogicalKeyboardKey.arrowLeft);
    expect(nodes['kernel']!.hasFocus, isTrue, reason: '卸载左移对位切换内核');
    await key(LogicalKeyboardKey.arrowLeft);
    expect(nodes['pin']!.hasFocus, isTrue, reason: '切换内核左移对位设置顶');
    await key(LogicalKeyboardKey.arrowLeft);
    expect(nodes['pin']!.hasFocus, isTrue, reason: '行首左移停住不跳层');

    nodes['log']!.requestFocus();
    await t.pump();
    await key(LogicalKeyboardKey.arrowRight);
    expect(nodes['import']!.hasFocus, isTrue, reason: '查看日志右移对位导入配置');
    await key(LogicalKeyboardKey.arrowLeft);
    expect(nodes['log']!.hasFocus, isTrue, reason: '导入配置左移对位查看日志');
  });

  test('源码契约：最近邻几何与不可见过滤在位', () {
    final scope = src('lib/pages/common/focus/ds_focus_scope.dart');
    expect(scope, contains('class DsDirectionalGeometry'));
    expect(scope, contains('dsFocusNodeVisible'));
    expect(scope, contains('IndexedStack'));
    expect(scope, contains('bool dsDirectionalMove'));
    final focusable = src('lib/pages/common/focus/ds_focusable.dart');
    expect(focusable, contains('addEarlyKeyEventHandler(_earlyDirectionKey)'));
    expect(focusable, contains('dsDirectionalMove('));
    expect(focusable, contains('_hasAncestorKeyLayer'));
    final first = src('lib/pages/common/focus/page_first_focus.dart');
    expect(first, contains('_orderedMove'));
    expect(first, contains('DsDirectionalGeometry.nearest'));
  });
}
