import 'package:ds_player/utils/extension/num_ext.dart' show toIntOrNull;
import 'package:ds_player/utils/json_utils.dart';
import 'package:ds_player/utils/text_sanitize.dart';
import 'dart:convert' show base64Encode, utf8;

import 'package:ds_player/http/init.dart';
import 'package:ds_player/models/t4/t4.dart';
import 'package:ds_player/services/log/log_bus.dart';
import 'package:ds_player/services/log/log_level.dart';
import 'package:ds_player/services/log/log_settings.dart';
import 'package:ds_player/services/py_plugin/py_spider_client.dart';
import 'package:ds_player/services/drpy3/drpy3_spider_client.dart';
import 'package:ds_player/services/web/web_resolvers.dart' show WebVodRegistry;
import 'package:ds_player/services/qjs_plugin/qjs_spider_client.dart';
import 'package:ds_player/services/jar_plugin/jar_spider_client.dart';
import 'package:ds_player/services/vpm_plugin/vpm_spider_client.dart';
import 'package:ds_player/services/pan/pan_drive_client.dart'
    show PanDriveException;
import 'package:ds_player/services/pan/pan_site_client.dart';
import 'package:ds_player/services/proxy/source_proxy.dart';
import 'package:ds_player/services/t4/cms_client.dart';
import 'package:ds_player/utils/url_normalize.dart';

/// T4 (drpyS) 六大接口客户端。全部 GET，直接对 site.api 拼参。
/// 约定：
/// - 每个请求带 `extend=<site.ext>`（空则不带）
/// - ext 筛选参数 = Base64(JSON.stringify({key: v}))
/// - 分页 pagecount 缺失时以 no_data 哨兵或空 list 判定
///
/// py 源分发（docs/plugin/PY-PLUGIN-DESIGN.md §6.7）：site.isPy 时六方法转发
/// PySpiderClient（Binder/AIDL），对外接口与返回结构完全同构——调用点无感。
class T4Client {
  T4Site site;
  T4Client(this.site);

  PySpiderClient? _py;
  PySpiderClient get py => _py ??= PySpiderClient(site);

  QjsSpiderClient? _qjs;
  QjsSpiderClient get qjs => _qjs ??= QjsSpiderClient(site);

  Drpy3SpiderClient? _drpy3;
  Drpy3SpiderClient get drpy3 => _drpy3 ??= Drpy3SpiderClient(site);

  JarSpiderClient? _jar;
  JarSpiderClient get jar => _jar ??= JarSpiderClient(site);

  VpmSpiderClient? _vpm;
  VpmSpiderClient get vpm => _vpm ??= VpmSpiderClient(site);

  CmsClient? _cms;
  CmsClient get cms => _cms ??= CmsClient(site);

  /// 网盘源（pan:// 虚拟源）：目录浏览 + 直链播放，无 HTTP 协议层
  PanSiteClient? _pan;
  PanSiteClient get pan => _pan ??= PanSiteClient(site);

  /// 慢查询阈值：超过打 W 级（成功快=D / 失败=E / 慢=W；
  /// 成功流水降 D 级防日志被接口记录占满，2026-12-30 日志审计）
  static const _slowMs = 5000;

  /// 成功日志级别纯函数（单测直测）：慢 W、快 D；失败恒 E 不走此函数
  static LogLevel timedSuccessLevel(int ms) =>
      ms > _slowMs ? LogLevel.warn : LogLevel.debug;

  String get _srcLabel =>
      '${site.name}${site.isPy ? '[py]' : site.isQjs ? '[qjs]' : site.isDrpy3 ? '[drpy3]' : site.isJar ? '[jar]' : site.isVpm ? '[vpm]' : site.isCms ? '[cms${site.cmsType}]' : site.isPan ? '[pan]' : ''}';

