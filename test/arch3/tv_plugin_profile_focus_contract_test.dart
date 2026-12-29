// TV 焦点修复（2026-12-29 主人蓝牙键盘真机）：
// ① 「我的」快捷卡左右显式逐格移焦（几何遍历跳格/串行）；
// ② 插件中心首焦重试窗放宽（串行 probe 超 90 帧旧上限，焦点停
//    AppBar 图标进不了列表）+ body scope 边界几何逃逸回 TabBar/
//    AppBar + 插件卡开关/按钮 DsFocusBox 焦点视觉。
import 'dart:io' show File;

import 'package:ds_player/pages/common/focus/page_first_focus.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

String src(String path) => File(path).readAsStringSync();

void main() {
  group('PageFirstFocus 行为（测试宿主为桌面，tvLike=true）', () {
    testWidgets('内容迟到超过旧 90 帧上限仍落首焦', (tester) async {
      final n1 = FocusNode();
      addTearDown(n1.dispose);
      var show = false;
      late StateSetter setOuter;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                setOuter = setState;
                return PageFirstFocus(
                  child: show
                      ? TextButton(
                          focusNode: n1,
                          onPressed: () {},
                          child: const Text('插件卡'),
                        )
                      : const SizedBox.shrink(),
                );
              },
            ),
          ),
        ),
      );
      // 空等 120 帧（>旧上限 90）：模拟插件串行 probe 未完成
      for (var i = 0; i < 120; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      setOuter(() => show = true);
      await tester.pump();
      await tester.pump();
      expect(n1.hasFocus, isTrue, reason: '迟到内容应仍被首焦重试接住');
    });

    testWidgets('escapeToOutside：列表顶按上几何逃逸到域外按钮', (tester) async {
      final outside = FocusNode();
      final inside = FocusNode();
      addTearDown(() {
        outside.dispose();
        inside.dispose();
      });
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                TextButton(
                  focusNode: outside,
                  onPressed: () {},
                  child: const Text('Tab栏'),
                ),
                PageFirstFocus(
                  escapeToOutside: true,
                  child: TextButton(
                    focusNode: inside,
                    onPressed: () {},
                    child: const Text('列表首项'),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
      expect(inside.hasFocus, isTrue, reason: '首焦落列表首项不抢顶栏');
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump();
      expect(outside.hasFocus, isTrue, reason: '顶边界按上应逃逸回域外');
    });
  });

  test('首焦重试上限放宽且逃逸接线在位', () {
    final s = src('lib/pages/common/focus/page_first_focus.dart');
    expect(s, contains('_maxRetryFrames = 600'));
    expect(s, contains('escapeToOutside'));
    expect(s, contains('DsFocusBoundary.register(_scope, _escape)'));
    final plugins = src('lib/pages/plugins/plugins_page.dart');
    expect(plugins, contains('escapeToOutside: true'));
  });

  test('插件卡开关/按钮全包 DsFocusBox 焦点视觉', () {
    final s = src('lib/pages/plugins/widgets/plugin_card.dart');
    expect(s, contains('_focusBtn('));
    expect(s, contains('Switch(value: enabled, onChanged: onToggle)'));
    // 开关/固化/置顶/特殊动作/卸载五处都经 _focusBtn
    expect('_focusBtn('.allMatches(s).length, greaterThanOrEqualTo(6));
  });

  test('我的快捷卡左右显式逐格移焦，首卡左不消费跨栏', () {
    final s = src('lib/pages/profile/profile_page.dart');
    expect(s, contains('_quickNodes'));
    expect(s, contains('_quickNodes[index - 1].requestFocus()'));
    expect(s, contains('_quickNodes[index + 1].requestFocus()'));
    expect(s, contains('focusNode: _quickNodes[index]'));
  });
}
