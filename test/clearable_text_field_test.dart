import 'package:ds_player/common/widgets/clearable_text_field.dart';
import 'package:ds_player/utils/storage_pref.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers/test_env.dart';

void main() {
  setUpAll(initTestEnv);
  setUp(() => resetBoxes(const ['setting']));

  Future<void> pump(WidgetTester t, Widget child) async {
    // fork TextField 需要 fork Material 祖先（material_ui 重定义了
    // Material/MaterialApp，官方版不被识别），与真机 GetMaterialApp 同源
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: const [
          DefaultMaterialLocalizations.delegate,
          DefaultWidgetsLocalizations.delegate,
        ],
        home: Material(child: child),
      ),
    );
  }

  testWidgets('初始无值无按钮，输入后显示，清空后消失', (t) async {
    final ctrl = TextEditingController();
    await pump(t, ClearableTextField(controller: ctrl));
    expect(find.byIcon(Icons.cancel_rounded), findsNothing);

    await t.enterText(find.byType(TextField), 'abc');
    await t.pump();
    expect(find.byIcon(Icons.cancel_rounded), findsOneWidget);

    await t.enterText(find.byType(TextField), '');
    await t.pump();
    expect(find.byIcon(Icons.cancel_rounded), findsNothing);
  });

  testWidgets('点击清除：controller 清空 + onChanged(\'\') + onClear 各触发一次', (t) async {
    final ctrl = TextEditingController(text: 'xyz');
    var changed = '';
    var cleared = 0;
    await pump(
      t,
      ClearableTextField(
        controller: ctrl,
        onChanged: (v) => changed = v,
        onClear: () => cleared++,
      ),
    );
    expect(find.byIcon(Icons.cancel_rounded), findsOneWidget);

    await t.tap(find.byIcon(Icons.cancel_rounded));
    await t.pump();
    expect(ctrl.text, isEmpty);
    expect(changed, isEmpty);
    expect(cleared, 1);
    // 清空后按钮消失
    expect(find.byIcon(Icons.cancel_rounded), findsNothing);
  });

  testWidgets('clearable:false 退化为普通 TextField，永无按钮', (t) async {
    final ctrl = TextEditingController(text: '有值');
    await pump(
      t,
      ClearableTextField(controller: ctrl, clearable: false),
    );
    expect(find.byIcon(Icons.cancel_rounded), findsNothing);
    await t.enterText(find.byType(TextField), '更多');
    await t.pump();
    expect(find.byIcon(Icons.cancel_rounded), findsNothing);
  });

  testWidgets('initialValue 自持 controller；obscureText 与 multiline 同样显示按钮', (t) async {
    await pump(
      t,
      const Column(
        children: [
          ClearableTextField(initialValue: '七猫'),
          ClearableTextField(
            initialValue: '密码',
            obscureText: true,
          ),
          ClearableTextField(initialValue: '多行', maxLines: 3),
        ],
      ),
    );
    expect(find.byIcon(Icons.cancel_rounded), findsNWidgets(3));

    // 用法二清除：onChanged('') 仍被回调（无 controller 字段的复位路径）
    var changed = '';
    await pump(
      t,
      ClearableTextField(
        initialValue: 'abc',
        onChanged: (v) => changed = v,
      ),
    );
    await t.tap(find.byIcon(Icons.cancel_rounded));
    await t.pump();
    expect(changed, isEmpty);
  });

  testWidgets('TV 接管态左右键移焦：搜索栏右到刷新/布局按钮、左回搜索栏',
      (t) async {
    // 2026-12-29 选择片源弹层实锤：只拦上下键时左右键被 readOnly
    // 光标消费，搜索栏按右到不了同行刷新按钮
    await t.runAsync(() async => Pref.debugTvKb = true);
    final refreshNode = FocusNode(debugLabel: 'refresh');
    final gridNode = FocusNode(debugLabel: 'grid');
    addTearDown(refreshNode.dispose);
    addTearDown(gridNode.dispose);
    await pump(
      t,
      Row(
        children: [
          const Expanded(
            child: ClearableTextField(
              initialValue: 'kw',
              autofocus: true,
            ),
          ),
          IconButton(
            focusNode: refreshNode,
            onPressed: () {},
            icon: const Icon(Icons.refresh_rounded),
          ),
          IconButton(
            focusNode: gridNode,
            onPressed: () {},
            icon: const Icon(Icons.grid_view_outlined),
          ),
        ],
      ),
    );
    await t.pump();
    expect(refreshNode.hasFocus, isFalse);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pump();
    // 有值时清除按钮在框内右侧，可能先落清除钮；再按右必到刷新钮
    if (!refreshNode.hasFocus) {
      await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await t.pump();
    }
    expect(refreshNode.hasFocus, isTrue, reason: '搜索栏按右应到刷新按钮');
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pump();
    expect(gridNode.hasFocus, isTrue, reason: '刷新按钮按右应到布局按钮');
    await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await t.pump();
    expect(refreshNode.hasFocus, isTrue, reason: '布局按钮按左应回刷新按钮');
  });
}
