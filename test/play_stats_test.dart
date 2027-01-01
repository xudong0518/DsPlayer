import 'package:ds_player/plugin/player_kernel/play_stats.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('PlayStatsMode', () {
    test('三档循环与默认简版', () {
      expect(PlayStatsMode.off.next, PlayStatsMode.simple);
      expect(PlayStatsMode.detail.next, PlayStatsMode.off);
      expect(PlayStatsMode.fromIndex(null), PlayStatsMode.simple);
      expect(PlayStatsMode.fromIndex(99), PlayStatsMode.simple);
    });
  });
  group('PlayStatsSnapshot', () {
    test('缺字段显示 -，五组齐全', () {
      const s = PlayStatsSnapshot(resolution: '1920x1080');
      expect(s.groups.keys, ['文件', '显示', '视频', '性能', '音频']);
      expect(s.plainText, contains('分辨率: 1920x1080'));
      expect(s.plainText, contains('编码: -'));
    });
    test('纯文本不含源地址形态', () {
      const s = PlayStatsSnapshot(
          kernelLabel: 'ExoKernel', extra: {'视频编码': 'hevc'});
      expect(s.plainText, isNot(contains('http')));
      expect(s.plainText, contains('编码: hevc'));
    });
  });
}
