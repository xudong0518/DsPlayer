import 'package:ds_player/models/t4/t4.dart';
import 'package:ds_player/common/widgets/confirm.dart';
import 'package:ds_player/pages/common/scope_args.dart';
import 'package:ds_player/common/widgets/states.dart';
import 'package:ds_player/common/widgets/vod_grid.dart';
import 'package:ds_player/pages/shared/vod_layout_sheet.dart';
import 'package:ds_player/utils/duration_utils.dart';
import 'package:ds_player/common/widgets/vod_card.dart'
    show VodCardLayout, vodCardLayoutFromPref;
import 'package:ds_player/pages/detail/detail_controller.dart' show DetailArgs;
import 'package:ds_player/router/app_pages.dart';
import 'package:ds_player/services/history_service.dart';
import 'package:ds_player/services/site/site_service.dart';
import 'package:ds_player/services/automation/ui_actions.dart';
import 'package:ds_player/pages/common/focus/ds_focusable.dart';
import 'package:ds_player/utils/platform_utils.dart';
import 'package:ds_player/utils/storage_pref.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart';

class HistoryPage extends StatefulWidget {
  const HistoryPage({super.key});

  @override
  State<HistoryPage> createState() => _HistoryPageState();
}

class _HistoryPageState extends State<HistoryPage> with ScopeArgsMixin {
  final HistoryService service = Get.find<HistoryService>();

  /// 条目焦点节点表（entryKey → 节点，页面内最小焦点记忆实现；
  /// A 线 FocusMemory 落地后可收编）：首条 autofocus 落首焦，进详情
  /// 返回后按原节点恢复，删除后落邻位。节点随页面 dispose 全释放
  final Map<String, FocusNode> _entryNodes = {};

  FocusNode _nodeFor(String key) => _entryNodes.putIfAbsent(
        key,
        () => FocusNode(debugLabel: 'history:$key'),
      );

  @override
  void dispose() {
    for (final n in _entryNodes.values) {
      n.dispose();
    }
    super.dispose();
  }

