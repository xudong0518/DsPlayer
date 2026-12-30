import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/services.dart'
    show MethodChannel, MissingPluginException, PlatformException;

import 'package:ds_player/models/t4/t4.dart';
import 'package:ds_player/services/jar_plugin/jar_store.dart';
import 'package:ds_player/services/plugin_center.dart' show PluginCenter;
import 'package:ds_player/utils/extension/num_ext.dart' show toIntOrNull;
import 'package:ds_player/utils/json_utils.dart';
import 'package:ds_player/utils/storage_pref.dart';
import 'package:ds_player/utils/text_sanitize.dart';

/// JAR 爬虫源客户端（市场条目 `jar`，TVBox 生态 csp 源）。
///
/// 与 T4Client/PySpiderClient/QjsSpiderClient 六方法同构：首页/分类/详情/
/// 搜索/播放/动作。执行链（对齐 v1.4.3 主进程直连）：Dart → MethodChannel
/// `com.dsplayer/jar_spider` → JarSpiderHost（主进程后台线程池）→
/// `JarSpiderBridge`（DexClassLoader 加载，反射用户 jar 的
/// `com.github.catvod.spider.<类名>`）。无 AIDL/独立进程/帧协议/兼容补丁。
///
/// 方法名映射（对齐插件 dispatch）：home → homeContent(bool)、homeVideo →
/// homeVideoContent、category → categoryContent(tid,pg,bool,ext)、detail →
/// detailContent(List)、search → searchContent(kw,bool,pg)、play →
/// playerContent(url,flag,List)、action → action(String)。
class JarSpiderClient {
  JarSpiderClient(this.site, {this._androidOverride});
  final T4Site site;

  /// 单测注入的平台判定覆盖（桌面测试无法构造 Android 环境）
  final bool? _androidOverride;

  static const MethodChannel _channel = MethodChannel('com.dsplayer/jar_spider');

  /// 单次调用上限：用户 jar 内部网络由其 okhttp 超时兜底，这里只防「桥挂死」
  static const _callTimeout = Duration(seconds: 60);

  /// 首次启动壳资源准备窗口：识别可重试的「初始化中/资源待就绪」结果后
  /// 有限次、带延迟重试，不无限轮询；耗尽后抛可识别异常（文案含「未就绪」，
  /// 由基座冷启动自愈退避继续自动重试），错误卡显示「引擎资源准备中」。
  static const _notReadyMaxAttempts = 4;
  static const _notReadyDelay = Duration(milliseconds: 800);

  /// 原生状态机返回的可重试码：业务 jar 未落盘 / 壳资源未就绪 / 初始化失败。
  /// 三者都不把失败结果当正常数据渲染，也不落永久加载失败。
  static const _retryableCodes = <String>{
    'JAR_NOT_READY',
    'RESOURCE_PENDING',
    'INIT_FAILED',
  };

  String? _jarPath;
  bool _prepared = false;

  /// 插件桥是否已 load（主进程直连，首个请求前显式初始化插件目录）
  bool _bridgeLoaded = false;

  /// 引擎不可用原因（桌面恒不可用；未装插件时原生侧返回明确文案）
  bool get supported => _androidOverride ?? Platform.isAndroid;

  /// 首页：home(filter) + homeVod，list 为空时用 homeVod 补（与 QJS 同构）。
  /// 结果进程内缓存 TTL 5 分钟（[JarHomeCache]，对齐 HomeSiteFeed/py
  /// home 缓存）：jar home 源端串行两段网络约 4-6s，切走切回不再全量
  /// 重拉；显式刷新经 [JarHomeCache.invalidate] 失效（2026-12-30 日志审计）。
  Future<({List<T4Category> classes, Map<String, List<T4FilterGroup>> filters,
          List<T4Vod> list})>
      home() async {
    final cached = JarHomeCache.get(site);
    if (cached != null) return cached;
    final res = await _homeInner();
    JarHomeCache.put(site, res);
    return res;
  }

