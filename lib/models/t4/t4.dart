/// T4 (drpyS) 数据模型，手写 fromJson，全部字段空安全。
library;

import 'package:ds_player/services/t4/danmaku_spec.dart';
import 'package:ds_player/utils/json_utils.dart';
import 'package:ds_player/utils/text_sanitize.dart';

/// 源返回字符串统一消毒（孤立代理 → U+FFFD）：dio 自动解码 Map、
/// jar/py/qjs 桥、存量 Hive 读回等旁路不经 JsonUtils.parse，模型层
/// 是所有引擎的共同收口，字段进 UI/编码/日志前在此洗净。
String _clean(dynamic v) =>
    v == null ? '' : sanitizeLoneSurrogates(v.toString());

/// 源声明静态动作（site 配置 more.actions 数组，对齐 DrPlayer
/// GlobalActionDialog 数据源格式：{name, action}；action 为纯文本指令
/// 或动作配置 JSON 串——字符串先原样保存，解析交给 ActionConfig 层）
class SiteActionDecl {
  final String name;
  final String action;
  const SiteActionDecl({required this.name, required this.action});

  /// 容错解析：Map = {name, action}（action 若为内联对象先编码成串）；
  /// 其他类型 = 字符串形态（名与指令同值，同 DrPlayer 基础动作语义）
  factory SiteActionDecl.fromJson(dynamic raw) {
    if (raw is Map) {
      final a = raw['action'];
      return SiteActionDecl(
        name: _clean(raw['name']),
        action: (a is Map || a is List) ? JsonUtils.encode(a) : _clean(a),
      );
    }
    final s = _clean(raw);
    return SiteActionDecl(name: s, action: s);
  }

  Map<String, dynamic> toDbMap() => {'name': name, 'action': action};
}

class T4Site {
  String key;
  String name;
  String api;
  String ext;
  int searchable;
  int quickSearch;
  int filterable;

  /// 合并分类声明（mergeList: 1，顶层与 more.mergeList 双写法任一命中；
  /// 标杆源：贝乐虎[儿]。语义：列表条目 = 一条视频，详情页把整分类
  /// 并表成单线路「合并播放」选集，docs/t4/MERGE-LIST-DESIGN.md §二）
  bool mergeList;

  /// 源图标（config 里 icon/logo 双写法，logo 为 drpyS 惯用）
  String icon;

  /// 源内容类型（drpyS config 的 `类型` 字段：影视/小说/漫画/短剧/音乐/听书/
  /// 动漫/图片/搜索；部分源缺省空串——书架统一书柜判定用，源名标签兜底，
  /// docs/reader/BOOKSHELF-DESIGN.md §3.3）
  String category;

  /// 所属配置 profile id（手动添加为 null；切换 profile 时带值源整体替换）
  String? fromProfile;

  /// 源声明静态动作（more.actions，全局动作弹窗聚合用；无声明 = 空）
  List<SiteActionDecl> moreActions;

  /// 站点来源协议（docs/plugin/PY-PLUGIN-DESIGN.md §6.3）：
  /// 't4'=drpyS JS 源（HTTP 直连，默认）；'py-online'=在线 py 源（接口 type=3
  /// 条目，api 存原始脚本 URL，本体下载缓存后由插件执行）；'py-local'=sdcard
  /// 本地 py 源（api 为空，直接读 /sdcard/dsplayer/spider/hipy/，docs/ui/IMPORT-AUTO-ROUTE-DESIGN.md §二）；
  /// 'qjs-online'=在线 JS 爬虫源（type=3 api 含 .js，QuickJS 插件执行，
  /// docs/plugin/QJS-PLUGIN-DESIGN.md §6.1）；'qjs-local'=sdcard 本地 JS 源；
  /// 'cms0'=CMS XML 资源站 / 'cms1'=CMS JSON 资源站（接口 type=0/1 条目，
  /// MacCMS 采集协议直连，docs/t4/CMS-ADAPTER-DESIGN.md）；
  /// 'web'=Web 源（type=3 家族 html 分支，api 指向一个 HTML 页面——在线
  /// https?:// / 本地 file:// / web:// 任意网页；WebView 渲染 + ds 桥调用
  /// 壳子能力，docs/web/WEB-SOURCE-DESIGN.md，在线/本地由 api 形态运行时
  /// 区分不做二元组）。
  String sourceType;

