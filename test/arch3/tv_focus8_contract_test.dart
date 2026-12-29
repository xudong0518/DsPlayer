// TV 点播/电视右移回归治理（2026-12-29 真机 #13）：插件中心已好，
// 点播/电视往右只能按一个。根因链：海报网格祖先滚动键层
// （PagedVodScrollView Focus.onKeyEvent 只管上下）被早期拦截一律
// 让行，左右落进 Scrollable Shortcuts 被 ScrollIntent 截胡；
// descendantsFocusable 播放器容器自身获焦时早期拦截直接 ignored，
// 右移进容器后卡死；原生焦点项走 SDK 几何遍历可落保活页重叠
// 节点；站源名右移走几何落点不可靠。修复：滚动键层左右不让行、
// 容器自身可移出、原生项同走最近邻、站源名显式逐格链，另加
// [DSDEBUG] dirKey 方向键诊断日志（节流、无用户内容）。
import 'dart:io' show File;

import 'package:ds_player/pages/common/focus/ds_focus_box.dart';
import 'package:ds_player/pages/common/focus/ds_focus_scope.dart';
import 'package:ds_player/pages/common/focus/ds_focusable.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show KeyEventResult;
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

  Future<void> key(WidgetTester t, LogicalKeyboardKey k) async {
    await t.sendKeyEvent(k);
    await t.pump();
  }

  testWidgets('海报网格行：滚动键层祖先下右移连按逐格不卡、左移对称', (t) async {
    final nodes = <String, FocusNode>{
      for (final k in ['g0', 'g1', 'g2', 'g3'])
        k: FocusNode(debugLabel: k),
    };
    final scrollKey =
        FocusNode(canRequestFocus: false, debugLabel: 'dsScrollKey');
    addTearDown(() {
      for (final n in nodes.values) {
        n.dispose();
      }
      scrollKey.dispose();
    });
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Focus(
            focusNode: scrollKey,
            // 只管上下（PagedVodScrollView 同形态），左右须不被截胡
            onKeyEvent: (node, event) =>
                event.logicalKey == LogicalKeyboardKey.arrowDown ||
                        event.logicalKey == LogicalKeyboardKey.arrowUp
                    ? KeyEventResult.handled
                    : KeyEventResult.ignored,
            child: ListView(
              children: [
                Row(
                  children: [
                    box(nodes['g0']!, '卡0', 120),
                    box(nodes['g1']!, '卡1', 120),
                    box(nodes['g2']!, '卡2', 120),
                    box(nodes['g3']!, '卡3', 120),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await t.pump();
    nodes['g0']!.requestFocus();
    await t.pump();
    await key(t, LogicalKeyboardKey.arrowRight);
    expect(nodes['g1']!.hasFocus, isTrue, reason: '右移第一步逐格');
    await key(t, LogicalKeyboardKey.arrowRight);
    expect(nodes['g2']!.hasFocus, isTrue, reason: '右移第二步不卡');
    await key(t, LogicalKeyboardKey.arrowRight);
    expect(nodes['g3']!.hasFocus, isTrue, reason: '右移第三步不卡');
    await key(t, LogicalKeyboardKey.arrowLeft);
    expect(nodes['g2']!.hasFocus, isTrue, reason: '左移对称逐格');
    await key(t, LogicalKeyboardKey.arrowLeft);
    expect(nodes['g1']!.hasFocus, isTrue);
  });

  testWidgets('播放器容器 descendantsFocusable 自身获焦右移可移出', (t) async {
    final player = FocusNode(debugLabel: 'player');
    final next = FocusNode(debugLabel: 'next');
    final prev = FocusNode(debugLabel: 'prev');
    addTearDown(() {
      player.dispose();
      next.dispose();
      prev.dispose();
    });
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Row(
            children: [
              box(prev, '频道', 100),
              DsFocusable(
                focusNode: player,
                descendantsFocusable: true,
                onActivate: () {},
                child: const SizedBox(width: 300, height: 120),
              ),
              box(next, '源', 100),
            ],
          ),
        ),
      ),
    );
    await t.pump();
    prev.requestFocus();
    await t.pump();
    await key(t, LogicalKeyboardKey.arrowRight);
    expect(player.hasFocus, isTrue, reason: '右移进播放器容器');
    await key(t, LogicalKeyboardKey.arrowRight);
    expect(next.hasFocus, isTrue, reason: '容器内再右移出不卡');
    await key(t, LogicalKeyboardKey.arrowLeft);
    expect(player.hasFocus, isTrue, reason: '左移回容器');
    await key(t, LogicalKeyboardKey.arrowLeft);
    expect(prev.hasFocus, isTrue, reason: '容器左移出对称');
  });

  testWidgets('原生按钮行在 DsFocusScope 内右移连按走最近邻不落重叠节点',
      (t) async {
    final nodes = <String, FocusNode>{
      for (final k in ['b0', 'b1', 'b2', 'ghost'])
        k: FocusNode(debugLabel: k),
    };
    addTearDown(() {
      for (final n in nodes.values) {
        n.dispose();
      }
    });
    Widget btn(String k) => TextButton(
          focusNode: nodes[k],
          onPressed: () {},
          child: SizedBox(width: 80, child: Text(k)),
        );
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DsFocusScope(
            onBoundary: (_) => false,
            child: IndexedStack(
              index: 1,
              children: [
                Row(children: [btn('ghost')]),
                Row(children: [btn('b0'), btn('b1'), btn('b2')]),
              ],
            ),
          ),
        ),
      ),
    );
    await t.pump();
    nodes['b0']!.requestFocus();
    await t.pump();
    await key(t, LogicalKeyboardKey.arrowRight);
    expect(nodes['b1']!.hasFocus, isTrue, reason: '原生项右移逐格');
    await key(t, LogicalKeyboardKey.arrowRight);
    expect(nodes['b2']!.hasFocus, isTrue, reason: '原生项右移第二步不卡');
    expect(nodes['ghost']!.hasFocus, isFalse, reason: '不落保活重叠节点');
  });

  test('源码契约：滚动键层标识/站源名链/诊断日志', () {
    final scope = src('lib/pages/common/focus/ds_focus_scope.dart');
    final focusable = src('lib/pages/common/focus/ds_focusable.dart');
    final paged = src('lib/common/widgets/paged_vod_scroll_view.dart');
    final vod = src('lib/pages/vod/vod_page.dart');
    expect(scope, contains('[DSDEBUG] dirKey'));
    expect(scope, contains('dsDirKeyLog'));
    expect(scope, contains('class DsDirectionalGeometry'));
    expect(focusable, contains('addEarlyKeyEventHandler(_earlyDirectionKey)'));
    expect(focusable, contains("'dsScrollKey'"));
    expect(paged, contains("debugLabel: 'dsScrollKey'"));
    expect(vod, contains("debugLabel: 'vodSite'"));
    expect(vod, contains('_headerNodes[0].requestFocus()'));
    expect(vod, contains('_siteNode.requestFocus()'));
    expect(vod, contains('DsFocusBoundary.notifyIfAtBoundary'));
  });
}