  /// 接口计时+日志包装（成功快 D / 失败 E / >5s W；traceId 由 LogBus 快照
  /// 自动关联当前操作链）。所有源类型（http/py Binder/qjs 引擎）的耗时
  /// 都在本层收口——T4Client 是唯一分发入口。
  /// 最近一次响应体原文（_get 记录 → _timed 成功日志 detail 消费；
  /// 同一 client 实例的调用串行，实例字段无竞态）
  String? _lastBody;

  Future<T> _timed<T>(
    String api,
    Future<T> Function() fn, {
    String Function(T data)? extraOf,
  }) async {
    final sw = Stopwatch()..start();
    try {
      final data = await fn();
      sw.stop();
      final ms = sw.elapsedMilliseconds;
      final extra = extraOf?.call(data) ?? '';
      final body = _lastBody;
      _lastBody = null;
      LogBus.instance.log(
        timedSuccessLevel(ms),
        't4',
        '$_srcLabel · $api ${ms}ms${extra.isEmpty ? '' : ' · $extra'}',
        detail: (body == null || body.isEmpty)
            ? null
            : '响应体：$body',
      );
      return data;
    } catch (e) {
      sw.stop();
      // 网盘服务连不上属预期故障（本机服务未起等），降 W 不刷 E
      final level = e is PanDriveException && e.unreachable
          ? LogLevel.warn
          : LogLevel.error;
      LogBus.instance.log(level, 't4',
          '$_srcLabel · $api 失败 ${sw.elapsedMilliseconds}ms · $e');
      rethrow;
    }
  }

  static String encodeExt(Map<String, String> filters) {
    if (filters.isEmpty) return '';
    return base64Encode(utf8.encode(JsonUtils.encode(filters)));
  }

  Uri _uri(Map<String, String> params) {
    // 相对 api 运行时兜底（2026-09-19 todo4#15）：配置侧 _parseConfigInto
    // 已归一，此处防手改库/老数据漏网
    final base = Uri.parse(normalizeRelativeUrl(site.api, [site.fromProfile ?? '']));
    // 保留 site.api 自带 query（如 pwd=），再叠加业务参数与 extend
    // 参数消毒：tid/keyword/vodId 可能来自 Hive 存量，Uri 编码
    // 孤立代理抛 UTF-16（home/category 前后刷屏残留）
    final p = <String, String>{
      for (final e in {...base.queryParameters, ...params}.entries)
        sanitizeLoneSurrogates(e.key): sanitizeLoneSurrogates(e.value),
    };
    if (site.ext.isNotEmpty) {
      p['extend'] = sanitizeLoneSurrogates(site.ext);
    }
    return base.replace(queryParameters: p);
  }

  Future<Map<String, dynamic>?> _get(
    Map<String, String> params,
  ) =>
      _getUri(_uri(params));

  /// cr 跳转等场景：URL 不基于 site.api（绝对地址或相对源 host 的路径），
  /// 响应解析与留档口径同 [_get]
  Future<Map<String, dynamic>?> _getUri(Uri uri) async {
    final res = await T4Request.get(
      uri.toString(),
      // 源代理白名单：命中的 HTTP 协议源走本机正向代理（未命中 null = 原逻辑）
      proxy: SourceProxyStore.instance.proxyForSite(site.key),
    );
    if (res == null) {
      _lastBody = null;
      return null;
    }
    // 响应体留档（_timed 成功日志 detail 消费；完整 JSON，UI 侧超长
    // 只做显示截断，复制/导出仍全文——2026-09-14 T4 日志完善）
    if (res is String) {
      _lastBody = res;
      try {
        return JsonUtils.parseMap(res);
      } catch (_) {
        return null;
      }
    }
    // dio 自动解码 Map 旁路 JsonUtils.parse：孤立代理递归消毒后再用
    final cleaned = res is Map ? sanitizeDecoded(res) : res;
    final map = cleaned is Map<String, dynamic>
        ? cleaned
        : cleaned is Map
            ? Map<String, dynamic>.from(cleaned)
            : null;
    if (map == null) {
      _lastBody = res.toString();
      return null;
    }
    // Map 分支留档（PERF B0-3）：全量 re-encode 主 isolate 每请求 20-60ms，
    // 仅悬浮日志开启时才保留（关闭 = 零拷贝跳过，响应体 detail 缺省）
    if (LogSettings.enabled.value) {
      try {
        _lastBody = JsonUtils.encode(map);
      } catch (_) {
        _lastBody = map.toString();
      }
    } else {
      _lastBody = null;
    }
    return map;
  }

