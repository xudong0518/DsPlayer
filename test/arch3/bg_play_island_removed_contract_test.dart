import 'dart:io';

import 'package:ds_player/services/drpy3/drpy3_module_resolve.dart';
import 'package:flutter_test/flutter_test.dart';

/// 真机回归契约（2027-01-02）：取消后台灵动岛悬浮窗、后台播放连播、
/// netdisk 示例未注册模块、详细参数浮层溢出。
void main() {
  test('scanImports 剥注释：注释里的示例 import 不是真依赖', () {
    const code = """
/*
 * 用法：import { a } from './lib/netdisk.js';
 */
// import { b } from './lib/ghost.js';
import { detectShare } from './lib/netdisk.js';
const u = 'https://example.com//path';
""";
    expect(Drpy3ModuleResolve.scanImports(code), ['./lib/netdisk.js']);
    // netdisk.js 自身头注释不得再含可被扫描的 import 示例
    final lib = File('assets/drpy3/lib/netdisk.js').readAsStringSync();
    expect(Drpy3ModuleResolve.scanImports(lib), isEmpty);
  });

  test('后台灵动岛悬浮窗已取消：无设置项/通道/权限', () {
    final tab = File('lib/pages/settings/tabs/player_tab.dart')
        .readAsStringSync();
    final main = File('lib/main.dart').readAsStringSync();
    final manifest = File('android/app/src/main/AndroidManifest.xml')
        .readAsStringSync();
    final activity = File(
      'android/app/src/main/kotlin/com/dsplayer/ds_player/MainActivity.kt',
    ).readAsStringSync();
    expect(tab, isNot(contains('后台灵动岛')));
    expect(main, isNot(contains('syncIslandOverlay')));
    expect(manifest, isNot(contains('SYSTEM_ALERT_WINDOW')));
    expect(activity, isNot(contains('IslandOverlay')));
  });

  test('后台播放：预解析下一首 + 解析重试 + 前台服务音乐持有', () {
    final c = File('lib/services/music/music_controller.dart')
        .readAsStringSync();
    final bg = File('lib/services/player/background_play.dart')
        .readAsStringSync();
    expect(c, contains('_prefetchNext'));
    expect(c, contains('_resolvePendingOnce'));
    expect(c, contains('BackgroundPlay.holdForMusic()'));
    expect(bg, contains('_musicHold'));
    expect(bg, contains('if (_musicHold) return;'));
  });

  test('详细参数浮层已移除，简版一行保留', () {
    final o = File('lib/plugin/player_kernel/widgets/kernel_info_overlay.dart')
        .readAsStringSync();
    final s = File('lib/plugin/player_kernel/play_stats.dart')
        .readAsStringSync();
    expect(o, isNot(contains('_detailPanel')));
    expect(s, isNot(contains("detail('详细版')")));
    expect(s, contains("simple('简版')"));
  });
}
