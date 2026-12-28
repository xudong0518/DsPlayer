/// 单行工具栏（设计稿 §五）：后退 / 前进 / 地址栏 / 刷新-停止 / 标签 / 菜单。
///
/// 窄屏（<360dp）前进键内收为「长按后退 = 前进」，用布局断点判定。
library;

import 'package:ds_player/common/density.dart';
import 'package:ds_player/pages/browser/browser_controller.dart';
import 'package:ds_player/services/browser/browser_limits.dart';
import 'package:ds_player/services/browser_prefs.dart';
import 'package:ds_player/utils/app_background.dart';
import 'package:ds_player/utils/app_colors.dart';
import 'package:get/get.dart';
import 'package:material_ui/material_ui.dart';

class BrowserToolbar extends StatelessWidget {
  const BrowserToolbar({
    super.key,
    required this.controller,
    required this.addressBar,
    required this.onTabPanel,
    required this.onMenu,
    required this.onTabNew,
    required this.onHome,
    this.onSniff,
  });

  final BrowserController controller;

  /// 地址栏组件由 L3 注入（兄弟 widget 不得互引）
  final Widget addressBar;

  final VoidCallback onTabPanel;
  final VoidCallback onMenu;
  final VoidCallback onTabNew;

  /// 回起始页（Via 式 home 键；已在起始页时空态禁用）
  final VoidCallback onHome;

  /// 自动嗅探结果面板入口（开启自动嗅探时显示雷达键；有候选亮数字红点）
  final VoidCallback? onSniff;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    // Obx 同步段读 activeIndex：切标签时工具栏（前进/后退可用态）必须重建
    return Obx(() {
      controller.activeIndex.value;
      controller.sniffRevision.value; // 自动嗅探开关切换：雷达键显隐
      // 起始页覆盖态：隐藏的 WebView 历史不应点亮前进/后退
      final blank = controller.activeTab?.isBlank ?? true;
      return Container(
        height: 52,
        padding: const EdgeInsets.symmetric(horizontal: 4),
        color: AppBackground.barColor(cs.brightness) ?? cs.surface,
        child: LayoutBuilder(
          builder: (context, cons) {
            final showForward =
                BrowserLimits.showForwardButton(cons.maxWidth);
            return Row(
              children: [
                _navButton(
                  icon: Icons.arrow_back_ios_new,
                  tooltip: '后退',
                  onPressed: controller.goBack,
                  enabledListenable:
                      blank ? null : controller.activeTab?.canGoBack,
                  onLongPress: showForward && !blank
                      ? controller.goForward
                      : null,
                ),
                if (showForward)
                  _navButton(
                    icon: Icons.arrow_forward_ios,
                    tooltip: '前进',
                    onPressed: controller.goForward,
                    enabledListenable:
                        blank ? null : controller.activeTab?.canGoForward,
                  ),
                Expanded(child: addressBar),
                // 自动嗅探（开启时显示；嗅到候选亮数字红点，可推送播放）
                if (BrowserPrefs.autoSniff)
                  Obx(() {
                    final hits =
                        controller.activeTab?.sniffHits.length ?? 0;
                    return Stack(
                      clipBehavior: Clip.none,
                      children: [
                        _plainButton(
                          icon: Icons.radar,
                          tooltip:
                              hits > 0 ? '嗅探结果（$hits）' : '自动嗅探（暂无）',
                          onPressed: onSniff ?? () {},
                        ),
                        if (hits > 0)
                          Positioned(
                            right: 0,
                            top: 0,
                            child: _redBadge(
                              context,
                              hits > 99 ? '99+' : '$hits',
                            ),
                          ),
                      ],
                    );
                  }),
                // 回起始页（起始页态禁用；Via 式 home 键）
                _plainButton(
                  icon: Icons.home_outlined,
                  tooltip: '起始页',
                  onPressed: blank ? () {} : onHome,
                  enabled: !blank,
                ),
                // 加载中 ⟳ → ✕（停止）
                Obx(() {
                  final loading =
                      controller.activeTab?.isLoading.value ?? false;
                  return _plainButton(
                    icon: loading ? Icons.close : Icons.refresh,
                    tooltip: loading ? '停止' : '刷新',
                    onPressed: loading
                        ? controller.stopLoading
                        : controller.reload,
                  );
                }),
                // 标签数角标
                Obx(() {
                  final count = controller.tabs.length;
                  return Stack(
                    clipBehavior: Clip.none,
                    children: [
                      _plainButton(
                        icon: Icons.tab_outlined,
                        tooltip: '标签页',
                        onPressed: onTabPanel,
                        onLongPress: onTabNew,
                      ),
                      if (count > 1)
                        Positioned(
                          right: 2,
                          top: 2,
                          child: _badge(context, '$count'),
                        ),
                    ],
                  );
                }),
                _plainButton(
                  icon: Icons.more_vert,
                  tooltip: '菜单',
                  onPressed: onMenu,
                ),
              ],
            );
          },
        ),
      );
    });
  }

  Widget _navButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback onPressed,
    required RxBool? enabledListenable,
    VoidCallback? onLongPress,
  }) {
    if (enabledListenable == null) {
      return _plainButton(
        icon: icon,
        tooltip: tooltip,
        onPressed: () {},
        enabled: false,
        onLongPress: onLongPress,
      );
    }
    return Obx(() => _plainButton(
          icon: icon,
          tooltip: tooltip,
          onPressed: onPressed,
          enabled: enabledListenable.value,
          onLongPress: onLongPress,
        ));
  }

  Widget _plainButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback onPressed,
    bool enabled = true,
    VoidCallback? onLongPress,
  }) {
    return SizedBox(
      width: 38,
      height: 38,
      child: IconButton(
        tooltip: tooltip,
        visualDensity: VisualDensity.compact,
        padding: EdgeInsets.zero,
        iconSize: Ds.ic3,
        onPressed: enabled ? onPressed : null,
        onLongPress: onLongPress,
        icon: Icon(icon),
      ),
    );
  }

  Widget _badge(BuildContext context, String text) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
      decoration: BoxDecoration(
        color: cs.primary,
        borderRadius: BorderRadius.circular(Ds.rCapsule),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: Ds.fsBadge,
          height: 1.1,
          fontWeight: FontWeight.w700,
          color: cs.onPrimary,
        ),
      ),
    );
  }

  /// 自动嗅探数字红点（候选计数，压不住时由调用方截断为 99+）
  Widget _redBadge(BuildContext context, String text) {
    return Container(
      constraints: const BoxConstraints(minWidth: 16),
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1.5),
      decoration: BoxDecoration(
        color: AppColors.danger,
        borderRadius: BorderRadius.circular(Ds.rCapsule),
        border: Border.all(color: Colors.white, width: 1),
      ),
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: const TextStyle(
          fontSize: Ds.fsBadge,
          height: 1.1,
          fontWeight: FontWeight.w700,
          color: Colors.white,
        ),
      ),
    );
  }
}