  /// jar 爬虫引擎包地址（TVBox 接口配置**顶层** `spider` 下发；仅
  /// [isJar] 站点非空）。形态：http(s) 在线包（本体下载缓存到
  /// files/jar_cache/）或 file:// 本地包。执行链见 JarSpiderClient。
  String spider;

  T4Site({
    required this.key,
    required this.name,
    required this.api,
    this.ext = '',
    this.searchable = 1,
    this.quickSearch = 0,
    this.filterable = 1,
    this.mergeList = false,
    this.icon = '',
    this.category = '',
    this.fromProfile,
    this.sourceType = 't4',
    this.spider = '',
    this.moreActions = const [],
  });

  /// py 源（在线缓存/本地文件两类）——T4Client 据此把六方法转发给 PySpiderClient
  bool get isPy => sourceType == 'py-online' || sourceType == 'py-local';

  /// QJS 源（在线/本地）——T4Client 据此把六方法转发给 QjsSpiderClient
  bool get isQjs => sourceType == 'qjs-online' || sourceType == 'qjs-local';

  /// drpy3 源（在线/本地）——QJS 引擎（qjs_ultra，原 fjs 版 2026-09-27 换核）执行，
  /// T4Client 据此把六方法转发给 Drpy3SpiderClient
  bool get isDrpy3 => sourceType == 'drpy3-online' || sourceType == 'drpy3-local';

  /// CMS 资源站（接口 type=0/1 条目，docs/t4/CMS-ADAPTER-DESIGN.md）——
  /// T4Client 据此把 home/category/detail/search 转发给 CmsClient
  bool get isCms => sourceType == 'cms0' || sourceType == 'cms1';

  /// Web 源（type=3 家族 html 分支，docs/web/WEB-SOURCE-DESIGN.md）——
  /// 首页/点播内容区整体让位 WebPane（WebView），播放链经 webresolve:// 惰性
  /// 解析；无协议层六方法（detail 走 WebVodRegistry 静态数据）
  bool get isWeb => sourceType == 'web';

  /// jar 爬虫源（TVBox csp 源）：api 形如 `csp_类名`，[spider] 指向 jar 包；
  /// T4Client 据此把六方法转发给 JarSpiderClient（插件 dex 桥反射执行）
  bool get isJar => sourceType == 'jar';

  /// 网盘源（WebDAV / Alist / Emby 账号生成的虚拟源）：api 形如
  /// `pan://<账号 id>`，T4Client 据此把六方法转发给 PanSiteClient
  /// （目录逐层浏览 + 直链播放，services/pan/pan_site_client.dart）
  bool get isPan => sourceType == 'pan';

  /// VPM 模块站源：key 形如 `module:<moduleId>:<instanceId>`（模块
  /// registerSource 的 sourceKey 口径），api/ext 存 ModuleSource 的
  /// api/extension；T4Client 据此把六方法转发给 VpmSpiderClient
  /// （MethodChannel spiderCall → 模块 engine().create() 的 Spider）。
  /// 站源由 SiteController 从已启用模块运行时派生，不落 profile，
  /// 模块停用/卸载即撤销（仿 pan 虚拟源）。
  bool get isVpm => sourceType == 'vpm';

  /// VPM 站源的模块 id（key 解析；非 vpm 源返回空串）
  String get vpmModuleId {
    if (!isVpm) return '';
    final parts = key.split(':');
    return parts.length >= 3 ? parts.sublist(1, parts.length - 1).join(':') : '';
  }

  /// VPM 站源的实例 id（key 末段；非 vpm 源返回空串）
  String get vpmInstanceId {
    if (!isVpm) return '';
    final parts = key.split(':');
    return parts.length >= 3 ? parts.last : '';
  }

  /// 反解为 TVBox 配置 type 数字（源配置查看/导出口径，2026-10-11 换源
  /// 长按菜单）：cms0→0 / cms1→1 / type=3 家族（py/qjs/drpy3/web）→ 3 / t4→4
  int get tvboxType => switch (sourceType) {
        'cms0' => 0,
        'cms1' => 1,
        'py-online' ||
        'py-local' ||
        'qjs-online' ||
        'qjs-local' ||
        'drpy3-online' ||
        'drpy3-local' ||
        'jar' ||
        'vpm' ||
        'web' => 3,
        _ => 4,
      };

