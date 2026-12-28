import 'dart:convert'
    show Base64Codec, LineSplitter, Utf8Decoder;

import 'package:ds_player/http/init.dart';
import 'package:ds_player/utils/json_utils.dart';
import 'package:ds_player/utils/storage.dart';
import 'package:ds_player/utils/storage_key.dart';
import 'package:get/get.dart';

/// 源代理异常（消息直接用于 toast 文案）
class SourceProxyException implements Exception {
  const SourceProxyException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 一条 Clash 订阅（只持久化解析出的节点名表，原始配置不落库控体积）
class ProxySubscription {
  const ProxySubscription({
    required this.id,
    required this.name,
    required this.url,
    this.proxyNames = const [],
    this.updatedAt = 0,
  });

  final String id;
  final String name;
  final String url;
  final List<String> proxyNames;
  final int updatedAt;

  ProxySubscription copyWith({
    String? name,
    String? url,
    List<String>? proxyNames,
    int? updatedAt,
  }) =>
      ProxySubscription(
        id: id,
        name: name ?? this.name,
        url: url ?? this.url,
        proxyNames: proxyNames ?? this.proxyNames,
        updatedAt: updatedAt ?? this.updatedAt,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'url': url,
        'proxyNames': proxyNames,
        'updatedAt': updatedAt,
      };

  static ProxySubscription? fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final url = json['url'];
    if (id is! String || id.isEmpty || url is! String || url.isEmpty) {
      return null;
    }
    final names = <String>[];
    final rawNames = json['proxyNames'];
    if (rawNames is List) {
      for (final n in rawNames) {
        final s = n?.toString().trim() ?? '';
        if (s.isNotEmpty && !names.contains(s)) names.add(s);
      }
    }
    final rawName = json['name'];
    var name = rawName is String ? rawName.trim() : '';
    if (name.isEmpty) name = Uri.tryParse(url)?.host ?? '订阅';
    return ProxySubscription(
      id: id,
      name: name,
      url: url,
      proxyNames: names,
      updatedAt: json['updatedAt'] is int ? json['updatedAt'] as int : 0,
    );
  }
}

/// 仅允许本机/局域网 HTTP 代理形态 `host:port`；不合法返回空串
String normalizeProxyAddress(String raw) {
  var s = raw.trim();
  if (s.isEmpty) return '';
  final scheme = s.indexOf('://');
  if (scheme >= 0) s = s.substring(scheme + 3);
  final slash = s.indexOf('/');
  if (slash >= 0) s = s.substring(0, slash);
  final at = s.lastIndexOf('@');
  if (at >= 0) s = s.substring(at + 1);
  final m = RegExp(r'^([^:\s]+):(\d{1,5})$').firstMatch(s);
  if (m == null) return '';
  final host = m.group(1)!;
  final port = int.tryParse(m.group(2)!) ?? 0;
  if (port <= 0 || port > 65535) return '';
  return '$host:$port';
}

/// 解析 Clash 订阅 / 节点列表里的代理节点名。
/// 支持：① Clash YAML 的 `proxies:` 段（块式 `- name:` 与行内 `- {name:}`）；
/// ② base64 包裹的订阅正文；③ 逐行节点 URI（vmess JSON ps / 各协议 #备注）。
List<String> parseClashProxyNames(String source) {
  final trimmed = source.trim();
  if (trimmed.isEmpty) return const [];
  return _parseProxyNames(trimmed, depth: 0);
}

List<String> _parseProxyNames(String text, {required int depth}) {
  // 1) Clash YAML：proxies 段
  final fromYaml = _parseYamlProxies(text);
  if (fromYaml.isNotEmpty) return fromYaml;
  // 2) 订阅整包 base64（常见机场格式）：解开重跑一层
  if (depth == 0) {
    final decoded = _base64ToText(text);
    if (decoded != null &&
        (decoded.contains('://') || decoded.contains('proxies'))) {
      final fromDecoded = _parseProxyNames(decoded, depth: 1);
      if (fromDecoded.isNotEmpty) return fromDecoded;
    }
  }
  // 3) 节点 URI 列表
  return _parseNodeUris(text);
}

