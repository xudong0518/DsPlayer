// TV 焦点修复六（2026-12-29 真机 #11 后）：点播页右上角 6 图标
// 右移逐格正常、左移每次跳最左列。根因：顶栏按钮无 onDirection、
// 无早期拦截，方向键走 SDK 几何遍历；左移几何无落点即触发内容区
// 只接左的跨栏通知直达左导航。修复：顶栏显式节点表左右逐格，
// 首个再左才跨栏；书架 AppBar/首页分类行尾同口径。
import 'dart:io' show File;

import 'package:ds_player/pages/common/focus/ds_focus_box.dart';
import 'package:ds_player/pages/common/focus/ds_focus_scope.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/test_env.dart';

String src(String path) => File(path).readAsStringSync();

void main() {
  setUpAll(initTestEnv);
  setUp(() => resetBoxes(const ['setting']));

  testWidgets('顶栏图标左右逐格，首个再左才跨栏回左导航', (t) async {
    final rail = FocusNode(debugLabel: 'rail');
    final nodes = List.generate(6, (i) => FocusNode(debugLabel: 'h$i'));
    final railScope = FocusScopeNode();
    final contentScope = FocusScopeNode();
    addTearDown(() {
      rail.dispose();
      for (final n in nodes) {
        n.dispose();
      }
      railScope.dispose();
      contentScope.dispose();
    });
    Widget btn(int index) => DsFocusBox(
          focusNode: nodes[index],
          onActivate: () {},
          onDirection: (dir) {
            if (dir == TraversalDirection.left) {
              if (index > 0) {
                nodes[index - 1].requestFocus();
              } else {
                DsFocusBoundary.notifyIfAtBoundary(nodes[index], dir);
              }
              return true;
            }
            if (dir == TraversalDirection.right && index < 5) {
              nodes[index + 1].requestFocus();
              return true;
            }
            return false;
          },
          child: IconButton(
            icon: const Icon(Icons.search),
            onPressed: () {},
          ),
        );
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Row(
            children: [
              DsFocusScope(
                node: railScope,
                child: DsFocusBox(
                  focusNode: rail,
                  onActivate: () {},
                  child: const SizedBox(width: 60, height: 48, child: Text('点播')),
                ),
              ),
              Expanded(
                child: DsFocusScope(
                  node: contentScope,
                  onBoundary: (dir) {
                    if (dir != TraversalDirection.left) return false;
                    rail.requestFocus();
                    return true;
                  },
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [for (var i = 0; i < 6; i++) btn(i)],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    nodes[5].requestFocus();
    await t.pump();
    for (var i = 4; i >= 0; i--) {
      await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await t.pump();
      expect(nodes[i].hasFocus, isTrue, reason: '左移逐格到 $i，不跳左导航');
      expect(rail.hasFocus, isFalse);
    }
    await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await t.pump();
    expect(rail.hasFocus, isTrue, reason: '首个再左才跨栏');
    nodes[0].requestFocus();
    await t.pump();
    for (var i = 1; i < 6; i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await t.pump();
      expect(nodes[i].hasFocus, isTrue, reason: '右移逐格到 $i');
    }
  });

  test('三处顶栏显式逐格源码契约', () {
    final vod = src('lib/pages/vod/vod_page.dart');
    expect(vod, contains('_headerNodes'));
    expect(vod, contains("debugLabel: 'vodHeader\$i'"));
    expect(vod, contains('DsFocusBoundary.notifyIfAtBoundary'));
    final shelf = src('lib/pages/shelf/shelf_page.dart');
    expect(shelf, contains("debugLabel: 'shelfHeader\$i'"));
    expect(shelf, contains('_headerActions'));
    final home = src('lib/pages/home/home_page.dart');
    expect(home, contains("debugLabel: 'homeHeader\$i'"));
    expect(home, contains('_headerDirection'));
  });
}