  Future<({List<T4Category> classes, Map<String, List<T4FilterGroup>> filters,
          List<T4Vod> list})>
      _homeInner() async {
    final homeJson = await _invokeMap('home', const ['1']);
    final classes = (homeJson?['class'] as List? ?? [])
        .map((e) => T4Category.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
    final filters = <String, List<T4FilterGroup>>{};
    final rawFilters = homeJson?['filters'];
    if (rawFilters is Map) {
      rawFilters.forEach((tid, groups) {
        if (groups is List) {
          filters[tid.toString()] = groups
              .map((g) =>
                  T4FilterGroup.fromJson(Map<String, dynamic>.from(g as Map)))
              .toList();
        }
      });
    }
    var list = _parseVodList(homeJson?['list']);
    if (list.isEmpty) {
      final vodJson = await _invokeMap('homeVideo', const []);
      list = _parseVodList(vodJson?['list']);
    }
    return (classes: classes, filters: filters, list: list);
  }

  Future<T4Page> category({
    required String tid,
    int pg = 1,
    Map<String, String> ext = const {},
  }) async {
    // 插件 parseExt 吃 JSON 对象串（键值均为字符串），空表传空串即可
    final extJson = ext.isEmpty ? '' : JsonUtils.encode(ext);
    final json = await _invokeMap(
      'category',
      [tid, '$pg', 'true', extJson],
    );
    final list = _parseVodList(json?['list']);
    return T4Page(list: list, page: pg, hasNext: _resolveHasNext(json, list, pg));
  }

  Future<T4Vod?> detail(String vodId) async {
    final json = await _invokeMap('detail', [vodId]);
    final rawList = json?['list'];
    if (rawList is List) {
      for (final raw in rawList) {
        if (raw is Map && (raw['vod_id'] == null || raw['vod_id'] == '')) {
          raw['vod_id'] = vodId;
        }
      }
    }
    final list = _parseVodList(rawList);
    for (final vod in list) {
      if (vod.vodId == vodId) return vod;
    }
    return list.isEmpty ? null : list.first;
  }

  Future<T4Page> search(String keyword, {int pg = 1}) async {
    // 桥 dispatch('search') 固定 quick=false（Boolean.valueOf(0)），页码取
    // args[1] 组成 searchContent(keyword, false, pg)；此前多传的 'false' 会被
    // 当成页码字符串，翻页必错。
    final json = await _invokeMap('search', [keyword, '$pg']);
    final list = _parseVodList(json?['list']);
    return T4Page(list: list, page: pg, hasNext: _resolveHasNext(json, list, pg));
  }

  /// 播放：playerContent 原始 JSON 直接进 PlayResolver（TVBox 形态：
  /// parse/playUrl/url/header 字段，与 py/qjs 一致）。
  ///
  /// 参数顺序必须按插件桥 dispatch('play') 的约定：args[0]=flag（线路名，
  /// 用于 `playerContent` 里 `config.has(flag)` 取该线路配置），args[1]=id
  /// （集播放串）。桥内部固定以 `emptyList()` 补第三参数。1.3.29 之前传的是
  /// [playUrl, flag]，flag 收到集地址 → 配置查不到 → 默认分支把线路名当播放
  /// 地址返回，表现为「未获取到有效播放地址」。
  Future<Map<String, dynamic>?> playRaw({
    required String playUrl,
    String flag = '',
  }) =>
      _invokeMap('play', [flag, playUrl]);

  /// 源内动作（cid 型 action 指令，响应可能是 JSON 或纯文本）。
  ///
  /// 宿主 → jar 只有 `call(method='action', args)` 这一条正向通道；
  /// `IJarSpiderBridge` 六方法里没有任何反向 UI 接口。返回值只按内容解析：
  /// 解不出 JSON 回退原文（普通字符串不能被 JsonUtils.parse 的 null 吞掉），
  /// 不额外重试、不把 null 当成功。
  Future<dynamic> action(String action) async {
    final data = await _call('action', [action]);
    if (data == null || data.isEmpty) return null;
    final parsed = JsonUtils.parse(data);
    // 原文回退同样消毒：jar 文本可能带孤立代理（存量/截断 emoji）
    return parsed ?? sanitizeLoneSurrogates(data);
  }

  /// 本地网关 /proxy 转发：插件 `Proxy.proxy(params)` 五元组
  /// [status, contentType, content, headers?, toBytes?]
  Future<List?> proxyLocal(Map<String, String> params) async {
    await _ensure();
    final data = await _callRaw(
      'proxy',
      {'params': params},
    );
    if (data is! String || data.isEmpty) return null;
    final parsed = JsonUtils.parseMap(data);
    if (parsed == null) return null;
    return [
      parsed['status'] ?? 200,
      parsed['contentType'] ?? 'application/octet-stream',
      parsed['content'] ?? '',
      parsed['headers'] ?? const <String, String>{},
      parsed['toBytes'],
    ];
  }

  // ============ 内部 ============

  /// 首次调用前置：解析/spider 下载 jar + createSpider（幂等；失败不置
  /// prepared，下次调用重试）。
  ///
  /// 对齐 v1.4.3 调用链：插件桥 `JarSpiderBridge.createSpider` 在
  /// `loaders.get(jarPath) == null` 时会自行 `loadJar(jarPath)`，且 `loadJar`
  /// 以 `loaders` 判空幂等；Dart 侧不再额外显式分派一次 `loadJar`，
  /// 避免点播刷新时的重复初始化。
  Future<void> _ensure() async {
    if (!supported) {
      throw const JarSpiderException('JAR 爬虫引擎仅 Android 支持');
    }
    // 插件中心开关（关掉后 csp_ 源调用直接拒绝，源条目与已下载 jar 保留）
    if (!Pref.jarPluginEnabled) {
      throw const JarSpiderException('JAR 爬虫引擎已停用，csp_ 源调用将被拒绝');
    }
    if (_prepared) return;
    final jarPath = await JarStore.ensureJarPath(site);
    _jarPath = jarPath;
    await _callRaw('createSpider', {
      'jarPath': jarPath,
      'siteKey': site.key,
      'api': site.api,
      'ext': site.ext,
    });
    _prepared = true;
  }

  Future<Map<String, dynamic>?> _invokeMap(
    String method,
    List<String> args,
  ) async {
    final data = await _call(method, args);
    if (data == null || data.isEmpty) return null;
    return JsonUtils.parseMap(data);
  }

  /// 执行一次用户 jar 方法，返回 data 原文（String?）。
  /// 请求 key 与 v1.4.3 handle('call') 读取的字段一致：method / args / siteKey
  /// （jarPath 由 _callRaw 统一带上），不携带任何诊断字段。
  Future<String?> _call(String method, List<String> args) async {
    await _ensure();
    final data = await _callRaw('call', {
      'method': method,
      // args 入 MethodChannel 前消毒：tid/vodId/keyword/flag 可能来自
      // Hive 存量（消毒上线前写入），codec utf8 编码孤立代理直接抛
      // UTF-16 错且 home/category 前后反复刷（2026-12-29 真机残留）
      'args': [for (final a in args) sanitizeLoneSurrogates(a)],
      'siteKey': sanitizeLoneSurrogates(site.key),
    });
    return data?.toString();
  }

  /// 显式 load 插件桥（对齐 v1.4.3：主进程 DexClassLoader 直连插件目录）
  Future<void> _ensureBridge() async {
    if (_bridgeLoaded) return;
    // 插件目录取不到（桌面/测试环境）时传空串，原生侧按默认插件目录兜底
    var dir = '';
    try {
      final pluginDir =
          await PluginCenter.filesPluginDir(plugin: JarStore.pluginDirName);
      dir = pluginDir.path;
    } catch (_) {}
    await _invokeNative('load', {'dir': dir, 'apk': false});
    _bridgeLoaded = true;
  }

  /// 原生通道调用 + 统一异常映射（超时 / 平台异常）
  Future<Object?> _invokeNative(String method, Map<String, Object?> args) async {
    try {
      return await _channel
          .invokeMethod<Object>(method, args)
          .timeout(_callTimeout);
    } on PlatformException catch (e) {
      throw _friendly(e);
    } on TimeoutException {
      // Dart 侧兜底超时：重置准备态，下次重试重新准备
      _prepared = false;
      throw const JarSpiderException(
        'JAR 引擎调用超时（插件无响应）',
        code: 'JAR_ENGINE_TIMEOUT',
      );
    } on MissingPluginException {
      throw const JarSpiderException(
        'JAR 爬虫引擎通道不可用（请安装/更新本体）',
        code: 'MISSING_CHANNEL',
      );
    }
  }

  /// 原生调用 + 统一错误处理；返回响应 data（createSpider 恒 null）。
  /// jarPath 由 [_ensure] 一次解析并缓存（对齐 v1.4.3 桥 `jarPath#siteKey`
  /// 幂等缓存），此处不再每次重跑 spider 地址解析/缓存查询。
  ///
  /// 壳资源（files/aowu/woshinidie.jar）由官方链路 createSpider → loadJar →
  /// Init.init 首次触发下载，宿主**不**在通道前置拦截；仅当桥返回真实初始化
  /// 失败（null Spider / 资源缺失）时由原生侧转成 INIT_FAILED，此处做有限次
  /// 带延迟重试，让宿主消费一次 destroyJar+loadJar 重初始化边沿。
  /// 不把「未就绪」当成功数据渲染，也不无限轮询；耗尽后抛带 code 的
  /// [JarSpiderException]，文案「引擎资源准备中（未就绪）」让上层错误卡与
  /// 冷启动自愈（3s/6s/12s）保持加载态，资源就绪后自动重新加载首页。
  Future<dynamic> _callRaw(String method, Map<String, Object?> extra) async {
    await _ensureBridge();
    final jarPath = _jarPath;
    if (jarPath == null || jarPath.isEmpty) {
      throw const JarSpiderException('JAR 引擎尚未准备就绪（缺少 jarPath）');
    }
    final args = <String, Object?>{'jarPath': jarPath, ...extra};
    var notReadyAttempts = 0;
    while (true) {
      final resp = await _invokeNative(method, args);
      if (resp == null) return null;
      final decoded = _decodeResponse(resp);
      if (decoded is! Map) return null;
      final map = decoded.cast<Object?, Object?>();
      if (map['ok'] != true) {
        final err = map['error']?.toString() ?? '未知错误';
        final kind = map['errorKind']?.toString() ?? '';
        final code = map['code']?.toString() ?? kind;
        if (code == 'JAR_NOT_READY' || _retryableCodes.contains(code)) {
          if (notReadyAttempts < _notReadyMaxAttempts) {
            notReadyAttempts++;
            await Future<void>.delayed(_notReadyDelay);
            continue;
          }
          if (code == 'JAR_NOT_READY') {
            throw const JarSpiderException(
              '引擎加载中（jar 未就绪），请稍后重试',
              code: 'JAR_NOT_READY',
            );
          }
          // 资源待就绪 / 初始化失败：显示「引擎资源准备中」并保留可重试码，
          // 文案含「未就绪」以触发基座 3s/6s/12s 冷启动自愈。
          throw JarSpiderException(
            '引擎资源准备中（未就绪），请稍后重试',
            code: code,
          );
        }
        final msg = kind == 'BRIDGE_NOT_LOADED'
            ? 'JAR 爬虫引擎插件未就绪（$err），请在插件中心 → 市场重装 jar 插件'
            : kind.isEmpty
                ? err
                : '$err（$kind）';
        throw JarSpiderException(msg, code: kind.isEmpty ? null : kind);
      }
      return map['data'];
    }
  }

  /// 宿主回传可能是 JSON 字符串（主进程桥协议）或 Map，统一解码。
  /// 两形态都过消毒：此前直连 jsonDecode 且 Map 形态原样返回，是
  /// UTF-16 残留旁路（2026-12-29 真机 home 前后仍刷）。
  static Object? _decodeResponse(Object resp) {
    if (resp is! String) return sanitizeDecoded(resp);
    if (resp.isEmpty) return null;
    try {
      final v = JsonUtils.parse(resp);
      if (v == null) throw const FormatException('空响应');
      return v;
    } catch (e) {
      throw JarSpiderException(
        'JAR 引擎返回解析失败：$e',
        code: 'JAR_BAD_RESPONSE',
      );
    }
  }

  static JarSpiderException _friendly(PlatformException e) =>
      switch (e.code) {
        'JAR_BRIDGE_ERR' => JarSpiderException(
            'JAR 爬虫引擎插件加载失败：${e.message ?? e.code}',
            code: e.code,
          ),
        _ => JarSpiderException(
            'JAR 引擎调用失败：${e.message ?? e.code}',
            code: e.code,
          ),
      };

  List<T4Vod> _parseVodList(dynamic raw) {
    if (raw is! List) return [];
    return raw
        .map((e) => T4Vod.fromJson(Map<String, dynamic>.from(e as Map)))
        .where((v) => v.isValid)
        .toList();
  }

  bool _resolveHasNext(Map<String, dynamic>? json, List<T4Vod> list, int pg) {
    if (json == null) return false;
    final pagecount =
        toIntOrNull(json['pagecount']) ?? toIntOrNull(json['totalPages']);
    if (pagecount != null) return pg < pagecount;
    if (list.isEmpty) return false;
    final limit = toIntOrNull(json['limit']) ?? toIntOrNull(json['pagesize']);
    final total = toIntOrNull(json['total']);
    if (limit != null && limit > 0 && total != null) return pg * limit < total;
    return true;
  }
}

/// jar home 结果缓存（进程内，TTL 5 分钟）。
///
/// 键 = 源 key+api+ext+spider：同 key 源改配置（换 jar 包/改 ext）自然
/// 不命中旧结果。只缓存非空结果——空结果是冷启动未就绪信号，缓存它
/// 会让自愈重试恒命中空、空态固化。命中返回可增长拷贝（调用方把
/// classes/list 直接赋进 RxList 并 clear/add，原样返回会污染缓存）。
abstract final class JarHomeCache {
  static const ttl = Duration(minutes: 5);
  static const _maxEntries = 16;

