import 'package:ds_player/services/log/log_bus.dart';
import 'package:ds_player/services/log/log_level.dart';
import 'package:ds_player/services/pan/pan_resolver.dart';
import 'package:ds_player/services/pan/pan_share.dart';
import 'package:ds_player/services/pan/pan_store.dart';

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

/// 内置网盘没接管成的原因引导（2026-12-29 真机：识别到分享但壳子侧
/// 条件不满足时界面只有源的「请到配置中心登录」一句，用户无从下手）。
/// 播放链最终失败时由详情页取走：toast 明说原因 + 跳网盘管理。
/// 只在最终失败时露面，源配置中心能播时不打扰。
/// 例外（2026-12-29 主人拍板）：该家接管开关已关闭是用户主动选择，
/// 壳子完全静默——不弹引导 toast、不跳网盘管理，只留 jar 自己的
/// 提示（如「请到配置中心登录夸夸云盘」）；接管开但未登录/失效
/// 引导照旧。门控收口在 [PanPlayFirst._setGuidance] 一处。
class PanPlayGuidance {
  const PanPlayGuidance({
    required this.providerName,
    required this.message,
    required this.atMs,
  });

  final String providerName;

  /// 给用户看的一句话（已含下一步动作）
  final String message;
  final int atMs;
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

  PanPlayGuidance? _guidance;

  /// 取走最近一次「识别到分享但没接管成」的引导（30 秒内有效，取走即清）。
  /// 详情页在播放链最终失败时调用；成功播放不调用、自然过期。
  PanPlayGuidance? takeGuidance() {
    final g = _guidance;
    _guidance = null;
    if (g == null) return null;
    if (DateTime.now().millisecondsSinceEpoch - g.atMs > 30000) return null;
    return g;
  }

  /// 分享链接根本没到壳子手里（集地址是 jar 不透明 id、push_agent
  /// detail 也不返回分享线路）时的最终引导：内置夸克未登录先引导
  /// 登录内置网盘（下次源给明文分享即可接管）；已登录则明说本次
  /// 拿不到分享、只能走源配置中心，不再只剩源的一句 toast。
  /// 夸克接管开关关闭时经 [_setGuidance] 门控静默（主人 2026-12-29：
  /// 关时只留 jar 自己的提示，壳子别弹别跳）。
  void noteShareUnresolved() {
    final account = PanStore.instance.accountOf('quark');
    if (account == null || !account.hasCredential) {
      _setGuidance('quark', '夸克网盘',
          '源未返回网盘分享链接，内置夸克网盘也未登录，已为你打开网盘管理');
    } else if (account.invalid) {
      _setGuidance('quark', '夸克网盘',
          '源未返回网盘分享链接，内置夸克网盘登录已失效，已为你打开网盘管理');
    } else {
      _setGuidance('quark', '夸克网盘',
          '源未返回网盘分享链接，内置网盘无从接管，请到源配置中心登录夸克云盘');
    }
    LogBus.instance.log(LogLevel.warn, 'play',
        '内置网盘无从接管 · 分享链接未到壳子手里（集地址/push 返回均无分享）');
  }

  /// 引导唯一出口：该家接管开关关闭时完全静默（不留引导，详情页
  /// 取不到即不弹壳子 toast、不跳网盘管理），并清掉先前残留引导
  /// 防过期误跳；只记一行脱敏诊断日志。接管开（含未设置默认开）
  /// 保持原引导行为，未登录/失效照旧引导。
  void _setGuidance(
      String providerKey, String providerName, String message) {
    if (!PanStore.instance.rawTakeover(providerKey)) {
      _guidance = null;
      LogBus.instance.log(LogLevel.info, 'play',
          '内置网盘引导跳过 · $providerName 接管开关已关闭，壳子不弹引导不跳网盘管理');
      return;
    }
    _guidance = PanPlayGuidance(
      providerName: providerName,
      message: message,
      atMs: DateTime.now().millisecondsSinceEpoch,
    );
  }

  /// 推送内容脱敏形态（只记长度/类型/分隔符计数，不记内容本身）：
  /// 下次真机日志凭此判型——是编码串、裸 id 还是文本带链接。
  static String describeShape(String content) {
    final c = content.trim();
    if (c.isEmpty) return '空内容';
    final scheme = RegExp(r'^([A-Za-z][A-Za-z0-9+.-]*)://').firstMatch(c);
    final kind = scheme != null
        ? 'scheme=${scheme.group(1)}'
        : c.contains('%')
            ? '含%编码'
            : RegExp(r'^[A-Za-z0-9+/=_-]+$').hasMatch(c) && c.length >= 24
                ? 'base64样长串'
                : RegExp(r'^[A-Za-z0-9_@.-]+$').hasMatch(c)
                    ? '裸id样'
                    : '文本';
    final hints = <String>[
      if (c.contains('quark')) '含quark字样',
      if (c.contains('夸克')) '含夸克字样',
      if (c.contains('pan.')) '含pan.字样',
      if (c.contains(r'$')) '含\$分隔',
      if (c.contains('#')) '含#分隔',
      if (c.contains(' ')) '含空格',
    ];
    return '长${c.length} · $kind${hints.isEmpty ? '' : ' · ${hints.join('/')}'}';
  }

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
      final content = playUrl.startsWith('push://')
          ? playUrl.substring('push://'.length)
          : playUrl;
      // 非 http 候选（集地址 id/编码串/push 内容）未识别必留形态行；
      // http 直链是普通源常态，不刷日志。上一轮只记 push:// 形态，
      // 集地址本身未识别时日志全无，无法判型（2026-12-29 真机）。
      if (content.trim().isNotEmpty && !content.startsWith('http')) {
        LogBus.instance.log(LogLevel.info, 'play',
            '内置网盘跳过 · 未识别为网盘分享 → 源配置中心 · '
            '形态 ${describeShape(content)}');
      }
      return null;
    }
    // 未登录 / 接管开关关闭 / 适配未接入：原样交回源配置中心链路
    // 同时留一条引导——源那边也播不了时，详情页 toast 明说原因并
    // 跳网盘管理，不再只剩源的「请到配置中心登录」。接管开关关闭
    // 这一支经 _setGuidance 门控静默，不弹不跳（主人 2026-12-29）。
    if (!_resolver.shouldTakeover(link)) {
      final store = PanStore.instance;
      final account = store.accountOf(link.provider.key);
      final String reason;
      if (!link.provider.adapterReady) {
        reason = '内置${link.provider.name}暂不支持分享解析';
      } else if (account == null || !account.hasCredential) {
        reason = '内置${link.provider.name}未登录';
      } else if (account.invalid) {
        reason = '内置${link.provider.name}登录已失效';
      } else {
        reason = '内置${link.provider.name}接管开关已关闭';
      }
      _setGuidance(
          link.provider.key, link.provider.name, '$reason，已为你打开网盘管理');
      LogBus.instance.log(LogLevel.info, 'play',
          '内置网盘未接管 · ${link.provider.name} · $reason → 源配置中心');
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
      // 驱动未装/未启动/登录失效：留引导，源也失败时明说 + 跳网盘管理
      final msg = '$e';
      if (msg.contains('网盘驱动') || msg.contains('登录')) {
        _setGuidance(link.provider.key, link.provider.name,
            '内置${link.provider.name}取流失败：$msg，已为你打开网盘管理');
      }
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
