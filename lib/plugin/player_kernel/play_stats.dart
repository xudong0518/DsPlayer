/// 播放参数浮层模式：关 / 简版（分辨率·网速一行）。
/// 详细版五组面板已移除（用户拍板：没用且竖屏盖大半屏）；
/// 存量持久化值 2（旧详细版）经 fromIndex 回落简版。
enum PlayStatsMode {
  off('关'),
  simple('简版');

  const PlayStatsMode(this.label);
  final String label;

  PlayStatsMode get next =>
      PlayStatsMode.values[(index + 1) % PlayStatsMode.values.length];

  static PlayStatsMode fromIndex(int? i) =>
      PlayStatsMode.values.elementAtOrNull(i ?? 1) ?? PlayStatsMode.simple;
}
