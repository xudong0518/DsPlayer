// 网盘管理入口迁移 + 对照图改版契约（2026-12-24 用户需求）：
// ① 入口从「设置 → 播放器」移到「实验室」，路由 /lab/pan 统一包 RouteBackdrop；
// ② 空态页：渐变云朵 + 「还没有网盘账号」+ 三协议副标题 + 主题色胶囊按钮；
// ③ 添加账号底部面板：无标题、协议分段、字段标签在上、红色清除钮、
//    左置开关（默认关/开）、左置箭头高级折叠、底部通栏「添加」。
import 'dart:io' show File;

import 'package:ds_player/pages/settings/pan/pan_builtin_tab.dart';
import 'package:ds_player/pages/settings/pan_manage_page.dart';
import 'package:ds_player/pages/shared/route_backdrop.dart';
import 'package:ds_player/router/app_pages.dart';
import 'package:ds_player/services/binary_plugin/service_manager.dart';
import 'package:ds_player/services/pan/pan_drive.dart';
import 'package:ds_player/services/pan/pan_store.dart';
import 'package:ds_player/utils/app_colors.dart';
import 'package:ds_player/utils/path_utils.dart';
import 'package:flutter_localizations/flutter_localizations.dart' as fll;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import '../helpers/test_env.dart';

class _FakePathProviderPlatform extends PathProviderPlatform {
  _FakePathProviderPlatform(this.supportPath);
  final String supportPath;

  @override
  Future<String?> getApplicationSupportPath() async => supportPath;
}

