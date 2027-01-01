import 'package:ds_player/models/t4/t4.dart';
import 'package:ds_player/pages/detail/detail_controller.dart' show DetailArgs;
import 'package:ds_player/router/app_pages.dart';
import 'package:ds_player/services/history_service.dart';
import 'package:ds_player/services/pan/media_library.dart';
import 'package:ds_player/services/pan/pan_drive.dart';
import 'package:get/get.dart';
import 'package:material_ui/material_ui.dart';

/// 网盘媒体库视图（v1.3.64）：最近观看横卡 + 分类行 + 海报墙。
/// 海报 = 网盘缩略图，点开进现有详情页（lib: 令牌按季选集）。
/// TV 遥控逐格焦点下包，本包触摸形态。
/// v1.3.66：最近观看绑续播、条目预置选集直达详情、分类标题展开全量。
/// v1.3.68：最近观看查看全部展开列表 + 清除（只清 pan 源条目）。
/// v1.3.69：查看全部改海报网格（同分类展开）+ 媒体库搜索。
/// v1.3.70：查看全部入口改点「最近观看」标题进入（标题带 ›，同分类标题），去掉单独链接，清除保留。
class MediaLibraryPage extends StatefulWidget {
  const MediaLibraryPage({super.key});

  @override
  State<MediaLibraryPage> createState() => _MediaLibraryPageState();
}

