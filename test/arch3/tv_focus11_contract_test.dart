// Rail 右进内容落焦失败（2026-12-30 真机 v1.3.43 日志）：
// entered=true focus=null 后焦点落顶栏图标 664,4，按下回 Rail。
// focus=null 是 debugLabel 在 release 恒 null 的误报；真因是
// focusScopeMemoryOrFirst 只按矩形相交过滤，保活页/顶栏截胡
// 首项与记忆。修复：候选真可见+阅读序首项+落焦校验重试，
// 日志记 enter scope target 标识@rect。
import 'dart:io' show File;

import 'package:ds_player/pages/common/focus/ds_focus_box.dart';
import 'package:ds_player/pages/common/focus/ds_focus_scope.dart';
import 'package:ds_player/pages/common/focus/focus_wrap.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show KeyEventResult;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/test_env.dart';

String src(String path) => File(path).readAsStringSync();

void main() {
  setUpAll(initTestEnv);
  setUp(() => resetBoxes(const ['setting']));

  Widget box(FocusNode node, String label,
          {double w = 120, double h = 40}) =>
      DsFocusBox(
        focusNode: node,
        onActivate: () {},
        child: SizedBox(width: w, height: h, child: Text(label)),
      );

  Future<void> key(WidgetTester t, LogicalKeyboardKey k) async {
    await t.sendKeyEvent(k);
    await t.pump();
  }

  testWidgets('壳结构：右进落内容首项（非顶栏/保活页）、下逐格、左回 Rail、再右回记忆',
      (t) async {
    final railScope = FocusScopeNode();
    final contentScope = FocusScopeNode();
    final railKey = dsKeyLayerNode('dsRailKey', canRequestFocus: false);
    final railNode = FocusNode(debugLabel: 'rail:nav.vod');
    final nodes = <String, FocusNode>{
      for (final k in ['hidden', 'site', 'icon', 'chip', 'card'])
        k: FocusNode(debugLabel: k),
    };
    addTearDown(() {
      railScope.dispose();
      contentScope.dispose();
      railKey.dispose();
      railNode.dispose();
      for (final n in nodes.values) {
        n.dispose();
      }
    });
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Row(
            children: [
              Focus(
                focusNode: railKey,
                onKeyEvent: (node, event) {
                  if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
                    focusScopeMemoryOrFirst(contentScope);
                    return KeyEventResult.handled;
                  }
                  return KeyEventResult.ignored;
                },
                child: DsFocusScope(
                  node: railScope,
                  child: box(railNode, '点播', w: 66, h: 32),
                ),
              ),
              Expanded(
                child: DsFocusScope(
                  node: contentScope,
                  onBoundary: (dir) {
                    if (dir != TraversalDirection.left) return false;
                    railNode.requestFocus();
                    return true;
                  },
                  // 保活页（IndexedStack 非激活）节点遍历序在前、
                  // rect 与激活页重叠：旧实现会截胡首项
                  child: IndexedStack(
                    index: 1,
                    children: [
                      Align(
                        alignment: Alignment.topLeft,
                        child: box(nodes['hidden']!, '保活页'),
                      ),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              box(nodes['site']!, '站源名', w: 200),
                              const Spacer(),
                              box(nodes['icon']!, '顶栏图标', w: 34, h: 42),
                            ],
                          ),
                          box(nodes['chip']!, '分类首chip'),
                          box(nodes['card']!, '首卡'),
                        ],
                      ),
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
    railNode.requestFocus();
    await t.pump();
    await key(t, LogicalKeyboardKey.arrowRight);
    expect(nodes['site']!.hasFocus, isTrue,
        reason: '右进落可见内容首项站源名，非顶栏图标/保活页');
    await key(t, LogicalKeyboardKey.arrowDown);
    expect(nodes['chip']!.hasFocus, isTrue, reason: '内容下逐格到分类 chip');
    await key(t, LogicalKeyboardKey.arrowDown);
    expect(nodes['card']!.hasFocus, isTrue, reason: '继续下到首卡');
    await key(t, LogicalKeyboardKey.arrowLeft);
    // 首卡最左再左：域内无左候选走边界回 Rail（或先到同列上层，
    // 两种都不得落保活页/顶栏）；连按至回 Rail 为止
    for (var i = 0; i < 3 && !railNode.hasFocus; i++) {
      await key(t, LogicalKeyboardKey.arrowLeft);
    }
    expect(railNode.hasFocus, isTrue, reason: '最左再左回 Rail');
    expect(nodes['hidden']!.hasFocus, isFalse, reason: '不落保活页');
    await key(t, LogicalKeyboardKey.arrowRight);
    expect(
      nodes.values.any((n) => n.hasFocus) && !nodes['hidden']!.hasFocus,
      isTrue,
      reason: '再右回内容记忆项（真可见）',
    );
  });

  test('源码契约：真可见候选+阅读序+校验重试+日志目标+版本 1.3.62', () {
    final wrap = src('lib/pages/common/focus/focus_wrap.dart');
    expect(wrap, contains('dsFocusNodeInvisibleReason(n)'));
    expect(wrap, contains('enter scope target='));
    expect(wrap, contains('_retryEnterScope(scope, 20)'));
    final shell = src('lib/pages/shell/shell_page.dart');
    expect(shell, contains('dsFocusNodeId(FocusManager.instance.primaryFocus)'));
    expect(shell, isNot(contains('primaryFocus?.debugLabel')));
    final pubspec = src('pubspec.yaml');
    expect(pubspec, contains('version: 1.3.70+198'));
    expect(pubspec, contains('- path: docs/changelog/v1.3.62.md'));
    expect(src('docs/changelog/v1.3.62.md'), contains('v1.3.62'));
    expect(src('docs/changelog/README.md'), contains('[v1.3.62]'));
    expect(src('docs/README.md'), contains('v1.3.62.md'));
  });
}