  /// 首页：class + filters + 推荐 list
  Future<({List<T4Category> classes, Map<String, List<T4FilterGroup>> filters,
          List<T4Vod> list})?>
      home() {
    return _timed('home', _homeInner,
        extraOf: (r) => '分类${r?.classes.length ?? 0} · 推荐${r?.list.length ?? 0}条');
  }

  Future<({List<T4Category> classes, Map<String, List<T4FilterGroup>> filters,
          List<T4Vod> list})?>
      _homeInner() async {
    if (site.isPy) return py.home();
    if (site.isQjs) return qjs.home();
    if (site.isDrpy3) return drpy3.home();
    if (site.isJar) return jar.home();
    if (site.isVpm) return vpm.home();
    if (site.isCms) return cms.home();
    // Web 源无协议层（UI 即源，docs/web/WEB-SOURCE-DESIGN.md）：内容区
    // 整体让位 WebPane，协议方法短路空页防误调（切源竞态窗口的 home 拉取）。
    // **空表必须可增长**：返回的 classes/list 会被直接赋进 RxList
    //（RxList.value 持有传入列表本身），`const []` 作 backing 后任何
    // clear/add 抛 "Cannot change the length of an unmodifiable list"——
    // 换源即崩（HomeController._onHomeSiteChanged → classes.clear()，
    // 2026-10-15 真机实锤）
    if (site.isWeb) {
      return (
        classes: <T4Category>[],
        filters: const <String, List<T4FilterGroup>>{},
        list: <T4Vod>[],
      );
    }
    if (site.isPan) return pan.home();
    final json = await _get({'filter': '1'});
    if (json == null) return null;
    final classes = (json['class'] as List? ?? [])
        .map((e) => T4Category.fromJson(Map<String, dynamic>.from(e)))
        .toList();
    final filters = <String, List<T4FilterGroup>>{};
    final rawFilters = json['filters'];
    if (rawFilters is Map) {
      rawFilters.forEach((tid, groups) {
        if (groups is List) {
          filters[tid.toString()] = groups
              .map((g) => T4FilterGroup.fromJson(Map<String, dynamic>.from(g)))
              .toList();
        }
      });
    }
    final list = _parseVodList(json['list']);
    return (classes: classes, filters: filters, list: list);
  }

  /// 分类（也用于推荐翻页：t 省略时部分源返回推荐）
  Future<T4Page> category({
    required String tid,
    int pg = 1,
    Map<String, String> ext = const {},
  }) {
    return _timed('category${tid.isEmpty ? '(推荐)' : ''}(pg:$pg)',
        () => _categoryInner(tid: tid, pg: pg, ext: ext),
        extraOf: (r) => '${r.list.length}条');
  }

  Future<T4Page> _categoryInner({
    required String tid,
    int pg = 1,
    Map<String, String> ext = const {},
  }) async {
    if (site.isPy) return py.category(tid: tid, pg: pg, ext: ext);
    if (site.isQjs) return qjs.category(tid: tid, pg: pg, ext: ext);
    if (site.isDrpy3) return drpy3.category(tid: tid, pg: pg, ext: ext);
    if (site.isJar) return jar.category(tid: tid, pg: pg, ext: ext);
    if (site.isVpm) return vpm.category(tid: tid, pg: pg, ext: ext);
    if (site.isCms) return cms.category(tid: tid, pg: pg, ext: ext);
    if (site.isWeb) return T4Page(list: <T4Vod>[], page: pg, hasNext: false);
    if (site.isPan) return pan.category(tid: tid, pg: pg);
    final params = <String, String>{
      // drpyS 约定：ac+有 t → 分类分支（api.js 只检查键存在）；tid 空串
      // = 推荐流，此时**不放 t 键**（发 t= 空值源端按分类处理会 500，
      // 贝乐虎[儿]实锤；无 t 才是标准的推荐列表语义）
      'ac': 'list',
      if (tid.isNotEmpty) 't': tid,
      'pg': '$pg',
    };
    final extEncoded = encodeExt(ext);
    if (extEncoded.isNotEmpty) params['ext'] = extEncoded;
    final json = await _get(params);
    final list = _parseVodList(json?['list']);
    final hasNext = _resolveHasNext(json, list, pg);
    return T4Page(list: list, page: pg, hasNext: hasNext);
  }

