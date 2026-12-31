import 'package:ds_player/models/t4/t4.dart';
import 'package:ds_player/pages/shared/vod_entry.dart';
import 'package:ds_player/services/history_service.dart';
import 'package:ds_player/services/pan/media_library.dart';
import 'package:ds_player/services/pan/pan_drive.dart';
import 'package:get/get.dart';
import 'package:material_ui/material_ui.dart';

/// 网盘媒体库视图（v1.3.64）：最近观看横卡 + 分类行 + 海报墙。
/// 海报 = 网盘缩略图，点开进现有详情页（lib: 令牌按季选集）。
/// TV 遥控逐格焦点下包，本包触摸形态。
class MediaLibraryPage extends StatelessWidget {
  const MediaLibraryPage({super.key});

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
                      onPressed: store.cancelScan, child: const Text('取消'))
                else
                  FilledButton.tonal(
                      onPressed: store.scan,
                      child: Text(items.isEmpty ? '开始扫描' : '重新扫描')),
              ],
            ),
          ),
          if (store.scanning.value) const LinearProgressIndicator(),
          Expanded(
            child: items.isEmpty
                ? const Center(child: Text('扫描后这里出海报墙\n媒体库目录在网盘账号编辑里指定，空=起始目录',
                    textAlign: TextAlign.center))
                : ListView(
                    children: [
                      _recentRow(context),
                      for (final e in cats.entries) ...[
                        _sectionTitle('${e.key} ${e.value.length}'),
                        SizedBox(
                          height: 196,
                          child: ListView.builder(
                            scrollDirection: Axis.horizontal,
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                            itemCount: e.value.length,
                            itemBuilder: (_, i) => _posterCard(context, e.value[i]),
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

  Widget _sectionTitle(String t) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
        child: Text(t,
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
      );

  Widget _poster(String url, {required double w, required double h}) {
    final placeholder = Container(
      width: w, height: h,
      color: Colors.black12,
      child: const Icon(Icons.movie_outlined, size: 40),
    );
    if (url.isEmpty) return placeholder;
    return Image.network(url,
        width: w, height: h, fit: BoxFit.cover,
        errorBuilder: (_, __, ___) => placeholder);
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
            Text(item.title,
                maxLines: 1, overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w600)),
            Text(item.subtitle,
                maxLines: 1, overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12, color: Colors.grey)),
          ],
        ),
      ),
    );
  }

  void _open(BuildContext context, LibraryItem item) {
    final account = PanDriveStore.instance.byId(item.accountId);
    if (account == null) return;
    openVod(
      context,
      panSiteOf(account),
      T4Vod(
        vodId: 'lib:${item.id}',
        vodName: item.title,
        vodPic: item.poster,
        vodRemarks: item.subtitle,
      ),
      onAction: (_) {},
    );
  }

  /// 最近观看：历史里 pan 源条目横卡 + 进度条
  Widget _recentRow(BuildContext context) {
    List<MapEntry<String, Map<String, dynamic>>> entries;
    try {
      entries = HistoryService.to.sortedEntries.where((e) {
        final site = e.value['site'];
        final key = site is Map ? '${site['key'] ?? ''}' : '';
        return key.startsWith('pan_');
      }).take(12).toList();
    } catch (_) {
      entries = const [];
    }
    if (entries.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionTitle('最近观看 ${entries.length}'),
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
              return Container(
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
                    Text('${v['vodName'] ?? ''} 第${ep + 1}集',
                        maxLines: 1, overflow: TextOverflow.ellipsis),
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}