List<String> _parseYamlProxies(String text) {
  final out = <String>[];
  final seen = <String>{};
  var inProxies = false;
  for (final line in const LineSplitter().convert(text)) {
    final trimmed = line.trim();
    if (trimmed.isEmpty || trimmed.startsWith('#')) continue;
    final indent = line.length - line.trimLeft().length;
    if (!inProxies) {
      if (indent == 0 &&
          RegExp(r'^proxies\s*:\s*(#.*)?$').hasMatch(trimmed)) {
        inProxies = true;
      }
      continue;
    }
    // 回到顶格键 = proxies 段结束
    if (indent == 0 && !trimmed.startsWith('-')) break;
    if (!trimmed.startsWith('-')) continue;
    final name = _proxyItemName(trimmed.substring(1).trim());
    if (name != null && name.isNotEmpty && seen.add(name)) out.add(name);
  }
  return out;
}

String? _proxyItemName(String rest) {
  if (rest.isEmpty) return null;
  if (rest.startsWith('{')) {
    // 行内 map：- {name: "香港 01", type: ss, ...}
    final m = RegExp(
      r'''(?:^|[{,\s])name\s*:\s*(?:"((?:[^"\\]|\\.)*)"|'([^']*)'|([^,}\s][^,}]*))''',
    ).firstMatch(rest);
    if (m == null) return null;
    final raw = m.group(1) ?? m.group(2) ?? m.group(3) ?? '';
    return _unquote(raw);
  }
  // 块式首行：- name: 香港 01
  if (rest.startsWith('name:')) {
    var v = rest.substring(5).trim();
    if (v.startsWith('"') || v.startsWith("'")) {
      final q = v[0];
      final end = v.indexOf(q, 1);
      if (end > 0) v = v.substring(1, end);
      return _unquote(v);
    }
    // 未加引号：剥掉行尾注释（空白 + #）
    final hash = RegExp(r'\s+#').firstMatch(v);
    if (hash != null) v = v.substring(0, hash.start);
    return _unquote(v);
  }
  return null;
}

String _unquote(String raw) {
  var s = raw.trim();
  if (s.length >= 2 && s.startsWith('"') && s.endsWith('"')) {
    s = s
        .substring(1, s.length - 1)
        .replaceAll(r'\"', '"')
        .replaceAll(r'\\', '\\');
  } else if (s.length >= 2 && s.startsWith("'") && s.endsWith("'")) {
    s = s.substring(1, s.length - 1).replaceAll("''", "'");
  }
  return s.trim();
}

List<String> _parseNodeUris(String text) {
  final out = <String>[];
  final seen = <String>{};
  void add(String? raw) {
    final s = raw?.trim() ?? '';
    if (s.isNotEmpty && seen.add(s)) out.add(s);
  }

  for (final line in const LineSplitter().convert(text)) {
    final t = line.trim();
    if (t.isEmpty || t.startsWith('#')) continue;
    if (!t.contains('://')) continue;
    if (t.startsWith('vmess://')) {
      final body = t.substring('vmess://'.length).split('#').first.trim();
      final decoded = _base64ToText(body);
      if (decoded != null) {
        final map = JsonUtils.parseMap(decoded);
        if (map != null) add(map['ps']?.toString());
      }
      continue;
    }
    final uri = Uri.tryParse(t);
    if (uri == null || uri.fragment.isEmpty) continue;
    try {
      add(Uri.decodeComponent(uri.fragment));
    } catch (_) {
      add(uri.fragment);
    }
  }
  return out;
}

