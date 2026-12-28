import 'package:ds_player/services/profile/growth_level.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('xpOfSeconds', () {
    test('整分钟取整：59 秒仍是 0 XP', () {
      expect(xpOfSeconds(0), 0);
      expect(xpOfSeconds(59), 0);
      expect(xpOfSeconds(60), 1);
      expect(xpOfSeconds(125), 2);
    });

    test('负数按 0 处理', () {
      expect(xpOfSeconds(-10), 0);
    });
  });

  group('段位', () {
    test('XP 边界', () {
      expect(growthRankOf(0).name, '倔强青铜');
      expect(growthRankOf(299).name, '倔强青铜');
      expect(growthRankOf(300).name, '秩序白银');
      expect(growthRankOf(19999).name, '至尊星耀');
      expect(growthRankOf(20000).name, '最强王者');
      expect(growthRankOf(999999).name, '最强王者');
    });

    test('距下一段 XP', () {
      expect(xpToNextRank(0), 300);
      expect(xpToNextRank(120), 180);
      expect(xpToNextRank(300), 700);
      expect(xpToNextRank(20000), 0);
    });

    test('最高段无下一段', () {
      expect(nextGrowthRankOf(19999)?.name, '最强王者');
      expect(nextGrowthRankOf(20000), isNull);
    });
  });

  group('growthDurationText', () {
    test('不足一小时 m:ss', () {
      expect(growthDurationText(0), '0:00');
      expect(growthDurationText(6), '0:06');
      expect(growthDurationText(3599), '59:59');
    });

    test('超过一小时 h:mm:ss', () {
      expect(growthDurationText(3600), '1:00:00');
      expect(growthDurationText(3723), '1:02:03');
    });

    test('负数按 0 处理', () {
      expect(growthDurationText(-1), '0:00');
    });
  });

  group('growthSceneOf', () {
    test('枚举名往返', () {
      for (final s in GrowthScene.values) {
        expect(growthSceneOf(s.name), s);
      }
    });

    test('未知/空按工具操作', () {
      expect(growthSceneOf('unknown'), GrowthScene.tools);
      expect(growthSceneOf(null), GrowthScene.tools);
    });
  });
}