  static final Map<
      String,
      ({
        List<T4Category> classes,
        Map<String, List<T4FilterGroup>> filters,
        List<T4Vod> list,
        DateTime at,
      })> _store = {};

  static String keyOf(T4Site site) =>
      '${site.key}\x1f${site.api}\x1f${site.ext}\x1f${site.spider}';

  /// 命中返回拷贝，未命中/过期返回 null。[now] 供单测注入时钟。
  static ({List<T4Category> classes, Map<String, List<T4FilterGroup>> filters, List<T4Vod> list})?
      get(T4Site site, {DateTime? now}) {
    final k = keyOf(site);
    final e = _store[k];
    if (e == null) return null;
    if ((now ?? DateTime.now()).difference(e.at) >= ttl) {
      _store.remove(k);
      return null;
    }
    return (
      classes: List<T4Category>.of(e.classes),
      filters: {
        for (final en in e.filters.entries)
          en.key: List<T4FilterGroup>.of(en.value),
      },
      list: List<T4Vod>.of(e.list),
    );
  }

  static void put(
    T4Site site,
    ({List<T4Category> classes, Map<String, List<T4FilterGroup>> filters, List<T4Vod> list}) res, {
    DateTime? now,
  }) {
    if (res.classes.isEmpty && res.list.isEmpty) return; // 空不缓存（见类注释）
    final k = keyOf(site);
    _store.remove(k);
    _store[k] = (
      classes: List<T4Category>.of(res.classes),
      filters: {
        for (final en in res.filters.entries)
          en.key: List<T4FilterGroup>.of(en.value),
      },
      list: List<T4Vod>.of(res.list),
      at: now ?? DateTime.now(),
    );
    while (_store.length > _maxEntries) {
      _store.remove(_store.keys.first);
    }
  }

  /// 显式刷新失效：清该源全部键（配置变更后的旧键一并清）
  static void invalidate(String siteKey) {
    _store.removeWhere((k, _) => k.startsWith('$siteKey\x1f'));
  }

  /// 单测清理
  static void clearForTest() => _store.clear();
}