  /// CMS 子类型：0=XML（ac=videolist） / 1=JSON（ac=detail）；非 CMS 恒 -1
  int get cmsType => sourceType == 'cms0'
      ? 0
      : sourceType == 'cms1'
          ? 1
          : -1;

  /// 搜索/分类等请求是否走通用 HTTP api 地址。引擎类源（py/qjs/drpy3/cms/web）
  /// 由 T4Client 分发给各自通道执行、不消费 api 地址（py-local 的 api 恒空串，
  /// web 的 api 是 HTML 页面地址），
  /// 入口过滤（如聚合搜索「可搜索源」）不得拿 api 空否挡它们。
  bool get usesHttpApi =>
      !isPy && !isQjs && !isDrpy3 && !isCms && !isWeb && !isJar && !isPan && !isVpm;

  factory T4Site.fromJson(Map<String, dynamic> json) {
    final ext = json['ext'];
    return T4Site(
      key: _clean(json['key']),
      name: _clean(json['name']),
      api: _clean(json['api']),
      ext: ext is Map ? JsonUtils.encode(ext) : _clean(ext),
      searchable: _toInt(json['searchable'], 1),
      quickSearch: _toInt(json['quickSearch'], 0),
      filterable: _toInt(json['filterable'], 1),
      mergeList:
          _toInt(json['mergeList'], 0) != 0 || _moreMergeFlag(json['more']),
      icon: _clean(json['icon'] ?? json['logo']),
      category: _clean(json['类型']),
      fromProfile: json['fromProfile'] == null ? null : _clean(json['fromProfile']),
      sourceType: json['sourceType'] == null ? 't4' : _clean(json['sourceType']),
      spider: _clean(json['spider']),
      moreActions: _parseMoreActions(json['more']),
    );
  }

  /// more.mergeList 容错判定（与 more.actions 同来源双写法）
  static bool _moreMergeFlag(dynamic more) =>
      more is Map && _toInt(more['mergeList'], 0) != 0;

  /// more.actions 容错解析：more 非 Map / actions 非 List 一律空表
  static List<SiteActionDecl> _parseMoreActions(dynamic more) {
    final list = more is Map ? more['actions'] : null;
    if (list is! List) return const [];
    return [
      for (final e in list)
        if (e != null) SiteActionDecl.fromJson(e),
    ];
  }

  factory T4Site.fromDbMap(Map map) =>
      T4Site.fromJson(Map<String, dynamic>.from(map));

  Map<String, dynamic> toDbMap() => {
    'key': key,
    'name': name,
    'api': api,
    'ext': ext,
    'searchable': searchable,
    'quickSearch': quickSearch,
    'filterable': filterable,
    'mergeList': mergeList ? 1 : 0,
    'icon': icon,
    '类型': category,
    if (fromProfile != null) 'fromProfile': fromProfile,
    'sourceType': sourceType,
    if (spider.isNotEmpty) 'spider': spider,
    if (moreActions.isNotEmpty)
      'more': {
        'actions': [for (final a in moreActions) a.toDbMap()],
      },
  };

  /// 是否可搜索（searchable: 0=不可搜）
  bool get canSearch => searchable != 0;

  /// 是否有筛选（filterable: 0=无筛选）
  bool get hasFilter => filterable != 0;

  @override
  bool operator ==(Object other) => other is T4Site && other.key == key;

  @override
  int get hashCode => key.hashCode;

  static int _toInt(dynamic v, int def) {
    if (v is int) return v;
    if (v is num) return v.toInt();
    if (v is String) return int.tryParse(v) ?? def;
    return def;
  }
}

class T4Category {
  final String typeId;
  final String name;
  // 构造即消毒（同 T4Vod 口径）：直构造旁路（category tabs 等）
  // 不得把孤立代理带入 UI。原 const 构造改为普通构造，
  // 调用点 const 须同步去除（home/vod '推荐' 字面量）
  T4Category({required String typeId, required String name})
      : typeId = sanitizeLoneSurrogates(typeId),
        name = sanitizeLoneSurrogates(name);

  factory T4Category.fromJson(Map<String, dynamic> json) => T4Category(
    typeId: _clean(json['type_id']),
    name: _clean(json['type_name']),
  );
}

class T4FilterOption {
  final String value;
  final String label;
  T4FilterOption({required String value, required String label})
      : value = sanitizeLoneSurrogates(value),
        label = sanitizeLoneSurrogates(label);

