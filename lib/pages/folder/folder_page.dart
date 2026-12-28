import 'package:ds_player/common/widgets/states.dart';
import 'package:ds_player/pages/shared/file_browser_content.dart';
import 'package:ds_player/pages/shared/vod_entry.dart';
import 'package:ds_player/common/widgets/paged_vod_scroll_view.dart';
import 'package:ds_player/models/t4/t4.dart' show T4Vod;
import 'package:ds_player/pages/detail/detail_controller.dart'
    show DetailArgs;
import 'package:ds_player/pages/folder/folder_controller.dart';
import 'package:ds_player/router/app_pages.dart' show Routes;
import 'package:ds_player/services/automation/ui_actions.dart';
import 'package:ds_player/utils/app_background.dart';
import 'package:material_ui/material_ui.dart';
import 'package:get/get.dart';

/// 目录浏览页（docs/t4/FOLDER-DESIGN.md §3.3）：folder 条目的文件管理器视图。
/// 嵌套 = 同一路由重复 push，每层独立 FolderController（tag 隔离），
/// 系统返回手势即「上一级」，栈下各层自动保活
class FolderBrowsePage extends StatefulWidget {
  const FolderBrowsePage({super.key, required this.args});

  final FolderArgs args;

  @override
  State<FolderBrowsePage> createState() => _FolderBrowsePageState();
}

class _FolderBrowsePageState extends State<FolderBrowsePage> {
  FolderArgs get args => widget.args;

  late final FolderController controller =
      Get.find<FolderController>(tag: args.tag);

  /// 文件浏览共享态（排序会话级/视图持久化，docs/ui/FOLDER-UI-REDESIGN.md）
  final FileBrowseState _browse = FileBrowseState();

  /// 当前目录已加载的可播条目（非 folder）：一键推送的选集来源。
  /// 分页未拉完时只含已加载部分——不为凑全目录额外翻页（源分页语义
  /// 各异），按钮文案与行为都按「当前已加载」口径
  List<T4Vod> get _playableItems =>
      controller.list.where((v) => !v.isFolder).toList();

  /// 一键推送全部视频（对齐 1.4.1 网盘目录形态）：当前目录全部可播
  /// 条目组装成单线路多集预置选集进详情页，逐集仍走源 play 解析
  /// （网盘分享条目在播放链由 pan_play_first 接管 + 极速档生效）
  void _pushAllVideos() {
    final items = _playableItems;
    if (items.isEmpty) return;
    String clean(String name) =>
        name.replaceAll(r'$', ' ').replaceAll('#', ' ').trim();
    final playUrl = items
        .map((v) => '${clean(v.vodName).isEmpty ? '视频' : clean(v.vodName)}'
            r'$'
            '${v.vodId}')
        .join('#');
    Get.toNamed(
      Routes.detail,
      arguments: DetailArgs(
        siteKey: args.site.key,
        vod: T4Vod(
          vodId: args.folder.vodId,
          vodName: args.folder.vodName,
          vodPic: args.folder.vodPic,
          playFrom: '全部视频',
          playUrl: playUrl,
        ),
        presetEpisodes: true,
      ),
      preventDuplicates: false,
    );
  }

  @override
  void dispose() {
    UiActions.unbindOwner('folderPush.d${args.depth}');
    // 正常由路由 SmartManagement 回收；兜底防热重载残留（已回收时返回
    // false 无副作用）
    Get.delete<FolderController>(tag: args.tag);
    super.dispose();
  }

  /// 统计文案（在 Obx 内调用，读 RxList 即响应）
  String _browserStats() {
    final items = controller.list.where(browserVisible).toList();
    final nFolder = items.where((v) => v.isFolder).length;
    return nFolder > 0 ? '${items.length} 项 · $nFolder 个文件夹' : '${items.length} 项';
  }

  /// 点路径段跳级：向下 popUntil 到 depth <= 目标层的那页路由
  /// （FolderArgs 随 settings.arguments 可查，是 Navigator 1.0 下唯一
  /// 可靠的层级判定；isFirst 兜底防误弹穿壳子根路由）
  void _jumpTo(int targetDepth) {
    if (targetDepth >= args.depth) return;
    Get.until((route) {
      if (route.isFirst) return true;
      final a = route.settings.arguments;
      return a is FolderArgs && a.depth <= targetDepth;
    });
  }

  @override
  Widget build(BuildContext context) {
    UiActions.bindScope('folderPush.d${args.depth}', {
      'folder.push_all.d${args.depth}': _pushAllVideos,
    });
    return Scaffold(
      // 背景图启用时页底透明透出壳子背景层（AppBackground）
      backgroundColor: AppBackground.scaffoldColor,
      appBar: AppBar(
        titleSpacing: 16,
        // 左上角返回 = 一步退出整个目录栈回到点播分类层（遥控 BACK 与
        // 路径条 ↑ 仍逐层：返回键逐层是导航语义，AppBar 返回是「离开」语义）
        leading: BackButton(
          onPressed: () => Get.until((r) =>
              r.isFirst || r.settings.arguments is! FolderArgs),
        ),
        title: Text(
          args.folder.vodName,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          Obx(
            () => IconButton(
              tooltip: '一键推送全部视频',
              icon: const Icon(Icons.playlist_play),
              onPressed: _playableItems.isEmpty ? null : _pushAllVideos,
            ),
          ),
        ],
      ),
      body: SafeArea(
        // bottom 默认 true：独立路由页非壳内 tab，底部无自绘底栏，
        // 文件列表/加载 footer 需避让系统导航栏（2026-10-17 全仓排查）
        child: Obx(() {
          // 只读 error：错误时整页重试；loading 的响应域下沉到列表局部 Obx
          final error = controller.error.value;
          if (error.isNotEmpty) {
            return ErrorRetry(error, onRetry: controller.reload);
          }
          // 文件浏览器式呈现（docs/ui/FOLDER-UI-REDESIGN.md）：路径层+
          // 工具层固定头 + 文件行列表；路径段点击跳级沿用 popUntil 机制
          return FileBrowserScaffold(
            state: _browse,
            crumbs: [
              for (final (i, seg) in args.path.indexed)
                FileCrumb(
                  seg,
                  // 末段 = 当前目录不可点；其余段跳回该层
                  onTap: i == args.path.length - 1 ? null : () => _jumpTo(i + 1),
                ),
            ],
            statsText: _browserStats,
            showUp: true,
            onUp: Get.back,
            actionIdSuffix: '.d${args.depth}',
            child: PagedVodScrollView(
              controller: controller,
              onTap: (vod) {
                // 子目录再 push 一层 / 普通条目进详情 / action
                // 条目走动作流程——递归天然成立，无特殊分支
                openVod(
                  context,
                  args.site,
                  vod,
                  depth: args.depth,
                  folderPath: args.path,
                  onAction: (signal) {
                    if (signal.refresh) controller.reload();
                  },
                );
              },
              browserMode: true,
              browseState: _browse,
              browserOnMenu: () =>
                  showBrowseSortViewSheet(context, _browse),
              // 空目录 → 空态（不算错误，对齐 DrPlayer）
              emptyText: '目录为空',
              emptyIcon: Icons.folder_open_outlined,
              emptyFillRemaining: true,
            ),
          );
        }),
      ),
    );
  }
}