  /// cr 演员跳转列表（FongMi CLICKER 约定，lib/utils/clicker_text.dart）：
  /// id 为绝对 URL 或相对源 host 的路径（如 hongguo/actor_info.php?user_id=x），
  /// 直接 GET 拿 CMS list 口径数据；无视 pg 的源靠空页/重复页判底兜住
  Future<T4Page> customList(String id, {int pg = 1}) {
    return _timed('custom(pg:$pg)', () => _customListInner(id, pg: pg),
        extraOf: (r) => '${r.list.length}条');
  }

  Future<T4Page> _customListInner(String id, {int pg = 1}) async {
    var uri = Uri.parse(id.startsWith('http') ? id : '${_apiOrigin()}/$id');
    // 追加 pg，保留 id 自带 query（user_id 等）不丢
    uri = uri.replace(queryParameters: {...uri.queryParameters, 'pg': '$pg'});
    final json = await _getUri(uri);
    final list = _parseVodList(json?['list']);
    return T4Page(list: list, page: pg, hasNext: _resolveHasNext(json, list, pg));
  }

  /// 源 api 的 scheme://host:port（相对路径 id 的拼接基座）
  String _apiOrigin() {
    final base = Uri.parse(site.api);
    final port = base.port;
    return '${base.scheme}://${base.host}${port > 0 ? ':$port' : ''}';
  }

  /// 详情。部分源不回传 vod_id，用请求参数回填。
  Future<T4Vod?> detail(String vodId) {
    return _timed('detail', () => _detailInner(vodId),
        extraOf: (v) => v == null ? '无返回' : '【${_episodeCount(v)}集】');
  }

  /// 总集数：vod_play_url 按线路 $$$ 切分后各线路 # 分集求和
  static int _episodeCount(T4Vod v) {
    if (v.playUrl.isEmpty) return 0;
    var total = 0;
    for (final line in v.playUrl.split(r'$$$')) {
      total += line.split('#').where((e) => e.trim().isNotEmpty).length;
    }
    return total;
  }

  Future<T4Vod?> _detailInner(String vodId) async {
    return normalizeDetailId(vodId, await _detailByEngine(vodId));
  }

  /// detail 回显 vod_id 归一为入口 id：传参源（复合 vod_id「站点$id」，如
  /// drpyS 采集之王 2026-10-11 实锤：ids=https://caiji.dbzy5.com$150675 成功、
  /// 回显残缺纯数字 150675）——收藏/历史/书架/重拉若持久化回显 id，重进
  /// detail 必失败（「获取详情失败」）；入口 id 是源自己列表给的，天然可再
  /// detail。非传参源回显==入口，此归一零影响。
  static T4Vod? normalizeDetailId(String vodId, T4Vod? vod) {
    if (vod == null || vod.vodId == vodId) return vod;
    return vod.copyWith(vodId: vodId);
  }