  factory T4FilterOption.fromJson(dynamic v) {
    if (v is Map) {
      return T4FilterOption(
        value: _clean(v['v']),
        label: _clean(v['n']),
      );
    }
    return T4FilterOption(value: _clean(v), label: _clean(v));
  }
}

class T4FilterGroup {
  final String key;
  final String name;
  final List<T4FilterOption> options;
  T4FilterGroup({
    required String key,
    required String name,
    required this.options,
  })  : key = sanitizeLoneSurrogates(key),
        name = sanitizeLoneSurrogates(name);

  factory T4FilterGroup.fromJson(Map<String, dynamic> json) => T4FilterGroup(
    key: _clean(json['key']),
    name: _clean(json['name']),
    options: (json['value'] as List? ?? [])
        .map(T4FilterOption.fromJson)
        .toList(),
  );
}

class T4Episode {
  final String name;
  final String url;
  T4Episode({required String name, required String url})
      : name = sanitizeLoneSurrogates(name),
        url = sanitizeLoneSurrogates(url);
}

class T4PlayLine {
  final String name;
  final List<T4Episode> episodes;
  T4PlayLine({required String name, required this.episodes})
      : name = sanitizeLoneSurrogates(name);
}

class T4Vod {
  final String vodId;
  final String vodName;
  final String vodPic;
  final String vodRemarks;
  // 详情扩展
  final String content;
  final String year;
  final String area;
  final String lang;
  final String actor;
  final String director;
  final String vodClass;
  final String score;

  /// vod_play_from: "线路A$$$线路B"
  final String playFrom;
  /// vod_play_url: "第01集$url1#第02集$url2$$$第01集$urlA#..."
  final String playUrl;
  final String vodTag;

  // 构造即消毒（2026-12-30 v1.3.44 真机 UTF-16 残留）：fromJson
  // 已 _clean，但直构造旁路（action/folder/history/favorite/shelf/
  // pan/cms/web 桥十余处）把源侧孤立代理原样带入，渲染/编码每帧
  // 抛 well-formed UTF-16。收口在模型构造，调用点零改动。
  T4Vod({
    required String vodId,
    required String vodName,
    String vodPic = '',
    String vodRemarks = '',
    String content = '',
    String year = '',
    String area = '',
    String lang = '',
    String actor = '',
    String director = '',
    String vodClass = '',
    String score = '',
    String playFrom = '',
    String playUrl = '',
    String vodTag = '',
  })  : vodId = sanitizeLoneSurrogates(vodId),
        vodName = sanitizeLoneSurrogates(vodName),
        vodPic = sanitizeLoneSurrogates(vodPic),
        vodRemarks = sanitizeLoneSurrogates(vodRemarks),
        content = sanitizeLoneSurrogates(content),
        year = sanitizeLoneSurrogates(year),
        area = sanitizeLoneSurrogates(area),
        lang = sanitizeLoneSurrogates(lang),
        actor = sanitizeLoneSurrogates(actor),
        director = sanitizeLoneSurrogates(director),
        vodClass = sanitizeLoneSurrogates(vodClass),
        score = sanitizeLoneSurrogates(score),
        playFrom = sanitizeLoneSurrogates(playFrom),
        playUrl = sanitizeLoneSurrogates(playUrl),
        vodTag = sanitizeLoneSurrogates(vodTag);

  factory T4Vod.fromJson(dynamic raw) {
    final json = raw is Map ? raw : const <String, dynamic>{};
    String s(String key) => _clean(json[key]);
    // 少数「配置中心」源不下发 vod_tag，改用 type_name='action' 标记动作
    // 条目（DrPlayer 双轨判定的已知形态，docs/t4/FOLDER-DESIGN.md §1.1）；
    // 仅在 vod_tag 空白时补，不覆盖源已给的 tag（folder 等语义不变）
    final tag = s('vod_tag');
    final typeName = s('type_name').toLowerCase();
    final actionTag = tag.trim().isEmpty && typeName.contains('action')
        ? 'action'
        : tag;
    return T4Vod(
      vodId: s('vod_id'),
      vodName: s('vod_name'),
      vodPic: s('vod_pic'),
      vodRemarks: s('vod_remarks'),
      content: s('vod_content'),
      year: s('vod_year'),
      area: s('vod_area'),
      lang: s('vod_lang'),
      actor: s('vod_actor'),
      director: s('vod_director'),
      vodClass: s('vod_class'),
      score: s('vod_score'),
      playFrom: s('vod_play_from'),
      playUrl: s('vod_play_url'),
      vodTag: actionTag,
    );
  }

