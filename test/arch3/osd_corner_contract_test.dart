import 'package:ds_player/plugin/player_kernel/widgets/kernel_osd_corner.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('osdCornerVisible', () {
    test('开关关闭一律不显示（与其余条件无关）', () {
      expect(
        osdCornerVisible(
          enabled: false,
          controlsVisible: false,
          elapsedSeconds: 0,
          limitMinutes: 5,
        ),
        isFalse,
      );
    });

    test('控制栏可见时让位，不叠加信息', () {
      expect(
        osdCornerVisible(
          enabled: true,
          controlsVisible: true,
          elapsedSeconds: 10,
          limitMinutes: 5,
        ),
        isFalse,
      );
    });

    test('档位内显示，到点即收起（边界取严格小于）', () {
      expect(
        osdCornerVisible(
          enabled: true,
          controlsVisible: false,
          elapsedSeconds: 299,
          limitMinutes: 5,
        ),
        isTrue,
      );
      expect(
        osdCornerVisible(
          enabled: true,
          controlsVisible: false,
          elapsedSeconds: 300,
          limitMinutes: 5,
        ),
        isFalse,
      );
    });
  });

  group('osdClockText', () {
    test('不足一小时按 mm:ss', () {
      expect(osdClockText(0), '00:00');
      expect(osdClockText(59), '00:59');
      expect(osdClockText(60), '01:00');
      expect(osdClockText(3599), '59:59');
    });

    test('超过一小时按 h:mm:ss', () {
      expect(osdClockText(3600), '1:00:00');
      expect(osdClockText(3661), '1:01:01');
    });

    test('负数按 0 处理', () {
      expect(osdClockText(-5), '00:00');
    });
  });

  group('formatOsdEpisodeTitle（屏显集数）', () {
    test('片名 + 第 N 集', () {
      expect(formatOsdEpisodeTitle('小猪佩奇', 1), '小猪佩奇 · 第 1 集');
      expect(formatOsdEpisodeTitle('  小猪佩奇  ', 12), '小猪佩奇 · 第 12 集');
    });

    test('缺省/非法集号只显示片名', () {
      expect(formatOsdEpisodeTitle('小猪佩奇', null), '小猪佩奇');
      expect(formatOsdEpisodeTitle('小猪佩奇', 0), '小猪佩奇');
      expect(formatOsdEpisodeTitle('小猪佩奇', -2), '小猪佩奇');
    });

    test('片名空白时只显示集号', () {
      expect(formatOsdEpisodeTitle('', 3), '第 3 集');
      expect(formatOsdEpisodeTitle('  ', 3), '第 3 集');
    });
  });
}