  Future<T4Vod?> _detailByEngine(String vodId) async {
    if (site.isPy) return py.detail(vodId);
    if (site.isQjs) return qjs.detail(vodId);
    if (site.isDrpy3) return drpy3.detail(vodId);
    if (site.isJar) return jar.detail(vodId);
    if (site.isVpm) return vpm.detail(vodId);
    if (site.isCms) return cms.detail(vodId);
    // Web 源：详情 = ds.openVod 推入的静态数据（WebVodRegistry，无协议层）
    if (site.isWeb) return WebVodRegistry.lookup(site.key, vodId);
    if (site.isPan) return pan.detail(vodId);
    final json = await _get({'ac': 'detail', 'ids': vodId});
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

  /// 搜索
  Future<T4Page> search(String keyword, {int pg = 1}) {
    return _timed('search(pg:$pg)', () => _searchInner(keyword, pg: pg),
        extraOf: (r) => '${r.list.length}条');
  }

  Future<T4Page> _searchInner(String keyword, {int pg = 1}) async {
    if (site.isPy) return py.search(keyword, pg: pg);
    if (site.isQjs) return qjs.search(keyword, pg: pg);
    if (site.isDrpy3) return drpy3.search(keyword, pg: pg);
    if (site.isJar) return jar.search(keyword, pg: pg);
    if (site.isVpm) return vpm.search(keyword, pg: pg);
    if (site.isCms) return cms.search(keyword, pg: pg);
    if (site.isWeb) return T4Page(list: <T4Vod>[], page: pg, hasNext: false);
    if (site.isPan) return T4Page(list: <T4Vod>[], page: pg, hasNext: false);
    final json = await _get({'wd': keyword, 'pg': '$pg'});
    final list = _parseVodList(json?['list']);
    return T4Page(list: list, page: pg, hasNext: _resolveHasNext(json, list, pg));
  }

  /// 播放：状态机入口，见 PlayResolver。
  /// drpyS 约定：play 键存在即进播放分支，**不带 ac**（api.js 分发顺序
  /// play 优先，但兼容端对 ac=play 可能有自己的处理，按规范省略）。
  Future<Map<String, dynamic>?> playRaw({
    required String playUrl,
    String flag = '',
  }) {
    return _timed('play', () => _playRawInner(playUrl: playUrl, flag: flag),
        extraOf: (j) {
      if (j == null) return '无返回';
      return 'jx=${j['jx'] ?? '-'} parse=${j['parse'] ?? '-'}';
    });
  }

  Future<Map<String, dynamic>?> _playRawInner({
    required String playUrl,
    String flag = '',
  }) {
    if (site.isPy) return py.playRaw(playUrl: playUrl, flag: flag);
    if (site.isQjs) return qjs.playRaw(playUrl: playUrl, flag: flag);
    if (site.isDrpy3) return drpy3.playRaw(playUrl: playUrl, flag: flag);
    if (site.isJar) return jar.playRaw(playUrl: playUrl, flag: flag);
    if (site.isVpm) return vpm.playRaw(playUrl: playUrl, flag: flag);
    // Web 源：直链集（电视 HLS/FLV 等无 resolve 标记）无 play 协议——
    // null → PlayResolver 直链兜底；webresolve:// 哨兵在 resolver 前置拦截
    if (site.isWeb) return Future.value(null);
    if (site.isPan) return pan.playRaw(playUrl: playUrl, flag: flag);
    return _get({'play': playUrl, 'flag': flag});
  }

  /// 动作（vod_tag=action 的源内动作条目，配合 ac=action）。
  /// 响应可能是 JSON 对象（action UI/专项动作），也可能是**纯文本**
  /// （如「设置成功」toast）——返回 dynamic 保留文本，由
  /// dispatchActionResult 统一分发（docs/t4/ACTION-DESIGN.md §2.4）
  Future<dynamic> action({
    required String action,
    String value = '',
    bool includeEmptyValue = false,
  }) {
    return _timed('action:$action',
        () => _actionInner(
              action: action,
              value: value,
              includeEmptyValue: includeEmptyValue,
            ));
  }

  Future<dynamic> _actionInner({
    required String action,
    String value = '',
    bool includeEmptyValue = false,
  }) {
    if (site.isPy) return py.action(action: action, value: value);
    if (site.isQjs) return qjs.action(action);
    if (site.isDrpy3) return drpy3.action(action, value: value);
    // jar 源：桥 dispatch('action') 按 Spider.action(String) 单参反射调用，
    // 只发 [action]，不伪造第二参数、不改变跨包契约。顶层 spider 由
    // JarStore 解析为 jarPath。
    if (site.isJar) return jar.action(action);
    if (site.isVpm) return vpm.action(action);
    if (site.isPan) return Future<dynamic>.value(null);
    final params = <String, String>{'ac': 'action', 'action': action};
    // 拉配置形态（value 空）**不带 value 参数**：ACTION-INTEGRATION-GUIDE
    // §2.1 明确「ac=action&action=<动作名>（不带 value）拉取配置」。带
    // `value=` 空串会让部分源 JSON.parse('') 抛错直接返回空，配置中心的
    // 纯动作名菜单因此永远拉不出来（2026-12-25 实锤）。
    // includeEmptyValue 仅供 fetchActionConfig 的自愈轮探测「value 键存在」
    // 形态的源，不参与常规拉配置。
    if (value.isNotEmpty || includeEmptyValue) params['value'] = value;
    return T4Request.get(
      _uri(params).toString(),
      proxy: SourceProxyStore.instance.proxyForSite(site.key),
    );
  }

  /// 测活：detail ids=1 空跑
  Future<bool> ping() async {
    if (site.isPan) {
      // 网盘源测活 = 实连一次（列目录/系统信息），连接失败即判死
      try {
        await pan.client.test();
        return true;
      } catch (_) {
        return false;
      }
    }
    if (site.isQjs) {
      try {
        final r = await home();
        return r != null && (r.list.isNotEmpty || r.classes.isNotEmpty);
      } catch (_) {
        return false;
      }
    }
    if (site.isDrpy3) {
      // dr3 测活：home 非空即活（与 qjs 同口径；HTTP ac=detail 分支对
      // file:// api 源恒失败——此前 dr3 源测活永远红）
      try {
        final r = await home();
        return r != null && (r.list.isNotEmpty || r.classes.isNotEmpty);
      } catch (_) {
        return false;
      }
    }
    if (site.isJar || site.isVpm) {
      // jar/vpm 源测活与 dr3 同口径（api 是 csp_ 哨兵，无 HTTP 探活语义）
      try {
        final r = await home();
        return r != null && (r.list.isNotEmpty || r.classes.isNotEmpty);
      } catch (_) {
        return false;
      }
    }
    if (site.isWeb) {
      // web 源免探活（2026-10-14 用户需求）：无协议层，HTTP 探活无意义
      // ——api 非空即正常（乱填地址进不了 isWeb 分类，归一化前置）
      return site.api.trim().isNotEmpty;
    }
    if (site.isPy || site.isCms) {
      try {
        final json = await detail('1');
        return json != null;
      } catch (_) {
        return false;
      }
    }
    try {
      final json = await _get({'ac': 'detail', 'ids': '1'});
      return json != null;
    } catch (_) {
      return false;
    }
  }

  List<T4Vod> _parseVodList(dynamic raw) {
    if (raw is! List) return [];
    // vod_tag=action 条目（源内动作，如设置中心）保留渲染，
    // 不可播由详情页入口拦截（SOURCE-COMPAT #8）
    return raw.map(T4Vod.fromJson).where((v) => v.isValid).toList();
  }

  bool _resolveHasNext(Map<String, dynamic>? json, List<T4Vod> list, int pg) {
    if (json == null) return false;
    final pagecount =
        toIntOrNull(json['pagecount']) ?? toIntOrNull(json['totalPages']);
    if (pagecount != null) return pg < pagecount;
    // pagecount 缺失：无 more 哨兵或空 list 判定
    if (list.isEmpty) return false;
    final total = toIntOrNull(json['total']) ?? toIntOrNull(json['recordcount']);
    final limit = toIntOrNull(json['limit']) ?? toIntOrNull(json['pagesize']);
    if (total != null && limit != null && limit > 0) {
      return pg * limit < total;
    }
    // 无法判定时假定还有下一页，由空列表翻页终止兜底
    return true;
  }
}
