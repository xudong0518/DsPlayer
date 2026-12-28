// Web 全屏浮钮契约（2026-12-24 对照图改版）：
// ① 双段浅色胶囊：左侧「…」开菜单列表，右侧「◉」直接退出全屏；
// ② 整颗胶囊仍可拖动，拖动不误触两个动作；
// ③ 就地全屏入口在 web_pane 注册双动作 UiActions id，并用新回调接线。
import 'dart:io' show File;

import 'package:ds_player/pages/web/web_menu.dart';
import 'package:flutter_localizations/flutter_localizations.dart' as fll;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/test_env.dart';

void main() {
  setUpAll(initTestEnv);

  Future<void> pumpFab(
    WidgetTester tester, {
    required VoidCallback onMenu,
    required VoidCallback onExit,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: const [
          ...GlobalMaterialLocalizations.delegates,
          fll.GlobalMaterialLocalizations.delegate,
          fll.GlobalWidgetsLocalizations.delegate,
          fll.GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: const [Locale('zh'), Locale('en')],
        locale: const Locale('zh', 'CN'),
        home: Scaffold(
          body: Stack(
            children: [
              Positioned.fill(
                child: WebFullscreenFab(onMenu: onMenu, onExit: onExit),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('左三点开列表，右圆点直接退出全屏；拖动不误触', (tester) async {
    var menuCalls = 0;
    var exitCalls = 0;
    await pumpFab(
      tester,
      onMenu: () => menuCalls++,
      onExit: () => exitCalls++,
    );

    // 新形态：三点 + 圆环实心点（旧展开箭头已移除）
    expect(find.byIcon(Icons.more_horiz), findsOneWidget);
    expect(find.byIcon(Icons.radio_button_checked), findsOneWidget);
    expect(find.byIcon(Icons.open_in_full), findsNothing);

    await tester.tap(find.byIcon(Icons.more_horiz));
    await tester.pump();
    expect(menuCalls, 1);
    expect(exitCalls, 0);

    await tester.tap(find.byIcon(Icons.radio_button_checked));
    await tester.pump();
    expect(menuCalls, 1);
    expect(exitCalls, 1);

    // 胶囊可拖动且拖动不触发点按
    await tester.drag(find.byIcon(Icons.more_horiz), const Offset(-80, -120));
    await tester.pump();
    expect(menuCalls, 1);
    expect(exitCalls, 1);
    expect(tester.takeException(), isNull);
  });

  test('web_pane 就地全屏接线：onMenu/onExit 分流并登记 UiActions id', () {
    final src = File('lib/pages/web/web_pane.dart').readAsStringSync();
    expect(src.contains("'web.fs.menu': _showFsMenu"), isTrue);
    expect(src.contains("'web.fs.exit': () => _requestFullscreen(false)"), isTrue);
    expect(src.contains('WebFullscreenFab('), isTrue);
    expect(src.contains('onMenu: _showFsMenu'), isTrue);
    expect(src.contains('onExit: () => _requestFullscreen(false)'), isTrue);
    expect(src.contains('WebFullscreenFab(onTap:'), isFalse);
  });
}
