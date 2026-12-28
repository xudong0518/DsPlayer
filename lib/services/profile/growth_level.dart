/// 本机成长记录：XP 换算、段位、场景归属（纯逻辑，均不联网）。
/// 成长值只用本机使用时长换算（每满 1 分钟 = 1 XP），
/// 「我的」页大神徽标与本机成长记录面板消费。
library;

/// 有效时长 → XP（整分钟取整：59 秒仍是 0 XP，与参考版一致）
int xpOfSeconds(int seconds) => seconds <= 0 ? 0 : seconds ~/ 60;

/// 成长场景（本机使用行为分类，面板分项时长按此展示）
enum GrowthScene {
  video('视频播放'),
  audio('音频 / 听书'),
  novel('小说阅读'),
  comic('漫画阅读'),
  webSource('Web 源'),
  browser('内置浏览器'),
  tools('工具操作');

  const GrowthScene(this.label);

  final String label;
}

/// 场景名 → 枚举（持久化反序列化用；未知按工具操作）
GrowthScene growthSceneOf(String? name) {
  for (final s in GrowthScene.values) {
    if (s.name == name) return s;
  }
  return GrowthScene.tools;
}

/// 段位（XP 下限升序）
class GrowthRank {
  const GrowthRank({
    required this.index,
    required this.name,
    required this.minXp,
  });

  final int index;
  final String name;
  final int minXp;
}

/// 段位表：青铜 → 王者，最高段不设上限
const List<GrowthRank> growthRanks = [
  GrowthRank(index: 0, name: '倔强青铜', minXp: 0),
  GrowthRank(index: 1, name: '秩序白银', minXp: 300),
  GrowthRank(index: 2, name: '荣耀黄金', minXp: 1000),
  GrowthRank(index: 3, name: '尊贵铂金', minXp: 2500),
  GrowthRank(index: 4, name: '永恒钻石', minXp: 5000),
  GrowthRank(index: 5, name: '至尊星耀', minXp: 10000),
  GrowthRank(index: 6, name: '最强王者', minXp: 20000),
];

/// 当前段位（负数按 0 处理）
GrowthRank growthRankOf(int xp) {
  final p = xp < 0 ? 0 : xp;
  var rank = growthRanks.first;
  for (final it in growthRanks) {
    if (p >= it.minXp) rank = it;
  }
  return rank;
}

/// 下一段位；已是最高段返回 null
GrowthRank? nextGrowthRankOf(int xp) {
  final cur = growthRankOf(xp);
  for (final it in growthRanks) {
    if (it.index > cur.index) return it;
  }
  return null;
}

/// 距下一段还差多少 XP（最高段 0）
int xpToNextRank(int xp) {
  final next = nextGrowthRankOf(xp);
  if (next == null) return 0;
  final remain = next.minXp - (xp < 0 ? 0 : xp);
  return remain < 0 ? 0 : remain;
}

/// 时:分:秒（不足一小时 `m:ss`，超过 `h:mm:ss`），与面板排版同款
String growthDurationText(int seconds) {
  final s = seconds < 0 ? 0 : seconds;
  final h = s ~/ 3600;
  final m = (s % 3600) ~/ 60;
  final ss = (s % 60).toString().padLeft(2, '0');
  if (h > 0) return '$h:${m.toString().padLeft(2, '0')}:$ss';
  return '$m:$ss';
}