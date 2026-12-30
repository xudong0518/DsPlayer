// 接口配置合并扫码页（2026-12-30 主人截图需求）：点播+直播合并
// 「添加接口」弹窗，左二维码右表单，历史直播/存储权限，手机扫码
// 填点播/直播回传电视确认落盘。
import 'dart:io' show File;

import 'package:ds_player/pages/settings/interface_config_dialog.dart';
import 'package:ds_player/services/gateway/push_inbox.dart'
    show PendingSitePreset;
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

String src(String path) => File(path).readAsStringSync();

void main() {
  group('预填三元（名称/点播/直播）', () {
    test('两项齐全消费一次', () {
      PendingSitePreset.put('n', 'http://a/vod', live: 'http://a/live');
      expect(PendingSitePreset.consume(),
          ('n', 'http://a/vod', 'http://a/live'));
      expect(PendingSitePreset.consume(), isNull);
    });

    test('只填直播也成立，只填点播兼容旧推送', () {
      PendingSitePreset.put('', '', live: 'http://a/live');
      expect(PendingSitePreset.consume(), ('推送接口', '', 'http://a/live'));
      PendingSitePreset.put('旧', 'http://a/vod');
      expect(PendingSitePreset.consume(), ('旧', 'http://a/vod', ''));
    });

    test('都空无待填', () {
      PendingSitePreset.put('n', '', live: '');
      expect(PendingSitePreset.consume(), isNull);
    });
  });

  testWidgets('合并弹窗结构：二维码区/历史直播/存储权限/点播直播两行确定',
      (t) async {
    t.view.physicalSize = const Size(1280, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    String? vod;
    String? live;
    await t.pumpWidget(
      MaterialApp(
        builder: FlutterSmartDialog.init(),
        home: Scaffold(
          body: InterfaceConfigDialog(
            initialVod: 'http://a/vod.json',
            initialLive: 'http://a/live.txt',
            historyLive: const [(name: '历史源', url: 'http://h/live.txt')],
            onConfirmVod: (url) async {
              vod = url;
              return null;
            },
            onConfirmLive: (url) async {
              live = url;
              return null;
            },
          ),
        ),
      ),
    );
    await t.pump();
    expect(find.text('添加接口'), findsOneWidget);
    expect(find.text('历史直播'), findsOneWidget);
    expect(find.text('存储权限'), findsOneWidget);
    expect(find.text('点播'), findsOneWidget);
    expect(find.text('直播'), findsOneWidget);
    expect(find.text('确定'), findsNWidgets(2));
    expect(find.text('刷新二维码'), findsOneWidget);

    // 两行确定各自落盘回调
    await t.tap(find.text('确定').first);
    await t.pump();
    expect(vod, 'http://a/vod.json');
    await t.tap(find.text('确定').last);
    await t.pump();
    expect(live, 'http://a/live.txt');

    // 历史直播点选填入直播行
    await t.tap(find.text('历史直播'));
    await t.pumpAndSettle();
    expect(find.text('历史源'), findsOneWidget);
    await t.tap(find.text('历史源'));
    await t.pumpAndSettle();
    await t.tap(find.text('确定').last);
    await t.pump();
    expect(live, 'http://h/live.txt');

    // 手机回传预填两行（弹窗打开时自己消费）
    PendingSitePreset.put('手机', 'http://p/vod', live: 'http://p/live');
    await t.pump();
    await t.tap(find.text('确定').first);
    await t.pump();
    expect(vod, 'http://p/vod');
    await t.tap(find.text('确定').last);
    await t.pump();
    expect(live, 'http://p/live');
  });


  testWidgets('手机横屏左右分栏：二维码在左、表单在右不裁切', (t) async {
    // 真机截图逻辑宽约 800：旧断点 520+默认边距触发堆叠裁切
    t.view.physicalSize = const Size(800, 360);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        builder: FlutterSmartDialog.init(),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showInterfaceConfigDialog(
                context,
                initialVod: 'http://a/vod.json',
                initialLive: 'http://a/live.txt',
                historyLive: const [],
                onConfirmVod: (_) async => null,
                onConfirmLive: (_) async => null,
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    final qr = t.getCenter(find.text('暂不可扫码'));
    final history = t.getCenter(find.text('历史直播'));
    expect(qr.dx, lessThan(history.dx), reason: '二维码须在表单左侧');
    expect(find.text('确定'), findsNWidgets(2));
  });


  testWidgets('手机竖屏上下堆叠：二维码居中在上、表单在下', (t) async {
    t.view.physicalSize = const Size(390, 844);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        builder: FlutterSmartDialog.init(),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showInterfaceConfigDialog(
                context,
                initialVod: 'http://a/vod.json',
                initialLive: 'http://a/live.txt',
                historyLive: const [],
                onConfirmVod: (_) async => null,
                onConfirmLive: (_) async => null,
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    final qr = t.getCenter(find.text('暂不可扫码'));
    final history = t.getCenter(find.text('历史直播'));
    expect(qr.dy, lessThan(history.dy), reason: '竖屏二维码须在表单上方堆叠');
    expect((qr.dx - 195).abs(), lessThan(2), reason: '竖屏二维码须居中');
    expect(find.text('确定'), findsNWidgets(2));
  });

  test('源码契约：入口合并+手机面板直播项+版本 1.3.52', () {
    final tab = src('lib/pages/settings/tabs/site_manage_tab.dart');
    expect(tab, contains('showInterfaceConfigDialog'));
    expect(tab, isNot(contains('Routes.qrSetting')),
        reason: '独立扫码入口已合并进添加接口弹窗');
    final panel = src('assets/web/push/index.html');
    expect(panel, contains('cfgLive'));
    expect(panel, contains("getElementById('cfgLive')"));
    final router = src('lib/services/gateway/push_router.dart');
    expect(router, contains("live: params['live']"));
    final pubspec = src('pubspec.yaml');
    expect(pubspec, contains('version: 1.3.52+180'));
    expect(pubspec, contains('- path: docs/changelog/v1.3.52.md'));
    expect(src('docs/changelog/v1.3.52.md'), contains('v1.3.52'));
    expect(src('docs/changelog/README.md'), contains('[v1.3.52]'));
    expect(src('docs/README.md'), contains('v1.3.52.md'));
    final dialog = src('lib/pages/settings/interface_config_dialog.dart');
    expect(dialog, contains('screen.width > screen.height'));
    expect(dialog, contains('constraints.maxWidth < 440'));
    expect(dialog, contains('insetPadding'));
  });
}