String? _base64ToText(String raw) {
  var s = raw.replaceAll(RegExp(r'\s+'), '');
  if (s.isEmpty || s.length < 4) return null;
  s = s.replaceAll('-', '+').replaceAll('_', '/');
  final pad = (4 - s.length % 4) % 4;
  final padded = pad == 0 ? s : s.padRight(s.length + pad, '=');
  try {
    return const Utf8Decoder(allowMalformed: false)
        .convert(const Base64Codec().decode(padded));
  } catch (_) {
    return null;
  }
}

/// 源代理配置表（Hive setting box 持久化）：
/// Clash 订阅列表 + 当前订阅 + 路由开关 + 本机代理 + 走代理的源白名单。
///
/// 真实分流边界（诚实口径）：本机自研引擎（py/qjs/drpy3/jar）在引擎内部
/// 各自建网络栈，Dart 侧无法按源拦截；本表仅对走 [T4Request] 的 HTTP
/// 协议源（含 CMS 采集）按白名单注入正向代理 `PROXY host:port`。
class SourceProxyStore {
  SourceProxyStore._();

  static final SourceProxyStore instance = SourceProxyStore._();

  final subscriptions = <ProxySubscription>[].obs;
  final activeId = ''.obs;
  final routeEnabled = false.obs;

  /// 本机代理地址（归一化 `host:port`，如 Clash 混合端口 127.0.0.1:7890）
  final localProxy = ''.obs;

  /// 走代理的源 key 白名单
  final whitelist = <String>[].obs;

  bool _loaded = false;

  void ensureLoaded() {
    if (_loaded) return;
    _loaded = true;
    try {
      final raw = GStorage.setting.get(SettingBoxKey.sourceProxyConfig);
      final map = raw is String ? JsonUtils.parseMap(raw) : null;
      if (map == null) return;
      final subs = map['subscriptions'];
      if (subs is List) {
        for (final item in subs) {
          if (item is Map) {
            final s = ProxySubscription.fromJson(
              Map<String, dynamic>.from(item),
            );
            if (s != null) subscriptions.add(s);
          }
        }
      }
      final aid = map['activeId'];
      activeId.value = aid is String ? aid : '';
      routeEnabled.value = map['routeEnabled'] == true;
      final lp = map['localProxy'];
      localProxy.value = lp is String ? normalizeProxyAddress(lp) : '';
      final wl = map['whitelist'];
      if (wl is List) {
        for (final k in wl) {
          final s = k?.toString().trim() ?? '';
          if (s.isNotEmpty && !whitelist.contains(s)) whitelist.add(s);
        }
      }
    } catch (_) {
      // 首次启动 / 测试环境无 Hive：当空配置
    }
  }

  ProxySubscription? byId(String id) {
    ensureLoaded();
    for (final s in subscriptions) {
      if (s.id == id) return s;
    }
    return null;
  }

  ProxySubscription? get activeSubscription {
    ensureLoaded();
    return byId(activeId.value);
  }

  /// 新订阅 id（毫秒时间戳；同毫秒追加序号防撞）
  String newSubscriptionId() {
    ensureLoaded();
    var id = '${DateTime.now().millisecondsSinceEpoch}';
    var i = 0;
    while (byId(id) != null) {
      id = '${DateTime.now().millisecondsSinceEpoch}_${i++}';
    }
    return id;
  }

  /// 添加订阅：拉取 → 解析节点名 → 落库（首条自动设为当前）
  Future<ProxySubscription> addSubscription({
    required String url,
    String name = '',
  }) async {
    ensureLoaded();
    final target = url.trim();
    if (target.isEmpty) throw const SourceProxyException('请填写订阅地址');
    final uri = Uri.tryParse(target);
    if (uri == null ||
        (!target.startsWith('http://') && !target.startsWith('https://'))) {
      throw const SourceProxyException('请输入完整订阅地址（http/https）');
    }
    final content = await _fetchSubscription(target);
    final names = parseClashProxyNames(content);
    if (names.isEmpty) {
      throw const SourceProxyException(
        '未解析到节点（需要 Clash 配置或节点订阅）',
      );
    }
    final host = uri.host;
    final title = name.trim().isEmpty
        ? (host.isEmpty ? '订阅${subscriptions.length + 1}' : host)
        : name.trim();
    final sub = ProxySubscription(
      id: newSubscriptionId(),
      name: title,
      url: target,
      proxyNames: names,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    );
    subscriptions.add(sub);
    if (activeId.value.isEmpty || byId(activeId.value) == null) {
      activeId.value = sub.id;
    }
    _persist();
    return sub;
  }

