import 'package:ds_player/models/t4/t4.dart';

/// 合并播放渐进列表（docs/t4/MERGE-LIST-DESIGN.md）：先播后补的纯数据结构。
///
/// - 维护 growable 选集列表（与 [T4PlayLine.episodes] 共用同一引用，追加
///   后由宿主 `lines.refresh()` 通知 UI）；
/// - 按源顺序追加分类条目，跳过空 vodId、自动去重；
/// - 条目元数据（名称/封面）直接保留分类列表原值，供详情标题/海报/屏显
///   跟随当前条目动态刷新，不发额外 detail 请求；
/// - 上限由 [maxEpisodes] 控制（超过后不再追加）。
class MergePlayList {
  MergePlayList({this.maxEpisodes = 500});

  final int maxEpisodes;

  /// growable：追加只改这一个列表对象，不重建 T4PlayLine
  final List<T4Episode> episodes = <T4Episode>[];

  final Map<String, T4Vod> _meta = <String, T4Vod>{};
  final Map<String, int> _indexById = <String, int>{};

  /// 历史恢复锚点：条目先播种但真实分类页尚未到达。锚点之前页的条目
  /// 需插到锚点前，保证渐进列表仍按源顺序排列；命中锚点所在页后解除
  String? _pendingAnchorId;

  bool get isFull => episodes.length >= maxEpisodes;

  bool containsId(String id) => _indexById.containsKey(id.trim());

  int indexOfId(String id) => _indexById[id.trim()] ?? -1;

  /// 播种一个条目（入口条目或历史恢复锚点）。返回是否新增。
  bool seed({
    required String id,
    required T4Vod meta,
    String fallbackName = '',
  }) {
    final key = id.trim();
    if (key.isEmpty || _indexById.containsKey(key) || isFull) return false;
    final name = _nameOrFallback(meta.vodName, fallbackName, episodes.length + 1);
    _meta[key] = meta;
    _indexById[key] = episodes.length;
    episodes.add(T4Episode(name: name, url: key));
    return true;
  }

  /// 标记历史恢复锚点（必须是已播种条目）：后续分页到达时按其源顺序
  /// 插入锚点前后的条目。
  void markAnchor(String id) {
    final key = id.trim();
    if (key.isNotEmpty && _indexById.containsKey(key)) {
      _pendingAnchorId = key;
    }
  }

  /// 追加一页分类条目。返回实际新增数量与是否有任何元数据/名称变化。
  ({int added, bool changed}) appendItems(List<T4Vod> items) {
    var added = 0;
    var changed = false;
    final anchorId = _pendingAnchorId;
    final hasAnchor = anchorId != null && _indexById.containsKey(anchorId);
    var anchorIndex = hasAnchor ? _indexById[anchorId]! : -1;
    // 锚点命中标记：命中锚点所在页后，其后的条目恢复普通尾追加
    var anchorPassed = false;
    var insertedBefore = false;
    for (final item in items) {
      final id = item.vodId.trim();
      if (id.isEmpty) continue;
      final existing = _indexById[id];
      if (existing != null) {
        _meta[id] = item;
        changed = true;
        if (hasAnchor && id == anchorId) anchorPassed = true;
        final rawName = item.vodName.trim();
        if (rawName.isNotEmpty &&
            existing < episodes.length &&
            episodes[existing].name != rawName) {
          episodes[existing] = T4Episode(name: rawName, url: id);
        }
        continue;
      }
      if (isFull) break;
      final ordinal = episodes.length + 1;
      final name = _nameOrFallback(item.vodName, '', ordinal);
      final ep = T4Episode(name: name, url: id);
      if (hasAnchor && !anchorPassed) {
        // 锚点页之前的数据/锚点页内锚点前的条目都插在锚点前，保持源顺序
        episodes.insert(anchorIndex, ep);
        _meta[id] = item;
        anchorIndex++;
        insertedBefore = true;
        _reindex();
      } else {
        _meta[id] = item;
        episodes.add(ep);
        _indexById[id] = episodes.length - 1;
      }
      added++;
      changed = true;
    }
    if (hasAnchor && anchorPassed) _pendingAnchorId = null;
    if (insertedBefore || added > 0) _reindex();
    return (added: added, changed: changed);
  }

  void _reindex() {
    _indexById.clear();
    for (var i = 0; i < episodes.length; i++) {
      _indexById[episodes[i].url] = i;
    }
  }

  /// 当前条目展示名（分类列表名称优先，空则回退当前选集条目名）
  String? displayNameOfId(String id) {
    final key = id.trim();
    if (key.isEmpty) return null;
    final raw = _meta[key]?.vodName.trim() ?? '';
    if (raw.isNotEmpty) return raw;
    final idx = _indexById[key];
    if (idx == null || idx >= episodes.length) return null;
    final epName = episodes[idx].name.trim();
    return epName.isEmpty ? null : epName;
  }

  /// 当前条目封面（分类列表原图，空则返回空串）
  String displayPicOfId(String id) {
    final key = id.trim();
    if (key.isEmpty) return '';
    return _meta[key]?.vodPic.trim() ?? '';
  }

  void clear() {
    episodes.clear();
    _meta.clear();
    _indexById.clear();
    _pendingAnchorId = null;
  }

  static String _nameOrFallback(
    String rawName,
    String fallbackName,
    int ordinal,
  ) {
    final raw = rawName.trim();
    if (raw.isNotEmpty) return raw;
    final fallback = fallbackName.trim();
    if (fallback.isNotEmpty) return fallback;
    return '第$ordinal集';
  }
}
