// Rail 右进内容失效（2026-12-30 真机 #15 日志）：Rail 右键全
// dirkey none，上下正常。根因：tvfocus9 让行白名单靠
// FocusNode.debugLabel，release 构建恒 null、永不命中，早期拦截
// 不让行吞掉右键，_onRailKey 右进内容等不到键；CI debug 形态
// debugLabel 有效故测试绿。改键层注册表标记（Expando，release
// 有效），七处键层节点统一 dsKeyLayerNode 创建。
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
    // 键层标记走注册表：debugLabel 在 release 恒 null（#15 真机
    // 日志右键全 none 实锤），白名单靠它永不命中
    final railKey = dsKeyLayerNode('dsRailKey', canRequestFocus: false);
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

  test('源码契约：键层注册表标记 + 让行不读 debugLabel + 版本对齐', () {
    final scope = src('lib/pages/common/focus/ds_focus_scope.dart');
    expect(scope, contains('dsKeyLayerNode'));
    expect(scope, contains('dsKeyLayerLabelOf'));
    expect(scope, contains('rootTotal='));
    final focusable = src('lib/pages/common/focus/ds_focusable.dart');
    expect(focusable, contains('dsKeyLayerLabelOf(w.focusNode)'));
    expect(focusable, isNot(contains('w.focusNode?.debugLabel')));
    for (final entry in const {
      'lib/pages/shell/shell_page.dart': "dsKeyLayerNode('dsRailKey'",
      'lib/pages/settings/settings_page.dart':
          "dsKeyLayerNode('dsSettingsTabsKey'",
      'lib/common/widgets/paged_vod_scroll_view.dart':
          "dsKeyLayerNode('dsScrollKey'",
      'lib/plugin/player_kernel/widgets/kernel_control_layer.dart':
          "dsKeyLayerNode('tvPlayerKeys'",
      'lib/pages/reader/novel_reader_view.dart':
          "dsKeyLayerNode('novelReaderKeys'",
      'lib/pages/reader/comic_reader_view.dart':
          "dsKeyLayerNode('comicReaderKeys'",
    }.entries) {
      expect(src(entry.key), contains(entry.value), reason: entry.key);
    }
    // 版本口径：每次更新 +0.01（主人 2026-12-30 新规）
    final pubspec = src('pubspec.yaml');
    expect(pubspec, contains('version: 1.3.71+199'));
    expect(pubspec, contains('- path: docs/changelog/v1.3.62.md'));
    expect(src('docs/changelog/v1.3.62.md'), contains('v1.3.62'));
    expect(src('docs/changelog/README.md'), contains('[v1.3.62]'));
  });
}
