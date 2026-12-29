// TV 焦点修复四（2026-12-29 真机 #10 三处）：
// ① 模块 tab 横幅只能下移、上不到顶部（逃逸挂 Actions 层被途中消费）
// ② 我的页快捷卡右移逐格、左移不动（onDirection 同样挂 Actions 层）
// ③ 选择片源搜索框按右到不了刷新/网格钮（祖先 Focus.onKeyEvent
//    收不到键 / ignoreTextFields 吞 intent）
// 三处统一改 FocusManager 早期键处理器 + 可见焦点框，本文件 Widget
// 实跑三条链路（祖先 Shortcuts 模拟途中消费方，早期层须抢先）。
import 'dart:io' show File;

import 'package:ds_player/common/widgets/clearable_text_field.dart';
import 'package:ds_player/pages/common/focus/ds_focus_box.dart';
import 'package:ds_player/pages/common/focus/ds_focus_scope.dart';
import 'package:ds_player/pages/common/focus/page_first_focus.dart';
import 'package:ds_player/utils/storage_pref.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/test_env.dart';

String src(String path) => File(path).readAsStringSync();

void main() {
  setUpAll(initTestEnv);
  setUp(() => resetBoxes(const ['setting']));

  testWidgets('快捷卡左移：祖先 Shortcuts 消费 arrowLeft 时仍逐格回', (t) async {
    final nodes = List.generate(3, (i) => FocusNode(debugLabel: 'q$i'));
    addTearDown(() {
      for (final n in nodes) {
        n.dispose();
      }
    });
    Widget tile(int index) => Expanded(
          child: DsFocusBox(
            focusNode: nodes[index],
            onDirection: (dir) {
              if (dir == TraversalDirection.left && index > 0) {
                nodes[index - 1].requestFocus();
                return true;
              }
              if (dir == TraversalDirection.right && index < 2) {
                nodes[index + 1].requestFocus();
                return true;
              }
              return false;
            },
            child: SizedBox(height: 48, child: Text('卡$index')),
          ),
        );
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Shortcuts(
            // 模拟途中消费方：祖先层把 arrowLeft 绑走（旧 Actions
            // 路径下 onDirection 永远收不到，左移焊死）
            shortcuts: const <ShortcutActivator, Intent>{
              SingleActivator(LogicalKeyboardKey.arrowLeft):
                  DoNothingAndStopPropagationIntent(),
            },
            child: Row(children: [tile(0), tile(1), tile(2)]),
          ),
        ),
      ),
    );
    nodes[0].requestFocus();
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pump();
    expect(nodes[1].hasFocus, isTrue, reason: '右移逐格');
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pump();
    expect(nodes[2].hasFocus, isTrue, reason: '右移逐格到末卡');
    await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await t.pump();
    expect(nodes[1].hasFocus, isTrue, reason: '左移逐格回（早期层抢先）');
    await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await t.pump();
    expect(nodes[0].hasFocus, isTrue, reason: '左移回首卡');
  });

  testWidgets('模块横幅上逃逸：祖先消费 arrowUp 时仍逃逸到域外顶栏', (t) async {
    final outside = FocusNode(debugLabel: 'tabBar');
    final inside = FocusNode(debugLabel: 'bannerRefresh');
    addTearDown(() {
      outside.dispose();
      inside.dispose();
    });
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              DsFocusBox(
                focusNode: outside,
                onActivate: () {},
                child: const SizedBox(
                  height: 40,
                  child: Text('模块'),
                ),
              ),
              Expanded(
                child: PageFirstFocus(
                  escapeToOutside: true,
                  child: Shortcuts(
                    shortcuts: const <ShortcutActivator, Intent>{
                      SingleActivator(LogicalKeyboardKey.arrowUp):
                          DoNothingAndStopPropagationIntent(),
                    },
                    child: ListView(
                      children: [
                        DsFocusBox(
                          focusNode: inside,
                          onActivate: () {},
                          child: const SizedBox(
                            height: 40,
                            child: Text('刷新'),
                          ),
                        ),
                        const SizedBox(height: 200),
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
    expect(inside.hasFocus, isTrue, reason: '首焦落横幅首项');
    await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await t.pump();
    expect(outside.hasFocus, isTrue, reason: '顶边界按上逃逸回顶栏');
  });

  testWidgets('片源搜索框右移：内层消费 arrowRight 时仍到刷新/网格钮', (t) async {
    await t.runAsync(() async => Pref.debugTvKb = true);
    final refreshNode = FocusNode(debugLabel: 'refresh');
    final gridNode = FocusNode(debugLabel: 'grid');
    addTearDown(() {
      refreshNode.dispose();
      gridNode.dispose();
    });
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: const [
          DefaultMaterialLocalizations.delegate,
          DefaultWidgetsLocalizations.delegate,
        ],
        home: Material(
          child: DsFocusScope(
            autofocus: true,
            child: Row(
              children: [
                const Expanded(
                  child: Shortcuts(
                    // 模拟文本编辑绑定在更近层消费 arrowRight
                    shortcuts: <ShortcutActivator, Intent>{
                      SingleActivator(LogicalKeyboardKey.arrowRight):
                          DoNothingAndStopPropagationIntent(),
                    },
                    child: ClearableTextField(autofocus: true),
                  ),
                ),
                DsFocusBox(
                  focusNode: refreshNode,
                  onActivate: () {},
                  child: IconButton(
                    onPressed: () {},
                    icon: const Icon(Icons.refresh_rounded),
                  ),
                ),
                DsFocusBox(
                  focusNode: gridNode,
                  onActivate: () {},
                  child: IconButton(
                    onPressed: () {},
                    icon: const Icon(Icons.grid_view_outlined),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pump();
    expect(refreshNode.hasFocus, isTrue, reason: '搜索框按右到刷新钮');
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pump();
    expect(gridNode.hasFocus, isTrue, reason: '刷新钮按右到网格钮');
    await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await t.pump();
    expect(refreshNode.hasFocus, isTrue, reason: '网格钮按左回刷新钮');
  });

  test('三处早期拦截与可见焦点接线在位', () {
    final focusable = src('lib/pages/common/focus/ds_focusable.dart');
    expect(focusable, contains('addEarlyKeyEventHandler(_earlyDirectionKey)'));
    final first = src('lib/pages/common/focus/page_first_focus.dart');
    expect(first, contains('addEarlyKeyEventHandler(_earlyEscapeKey)'));
    expect(first, contains('DsFocusBoundary.register(_scope, _escape)'));
    final field = src('lib/common/widgets/clearable_text_field.dart');
    expect(field, contains('addEarlyKeyEventHandler(_earlyArrowKey)'));
    expect(field, contains('_geometricFallback'));
    expect(field, contains('TvKeys.isLeft(event.logicalKey)'));
    expect(field, contains('TvKeys.isRight(event.logicalKey)'));
    final picker = src('lib/pages/shared/site_picker_sheet.dart');
    expect(picker, contains("tooltip: '刷新源列表'"));
    expect(picker, contains('DsFocusBox('));
    final modules = src('lib/pages/plugins/widgets/vpm_modules_tab.dart');
    expect(modules, contains('DsFocusBox('));
    final plugins = src('lib/pages/plugins/plugins_page.dart');
    expect(plugins, contains('_tabLabel(4, \'模块\')'));
    expect(plugins, contains('escapeToOutside: true'));
    final profile = src('lib/pages/profile/profile_page.dart');
    expect(profile, contains('_quickNodes[index - 1].requestFocus()'));
    expect(profile, contains('_quickNodes[index + 1].requestFocus()'));
  });
}
