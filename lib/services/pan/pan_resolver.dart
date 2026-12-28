import 'package:ds_player/services/pan/pan_driver_adapter.dart';
import 'package:ds_player/services/pan/pan_provider.dart';
import 'package:ds_player/services/pan/pan_share.dart';
import 'package:ds_player/services/pan/pan_store.dart';

/// 一次接管解析出的视频（直链 + 防盗链头）
class PanResolvedVideo {
  const PanResolvedVideo({
    required this.name,
    required this.url,
    this.headers = const {},
  });

  final String name;
  final String url;
  final Map<String, String> headers;
}

/// 整部分享的解析产物（[episodes] 已按集号排序，可直接进详情页选集）
class PanResolveResult {
  const PanResolveResult({
    required this.title,
    required this.episodes,
    this.truncated = false,
  });

  final String title;
  final List<PanResolvedVideo> episodes;

  /// 超过选集上限被截断（提示用户目录过大）
  final bool truncated;
}

/// 单家网盘的取流适配（骨架期无实现；接入时 register 即生效）
abstract class PanAdapter {
  String get providerKey;

  /// 校验凭据是否仍有效（进页自动验证 / 失效标红）
  Future<bool> verify(PanAccount account);

  /// 列出分享根目录（根为文件夹时自动下钻一层）
  Future<List<PanFile>> list(PanShareLink link);

  /// 单个文件取直链
  Future<PanResolvedVideo?> direct(PanShareLink link, PanFile file);
}

/// 内置网盘解析门面：推送/网页规则拿到的分享链接先过这里判定是否接管；
/// 未接入适配或未登录的家一律返回 null（调用方按原链路交给接口解析）。
class PanResolver {
  PanResolver._();

  static final PanResolver instance = PanResolver._();

  final Map<String, PanAdapter> _adapters = {};
  bool _defaultsInjected = false;

  /// 懒注入 pan-driver 适配器（支持分享解析的家；测试可先行 register 覆盖）
  void _ensureDefaults() {
    if (_defaultsInjected) return;
    _defaultsInjected = true;
    for (final p in panProviders) {
      if (!p.adapterReady) continue;
      _adapters.putIfAbsent(p.key, () => PanDriverAdapter(p.key));
    }
  }

  void register(PanAdapter adapter) {
    _adapters[adapter.providerKey] = adapter;
  }

  PanAdapter? adapterOf(String providerKey) {
    _ensureDefaults();
    return _adapters[providerKey];
  }

  /// 文本里是不是一条可接管的网盘分享（不是 → 完全不影响原链路）
  PanShareLink? detect(String text) => parsePanShare(text);

  /// 该分享是否由内置网盘接管：适配已接入 + 该家已登录 + 开关开启。
  /// 未登录的家**从不接管**（对照版语义：原样交给接口）
  bool shouldTakeover(PanShareLink link) {
    _ensureDefaults();
    return link.provider.adapterReady &&
        _adapters.containsKey(link.provider.key) &&
        PanStore.instance.takeoverEnabled(link.provider.key);
  }

  /// 解析整部分享为选集；未登录/未接管返回 null
  Future<PanResolveResult?> resolveShare(PanShareLink link) async {
    _ensureDefaults();
    final adapter = _adapters[link.provider.key];
    if (adapter == null) return null;
    final account = PanStore.instance.accountOf(link.provider.key);
    if (account == null || !account.hasCredential) return null;
    final files = await adapter.list(link);
    final capped = capEpisodes(pickEpisodeFiles(files));
    if (capped.files.isEmpty) return null;
    final videos = <PanResolvedVideo>[];
    for (final f in capped.files) {
      final v = await adapter.direct(link, f);
      if (v != null) videos.add(v);
    }
    if (videos.isEmpty) return null;
    return PanResolveResult(
      title: shareTitleOf(link),
      episodes: videos,
      truncated: capped.truncated,
    );
  }
}

/// 分享标题兜底（各家适配可覆盖；骨架期取域名 + 分享 id 末段）
String shareTitleOf(PanShareLink link) {
  final segs = Uri.tryParse(link.url)
          ?.pathSegments
          .where((s) => s.trim().isNotEmpty)
          .toList() ??
      const <String>[];
  final tail = segs.isEmpty ? '' : segs.last;
  return tail.isEmpty ? link.provider.name : '${link.provider.name} · $tail';
}