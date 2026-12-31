// 自建网盘浏览项 + 底栏网盘 tab（2026-12-31 主人拍板方案A：
// 卡片平铺测试/浏览/编辑/删除+启用开关，首个启用账号自动生成
// 系统托管「网盘」tab，删光移除、用户停用不复活）。
import 'dart:io' show File;

import 'package:ds_player/models/common/custom_tab.dart'
    show CustomTabConfig, panTabId, syncPanTabConfig;
import 'package:ds_player/services/pan/pan_drive.dart'
    show PanDriveAccount, PanDriveProtocol;
import 'package:flutter_test/flutter_test.dart';

String src(String path) => File(path).readAsStringSync();

void main() {
  test('纯逻辑：首个账号生成托管 tab，删光移除，停用不复活', () {
    final created = syncPanTabConfig(const [], ['pan_1'], dismissed: false);
    expect(created.length, 1);
    expect(created.single.id, panTabId);
    expect(created.single.label, '网盘');
    expect(created.single.iconKey, 'cloud');
    expect(created.single.siteKeys, ['pan_1']);
    expect(created.single.enabled, isTrue);

    // 多账号更新白名单，保留用户改名/停用态
    final renamed = [
      created.single.copyWith(label: '我的盘', enabled: false),
      const CustomTabConfig(id: 'x', label: '小说'),
    ];
    final updated =
        syncPanTabConfig(renamed, ['pan_1', 'pan_2'], dismissed: true);
    expect(updated.first.label, '我的盘');
    expect(updated.first.enabled, isFalse);
    expect(updated.first.siteKeys, ['pan_1', 'pan_2']);
    expect(updated.length, 2);

    // 删光/全停用移除托管 tab，用户自建 tab 不动
    final removed = syncPanTabConfig(updated, const [], dismissed: false);
    expect(removed.map((c) => c.id), ['x']);

    // 用户停用过且无现存托管 tab：不复活
    expect(syncPanTabConfig(const [], ['pan_1'], dismissed: true), isEmpty);
  });

  test('账号启用开关：默认开、json 往返、老数据缺字段默认开', () {
    const a = PanDriveAccount(
      id: '1',
      protocol: PanDriveProtocol.alist,
      name: '记录',
      url: 'http://127.0.0.1:5244',
    );
    expect(a.enabled, isTrue);
    final off = a.copyWith(enabled: false);
    expect(PanDriveAccount.fromJson(off.toJson())?.enabled, isFalse);
    final legacy = Map<String, dynamic>.of(a.toJson())..remove('enabled');
    expect(PanDriveAccount.fromJson(legacy)?.enabled, isTrue);
  });

  test('源码契约：卡片操作行+浏览直达+tab 同步+版本 1.3.62', () {
    final manage = src('lib/pages/settings/pan_manage_page.dart');
    expect(manage, contains("'测试'"));
    expect(manage, contains("'浏览'"));
    expect(manage, contains("'编辑'"));
    expect(manage, contains("'删除'"));
    expect(manage, contains('_toggleEnabled'));
    expect(manage, contains('openPanSite(panSiteKeyOf(a.id))'));
    expect(manage, contains('syncPanTab()'));

    final shell = src('lib/pages/shell/shell_page.dart');
    expect(shell, contains('void syncPanTab()'));
    expect(shell, contains('bool openPanSite(String siteKey)'));
    expect(shell, contains('panTabDismissed = true'));
    expect(shell, contains('systemSync'));

    final site = src('lib/services/site/site_service.dart');
    expect(site, contains('drives.where((a) => a.enabled)'));

    final pubspec = src('pubspec.yaml');
    expect(pubspec, contains('version: 1.3.66+194'));
    expect(pubspec, contains('- path: docs/changelog/v1.3.62.md'));
    expect(src('docs/changelog/v1.3.62.md'), contains('v1.3.62'));
    expect(src('docs/changelog/README.md'), contains('[v1.3.62]'));
    expect(src('docs/README.md'), contains('v1.3.62.md'));
  });
}