class _MediaLibraryPageState extends State<MediaLibraryPage> {
  final _searchCtrl = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final store = MediaLibraryStore.instance..ensureLoaded();
    return Obx(() {
      final items = store.items.toList();
      final cats = <String, List<LibraryItem>>{};
      for (final i in items) {
        cats.putIfAbsent(i.category, () => []).add(i);
      }
      return Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    store.scanning.value
                        ? store.scanStatus.value
                        : (items.isEmpty
                              ? '还没有媒体库，点扫描按文件名分组分季'
                              : '共 ${items.length} 部 · ${store.scanStatus.value}'),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (store.scanning.value)
                  TextButton(
                    onPressed: store.cancelScan,
                    child: const Text('取消'),
                  )
                else
                  FilledButton.tonal(
                    onPressed: store.scan,
                    child: Text(items.isEmpty ? '开始扫描' : '重新扫描'),
                  ),
              ],
            ),
          ),
          if (store.scanning.value) const LinearProgressIndicator(),
          if (items.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
              child: TextField(
                controller: _searchCtrl,
                onChanged: (v) => setState(() => _query = v.trim()),
                decoration: InputDecoration(
                  hintText: '搜索媒体库影视名',
                  prefixIcon: const Icon(Icons.search),
                  suffixIcon: _query.isEmpty
                      ? null
                      : IconButton(
                          icon: const Icon(Icons.clear),
                          tooltip: '清除搜索',
                          onPressed: () {
                            _searchCtrl.clear();
                            setState(() => _query = '');
                          },
                        ),
                  border: const OutlineInputBorder(),
                  isDense: true,
                ),
              ),
            ),
          Expanded(
            child: _query.isNotEmpty
                ? _searchResults(context, items)
                : items.isEmpty
                ? const Center(
                    child: Text(
                      '扫描后这里出海报墙\n媒体库目录在网盘账号编辑里指定，空=起始目录',
                      textAlign: TextAlign.center,
                    ),
                  )
                : ListView(
                    children: [
                      _recentRow(context),
                      for (final e in cats.entries) ...[
                        _sectionTitle(
                          '${e.key} ${e.value.length} ›',
                          onTap: () => _openCategory(context, e.key, e.value),
                        ),
                        SizedBox(
                          height: 196,
                          child: ListView.builder(
                            scrollDirection: Axis.horizontal,
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                            itemCount: e.value.length,
                            itemBuilder: (_, i) =>
                                _posterCard(context, e.value[i]),
                          ),
                        ),
                      ],
                      const SizedBox(height: 24),
                    ],
                  ),
          ),
        ],
      );
    });
  }

  /// 搜索结果（v1.3.69）：按影视名实时过滤（不区分大小写），
  /// 海报网格同分类展开，点结果进详情；无结果空态。
  Widget _searchResults(BuildContext context, List<LibraryItem> items) {
    final q = _query.toLowerCase();
    final hits = items.where((i) => i.title.toLowerCase().contains(q)).toList();
    if (hits.isEmpty) {
      return Center(child: Text('没有找到「$_query」'));
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Text(
            '搜索结果 ${hits.length}',
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
          ),
        ),
        Expanded(
          child: GridView.builder(
            padding: const EdgeInsets.all(12),
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 3,
              mainAxisSpacing: 12,
              crossAxisSpacing: 8,
              childAspectRatio: 110 / 196,
            ),
            itemCount: hits.length,
            itemBuilder: (c, i) => _posterCard(c, hits[i]),
          ),
        ),
      ],
    );
  }

  Widget _sectionTitle(String t, {VoidCallback? onTap}) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Text(
        t,
        style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
      ),
    ),
  );

  void _openCategory(
    BuildContext context,
    String name,
    List<LibraryItem> items,
  ) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => Scaffold(
          appBar: AppBar(title: Text('$name ${items.length}')),
          body: GridView.builder(
            padding: const EdgeInsets.all(12),
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 3,
              mainAxisSpacing: 12,
              crossAxisSpacing: 8,
              childAspectRatio: 110 / 196,
            ),
            itemCount: items.length,
            itemBuilder: (c, i) => _posterCard(c, items[i]),
          ),
        ),
      ),
    );
  }

  Widget _poster(String url, {required double w, required double h}) {
    final placeholder = Container(
      width: w,
      height: h,
      color: Colors.black12,
      child: const Icon(Icons.movie_outlined, size: 40),
    );
    if (url.isEmpty) return placeholder;
    return Image.network(
      url,
      width: w,
      height: h,
      fit: BoxFit.cover,
      errorBuilder: (_, __, ___) => placeholder,
    );
  }

  Widget _posterCard(BuildContext context, LibraryItem item) {
    return GestureDetector(
      onTap: () => _open(context, item),
      child: Container(
        width: 110,
        margin: const EdgeInsets.symmetric(horizontal: 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: _poster(item.poster, w: 110, h: 140),
            ),
            const SizedBox(height: 4),
            Text(
              item.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            Text(
              item.subtitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12, color: Colors.grey),
            ),
          ],
        ),
      ),
    );
  }

  void _open(BuildContext context, LibraryItem item) {
    final account = PanDriveStore.instance.byId(item.accountId);
    if (account == null) return;
    // 预置选集直达详情（v1.3.66）：不再经 openVod 分发 + lib: detail
    // 回查（真机点条目无展开），线路/集串在此按季组好，详情页直接
    // 展开选集起播，每集仍走 pan play 解析直链。
    final vod = T4Vod(
      vodId: 'lib:${item.id}',
      vodName: item.title,
      vodPic: item.poster,
      vodRemarks: item.subtitle,
      vodClass: item.category,
      year: item.year?.toString() ?? '',
      playFrom: item.seasons
          .map((s) => item.seasons.length > 1 ? '第${s.seasonNo}季' : '网盘')
          .join(r'$$$'),
      playUrl: item.seasons
          .map(
            (s) => s.episodes
                .map(
                  (e) =>
                      '${panEpisodeName(e.name)}\$${panPlayToken(account.id, e.path)}',
                )
                .join('#'),
          )
          .join(r'$$$'),
    );
    Get.toNamed(
      Routes.detail,
      arguments: DetailArgs(
        siteKey: panSiteKeyOf(account.id),
        vod: vod,
        tabId: 'system-pan',
        presetEpisodes: true,
      ),
      preventDuplicates: false,
    );
  }

  /// 最近观看续播（v1.3.66）：按历史条目进详情，详情页历史恢复
  /// 自动落到上次集数/进度；lib: 条目走预置选集同 _open。
  void _openRecent(Map<String, dynamic> v) {
    final site = v['site'];
    final key = site is Map ? '${site['key'] ?? ''}' : '';
    if (!key.startsWith('pan_')) return;
    final vodId = '${v['entryVodId'] ?? v['vodId'] ?? ''}';
    if (vodId.startsWith('lib:')) {
      final item = MediaLibraryStore.instance.byId(vodId.substring(4));
      if (item != null) {
        // context 不参与路由（Get 全局导航），传空上下文占位不可行，
        // 故 _open 内部不依赖 context，此处复用同一构造
        _openLibraryItem(item);
        return;
      }
    }
    Get.toNamed(
      Routes.detail,
      arguments: DetailArgs(
        siteKey: key,
        vod: T4Vod(
          vodId: vodId,
          vodName: '${v['vodName'] ?? ''}',
          vodPic: '${v['vodPic'] ?? ''}',
          vodRemarks: '${v['vodRemarks'] ?? ''}',
        ),
        tabId: 'system-pan',
      ),
      preventDuplicates: false,
    );
  }

  void _openLibraryItem(LibraryItem item) {
    final account = PanDriveStore.instance.byId(item.accountId);
    if (account == null) return;
    Get.toNamed(
      Routes.detail,
      arguments: DetailArgs(
        siteKey: panSiteKeyOf(account.id),
        vod: T4Vod(
          vodId: 'lib:${item.id}',
          vodName: item.title,
          vodPic: item.poster,
          vodRemarks: item.subtitle,
          vodClass: item.category,
          year: item.year?.toString() ?? '',
          playFrom: item.seasons
              .map((s) => item.seasons.length > 1 ? '第${s.seasonNo}季' : '网盘')
              .join(r'$$$'),
          playUrl: item.seasons
              .map(
                (s) => s.episodes
                    .map(
                      (e) =>
                          '${panEpisodeName(e.name)}\$${panPlayToken(account.id, e.path)}',
                    )
                    .join('#'),
              )
              .join(r'$$$'),
        ),
        tabId: 'system-pan',
        presetEpisodes: true,
      ),
      preventDuplicates: false,
    );
  }

  /// 最近观看条目：历史里 pan 源全部条目（横卡只展示前 12，
  /// 查看全部展开全量）。清除也只删这批 key，不动其他源历史/收藏。
  List<MapEntry<String, Map<String, dynamic>>> _panRecentEntries() {
    try {
      return HistoryService.to.sortedEntries.where((e) {
        final site = e.value['site'];
        final key = site is Map ? '${site['key'] ?? ''}' : '';
        return key.startsWith('pan_');
      }).toList();
    } catch (_) {
      return const [];
    }
  }

  /// 清除最近观看（v1.3.68）：确认弹窗后逐条 remove pan 条目。
  /// remove 自带墓碑，播放中条目不会被 record 写回复活；
  /// 其他源历史与收藏完全不碰。
  Future<void> _confirmClearRecent(BuildContext context, int count) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('清除最近观看'),
        content: Text('清除网盘最近观看 $count 条？只清网盘记录，不影响其他源历史与收藏。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(c).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(c).pop(true),
            child: const Text('清除'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    for (final e in _panRecentEntries()) {
      HistoryService.to.remove(e.key);
    }
  }

  /// 查看全部（v1.3.69）：最近观看全量海报网格，同电视剧分类展开
  /// 形态（3 列海报卡）；点卡续播，海报右上删除钮单条删，
  /// 顶栏一键清除（同确认弹窗，只清 pan 条目）。
  void _openRecentAll(BuildContext context) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (pageContext) => Obx(() {
          final entries = _panRecentEntries();
          return Scaffold(
            appBar: AppBar(
              title: Text('最近观看 ${entries.length}'),
              actions: [
                if (entries.isNotEmpty)
                  TextButton(
                    onPressed: () =>
                        _confirmClearRecent(pageContext, entries.length),
                    child: const Text('清除'),
                  ),
              ],
            ),
            body: entries.isEmpty
                ? const Center(child: Text('暂无最近观看'))
                : GridView.builder(
                    padding: const EdgeInsets.all(12),
                    gridDelegate:
                        const SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 3,
                          mainAxisSpacing: 12,
                          crossAxisSpacing: 8,
                          childAspectRatio: 110 / 196,
                        ),
                    itemCount: entries.length,
                    itemBuilder: (_, i) => _recentPosterCard(entries[i]),
                  ),
          );
        }),
      ),
    );
  }

  /// 最近观看海报卡：同分类海报卡形态，副标题集数/已看%，
  /// 右上小删除钮单条删（不触发续播）。
  Widget _recentPosterCard(MapEntry<String, Map<String, dynamic>> e) {
    final v = e.value;
    final pos = (v['position'] as num?)?.toDouble() ?? 0;
    final dur = (v['duration'] as num?)?.toDouble() ?? 0;
    final ep = (v['episodeIndex'] as num?)?.toInt() ?? 0;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _openRecent(v),
      child: Container(
        width: 110,
        margin: const EdgeInsets.symmetric(horizontal: 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Stack(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: _poster('${v['vodPic'] ?? ''}', w: 110, h: 140),
                ),
                Positioned(
                  right: 0,
                  top: 0,
                  child: IconButton(
                    icon: const Icon(Icons.delete_outline, size: 20),
                    tooltip: '删除这条',
                    onPressed: () => HistoryService.to.remove(e.key),
                  ),
                ),
                if (dur > 0)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: LinearProgressIndicator(
                      value: (pos / dur).clamp(0, 1),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              '${v['vodName'] ?? ''}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            Text(
              dur > 0
                  ? '第${ep + 1}集 · 已看 ${(pos / dur * 100).clamp(0, 100).round()}%'
                  : '第${ep + 1}集',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12, color: Colors.grey),
            ),
          ],
        ),
      ),
    );
  }

  /// 最近观看：历史里 pan 源条目横卡 + 进度条（前 12 条）
  Widget _recentRow(BuildContext context) {
    final all = _panRecentEntries();
    if (all.isEmpty) return const SizedBox.shrink();
    final entries = all.take(12).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 8, 8),
          child: Row(
            children: [
              Expanded(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => _openRecentAll(context),
                  child: Text(
                    '最近观看 ${all.length} ›',
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ),
              TextButton(
                onPressed: () => _confirmClearRecent(context, all.length),
                child: const Text('清除'),
              ),
            ],
          ),
        ),
        SizedBox(
          height: 150,
          child: ListView.builder(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            itemCount: entries.length,
            itemBuilder: (_, i) {
              final v = entries[i].value;
              final pos = (v['position'] as num?)?.toDouble() ?? 0;
              final dur = (v['duration'] as num?)?.toDouble() ?? 0;
              final ep = (v['episodeIndex'] as num?)?.toInt() ?? 0;
              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => _openRecent(v),
                child: Container(
                  width: 220,
                  margin: const EdgeInsets.symmetric(horizontal: 4),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: _poster('${v['vodPic'] ?? ''}', w: 220, h: 104),
                      ),
                      if (dur > 0)
                        LinearProgressIndicator(value: (pos / dur).clamp(0, 1)),
                      const SizedBox(height: 4),
                      Text(
                        '${v['vodName'] ?? ''} 第${ep + 1}集',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}