  /// no_data 哨兵条目过滤（协议通用约定）。
  /// 注意：部分源 detail 时不回传 vod_id，不能因 id 为空误杀条目。
  bool get isValid => (vodId.isNotEmpty || vodName.isNotEmpty) &&
      vodId != 'no_data';

  T4Vod copyWith({String? vodId, String? vodPic, String? vodName}) => T4Vod(
        vodId: vodId ?? this.vodId,
        vodName: vodName ?? this.vodName,
        vodPic: vodPic ?? this.vodPic,
        vodRemarks: vodRemarks,
        content: content,
        year: year,
        area: area,
        lang: lang,
        actor: actor,
        director: director,
        vodClass: vodClass,
        score: score,
        playFrom: playFrom,
        playUrl: playUrl,
        vodTag: vodTag,
      );

  /// 详情图缺省回退（约定）：detail 未返回有效图片时沿用进详情页前
  /// 列表卡片的图（如红果果等源 detail 不回传 vod_pic）
  T4Vod withPicFallback(String listPic) =>
      vodPic.isEmpty ? copyWith(vodPic: listPic) : this;

  /// 特殊动作条目（配置中心/设置中心源的功能卡）。
  ///
  /// 判定两条，任一命中即动作条目：
  /// 1. vod_tag 含 action（容忍大小写/空白/附加词，如 'action,配置'），
  ///    中文 '动作' 同义；
  /// 2. vod_id 本身就是**内联 action 配置 JSON**（`{` 起始且能解析出
  ///    actionId 或 type）——部分「配置中心」源不下发 vod_tag，靠 vod_id
  ///    形态识别（对齐 DrPlayer 设置中心源，ACTION-INTEGRATION-GUIDE §2.1）。
  ///    漏判会把整串 JSON 当影片 id 发 ac=detail，源返回空 → 详情页只显示
  ///    「获取详情失败」（2026-12-25 配置中心源实锤）。
  bool get isAction {
    final t = vodTag.trim().toLowerCase();
    return t == '动作' || t.contains('action') || hasInlineActionConfig;
  }

  /// vod_id 是否为可直接渲染的内联 action 配置（openActionEntry 消费同款
  /// 解析口径：JsonUtils.parseMap 兼容单引号 JS 字面量）。
  late final bool hasInlineActionConfig = _detectInlineActionConfig();

  bool _detectInlineActionConfig() {
    final id = vodId.trimLeft();
    if (!id.startsWith('{')) return false;
    final map = JsonUtils.parseMap(id);
    if (map == null || map.isEmpty) return false;
    // 不强求 actionId/type（配置中心源形态多样：可能只有 option/title），
    // 但必须带任一 action 配置字段，避免把任意 JSON id 当动作条目
    const keys = {
      'actionid', 'type', 'option', 'input', 'msg', 'htmlmsg', 'title',
      'url', 'qrcode', 'button', 'selectdata', 'content', 'column',
    };
    return map.keys.any((k) => keys.contains(k.toString().toLowerCase()));
  }

  /// 目录型条目（文件管理器式源）：宽松匹配，兼容 'folder xxx' 附加词形态
  /// （对齐 DrPlayer vod_tag.includes('folder')，勿改全等；docs/t4/FOLDER-DESIGN.md §3.1）
  bool get isFolder => vodTag.contains('folder');

  /// msearch 条目（TVBox 源生态约定）：vod_id 带 `msearch:` 前缀 = 搜索
  /// 关键词入口，点击不进详情、拿名字跳全局搜索（SOURCE-COMPAT #27）
  bool get isMsearch => vodId.startsWith('msearch:');

  /// msearch 条目的搜索词：vod_name 优先，前缀后携带词兜底；两者皆空
  /// （含纯空白名）返回 null（调用方退回普通详情路径）
  String? get msearchKeyword {
    if (!isMsearch) return null;
    final name = vodName.trim();
    if (name.isNotEmpty) return name;
    final carried = vodId.substring('msearch:'.length).trim();
    return carried.isEmpty ? null : carried;
  }

