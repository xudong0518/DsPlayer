// TV 壳内页右/下全失效治理（2026-12-29 真机 #14）：点播/电视/搜索/
// 实验室/我的右键下键都过不去，只有最左列能上下；插件中心正常。
// 根因：DsFocusable 早期拦截「任意祖先 Focus.onKeyEvent 都让行」，
// 内容项祖先链上的框架/滚动类 Focus 误判自有键层，方向键被让行
// 吞掉。改白名单标签制（dsRailKey/dsSettingsTabsKey/tvPlayerKeys/
// 阅读器 chrome），未知祖先不让行。另 dirKey 日志此前 [DSDEBUG]
// 前缀被 LogBus 推断 D 级、release levelFloor 挡掉，导出看不到；
// 改 [dirKey] 前缀 + LogBus 保底采集（同 play 口径）。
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

  Widget box(FocusNode node, String label) => DsFocusBox(
        focusNode: node,
        onActivate: () {},
        child: SizedBox(width: 120, height: 40, child: Text(label)),
      );

  Future<void> key(WidgetTester t, LogicalKeyboardKey k) async {
    await t.sendKeyEvent(k);
    await t.pump();
  }

  testWidgets('壳结构：Rail 右进内容、未知祖先键层下右/下逐格、左回 Rail',
      (t) async {
    final railScope = FocusScopeNode();
    final contentScope = FocusScopeNode();
    final railKey =
        FocusNode(canRequestFocus: false, debugLabel: 'dsRailKey');
    final railNode = FocusNode(debugLabel: 'rail:nav.vod');
    final nodes = <String, FocusNode>{
      for (final k in ['a', 'b', 'c', 'd']) k: FocusNode(debugLabel: k),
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
                  child: box(railNode, '点播'),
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
                  // 未知祖先键层（框架/滚动类 Focus 同形态）：此前
                  // 被误判自有键层让行，右/下全吞（#14 实锤）
                  child: Focus(
                    onKeyEvent: (node, event) => KeyEventResult.ignored,
                    child: ListView(
                      children: [
                        Row(children: [
                          box(nodes['a']!, 'A'),
                          box(nodes['b']!, 'B'),
                        ]),
                        Row(children: [
                          box(nodes['c']!, 'C'),
                          box(nodes['d']!, 'D'),
                        ]),
                      ],
                    ),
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
    expect(nodes['a']!.hasFocus, isTrue, reason: 'Rail 右进内容首项');
    await key(t, LogicalKeyboardKey.arrowRight);
    expect(nodes['b']!.hasFocus, isTrue, reason: '内容右逐格不被未知祖先吞');
    await key(t, LogicalKeyboardKey.arrowDown);
    expect(nodes['d']!.hasFocus, isTrue, reason: '内容下逐格对位');
    await key(t, LogicalKeyboardKey.arrowLeft);
    expect(nodes['c']!.hasFocus, isTrue, reason: '内容左逐格');
    await key(t, LogicalKeyboardKey.arrowLeft);
    expect(railNode.hasFocus, isTrue, reason: '最左再左回 Rail');
  });

  test('源码契约：让行白名单 + 键层标签 + dirKey 日志保底', () {
    final focusable = src('lib/pages/common/focus/ds_focusable.dart');
    expect(focusable, contains('_keyLayerLabels'));
    expect(focusable, contains("'dsRailKey'"));
    expect(focusable, contains("'dsSettingsTabsKey'"));
    expect(focusable, contains("'tvPlayerKeys'"));
    final shell = src('lib/pages/shell/shell_page.dart');
    expect(shell, contains("dsKeyLayerNode('dsRailKey'"));
    final settings = src('lib/pages/settings/settings_page.dart');
    expect(settings, contains("dsKeyLayerNode('dsSettingsTabsKey'"));
    final scope = src('lib/pages/common/focus/ds_focus_scope.dart');
    expect(scope, contains("debugPrint('[dirKey]"));
    final bus = src('lib/services/log/log_bus.dart');
    expect(bus, contains("tag != 'dirkey'"));
    expect(bus, contains("tag == 'dirkey'"));
  });
}
