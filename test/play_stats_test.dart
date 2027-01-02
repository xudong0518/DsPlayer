import 'package:ds_player/plugin/player_kernel/play_stats.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/fake_player_kernel.dart';
import 'helpers/test_env.dart';

void main() {
  setUpAll(initTestEnv);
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
  group('PlayerKernel.statsSnapshot', () {
    test('秒级 RxInt 换算毫秒展示，内核名非 runtimeType', () async {
      // PlayerKernel 基类构造读 Pref，需要 Hive（同 kernel_live_badge_test）
      await resetAllBoxes();
      final k = FakeKernel('exo');
      k.position.value = 65;
      k.buffered.value = 120;
      k.duration.value = 2700;
      k.durationInMilliseconds = 2700000;
      final s = k.statsSnapshot();
      expect(s.positionMs, 65000);
      expect(s.durationMs, 2700000);
      expect(s.bufferedMs, 120000);
      expect(s.plainText, contains('位置: 01:05'));
      expect(s.plainText, contains('时长: 45:00'));
      expect(s.plainText, contains('已缓冲: 02:00'));
      // release 混淆下 runtimeType 是短码（真机 Tka），标签必须是身份名
      expect(s.kernelLabel, isIn(['ExoPlayer', 'MDK']));
    });
  });
}
