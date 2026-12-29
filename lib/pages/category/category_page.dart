import 'package:ds_player/pages/shared/category_chips_bar.dart';
import 'package:ds_player/common/widgets/states.dart';
import 'package:ds_player/pages/shared/vod_entry.dart';
import 'package:ds_player/common/widgets/paged_vod_scroll_view.dart';
import 'package:ds_player/pages/category/category_controller.dart';
import 'package:ds_player/utils/app_background.dart';
import 'package:ds_player/utils/platform_utils.dart';
import 'package:ds_player/utils/wide_layout.dart' show isLandscapeUiForm;
import 'package:material_ui/material_ui.dart';
import 'package:get/get.dart';

/// cr 跳转分类页：多 tab（cr JSON 数组）+ 网格 + 分页。条目点击走 openVod
/// 统一分发（普通条目进详情，分类页 context 无 merge 上下文，不传 tid）
class CategoryPage extends StatefulWidget {
  const CategoryPage({super.key, required this.args});

  final CategoryArgs args;

  @override
  State<CategoryPage> createState() => _CategoryPageState();
}

class _CategoryPageState extends State<CategoryPage> {
  CategoryArgs get args => widget.args;

  late final CategoryController controller =
      Get.find<CategoryController>(tag: args.tag);

  /// 网格首卡焦点节点（TV/横屏进页与切 tab 焦点落首卡，同 vod_page
  /// 口径；竖屏传 null 不参与，触摸零变化）。切 tab 经
  /// CategoryController.switchTab 的 scrollResetSignal 武装
  /// PagedVodScrollView 的首卡抢焦，数据到达即消费
  final FocusNode _firstCardFocus = FocusNode(debugLabel: 'categoryFirstCard');

  @override
  void dispose() {
    _firstCardFocus.dispose();
    // 正常由路由 SmartManagement 回收；兜底防热重载残留（已回收时返回
    // false 无副作用）
    Get.delete<CategoryController>(tag: args.tag);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      // 背景图启用时页底透明透出壳子背景层（AppBackground）
      backgroundColor: AppBackground.scaffoldColor,
      appBar: AppBar(
        titleSpacing: 16,
        title: Text(
          args.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        // 单 tab 无切换语义，不渲染 chips 行
        bottom: args.tabs.length > 1
            ? PreferredSize(
                preferredSize: const Size.fromHeight(28),
                child: Obx(() => CategoryChipsBar(
                      scope: args.tag,
                      tabs: controller.chipTabs,
                      selectedIndex: controller.tabIndex.value,
                      onSelect: controller.switchTab,
                    )),
              )
            : null,
      ),
      body: SafeArea(
        // bottom 默认 true：独立路由页非壳内 tab，底部无自绘底栏，
        // 网格/加载 footer 需避让系统导航栏（2026-10-17 全仓排查）
        child: Obx(() {
          // 只读 error：错误时整页重试；loading 的响应域下沉到网格局部 Obx
          final error = controller.error.value;
          if (error.isNotEmpty) {
            return ErrorRetry(error, onRetry: controller.reload);
          }
          return PagedVodScrollView(
            controller: controller,
            // TV/横屏进页/切 tab 焦点落网格首卡（同 vod_page；列表流/
            // Still 布局首卡节点不挂树时 PagedVodScrollView 保持武装，
            // 方向键首按走 SDK 默认落焦——已知限制，见汇报）
            firstCardFocusNode: isLandscapeUiForm ? _firstCardFocus : null,
            onTap: (vod) async {
              // 从旧详情跳进来的分类页：点条目下钻（详情/目录都会 push 新页，
              // action 只弹窗不动栈）即销毁旧详情——postFrame 确保 push 已
              // 入栈后再摘路由（isActive 防已被 pop 的秒退竞态）
              final prev = args.fromDetailRoute;
              if (prev != null && !vod.isAction) {
                final nav = Navigator.of(context);
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (prev.isActive) nav.removeRoute(prev);
                });
              }
              await openVod(context, args.site, vod,
                  onAction: (signal) => controller.reload());
              // 焦点记忆兜底：详情/子页返回后 ModalRoute.restoreFocus
              // 应恢复原卡；原卡已被列表回收（焦点丢失）时落回首卡，
              // 不让遥控无焦点盲走。原卡仍挂树时不干预（真记忆）
              if (!mounted || !PlatformUtils.tvLike) return;
              final cur = FocusManager.instance.primaryFocus;
              if (cur == null || cur.context == null) {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted && _firstCardFocus.context != null) {
                    _firstCardFocus.requestFocus();
                  }
                });
              }
            },
            emptyText: '暂无内容',
          );
        }),
      ),
    );
  }
}
