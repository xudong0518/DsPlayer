import 'package:ds_player/services/log/log_bus.dart';
import 'package:ds_player/services/log/log_level.dart';
import 'package:ds_player/services/pan/pan_resolver.dart';
import 'package:ds_player/services/pan/pan_share.dart';

/// 播放链路「内置网盘优先」的一次命中：单集直链 + 防盗链头。
class PanPlayHit {
  const PanPlayHit({
    required this.url,
    required this.headers,
    required this.providerName,
    required this.episodeCount,
  });

  final String url;
  final Map<String, String> headers;
  final String providerName;
  final int episodeCount;
}

class _DirCache {
  const _DirCache(this.files, this.at);

  final List<PanFile> files;
  final int at;
}

/// 播放地址优先交给内置网盘解析（用户 2026-12-27：源优先走内置网盘，
/// 内置盘没登录再走源配置中心）。
///
/// 判定完全复用 [PanResolver.shouldTakeover]：适配已接入 + 该家已登录 +
/// 接管开关开启，三个条件缺一即返回 null，调用方原样交给源（配置中心 /
/// push_agent）链路；识别不到、解析异常、取不到直链同样回退，不让内置
/// 网盘的故障变成播放失败。只做只读识别 + 本机 pan-driver 取流，不改
/// 业务 jar、不改配置、不动 push_agent。
class PanPlayFirst {
  PanPlayFirst({
    PanResolver? resolver,
    this.directoryTtl = const Duration(minutes: 10),
  }) : _resolver = resolver ?? PanResolver.instance;

  static final PanPlayFirst instance = PanPlayFirst();

  final PanResolver _resolver;
  final Duration directoryTtl;

  /// 分享目录缓存（key = 家/链接/提取码）：整部分享只 list 一次，点集时
  /// 只取当前集直链，避免每集重跑整部分享解析 + 逐集取链。
  final Map<String, _DirCache> _dirs = {};

  /// 可识别候选：原样 + `push://` 剥壳（`push://<分享链接文本>` 是聚合源
  /// 常见形态，content 往往还带说明/提取码）。
  static List<String> candidates(String playUrl) {
    final out = <String>[playUrl];
    if (playUrl.startsWith('push://')) {
      final content = playUrl.substring('push://'.length);
      if (content.isNotEmpty) out.add(content);
    }
    return out;
  }

  PanShareLink? detect(String playUrl) {
    for (final c in candidates(playUrl)) {
      final link = _resolver.detect(c);
      if (link != null) return link;
    }
    return null;
  }

  Future<PanPlayHit?> resolve(
    String playUrl, {
    int episodeIndex = 0,
    String episodeName = '',
  }) async {
    final link = detect(playUrl);
    if (link == null) {
      // 推送内容不是分享链接形态（源内 id 等）：内置网盘无从接管，走源
      // 配置中心。只记原因不记 content（可能含凭据/长文本），便于真机
      // 日志判定「网盘优先没生效」是没识别到还是没登录。
      if (playUrl.startsWith('push://')) {
        LogBus.instance.log(LogLevel.info, 'play',
            '内置网盘跳过 · 推送内容未识别为网盘分享 → 源配置中心');
      }
      return null;
    }
    // 未登录 / 接管开关关闭 / 适配未接入：原样交回源配置中心链路
    if (!_resolver.shouldTakeover(link)) {
      LogBus.instance.log(LogLevel.info, 'play',
          '内置网盘未接管 · ${link.provider.name} · 未登录或接管开关关闭 → 源配置中心');
      return null;
    }
    final adapter = _resolver.adapterOf(link.provider.key);
    if (adapter == null) return null;
    final key = '${link.provider.key}|${link.url}|${link.pwd}';
    try {
      final files = await _directory(key, link, adapter);
      if (files.isEmpty) return null;
      final file = _pickFile(
        files,
        episodeIndex: episodeIndex,
        episodeName: episodeName,
      );
      final video = await adapter.direct(link, file);
      if (video == null || video.url.isEmpty) return null;
      return PanPlayHit(
        url: video.url,
        headers: video.headers,
        providerName: link.provider.name,
        episodeCount: files.length,
      );
    } catch (e) {
      // 缓存的目录可能对应已失效的分享会话：清掉后回退，下次重新 list
      _dirs.remove(key);
      LogBus.instance.log(LogLevel.warn, 'play',
          '内置网盘优先解析失败，回退源链路 · ${link.provider.name} · $e');
      return null;
    }
  }

  Future<List<PanFile>> _directory(
    String key,
    PanShareLink link,
    PanAdapter adapter,
  ) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final cached = _dirs[key];
    if (cached != null && now - cached.at < directoryTtl.inMilliseconds) {
      return cached.files;
    }
    final files = capEpisodes(pickEpisodeFiles(await adapter.list(link))).files;
    _dirs[key] = _DirCache(files, now);
    return files;
  }

  /// 选集对齐：目录只有一项直接取；否则优先按源选集名的集号找同名集，
  /// 找不到再按选集下标（clamp 防越界）。目录与源集数不等也不会崩。
  static PanFile _pickFile(
    List<PanFile> files, {
    required int episodeIndex,
    required String episodeName,
  }) {
    if (files.length == 1) return files.first;
    final wanted = panEpisodeNo(episodeName);
    if (wanted != null) {
      for (final f in files) {
        if (panEpisodeNo(f.name) == wanted) return f;
      }
    }
    return files[episodeIndex.clamp(0, files.length - 1).toInt()];
  }
}