  /// 删除条目后焦点落邻位（下一条优先，无则上一条/首条）：
  /// 被删条目持焦时其节点随列表重建卸载，焦点丢失遥控盲走
  void _removeEntry(String entryKey, int index, List<String> keys) {
    service.remove(entryKey);
    if (!PlatformUtils.tvLike) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      for (final k in [
        if (index + 1 < keys.length) keys[index + 1],
        if (index > 0) keys[index - 1],
        if (keys.isNotEmpty) keys.first,
      ]) {
        final n = _entryNodes[k];
        if (n != null && n.context != null && n.canRequestFocus) {
          n.requestFocus();
          return;
        }
      }
    });
  }

  @override
  String get scopeFullRoute => Routes.history;

  @override
  void initState() {
    super.initState();
    parseScopeArgs();
    UiActions.bindScope('history', {
      'history.layout': _pickLayout,
      'history.view_all': viewAll,
      'history.clear': _confirmClear,
    });
  }

  /// 清空全部历史（确认框 → service.clear，同收藏页）
  Future<void> _confirmClear() async {
    if (await confirmAction(
      context,
      content: '确定清空全部观看历史？',
      confirmText: '清空',
    )) {
      await service.clear();
    }
  }

  /// 布局以 State 字段驱动（setState 必然刷新）；Pref 仅做持久化。
  /// 依赖「build 内读 Pref + setState」的组合在 Obx 页面上实测不即时刷新
  /// 页内布局 Rx：Obx 消费依赖读取，切布局自动重建（不再 forceAppUpdate）
  final Rx<VodCardLayout> _layout = vodCardLayoutFromPref(
    Pref.historyCardLayout,
  ).obs;

  Future<void> _pickLayout() async {
    final picked = await showVodLayoutPicker<VodCardLayout>(
      context,
      current: _layout.value,
    );
    if (picked == null || picked == _layout.value) return;
    _layout.value = picked;
    Pref.setHistoryCardLayout(picked.name);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 16,
        title: Text(scopeFiltered ? '观看历史 · $scopeLabel' : '观看历史'),
        bottom: scopeBar(context),
        actions: [
          IconButton(
            tooltip: '布局',
            icon: const Icon(Icons.grid_view_outlined, size: 20),
            onPressed: _pickLayout,
          ),
          // 清空按钮仅全量态显示（语义同收藏页裁决）。
          // ⚠️ 必须先读 Rx 再判 scopeFiltered：&& 短路会让过滤态的 Obx
          // 零依赖 → GetX improper use 红条盖 AppBar（2026-10-03 实锤）
          Obx(
            () {
              // ignore: invalid_use_of_protected_member
              final hasItems = service.histories.value.isNotEmpty;
              if (scopeFiltered || !hasItems) return const SizedBox.shrink();
              return IconButton(
                tooltip: '清空历史',
                icon: const Icon(Icons.delete_outline, size: 20),
                onPressed: _confirmClear,
              );
            },
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Obx(() {
          final entries = filterByScope(service.sortedEntries);
          if (entries.isEmpty) {
            // 过滤态空态差异化（同收藏页；历史含阅读进度，小说 tab 天然覆盖）
            if (scopeFiltered) {
              return EmptyState(
                scopeHasNovelOrComic
                    ? '该范围内暂无观看记录\n小说/漫画内容的历史与阅读进度在书架'
                    : '该范围内暂无观看记录',
              );
            }
            return const EmptyState('暂无观看记录');
          }
          final layout = _layout.value;
          final width = MediaQuery.sizeOf(context).width;
          final isGrid =
              layout == VodCardLayout.grid ||
              layout == VodCardLayout.posterLarge ||
              layout == VodCardLayout.still;

          final entryKeys = [for (final e in entries) e.key];
          Widget entryCard(Map item, String entryKey, int index) {
            final site = SiteController.to.byKey(
              (item['site'] is Map ? item['site']['key']?.toString() : null) ??
                  '',
            );
            final eps = item['episodeIndex'] as int? ?? 0;
            final position = item['position'] as int? ?? 0;
            final duration = item['duration'] as int? ?? 0;
            final time = DateTime.fromMillisecondsSinceEpoch(
              item['time'] as int? ?? 0,
            );
            final progress = duration > 0
                ? (position / duration).clamp(0.0, 1.0)
                : 0.0;
            final sourceName = site?.name ?? '源已删除';
            final vod = T4Vod(
              vodId: (item['entryVodId'] ?? item['vodId'])?.toString() ?? '',
              vodName: item['vodName']?.toString() ?? '',
              vodPic: item['vodPic']?.toString() ?? '',
              vodRemarks: item['vodRemarks']?.toString() ?? '',
            );
            Future<void> open() async {
              if (site == null) {
                // VPM 站源随模块停用/卸载撤销：条目保留，启用模块后可打开
                // （播放地址多为模块本地流，停用后失效，不硬开）
                final isVpm = item['site'] is Map &&
                    item['site']['sourceType']?.toString() == 'vpm';
                SmartDialog.showToast(
                  isVpm ? '所属模块已停用或卸载，启用后可打开' : '原源已删除，无法打开',
                );
                return;
              }
              await Get.toNamed(
                Routes.detail,
                arguments: DetailArgs(siteKey: site.key, vod: vod),
              );
              // 焦点记忆：详情返回后恢复原条目（节点仍挂树才请求；
              // DsFocusable 获焦自带滚入视野，列表滚动跟随焦点）
              if (!mounted || !PlatformUtils.tvLike) return;
              final n = _entryNodes[entryKey];
              if (n != null && n.context != null && n.canRequestFocus) {
                n.requestFocus();
              }
            }

            // 进度呈现（Q2 裁决）：列表类 = 卡下细进度条；网格类 = 封面左上
            // 角进度胶囊。删除交互（Q3 裁决）：统一长按删除（OK 长按/触摸
            // 长按同源，2026-10-07 焦点审计——外层裸 GD 的长按遥控不可达）
            final card = isGrid
                ? Stack(
                    children: [
                      vodGridCardOf(
                        layout,
                        vod,
                        onTap: (_) => open(),
                        subtitle: '$sourceName · 第${eps + 1}集',
                        onLongPress: () => _removeEntry(entryKey, index, entryKeys),
                      ),
                      Positioned(
                        left: 4,
                        top: 4,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.55),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            'EP${eps + 1}'
                            '${progress > 0 ? ' · ${(progress * 100).round()}%' : ''}',
                            style: const TextStyle(
                              fontSize: 10,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ),
                    ],
                  )
                : Column(
                    // ListView 无界高度里必须 min，否则撑满视口把进度条
                    // 推到每屏底部
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      vodListCardOf(
                        layout,
                        vod,
                        onTap: (_) => open(),
                        subtitle:
                            '$sourceName · 第${eps + 1}集 · ${DurationUtils.formatClock(Duration(seconds: position))}'
                            ' · ${time.month}/${time.day}',
                        onLongPress: () => _removeEntry(entryKey, index, entryKeys),
                      ),
                      const SizedBox(height: 4),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(3),
                        child: LinearProgressIndicator(
                          value: progress,
                          minHeight: 3,
                          color: cs.primary,
                          backgroundColor: cs.surfaceContainerHighest,
                        ),
                      ),
                    ],
                  );
            // 外层 DsFocusable 统一持焦（节点表记忆 + 首条首焦）：
            // descendantsAreFocusable 原子化使内层卡片焦点让位，
            // OK=打开、OK 长按=删除与触摸同源；触摸形态视觉透传零变化
            return DsFocusable(
              focusNode: _nodeFor(entryKey),
              autofocus: index == 0 && PlatformUtils.tvLike,
              onActivate: open,
              onLongPressActivate: () =>
                  _removeEntry(entryKey, index, entryKeys),
              child: card,
            );
          }

          Widget list = isGrid
              ? GridView.builder(
                  padding: const EdgeInsets.all(8),
                  gridDelegate: vodLayoutDelegate(
                    layout,
                    width,
                    padding: const EdgeInsets.all(8),
                  ),
                  itemCount: entries.length,
                  itemBuilder: (context, i) =>
                      entryCard(entries[i].value, entries[i].key, i),
                )
              : ListView.separated(
                  padding: const EdgeInsets.all(8),
                  itemCount: entries.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 8),
                  itemBuilder: (context, i) =>
                      entryCard(entries[i].value, entries[i].key, i),
                );
          return list;
        }),
      ),
    );
  }
}