  /// 解析线路/选集
  late final List<T4PlayLine> lines = _parseLines();

  List<T4PlayLine> _parseLines() {
    if (playFrom.isEmpty || playUrl.isEmpty) return const [];
    final froms = playFrom.split('\$\$\$');
    final urlGroups = playUrl.split('\$\$\$');
    final lines = <T4PlayLine>[];
    for (var i = 0; i < froms.length; i++) {
      final episodes = <T4Episode>[];
      if (i < urlGroups.length) {
        final items = urlGroups[i]
            .split('#')
            .where((e) => e.trim().isNotEmpty);
        var idx = 0;
        for (final item in items) {
          final parts = item.split('\$');
          // 缺 name$ 前缀（整段为 URL）时用「第N集」兜底
          final hasPrefix = parts.length > 1 && parts.first.trim().isNotEmpty;
          final url = hasPrefix ? parts.sublist(1).join('\$') : item;
          if (url.isEmpty) continue;
          idx++;
          final name = hasPrefix ? parts.first.trim() : '第$idx集';
          episodes.add(T4Episode(
            name: sanitizeLoneSurrogates(name),
            url: sanitizeLoneSurrogates(url),
          ));
        }
      }
      lines.add(T4PlayLine(
          name: sanitizeLoneSurrogates(froms[i].trim()),
          episodes: episodes,
        ));
    }
    return lines;
  }

  @override
  String toString() => 'T4Vod($vodId, $vodName)';
}

/// 分页归一结果
class T4Page {
  final List<T4Vod> list;
  final int page;
  final bool hasNext;
  const T4Page({required this.list, required this.page, required this.hasNext});
}

/// novel / pics 为壳子自定义阅读协议（docs/reader/READER-DESIGN.md §3.1）：
/// ac=play 直链分支下 url 前缀命中，由 PlayResolver 出口统一改写 type
enum PlayType { direct, parse, sniff, novel, pics }

class T4Quality {
  final String name;
  final String url;
  const T4Quality({required this.name, required this.url});
}

/// novel:// 载荷内容模型：整章正文一次性内联，content 按 \n 分段
class NovelChapterContent {
  final String title;
  final String content;

  const NovelChapterContent({required this.title, required this.content});
}

class ComicImage {
  final String url;

  /// 已并表的单图请求头（@尾缀 + play headers，单图优先）
  final Map<String, String> headers;

  const ComicImage({required this.url, this.headers = const {}});
}

class ComicChapterImages {
  final String title;
  final List<ComicImage> images;

  const ComicChapterImages({required this.title, required this.images});
}

class T4PlayResult {
  final PlayType type;
  final String url;
  final List<T4Quality> qualities;
  final Map<String, String> headers;
  final String danmakuUrl;

  /// 弹幕描述符（2026-12 实时弹幕/随集推送）：源侧 `danmaku` 字段的完整
  /// 解析结果——普通地址 / 直播订阅（ws/wss、web:// 弹幕页）/ 内联弹幕 /
  /// 显式「本集无弹幕」。null = 源未提供（宿主回落按片名自动匹配）。
  /// [danmakuUrl] 保留普通地址形态（兼容存量消费点）。
  final DanmakuSpec? danmakuSpec;
  final String? sniffScript;
  final Map<String, String>? parseExtra;
  final String? parseUrl;

  /// 音乐源直链附带的 LRC 歌词原文（drpyS lazy 返回 `lrc`，视频源恒空；
  /// docs/music/MUSIC-PLAYER-DESIGN.md 歌词适配）
  final String lrc;

  /// 音乐源直链附带的单曲封面（lazy 返回 `pic`/`cover`，优先于专辑大图）
  final String pic;

  /// `music://` 音频直链声明（有的音乐源给直链/多画质项加此前缀显式声明
  /// 音频）：resolver 已剥离前缀，此标记=true 表示产物是音乐直链——
  /// 无音频后缀也走音乐播放器接管（强于后缀白名单的显式语义）
  final bool musicHint;

  /// 源侧字幕下发（SUBTITLE-DESIGN.md §八 P2，FongMi `Result.subs` 同名
  /// 同构）：[{name,url,lang,format}]——服务端支持不在本仓范围，字段缺失
  /// 解析为空表零感
  final List<T4Sub> subs;

