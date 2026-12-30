// 焦点系统全面审计（2026-12-30 真机 v1.3.44 日志）：
// enter scope failed candidates=0 后 Rail 右进恒 entered=false。
// 根因：候选源 traversalDescendants 只递归 scope 子树（普通
// Focus 容器下节点缺席）+ 单级全有全无过滤无兜底 + 日志无
// 逐环节计数。修复：descendants 全后代 + L0..L4 分级兜底 +
// 计数日志；UTF-16 模型构造消毒收口。
import 'dart:io' show File;

import 'package:ds_player/models/t4/t4.dart' show T4Vod;
import 'package:ds_player/pages/common/focus/ds_focus_box.dart';
import 'package:ds_player/pages/common/focus/ds_focus_scope.dart';
import 'package:ds_player/pages/common/focus/focus_wrap.dart';
import 'package:ds_player/utils/text_sanitize.dart' show hasLoneSurrogate;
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
          {double w = 160, double h = 40}) =>
      DsFocusBox(
        focusNode: node,
        onActivate: () {},
        child: SizedBox(width: w, height: h, child: Text(label)),
      );

  // 壳结构：Rail scope + 内容 scope(IndexedStack 保活)；内容项
  // 挂普通 Focus 容器（滚动区键层形态）之下——旧候选源盲区
  Future<({FocusNode rail})> pumpShell(
    WidgetTester t, {
    required Widget content,
  }) async {
    final railScope = FocusScopeNode();
    final contentScope = FocusScopeNode();
    final railKey = dsKeyLayerNode('dsRailKey', canRequestFocus: false);
    final rail = FocusNode(debugLabel: 'rail');
    addTearDown(() {
      railScope.dispose();
      contentScope.dispose();
      railKey.dispose();
      rail.dispose();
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
                  child: box(rail, '点播', w: 66, h: 32),
                ),
              ),
              Expanded(
                child: DsFocusScope(
                  node: contentScope,
                  child: IndexedStack(
                    index: 1,
                    children: [
                      Align(
                        alignment: Alignment.topLeft,
                        child: box(FocusNode(), '保活页'),
                      ),
                      content,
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
    rail.requestFocus();
    await t.pump();
    return (rail: rail);
  }

  testWidgets('普通 Focus 容器下内容项：右进落首项（旧候选源盲区）', (t) async {
    late FocusNode site, card;
    final nodes = await pumpShell(
      t,
      content: Builder(
        builder: (context) => Focus(
          canRequestFocus: false,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              box(site = FocusNode(debugLabel: 'site'), '站源名'),
              box(card = FocusNode(debugLabel: 'card'), '首卡'),
            ],
          ),
        ),
      ),
    );
    expect(nodes.rail.hasFocus, isTrue);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pump();
    expect(site.hasFocus, isTrue, reason: '右进落容器内首项，不卡死');
    expect(card.hasFocus, isFalse);
  });

  testWidgets('严格候选为0（屏外中心）：分级兜底落焦不 entered=false', (t) async {
    late FocusNode card;
    await pumpShell(
      t,
      content: Align(
        alignment: Alignment.topLeft,
        child: Transform.translate(
          // 中心远出内容域（滚动屏外形态）：L0/L1 全灭，L2 兜底
          offset: const Offset(0, 2000),
          child: box(card = FocusNode(debugLabel: 'card'), '屏外卡'),
        ),
      ),
    );
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pump();
    expect(card.hasFocus, isTrue, reason: 'L2 真可见屏外兜底落焦');
  });

  testWidgets('严格候选为0（Visibility 误杀）：L3 兜底落焦', (t) async {
    late FocusNode site;
    await pumpShell(
      t,
      content: Visibility(
        visible: false,
        maintainState: true,
        maintainSize: true,
        maintainAnimation: true,
        child: Align(
          alignment: Alignment.topLeft,
          child: box(site = FocusNode(debugLabel: 'site'), '站源名'),
        ),
      ),
    );
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pump();
    expect(site.hasFocus, isTrue, reason: 'L3 可聚焦+中心在域兜底，不卡死');
  });

  test('T4Vod 直构造孤立代理消毒（UTF-16 收口）', () {
    final vod = T4Vod(
      vodId: 'id\ud83d',
      vodName: '🔥┃短剧\ud83d┃推荐',
      vodPic: 'http://x/\udc00.jpg',
    );
    expect(hasLoneSurrogate(vod.vodId), isFalse);
    expect(hasLoneSurrogate(vod.vodName), isFalse);
    expect(hasLoneSurrogate(vod.vodPic), isFalse);
    expect(vod.vodName, contains('🔥'), reason: '成对代理 emoji 保留');
  });

  test('源码契约：全后代候选+分级兜底+计数日志+版本 1.3.52', () {
    final wrap = src('lib/pages/common/focus/focus_wrap.dart');
    expect(wrap, contains('scope.descendants'));
    expect(wrap, contains('level=\$level'));
    expect(wrap, contains('invisible=\$invisible'));
    expect(wrap, contains('dsFocusNodeInvisibleReason(n)'));
    final scope = src('lib/pages/common/focus/ds_focus_scope.dart');
    expect(scope, contains('dsFocusNodeInvisibleReason'));
    // v1.3.46：IndexedStack 序号比对恒误判激活页，已删除该分支
    expect(scope, isNot(contains("'indexedStack'")));
    final focusable = src('lib/pages/common/focus/ds_focusable.dart');
    expect(focusable, contains('yield ancestorKeyLayer node=\${dsFocusNodeId(_node)}'));
    final pubspec = src('pubspec.yaml');
    expect(pubspec, contains('version: 1.3.52+180'));
    expect(pubspec, contains('- path: docs/changelog/v1.3.52.md'));
    expect(src('docs/changelog/v1.3.52.md'), contains('v1.3.52'));
    expect(src('docs/changelog/README.md'), contains('[v1.3.52]'));
    expect(src('docs/README.md'), contains('v1.3.52.md'));
  });
}
