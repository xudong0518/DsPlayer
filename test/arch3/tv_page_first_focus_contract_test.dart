// TV 页面可达性 P0+P1 契约（子任务 B）：
// ① PageFirstFocus 页级首焦（tvLike 门 + active 门防 TabBarView 预构建抢焦）；
// ② 分类/历史/收藏/插件中心/设置二级页/网盘管理首焦接线；
// ③ 插件中心裸 TextField 全换 ClearableTextField（TV 自绘键盘可达）；
// ④ 历史/收藏焦点记忆（节点表 + 返回恢复 + 删除落邻位）；
// ⑤ 选集首焦落当前集（详情内嵌 + 弹层，武装窗防连播切集抢焦）。
import 'dart:io' show File;

import 'package:ds_player/pages/common/focus/page_first_focus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

String src(String path) => File(path).readAsStringSync();

void main() {
  group('PageFirstFocus 行为（测试宿主为桌面，tvLike=true）', () {
    testWidgets('挂载后焦点落域内第一个可聚焦项', (tester) async {
      final n1 = FocusNode();
      final n2 = FocusNode();
      addTearDown(() {
        n1.dispose();
        n2.dispose();
      });
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PageFirstFocus(
              child: Column(
                children: [
                  TextButton(
                    focusNode: n1,
                    onPressed: () {},
                    child: const Text('一'),
                  ),
                  TextButton(
                    focusNode: n2,
                    onPressed: () {},
                    child: const Text('二'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(n1.hasFocus, isTrue);
      expect(n2.hasFocus, isFalse);
    });

    testWidgets('active=false 不抢焦，翻 true 后落首焦（TabBarView 预构建门）',
        (tester) async {
      final n1 = FocusNode();
      addTearDown(n1.dispose);
      Widget app(bool active) => MaterialApp(
            home: Scaffold(
              body: PageFirstFocus(
                active: active,
                child: TextButton(
                  focusNode: n1,
                  onPressed: () {},
                  child: const Text('一'),
                ),
              ),
            ),
          );
      await tester.pumpWidget(app(false));
      await tester.pump();
      expect(n1.hasFocus, isFalse);
      await tester.pumpWidget(app(true));
      await tester.pump();
      expect(n1.hasFocus, isTrue);
    });
  });

  test('PageFirstFocus gate 在 tvLike 且重试有上限', () {
    final s = src('lib/pages/common/focus/page_first_focus.dart');
    expect(s, contains('PlatformUtils.tvLike'));
    expect(s, contains('_maxRetryFrames'));
    expect(s, contains('traversalDescendants'));
  });

  test('分类页首卡节点 + 切 tab 发 scrollResetSignal 武装抢焦', () {
    final page = src('lib/pages/category/category_page.dart');
    expect(page, contains('firstCardFocusNode: isLandscapeUiForm'));
    expect(page, contains('_firstCardFocus'));
    final ctl = src('lib/pages/category/category_controller.dart');
    expect(ctl, contains('scrollResetSignal.value++'));
  });

  test('历史/收藏首焦 + 节点表记忆 + 删除落邻位', () {
    for (final p in [
      'lib/pages/history/history_page.dart',
      'lib/pages/favorite/favorite_page.dart',
    ]) {
      final s = src(p);
      expect(s, contains('_entryNodes'), reason: p);
      expect(s, contains('autofocus: index == 0 && PlatformUtils.tvLike'),
          reason: p);
      expect(s, contains('_removeEntry'), reason: p);
      // 返回恢复：await 导航后按原节点 requestFocus
      expect(s, contains('_entryNodes[entryKey]'), reason: p);
    }
  });

  test('插件中心五 tab 首焦包装 + 初始 tab 同步', () {
    final s = src('lib/pages/plugins/plugins_page.dart');
    for (var i = 0; i < 5; i++) {
      expect(s, contains('_tabFocus($i,'), reason: 'tab $i');
    }
    expect(s, contains('late int _tabIndex = _initialTab'));
    expect(s, contains('PageFirstFocus(active: _tabIndex == i'));
  });

  test('插件中心四文件无裸 TextField（全换 ClearableTextField）', () {
    // 裸框正则：行内 TextField( 且前面不是 Clearable 前缀
    final bare = RegExp(r'(?<!Clearable)(?<!\w)TextField\(');
    for (final p in [
      'lib/pages/plugins/widgets/service_sheets.dart',
      'lib/pages/plugins/widgets/binary_sheets.dart',
      'lib/pages/plugins/widgets/py_deps_sheet.dart',
      'lib/pages/plugins/widgets/vpm_modules_tab.dart',
    ]) {
      final s = src(p);
      expect(bare.hasMatch(s), isFalse, reason: '$p 仍有裸 TextField');
      expect(s, contains('ClearableTextField('), reason: p);
      expect(
        s,
        contains(
            "import 'package:ds_player/common/widgets/clearable_text_field.dart';"),
        reason: p,
      );
    }
    // JSON 长配置关清除钮防误触整段丢失，TV 键盘接管不受影响
    expect(src('lib/pages/plugins/widgets/vpm_modules_tab.dart'),
        contains('clearable: false'));
  });

  test('设置二级页与网盘管理首焦接线', () {
    for (final p in [
      'lib/pages/settings/parse_manage_page.dart',
      'lib/pages/settings/sniff_rules_page.dart',
      'lib/pages/settings/custom_tabs_page.dart',
      'lib/pages/settings/pan_manage_page.dart',
      'lib/pages/settings/pan/pan_login_sheet.dart',
    ]) {
      expect(src(p), contains('PageFirstFocus'), reason: p);
    }
    final pan = src('lib/pages/settings/pan_manage_page.dart');
    expect(pan, contains('active: _tab.index == 0'));
    expect(pan, contains('active: _tab.index == 1'));
  });

  test('选集首焦落当前集且有武装窗（连播切集不抢焦）', () {
    final s = src('lib/pages/detail/episode_panel.dart');
    expect(s, contains('slice[i] == widget.currentIndex'));
    expect(s, contains('_focusArmed'));
    expect(s, contains('_armInitialFocusWindow'));
    // 旧口径「切片首格」不得残留
    expect(s, isNot(contains('autofocus: i == 0')));
  });
}
