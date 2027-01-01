// 点站源名打不开选择片源弹层（2026-12-30 主人真机 v1.3.50）：
// OK 按下（KeyDown）在顶栏站源名打开弹层，弹层首焦落当前使用项，
// 同一次物理按键的松开（KeyUp）派发到当前项；当前项带长按语义，
// 旧逻辑把「没见过 KeyDown」当 held=0 短按激活，弹层刚打开就被
// 当前项选中关闭，表象为直接 toast「已切换到当前源」。
// 修复：DsFocusable 没在本节点见过 KeyDown 的 KeyUp 吞掉不激活；
// 焦点移走作废未完成的按下记录。正常短按/长按语义不变。
import 'dart:io' show File;

import 'package:ds_player/pages/common/focus/ds_focusable.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';

String src(String path) => File(path).readAsStringSync();

void main() {
  Future<FocusNode> pumpItem(
    WidgetTester tester, {
    required void Function() onActivate,
    required void Function() onLongPress,
  }) async {
    final node = FocusNode();
    addTearDown(node.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DsFocusable(
            focusNode: node,
            onActivate: onActivate,
            onLongPressActivate: onLongPress,
            child: const SizedBox(width: 100, height: 40),
          ),
        ),
      ),
    );
    node.requestFocus();
    await tester.pump();
    expect(node.hasPrimaryFocus, isTrue);
    return node;
  }

  testWidgets('孤立 KeyUp（弹层打开同一次按键的松开）不激活', (tester) async {
    var activated = 0;
    var longPressed = 0;
    await pumpItem(
      tester,
      onActivate: () => activated++,
      onLongPress: () => longPressed++,
    );
    // 本节点没见过 KeyDown，直接收到 KeyUp = 打开弹层那次按键的松开
    await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(activated, 0, reason: '孤立 KeyUp 不得当短按选中当前项关弹层');
    expect(longPressed, 0);
  });

  testWidgets('正常短按（down+up）仍激活', (tester) async {
    var activated = 0;
    var longPressed = 0;
    await pumpItem(
      tester,
      onActivate: () => activated++,
      onLongPress: () => longPressed++,
    );
    await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(activated, 1);
    expect(longPressed, 0);
  });

  testWidgets('正常长按（down 保持 ≥400ms+up）仍走长按', (tester) async {
    var activated = 0;
    var longPressed = 0;
    await pumpItem(
      tester,
      onActivate: () => activated++,
      onLongPress: () => longPressed++,
    );
    await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
    // _handleOkMenuKey 用 DateTime.now() 计时，fake async pump 不推进
    // 真实时钟——runAsync 真等 450ms 再松开
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 450)),
    );
    await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(activated, 0);
    expect(longPressed, 1);
  });

  test('源码契约：孤立 KeyUp 守卫+失焦清记录+版本 1.3.62', () {
    final focusable = src('lib/pages/common/focus/ds_focusable.dart');
    expect(focusable, contains('if (downAt == null)'));
    expect(focusable, contains('if (!v) _okDownAt = null;'));
    // 弹层侧首焦当前项/逐项节点链保持（v1.3.50 修复不回退）
    final sheet = src('lib/pages/shared/site_picker_sheet.dart');
    expect(sheet, contains('_focusCurrentInitially'));
    expect(sheet, contains('sitePickerFocusTarget'));
    final pubspec = src('pubspec.yaml');
    expect(pubspec, contains('version: 1.3.67+195'));
    expect(pubspec, contains('- path: docs/changelog/v1.3.62.md'));
    expect(src('docs/changelog/v1.3.62.md'), contains('v1.3.62'));
    expect(src('docs/changelog/README.md'), contains('[v1.3.62]'));
    expect(src('docs/README.md'), contains('v1.3.62.md'));
  });
}
