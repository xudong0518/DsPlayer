// TV 焦点秩序修复（2026-12-29 真机 #11 插件中心）：左右移动会
// 移到上一层看不到光标、上下对不到也会出去。根因：几何逃逸候选
// 含下层壳子/相邻 tab 节点 + 顶栏焦点走 SDK 全局几何。改行序
// 遍历：左右同行逐格行边停住、上下行序对位、候选限本路由顶栏
// 与当前 tab。本文件 Widget 实跑秩序链路 + 源码契约。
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

  testWidgets('插件中心行序：左右不跳层、上下对位、相邻 tab 不截胡',
      (t) async {
    final nodes = <String, FocusNode>{
      for (final k in [
        'back', 'shield', 'tab0', 'tab1', 'tab2',
        'search', 'clear', 'sw', 'b0', 'b1', 'b2', 'fab', 'otherTab',
      ])
        k: FocusNode(debugLabel: k),
    };
    addTearDown(() {
      for (final n in nodes.values) {
        n.dispose();
      }
    });
    Widget box(String k, double w) => DsFocusBox(
          focusNode: nodes[k],
          onActivate: () {},
          child: SizedBox(width: w, height: 40, child: Text(k)),
        );
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          floatingActionButton: box('fab', 56),
          body: Column(
            children: [
              // AppBar 行：返回（左）+ 盾牌（右）
              Row(children: [
                box('back', 48),
                const Spacer(),
                box('shield', 48),
              ]),
              // TabBar 行
              Row(children: [box('tab0', 80), box('tab1', 80), box('tab2', 80)]),
              Expanded(
                child: PageFirstFocus(
                  escapeToOutside: true,
                  child: ListView(
                    children: [
                      // 横幅行：搜索 + 清空置顶（右）
                      Row(children: [
                        const Spacer(),
                        box('search', 48),
                        box('clear', 80),
                      ]),
                      // 卡片开关行（右）
                      Row(children: [const Spacer(), box('sw', 56)]),
                      // 相邻 tab 预构建域（inactive）：夹在行间也不截胡
                      PageFirstFocus(
                        active: false,
                        escapeToOutside: true,
                        child: Row(children: [box('otherTab', 120)]),
                      ),
                      // 卡内按钮行
                      Row(children: [box('b0', 90), box('b1', 90), box('b2', 90)]),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await t.pump();
    bool has(String k) => nodes[k]!.hasFocus;
    Future<void> key(LogicalKeyboardKey k) async {
      await t.sendKeyEvent(k);
      await t.pump();
    }

    expect(has('search'), isTrue, reason: '首焦落横幅首项');
    await key(LogicalKeyboardKey.arrowRight);
    expect(has('clear'), isTrue, reason: '同行右移逐格');
    await key(LogicalKeyboardKey.arrowRight);
    expect(has('clear'), isTrue, reason: '行边停住，不跳上一层盾牌');
    await key(LogicalKeyboardKey.arrowDown);
    expect(has('sw'), isTrue, reason: '下移对位到卡片开关行');
    await key(LogicalKeyboardKey.arrowLeft);
    expect(has('sw'), isTrue, reason: '单项行左移停住，不跳层');
    await key(LogicalKeyboardKey.arrowDown);
    expect(has('b2'), isTrue, reason: '下移跳过相邻 tab 域、对位最右按钮');
    await key(LogicalKeyboardKey.arrowLeft);
    expect(has('b1'), isTrue, reason: '按钮行左移逐格');
    await key(LogicalKeyboardKey.arrowLeft);
    expect(has('b0'), isTrue);
    await key(LogicalKeyboardKey.arrowLeft);
    expect(has('b0'), isTrue, reason: '行首左移停住');
    await key(LogicalKeyboardKey.arrowUp);
    expect(has('sw'), isTrue, reason: '上移对位回开关行（横向最近）');
    await key(LogicalKeyboardKey.arrowUp);
    expect(has('clear'), isTrue, reason: '上移对位回横幅行');
    await key(LogicalKeyboardKey.arrowUp);
    expect(has('tab2'), isTrue, reason: '上移落 TabBar 对位标签');
    await key(LogicalKeyboardKey.arrowLeft);
    expect(has('tab1'), isTrue, reason: 'Tab 行左移逐格');
    await key(LogicalKeyboardKey.arrowUp);
    expect(has('back'), isTrue, reason: '上移落 AppBar 对位项');
    await key(LogicalKeyboardKey.arrowRight);
    expect(has('shield'), isTrue, reason: 'AppBar 行右移逐格');
    await key(LogicalKeyboardKey.arrowRight);
    expect(has('shield'), isTrue, reason: 'AppBar 行边停住');
    await key(LogicalKeyboardKey.arrowDown);
    expect(has('tab2'), isTrue, reason: '顶栏下移回 TabBar 对位');
    // FAB 是末行：从按钮行下移可达、再下停住
    nodes['b2']!.requestFocus();
    await t.pump();
    await key(LogicalKeyboardKey.arrowDown);
    expect(has('fab'), isTrue, reason: '末行下移落 FAB');
    await key(LogicalKeyboardKey.arrowDown);
    expect(has('fab'), isTrue, reason: '末行停住不出去');
  });

  test('行序遍历与裸控件包框接线在位', () {
    final first = src('lib/pages/common/focus/page_first_focus.dart');
    expect(first, contains('_orderedMove'));
    expect(first, contains('_candidates()'));
    expect(first, contains('ModalRoute.of(context)'));
    // 左右不逃逸
    expect(first, contains('direction == TraversalDirection.left'));
    final plugins = src('lib/pages/plugins/plugins_page.dart');
    expect(plugins, contains('_fabFocus'));
    expect(plugins, contains("tooltip: '返回'"));
    for (final f in [
      'lib/pages/plugins/widgets/services_tab.dart',
      'lib/pages/plugins/widgets/process_tab.dart',
      'lib/pages/plugins/widgets/market_tab.dart',
      'lib/pages/plugins/widgets/vpm_modules_tab.dart',
    ]) {
      expect(src(f), contains('DsFocusBox('), reason: '$f 裸控件须包可见焦点框');
    }
    final services = src('lib/pages/plugins/widgets/services_tab.dart');
    expect(services, contains('showButtonMenu()'));
  });
}
