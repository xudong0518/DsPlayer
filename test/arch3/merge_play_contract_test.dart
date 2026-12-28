import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String _read(String path) => File(path).readAsStringSync();

void main() {
  group('合并播放 UI 契约', () {
    test('选集面板展示补页状态并提供重试动作', () {
      final panel = _read('lib/pages/detail/episode_panel.dart');
      expect(panel, contains('episodeMergeBanner'));
      expect(panel, contains("episode_grid.merge_retry"));
      expect(panel, contains("episode_board.merge_retry"));
      expect(panel, contains('retryMergeLoad'));
      expect(panel, contains('c.displayVodName'));
      expect(panel, contains('c.displayVodPic'));
      // 渐进补页只追加，不把用户浏览分页拉回当前集
      expect(RegExp(r'if \(widget\.currentIndex != oldWidget\.currentIndex\)')
          .allMatches(panel).length, 2);
    });

    test('详情页动态标题/封面/屏显透传', () {
      final page = _read('lib/pages/detail/detail_page.dart');
      expect(page, contains('c.displayVodPic'));
      expect(page, contains('c.displayVodName'));
      expect(page, contains('osdTitleBuilder: () => c.osdTitle'));
      expect(page, contains('onRetryMerge: c.retryMergeLoad'));
    });

    test('屏显文本使用统一行盒与单行省略（iOS 对齐）', () {
      final osd = _read('lib/plugin/player_kernel/widgets/kernel_osd_corner.dart');
      expect(osd, contains('SafeArea'));
      expect(osd, contains('StrutStyle'));
      expect(osd, contains('forceStrutHeight: true'));
      expect(osd, contains('overflow: TextOverflow.ellipsis'));
    });
  });

  group('极速播放内置后端契约', () {
    test('设置页提供极速播放后端分段控件与提示弹窗', () {
      final tab = _read('lib/pages/settings/tabs/player_tab.dart');
      expect(tab, contains('极速播放后端'));
      expect(tab, contains('FastPlayBackend.builtin'));
      expect(tab, contains('FastPlayBackend.external'));
      expect(tab, contains('请在播放页开启极速播放。外部 Go 需要安装并启动 mediaProxy 服务；切换后端从下次播放起生效。'));
    });

    test('详情控制器代理回退/换画质代际守卫在位', () {
      final c = _read('lib/pages/detail/detail_controller.dart');
      expect(c, contains('_fallbackToDirectOnce'));
      expect(c, contains('startSeq != _startPlaySeq'));
      expect(c, contains('FastPlayService.resolveForPlay'));
    });
  });
}