  /// 代理改写前的原始直链（2026-09-12 防污染自愈）：applyProxy 改写时
  /// 携带，代理端点失效时宿主用它直连重试；非代理结果恒 null
  final String? rawUrl;
  final Map<String, String>? rawHeaders;

  const T4PlayResult({
    required this.type,
    this.url = '',
    this.qualities = const [],
    this.headers = const {},
    this.danmakuUrl = '',
    this.danmakuSpec,
    this.sniffScript,
    this.parseExtra,
    this.parseUrl,
    this.lrc = '',
    this.pic = '',
    this.musicHint = false,
    this.subs = const [],
    this.rawUrl,
    this.rawHeaders,
  });

  T4PlayResult copyWith({PlayType? type, String? url, List<T4Quality>? qualities}) =>
      T4PlayResult(
        type: type ?? this.type,
        url: url ?? this.url,
        qualities: qualities ?? this.qualities,
        headers: headers,
        danmakuUrl: danmakuUrl,
        danmakuSpec: danmakuSpec,
        sniffScript: sniffScript,
        parseExtra: parseExtra,
        parseUrl: parseUrl,
        lrc: lrc,
        pic: pic,
        musicHint: musicHint,
        subs: subs,
        rawUrl: rawUrl,
        rawHeaders: rawHeaders,
      );
}

/// 源侧下发的单条字幕（FongMi `Sub` 精简同名同构）
class T4Sub {
  final String name;
  final String url;
  final String lang;
  final String format;

  const T4Sub({
    required this.name,
    required this.url,
    this.lang = '',
    this.format = '',
  });

  factory T4Sub.fromMap(Map<String, dynamic> m) => T4Sub(
        name: _clean(m['name']),
        url: _clean(m['url']),
        lang: _clean(m['lang']),
        format: _clean(m['format']),
      );
}

/// T4 (drpyS) 图片防盗链约定：真实 URL 尾缀内嵌请求头
/// `xxx.jpg@Referer=https://a/b@User-Agent=Mozilla...`。
/// 不剥离直接请求会因 URL 非法/防盗链 403 导致图片全挂。
/// （协议约定收口在模型层：T4Image 海报与漫画阅读共用）
({String url, Map<String, String> headers}) parseT4PicUrl(String raw) {
  final at = raw.indexOf('@');
  if (at <= 0) return (url: raw, headers: const {});
  final headers = <String, String>{};
  for (final part in raw.substring(at + 1).split('@')) {
    final eq = part.indexOf('=');
    if (eq <= 0) continue;
    headers[part.substring(0, eq).trim()] = part.substring(eq + 1).trim();
  }
  return (url: raw.substring(0, at), headers: headers);
}

/// 合并分类（mergeList）线路构建（docs/t4/MERGE-LIST-DESIGN.md §二）：
/// 整分类条目并表为单线路「合并播放」。episode.url 暂存条目 vodId
/// （merge 线路专用语义，播放前由 DetailController 经 mergedPlayTarget
/// 前置换真，不直接进 resolver）。vodId 空的条目跳过；
/// 集名 = 条目 vodName（不带 remarks），全空兜底「第N集」。
T4PlayLine buildMergedLine(List<T4Vod> items, {String lineName = '合并播放'}) {
  final eps = <T4Episode>[];
  for (final v in items) {
    if (v.vodId.isEmpty) continue;
    final name = v.vodName.trim().isEmpty
        ? '第${eps.length + 1}集'
        : v.vodName.trim();
    eps.add(T4Episode(
      name: sanitizeLoneSurrogates(name),
      url: sanitizeLoneSurrogates(v.vodId),
    ));
  }
  return T4PlayLine(name: lineName, episodes: eps);
}

/// merge 条目 detail 结果 → 真实播放目标：首个非空线路的第一集
/// （url + 该线路名作 flag）。全空返回 null（调用方提示换集）。
/// 直链/嗅探/解析（jx=1）/push:// 四型地址**原样透传**——本函数只做
/// 「挑行选集」，后续直链/嗅探/解析/推送链路完全复用 PlayResolver
/// 状态机，零改写（docs/t4/MERGE-LIST-DESIGN.md §三）。
({String url, String flag})? mergedPlayTarget(T4Vod detail) {
  for (final l in detail.lines) {
    if (l.episodes.isNotEmpty) {
      return (url: l.episodes.first.url, flag: l.name);
    }
  }
  return null;
}
