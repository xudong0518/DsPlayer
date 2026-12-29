import 'dart:io';

import 'package:ds_player/pages/common/focus/ds_focus_scope.dart';
import 'package:ds_player/pages/common/focus/ds_focusable.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

String _read(String path) => File(path).readAsStringSync();

/// TV 焦点跨栏（2026-12-29 主人蓝牙键盘真机纠正）：左导航与内容区
/// 双向互通、设置左右栏互通。根因是旧困域定稿 + DsFocusScope.onBoundary
/// 的 Actions 路径收不到事件（DsFocusable 自带 DirectionalFocusIntent
/// Action 最近者胜），边界通知改走 DsFocusBoundary 注册表。
void main() {
  group('边界通知机制（Widget 实跑）', () {
    Future<void> pumpTwo(WidgetTester t, List<TraversalDirection> hits) async {
      await t.pumpWidget(
        MaterialApp(
          home: Material(
            child: DsFocusScope(
              onBoundary: (dir) {
                hits.add(dir);
                return true;
              },
              child: const Row(
                children: [
                  DsFocusable(
                    autofocus: true,
                    child: SizedBox(width: 80, height: 40, child: Text('A')),
                  ),
                  DsFocusable(
                    child: SizedBox(width: 80, height: 40, child: Text('B')),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await t.pump();
    }

    testWidgets('域内移动不触发边界，到左边界再按左才触发', (t) async {
      final hits = <TraversalDirection>[];
      await pumpTwo(t, hits);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await t.pump();
      expect(hits, isEmpty, reason: 'A→B 域内移动成功不应报边界');
      await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await t.pump();
      expect(hits, isEmpty, reason: 'B→A 域内移动成功不应报边界');
      await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await t.pump();
      expect(hits, [TraversalDirection.left], reason: 'A 最左再按左应报左边界');
    });

    testWidgets('子域不接管时向外层冒泡', (t) async {
      final hits = <String>[];
      await t.pumpWidget(
        MaterialApp(
          home: Material(
            child: DsFocusScope(
              onBoundary: (dir) {
                hits.add('outer');
                return true;
              },
              child: DsFocusScope(
                onBoundary: (dir) {
                  hits.add('inner');
                  return false;
                },
                child: const DsFocusable(
                  autofocus: true,
                  child: SizedBox(width: 80, height: 40, child: Text('A')),
                ),
              ),
            ),
          ),
        ),
      );
      await t.pump();
      await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await t.pump();
      expect(hits, ['inner', 'outer']);
    });
  });

  group('跨栏接线（源码契约）', () {
    test('壳：Rail 右键进内容、内容左边界回 Rail 当前项', () {
      final shell = _read('lib/pages/shell/shell_page.dart');
      expect(shell, contains('case LogicalKeyboardKey.arrowRight:'));
      expect(shell, contains('focusScopeMemoryOrFirst(_contentScope)'));
      expect(shell, contains('if (dir != TraversalDirection.left) return false;'));
      expect(shell, contains('_focusRailCurrent();'));
      expect(shell, isNot(contains('按右不再进内容区')));
    });

    test('设置：左菜单右键进右列、右列左边界回左菜单当前项', () {
      final settings = _read('lib/pages/settings/settings_page.dart');
      expect(settings, contains('case LogicalKeyboardKey.arrowRight:'));
      expect(settings, contains('focusScopeMemoryOrFirst(_contentScope)'));
      expect(settings, contains('_tabNodeFor(safe).requestFocus()'));
      expect(settings, isNot(contains('按右不再进内容区')));
    });

    test('边界注册表与移焦失败通知在位', () {
      final scope = _read('lib/pages/common/focus/ds_focus_scope.dart');
      expect(scope, contains('abstract final class DsFocusBoundary'));
      expect(scope, contains('notifyIfAtBoundary'));
      final focusable = _read('lib/pages/common/focus/ds_focusable.dart');
      expect(
        focusable,
        contains('DsFocusBoundary.notifyIfAtBoundary(before, intent.direction)'),
      );
    });

    test('Web 转发层未消费到边界时通知跨栏，页面消费不跨', () {
      final web = _read('lib/pages/web/web_tv_keys.dart');
      expect(web, contains('DsFocusBoundary.notifyIfAtBoundary(focusNode, dir)'));
      expect(web, contains('if (consumed || dir == null) return;'));
    });

    test('Web 左右键空间兜底在位：焦点未动移焦、无候选回 0 跨栏', () {
      final web = _read('lib/pages/web/web_tv_keys.dart');
      expect(web, contains('document.activeElement !== t'));
      expect(web, contains('if(!best) return 0'));
      expect(web, contains('data-ds-tv-fallback'));
    });

    test('TV 输入框四方向全移焦（搜索栏右到同行按钮）', () {
      final field = _read('lib/common/widgets/clearable_text_field.dart');
      expect(field, contains('TvKeys.isLeft(event.logicalKey)'));
      expect(field, contains('TvKeys.isRight(event.logicalKey)'));
      expect(field, isNot(contains('左右键留给')));
    });

    test('搜索键盘子域右逃逸、左冒泡', () {
      final search = _read('lib/pages/search/search_page.dart');
      expect(search, contains('focusGeometricEscape(_kbScope, dir)'));
      expect(search, contains('DsFocusScope('));
    });
  });
}