void main() {
  setUpAll(() async {
    await initTestEnv();
    PathProviderPlatform.instance =
        _FakePathProviderPlatform(appSupportDirPath);
    await ServiceManager.ensureLoaded();
    // 契约测试跑在空服务仓库里：显式注入「已安装」以验证双页签形态；
    // 未安装态由下面专门的用例覆盖（用户卸载驱动服务后只剩图2）。
    PanManagePage.driverInstalledCheck = () async => true;
  });

  setUp(() {
    // 本文件只测网盘页内存态：不 await Hive clear——「全部关闭/开启」会触发
    // 异步落盘，widget 测试的 fake async 结束前写操作未排空时，下一用例
    // clear setting box 会等锁至超时（生产环境不受影响）。
    PanDriveStore.instance.drives.clear();
    PanStore.instance.accounts.clear();
    PanStore.instance.takeover.clear();
  });

  Future<void> pumpPage(WidgetTester tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        // 双注册 fork + 官方本地化（同 main.dart：缺 fork 侧弹层内
        // _getRouteLabel 直接红屏）
        localizationsDelegates: [
          ...GlobalMaterialLocalizations.delegates,
          fll.GlobalMaterialLocalizations.delegate,
          fll.GlobalWidgetsLocalizations.delegate,
          fll.GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: [Locale('zh'), Locale('en')],
        locale: Locale('zh', 'CN'),
        home: PanManagePage(),
      ),
    );
    await tester.pumpAndSettle();
  }

  test('网盘管理路由登记为 /lab/pan 并包 RouteBackdrop（背景透出）', () {
    expect(Routes.panManage, '/lab/pan');
    final entry = Routes.getPages.firstWhere((p) => p.name == Routes.panManage);
    final root = entry.page();
    expect(root, isA<RouteBackdrop>());
    expect((root as RouteBackdrop).child, isA<PanManagePage>());
  });

  test('入口已迁到实验室页：实验室有卡片与 UiActions，且排在最后；播放器设置无残留', () {
    final lab = File('lib/pages/lab/lab_page.dart').readAsStringSync();
    expect(lab.contains("'lab.pan'"), isTrue);
    expect(lab.contains('Routes.panManage'), isTrue);
    expect(lab.contains('网盘管理'), isTrue);
    // 用户要求：网盘管理放到实验室最下面
    final sniffPos = lab.indexOf('_sniffCard(context, cs)');
    final panPos = lab.indexOf('_panCard(cs)');
    expect(sniffPos, greaterThan(0));
    expect(panPos, greaterThan(sniffPos));

    final playerTab =
        File('lib/pages/settings/tabs/player_tab.dart').readAsStringSync();
    expect(playerTab.contains('PanManagePage'), isFalse);
    expect(playerTab.contains('showPanDriveEditor'), isFalse);
    expect(playerTab.contains('pan_manage_page'), isFalse);
    expect(playerTab.contains('网盘管理'), isFalse);
  });

  testWidgets('卸载网盘驱动服务后：只剩自建网盘空态（对照图2），无页签栏与 17 家卡片',
      (tester) async {
    PanManagePage.driverInstalledCheck = () async => false;
    addTearDown(() => PanManagePage.driverInstalledCheck = () async => true);
    await pumpPage(tester);
    expect(find.text('网盘管理'), findsOneWidget);
    expect(find.byType(TabBar), findsNothing);
    expect(find.text('内置网盘'), findsNothing);
    expect(find.text('自建网盘'), findsNothing);
    expect(find.byType(PanBuiltinTab), findsNothing);
    expect(find.text('接管 17/17'), findsNothing);
    expect(find.byTooltip('刷新'), findsNothing);
    expect(find.text('开：该家网盘链接由内置网盘解析播放，夸克登录态同步给接口；关：原样交给接口的网盘解析，不同步'),
        findsNothing);
    expect(find.text('还没有网盘账号'), findsOneWidget);
    expect(find.text('支持 WebDAV / Alist / Emby 三协议'), findsOneWidget);
    expect(find.byIcon(Icons.cloud), findsOneWidget);
    expect(find.widgetWithText(FilledButton, '添加账号'), findsOneWidget);
    // 单页时空态自带大按钮，AppBar 不再重复放入口
    expect(find.byTooltip('添加账号'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('默认「内置网盘」页签：双页签 + 工具条 + 说明 + 17 家全部接管 + 一键开关',
      (tester) async {
    await pumpPage(tester);
    expect(find.text('网盘管理'), findsOneWidget);
    expect(find.text('内置网盘'), findsOneWidget);
    expect(find.text('自建网盘'), findsOneWidget);
    expect(find.byType(TabBar), findsOneWidget);
    expect(find.byType(PanBuiltinTab), findsOneWidget);

    // 内置页签不显示自建页的 AppBar 添加按钮
    expect(find.byTooltip('添加账号'), findsNothing);
    expect(find.text('接管 17/17'), findsOneWidget);
    expect(find.text('全部开启'), findsOneWidget);
    expect(find.text('全部关闭'), findsOneWidget);
    expect(find.byTooltip('刷新'), findsOneWidget);
    expect(
      find.text('开：该家网盘链接由内置网盘解析播放，夸克登录态同步给接口；关：原样交给接口的网盘解析，不同步'),
      findsOneWidget,
    );

    // 列表首项对照图：夸克网盘 · 未登录 · 网页 / 扫码 / 短信 / Cookie
    expect(find.text('夸克网盘'), findsOneWidget);
    expect(find.text('未登录 · 网页 / 扫码 / 短信 / Cookie'), findsOneWidget);
    expect(find.text('UC 网盘'), findsOneWidget);
    expect(find.text('未登录 · 网页 / Cookie'), findsOneWidget);

    // 可见项开关默认全开
    final switches =
        tester.widgetList<Switch>(find.byType(Switch)).toList();
    expect(switches, isNotEmpty);
    expect(switches.every((s) => s.value), isTrue);

    // 全部关闭 → 计数与可见开关同步；全部开启 → 恢复
    await tester.tap(find.text('全部关闭'));
    await tester.pumpAndSettle();
    expect(find.text('接管 0/17'), findsOneWidget);
    expect(
      tester.widgetList<Switch>(find.byType(Switch)).every((s) => !s.value),
      isTrue,
    );
    await tester.tap(find.text('全部开启'));
    await tester.pumpAndSettle();
    expect(find.text('接管 17/17'), findsOneWidget);
    expect(
      tester.widgetList<Switch>(find.byType(Switch)).every((s) => s.value),
      isTrue,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('点内置网盘卡片弹出居中「选择登录方式」弹窗：方式行 → Cookie 表单 → 切换回来',
      (tester) async {
    await pumpPage(tester);
    await tester.tap(find.byKey(const ValueKey('pan_builtin_quark')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // 图1 形态：居中对话框，标题「夸克网盘 · 登录」+「选择登录方式」
    expect(find.byType(Dialog), findsOneWidget);
    expect(find.text('夸克网盘 · 登录'), findsOneWidget);
    expect(find.text('选择登录方式'), findsOneWidget);
    expect(find.byTooltip('关闭'), findsOneWidget);

    // 夸克四种登录方式：网页 / 扫码 / 短信 / 直填 Cookie（蓝色箭头行）
    for (final mode in ['web', 'qrcode', 'sms', 'cookie']) {
      expect(find.byKey(ValueKey('pan_login_mode_$mode')), findsOneWidget);
    }
    expect(find.text('网页登录'), findsOneWidget);
    expect(find.text('扫码登录'), findsOneWidget);
    expect(find.text('短信验证码'), findsOneWidget);
    expect(find.text('直填 Cookie'), findsOneWidget);

    // 点「直填 Cookie」进入对应表单：粘贴框 + 登录按钮 + 可切换方式
    await tester.tap(find.byKey(const ValueKey('pan_login_mode_cookie')));
    await tester.pumpAndSettle();
    expect(find.text('选择登录方式'), findsNothing);
    expect(find.text('切换登录方式'), findsOneWidget);
    expect(find.text('name=value; name2=value2'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, '登录'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // 「切换登录方式」回到第一屏
    await tester.tap(find.text('切换登录方式'));
    await tester.pumpAndSettle();
    expect(find.text('选择登录方式'), findsOneWidget);
    expect(find.byKey(const ValueKey('pan_login_mode_web')), findsOneWidget);

    // 关闭弹窗
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsNothing);
  });

  testWidgets('点图1「扫码登录」不再落到图2 中转表单', (tester) async {
    await pumpPage(tester);
    await tester.tap(find.byKey(const ValueKey('pan_builtin_quark')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('pan_login_mode_qrcode')), findsOneWidget);

    // 点扫码 → 直接走该方式状态机（服务未就绪时停在可见错误卡），
    // 不再出现网页 chips / 说明 / 「打开登录页」按钮那一屏。
    await tester.tap(find.byKey(const ValueKey('pan_login_mode_qrcode')));
    await tester.pumpAndSettle();
    expect(find.byType(ChoiceChip), findsNothing);
    expect(find.text('打开登录页'), findsNothing);
    expect(find.text('将打开官方登录页，在页面内完成登录后会自动返回。'),
        findsNothing);
    expect(find.text('选择登录方式'), findsNothing);
    expect(find.text('切换登录方式'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('切到「自建网盘」：空态页对照：云朵图标、两行文案、主题色「添加账号」胶囊按钮',
      (tester) async {
    await pumpPage(tester);
    await tester.tap(find.text('自建网盘'));
    await tester.pumpAndSettle();
    expect(find.text('网盘管理'), findsOneWidget);
    expect(find.text('还没有网盘账号'), findsOneWidget);
    expect(find.text('支持 WebDAV / Alist / Emby 三协议'), findsOneWidget);
    expect(find.byIcon(Icons.cloud), findsOneWidget);
    expect(find.widgetWithText(FilledButton, '添加账号'), findsOneWidget);
    expect(find.byTooltip('添加账号'), findsOneWidget);

    // 居中纵排：云朵 → 标题 → 副标题 → 按钮
    final cloudY = tester.getCenter(find.byIcon(Icons.cloud)).dy;
    final titleY = tester.getCenter(find.text('还没有网盘账号')).dy;
    final subY = tester.getCenter(find.text('支持 WebDAV / Alist / Emby 三协议')).dy;
    final btnY = tester
        .getCenter(find.widgetWithText(FilledButton, '添加账号'))
        .dy;
    expect(cloudY, lessThan(titleY));
    expect(titleY, lessThan(subY));
    expect(subY, lessThan(btnY));
    expect(tester.takeException(), isNull);
  });

  testWidgets('添加账号面板对照：协议分段 + 标签在上字段 + 红色清除钮 + 开关 + 高级折叠',
      (tester) async {
    await pumpPage(tester);
    await tester.tap(find.text('自建网盘'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '添加账号'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // 无面板标题：顶部直接是「协议」标签
    expect(find.text('协议'), findsOneWidget);
    final segmented = tester.widget<SegmentedButton<PanDriveProtocol>>(
      find.byType(SegmentedButton<PanDriveProtocol>),
    );
    expect(segmented.selected, {PanDriveProtocol.webdav});
    expect(
      [for (final s in segmented.segments) (s.label as Text).data],
      ['WebDAV', 'Alist', 'Emby'],
    );

    // 7 个基础字段（高级区折叠时不构建，含媒体库目录）
    var fields = tester.widgetList<TextField>(find.byType(TextField)).toList();
    expect(fields.length, 7);
    expect(fields[0].decoration?.hintText, '我的 WebDAV');
    expect(fields[1].decoration?.hintText, 'http://192.168.1.10:5005/dav');
    expect(fields[2].decoration?.hintText, 'anonymous');
    expect(fields[3].obscureText, isTrue);
    expect(fields[4].decoration?.hintText, 'emby api_key');
    expect(fields[5].controller?.text, '/');
    expect(fields[6].decoration?.hintText, '/影视');

    // 字段标签在输入框上方（非浮动 label）
    expect(
      tester.getBottomLeft(find.text('名称')).dy,
      lessThanOrEqualTo(tester.getTopLeft(find.byType(TextField).first).dy),
    );

    // 起始目录默认有值 → 唯一的红色大号清除钮
    expect(find.byIcon(Icons.cancel_rounded), findsOneWidget);
    final clearBtn = tester.widget<IconButton>(
      find.widgetWithIcon(IconButton, Icons.cancel_rounded),
    );
    expect(clearBtn.color, AppColors.danger);
    expect(tester.widget<Icon>(find.byIcon(Icons.cancel_rounded)).size, 20);

    // 两个开关：开关在左、文案在右；默认 关 / 开
    final switches = tester.widgetList<Switch>(find.byType(Switch)).toList();
    expect(switches.map((s) => s.value).toList(), [false, true]);
    expect(find.text('显示全部文件'), findsOneWidget);
    expect(find.text('关 = 只显示音视频与文件夹（推荐）'), findsOneWidget);
    expect(find.text('容忍自签证书'), findsOneWidget);
    expect(find.text('局域网自签 HTTPS 服务需开启（默认开）'), findsOneWidget);
    expect(
      tester.getCenter(find.byType(Switch).first).dx,
      lessThan(tester.getCenter(find.text('显示全部文件')).dx),
      reason: '对照图：开关在左、文案在右',
    );

    // 高级折叠行：左侧展开箭头，默认折叠
    const advTitle = '高级（目录密码 / 自定义请求头）';
    expect(find.text(advTitle), findsOneWidget);
    expect(find.text('目录密码'), findsNothing);
    expect(
      tester.getCenter(find.byIcon(Icons.expand_more)).dx,
      lessThan(tester.getCenter(find.text(advTitle)).dx),
      reason: '对照图：展开箭头在左',
    );

    // 底部通栏「添加」按钮
    expect(find.widgetWithText(FilledButton, '添加'), findsOneWidget);

    // 点开高级：露出目录密码 + 自定义请求头两字段
    await tester.ensureVisible(find.text(advTitle));
    await tester.pumpAndSettle();
    await tester.tap(find.text(advTitle));
    await tester.pumpAndSettle();
    expect(find.text('目录密码'), findsOneWidget);
    expect(find.text('自定义请求头'), findsOneWidget);
    fields = tester.widgetList<TextField>(find.byType(TextField)).toList();
    expect(fields.length, 9);

    // 切协议：地址占位符随协议联动（Alist）
    await tester.ensureVisible(find.text('Alist'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Alist'));
    await tester.pumpAndSettle();
    fields = tester.widgetList<TextField>(find.byType(TextField)).toList();
    expect(fields[1].decoration?.hintText, 'http://192.168.1.10:5244');
    expect(tester.takeException(), isNull);
  });
}