  /// 刷新订阅：重拉地址并更新节点表
  Future<ProxySubscription> refreshSubscription(String id) async {
    ensureLoaded();
    final cur = byId(id);
    if (cur == null) throw const SourceProxyException('订阅不存在');
    final content = await _fetchSubscription(cur.url);
    final names = parseClashProxyNames(content);
    if (names.isEmpty) {
      throw const SourceProxyException('未解析到节点（订阅内容可能已失效）');
    }
    final next = cur.copyWith(
      proxyNames: names,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    );
    final i = subscriptions.indexWhere((s) => s.id == id);
    if (i >= 0) subscriptions[i] = next;
    subscriptions.refresh();
    _persist();
    return next;
  }

  void removeSubscription(String id) {
    ensureLoaded();
    final before = subscriptions.length;
    subscriptions.removeWhere((s) => s.id == id);
    if (subscriptions.length == before) return;
    if (activeId.value == id) {
      activeId.value = subscriptions.isEmpty ? '' : subscriptions.first.id;
    }
    _persist();
  }

  void setActive(String id) {
    ensureLoaded();
    if (id.isNotEmpty && byId(id) == null) return;
    if (activeId.value == id) return;
    activeId.value = id;
    _persist();
  }

  void setRouteEnabled(bool enabled) {
    ensureLoaded();
    if (routeEnabled.value == enabled) return;
    routeEnabled.value = enabled;
    _persist();
  }

  /// 设置本机代理地址；空串 = 清除。格式不合法返回 false 且不改动
  bool setLocalProxy(String raw) {
    ensureLoaded();
    final text = raw.trim();
    if (text.isEmpty) {
      localProxy.value = '';
      _persist();
      return true;
    }
    final norm = normalizeProxyAddress(text);
    if (norm.isEmpty) return false;
    localProxy.value = norm;
    _persist();
    return true;
  }

  bool isWhitelisted(String siteKey) {
    ensureLoaded();
    return whitelist.contains(siteKey);
  }

  void setWhitelisted(String siteKey, bool on) {
    ensureLoaded();
    final key = siteKey.trim();
    if (key.isEmpty) return;
    final has = whitelist.contains(key);
    if (on && !has) {
      whitelist.add(key);
    } else if (!on && has) {
      whitelist.remove(key);
    } else {
      return;
    }
    _persist();
  }

  /// 该源当前应走的正向代理（`host:port`）；不满足路由条件返回 null
  String? proxyForSite(String siteKey) {
    ensureLoaded();
    if (!routeEnabled.value) return null;
    final p = localProxy.value;
    if (p.isEmpty) return null;
    if (!whitelist.contains(siteKey)) return null;
    return p;
  }

  Future<String> _fetchSubscription(String url) async {
    dynamic data;
    try {
      data = await T4Request.get(url);
    } catch (_) {
      data = null;
    }
    if (data == null) {
      throw const SourceProxyException('订阅拉取失败（检查地址与网络）');
    }
    final text = data is String ? data : JsonUtils.encode(data);
    if (text.trim().isEmpty) {
      throw const SourceProxyException('订阅内容为空');
    }
    return text;
  }

  void _persist() {
    try {
      GStorage.setting.put(
        SettingBoxKey.sourceProxyConfig,
        JsonUtils.encode({
          'subscriptions': [for (final s in subscriptions) s.toJson()],
          'activeId': activeId.value,
          'routeEnabled': routeEnabled.value,
          'localProxy': localProxy.value,
          'whitelist': List<String>.from(whitelist),
        }),
      );
    } catch (_) {}
  }
}
