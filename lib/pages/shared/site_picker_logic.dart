import 'package:flutter/widgets.dart' show TraversalDirection;

/// 片源弹层纯逻辑（布局步长/每行项数/遥控显式节点链目标）：
/// 自 site_picker_sheet.dart 抽出（文件 1200 行上限），弹层文件
/// export 转发，既有 import 路径不变。

/// 布局族（右上按钮循环切换，持久化为该字符串）：
/// list=列表行 / grid=3列网格 / compact=4列紧凑 / icons=5列纯图标
const List<String> kSitePickerLayouts = ['list', 'grid', 'compact', 'icons'];

/// 打开弹层自动定位当前源（2026-10-04 用户反馈：选中的源排得靠后时每次
/// 都要手动滚动找）：布局 → 单项主轴步长（px）。与 build 中各布局的
/// delegate 常量一一对应——list 行高 44 + 分隔 4；grid 3列/间距8/比例0.98、
/// compact 4列/间距8/比例1.1、icons 5列/间距6/比例1.0（单元宽 = 内容宽
/// 反推，内容宽 = 屏宽 - 弹层左右各 16 边距）。改 delegate 必须同步这里。
double sitePickerItemStride(String layout, double contentWidth) =>
    switch (layout) {
      'grid' => (contentWidth - 16) / 3 / 0.98 + 8,
      'compact' => (contentWidth - 24) / 4 / 1.1 + 8,
      'icons' => (contentWidth - 24) / 5 / 1.0 + 6,
      _ => 48.0,
    };

/// 布局每行项数（网格族 = crossAxisCount；列表 = 1）：定位偏移 = 行号 ×
/// 行步长——2026-10-17 根修（用户实锤「只有列表布局定位稳」：原实现
/// `idx * stride` 把网格列当成长列表，偏移过冲列数倍）。改 delegate
/// 的 crossAxisCount 必须同步这里（site_picker_tag_test 对账）。
int sitePickerPerRowOf(String layout) => switch (layout) {
      'grid' => 3,
      'compact' => 4,
      'icons' => 5,
      _ => 1,
    };

/// 片源列表遥控显式节点链目标（2026-12-30 主人真机 v1.3.49：当前使用
/// 项按一下下跳到远处「短剧推荐」）。根因：列表项无显式节点/方向逻辑，
/// 全靠全局几何最近邻；ListView cacheExtent 内、视口上方被裁切的缓存行
/// 仍是几何候选（dsFocusNodeVisible 不查裁切、inScope 最近邻不带视口
/// 过滤），其 rect 恰在 tag chips 下方，gap 比首个可见行更小而胜出，
/// 获焦后 ensureVisible 把列表滚到该远处行。且弹层打开首焦在搜索/chips、
/// 当前项只有描边徽标，表象即「从当前项跳走」。
/// 改法：弹层内按列表序号显式移动，不动全局几何（五壳页/插件中心零回归）。
/// 返回：>=0 目标序号；-1 = 上到 tag chips；-2 = 末行停住（消费不跳）；
/// null = 不接管走几何（列表左右、网格行首左/行尾右）。
int? sitePickerFocusTarget(
  int index,
  TraversalDirection dir, {
  required int perRow,
  required int count,
}) {
  if (count <= 0 || index < 0 || index >= count) return null;
  return switch (dir) {
    TraversalDirection.down => index + perRow < count
        ? index + perRow
        : (index ~/ perRow < (count - 1) ~/ perRow ? count - 1 : -2),
    TraversalDirection.up => index - perRow >= 0 ? index - perRow : -1,
    TraversalDirection.left =>
      perRow > 1 && index % perRow > 0 ? index - 1 : null,
    TraversalDirection.right =>
      perRow > 1 && index % perRow < perRow - 1 && index + 1 < count
          ? index + 1
          : null,
  };
}

