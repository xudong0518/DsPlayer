import 'dart:convert' show Base64Codec, Utf8Codec;

import 'package:ds_player/models/t4/t4.dart';
import 'package:ds_player/utils/json_utils.dart';
import 'package:ds_player/utils/storage.dart';
import 'package:ds_player/utils/storage_key.dart';
import 'package:get/get.dart';

/// 网盘协议（v1.3.10 对照：WebDAV / Alist / Emby 三协议账号体系）。
enum PanDriveProtocol {
  webdav('WebDAV'),
  alist('Alist'),
  emby('Emby');

  const PanDriveProtocol(this.label);

  final String label;

  /// 存储键（勿改：老账号反序列化依赖）
  String get key => name;

  static PanDriveProtocol of(String? raw) => switch (raw) {
        'alist' => alist,
        'emby' => emby,
        _ => webdav,
      };
}

/// 一个网盘账号（凭据只落本机 setting box，不上传、不写日志）。
class PanDriveAccount {
  const PanDriveAccount({
    required this.id,
    required this.protocol,
    required this.name,
    required this.url,
    this.user = '',
    this.pass = '',
    this.token = '',
    this.root = '/',
    this.showAll = false,
    this.allowSelfSigned = true,
    this.dirPassword = '',
    this.headers = '',
    this.checkedAt = 0,
    this.ok = false,
    this.enabled = true,
    this.mediaRoot = '',
  });

  /// 稳定 id（源 key = `pan_<id>`，勿改）
  final String id;

  final PanDriveProtocol protocol;

  final String name;

  /// 服务地址（WebDAV 含 dav 路径）
  final String url;

  /// 用户名（可空）
  final String user;

  /// 密码（可空）
  final String pass;

  /// 令牌 token（Emby api_key / Alist token，可空 = 免密直连）
  final String token;

  /// 起始目录（WebDAV/Alist 有效；Emby 忽略）
  final String root;

  /// 显示全部文件（关 = 只显示音视频与文件夹）
  final bool showAll;

  /// 容忍自签证书（局域网自签名 HTTPS 服务需开启，默认开）
  final bool allowSelfSigned;

  /// 目录密码（高级项，Alist 私有目录）
  final String dirPassword;

  /// 自定义请求头原文（高级项，每行 `Key: Value`）
  final String headers;

  /// 最近一次连接测试时间（毫秒；0 = 从未测试）
  final int checkedAt;

  /// 最近一次连接测试结果
  final bool ok;

  /// 是否启用（v1.3.60：关 = 虚拟源下线、网盘 tab 隐藏该账号）
  final bool enabled;

  /// 媒体库扫描目录（v1.3.64；空 = 用起始目录 root）
  final String mediaRoot;

  String get statusLabel =>
      checkedAt == 0 ? '未测试' : (ok ? '连接正常' : '连接失败');

  PanDriveAccount copyWith({
    PanDriveProtocol? protocol,
    String? name,
    String? url,
    String? user,
    String? pass,
    String? token,
    String? root,
    bool? showAll,
    bool? allowSelfSigned,
    String? dirPassword,
    String? headers,
    int? checkedAt,
    bool? ok,
    bool? enabled,
    String? mediaRoot,
  }) =>
      PanDriveAccount(
        id: id,
        protocol: protocol ?? this.protocol,
        name: name ?? this.name,
        url: url ?? this.url,
        user: user ?? this.user,
        pass: pass ?? this.pass,
        token: token ?? this.token,
        root: root ?? this.root,
        showAll: showAll ?? this.showAll,
        allowSelfSigned: allowSelfSigned ?? this.allowSelfSigned,
        dirPassword: dirPassword ?? this.dirPassword,
        headers: headers ?? this.headers,
        checkedAt: checkedAt ?? this.checkedAt,
        ok: ok ?? this.ok,
        enabled: enabled ?? this.enabled,
        mediaRoot: mediaRoot ?? this.mediaRoot,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'protocol': protocol.key,
        'name': name,
        'url': url,
        'user': user,
        'pass': pass,
        'token': token,
        'root': root,
        'showAll': showAll,
        'allowSelfSigned': allowSelfSigned,
        'dirPassword': dirPassword,
        'headers': headers,
        'checkedAt': checkedAt,
        'ok': ok,
        'enabled': enabled,
        'mediaRoot': mediaRoot,
      };

  static PanDriveAccount? fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final url = json['url'];
    if (id is! String || id.isEmpty || url is! String || url.isEmpty) {
      return null;
    }
    String s(String k) => json[k] is String ? json[k] as String : '';
    return PanDriveAccount(
      id: id,
      protocol: PanDriveProtocol.of(json['protocol']?.toString()),
      name: s('name'),
      url: url,
      user: s('user'),
      pass: s('pass'),
      token: s('token'),
      root: s('root').isEmpty ? '/' : s('root'),
      showAll: json['showAll'] == true,
      allowSelfSigned: json['allowSelfSigned'] != false,
      dirPassword: s('dirPassword'),
      headers: s('headers'),
      checkedAt: json['checkedAt'] is int ? json['checkedAt'] as int : 0,
      ok: json['ok'] == true,
      enabled: json['enabled'] != false,
      mediaRoot: s('mediaRoot'),
    );
  }
}

/// 网盘账号表（Hive setting box 持久化；UI / 点播页桥 / 取流共用一份）。
class PanDriveStore {
  PanDriveStore._();

  static final PanDriveStore instance = PanDriveStore._();

  final drives = <PanDriveAccount>[].obs;

  /// 账号变更代际（保存/删除自增）：已打开的目录/点播列表监听后重拉，
  /// 使「显示全部文件」等开关保存即生效，不必手动刷新（v1.3.62）
  final revision = 0.obs;

  bool _loaded = false;

  void ensureLoaded() {
    if (_loaded) return;
    _loaded = true;
    try {
      final raw = GStorage.setting.get(SettingBoxKey.panDrives);
      final list = JsonUtils.parse(raw is String ? raw : '[]');
      if (list is List) {
        for (final item in list) {
          if (item is Map) {
            final a = PanDriveAccount.fromJson(Map<String, dynamic>.from(item));
            if (a != null) drives.add(a);
          }
        }
      }
    } catch (_) {
      // 首次启动 / 测试环境无 Hive：当空表
    }
  }

  PanDriveAccount? byId(String id) {
    ensureLoaded();
    for (final a in drives) {
      if (a.id == id) return a;
    }
    return null;
  }

  /// 新增或更新（同 id 覆盖）
  void save(PanDriveAccount account) {
    ensureLoaded();
    final idx = drives.indexWhere((a) => a.id == account.id);
    if (idx >= 0) {
      drives[idx] = account;
    } else {
      drives.add(account);
    }
    drives.refresh();
    revision.value++;
    _persist();
  }

  void remove(String id) {
    ensureLoaded();
    final before = drives.length;
    drives.removeWhere((a) => a.id == id);
    if (drives.length == before) return;
    revision.value++;
    _persist();
  }

  /// 新账号 id（毫秒时间戳；同毫秒追加序号防撞）
  String newId() {
    var id = '${DateTime.now().millisecondsSinceEpoch}';
    var i = 0;
    while (byId(id) != null) {
      id = '${DateTime.now().millisecondsSinceEpoch}_${i++}';
    }
    return id;
  }

  void _persist() {
    try {
      GStorage.setting.put(
        SettingBoxKey.panDrives,
        JsonUtils.encode([for (final a in drives) a.toJson()]),
      );
    } catch (_) {}
  }
}

// ===== 纯逻辑（离线可单测） =====

/// 音视频后缀（「显示全部文件」关闭时的可见白名单）
const Set<String> panMediaExts = {
  // 视频
  'mp4', 'mkv', 'avi', 'flv', 'mov', 'wmv', 'ts', 'm2ts', 'webm', 'rmvb',
  'rm', 'm4v', 'mpg', 'mpeg', '3gp', 'vob', 'iso', 'm3u8', 'strm',
  // 音频
  'mp3', 'flac', 'm4a', 'aac', 'wav', 'ape', 'ogg', 'opus', 'wma', 'mka',
  'dts', 'alac', 'amr', 'mid', 'midi',
};

String panExtOf(String name) {
  final i = name.lastIndexOf('.');
  if (i <= 0 || i == name.length - 1) return '';
  return name.substring(i + 1).toLowerCase();
}

bool panIsMediaName(String name) => panMediaExts.contains(panExtOf(name));

/// 条目是否展示：目录恒显示；文件按 [showAll] 决定是否只留音视频
bool panShowEntry({
  required String name,
  required bool isDir,
  required bool showAll,
}) {
  if (isDir) return true;
  if (showAll) return true;
  return panIsMediaName(name);
}

/// 选集名：去后缀 + 消毒 `$/#`（playUrl 分隔符）+ 折叠空白；空回退「视频」
String panEpisodeName(String fileName) {
  var n = fileName.trim();
  if (n.startsWith('.') && !n.substring(1).contains('.')) n = '';
  final ext = panExtOf(n);
  if (ext.isNotEmpty) n = n.substring(0, n.length - ext.length - 1);
  n = n.replaceAll(r'$', ' ').replaceAll('#', ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
  return n.isEmpty ? '视频' : n;
}

/// 父目录路径（`/a/b.mp4` → `/a`；根文件 → `/`；无斜杠 → 空）
String panParentDir(String path) {
  var p = path.trim();
  while (p.endsWith('/') && p.length > 1) {
    p = p.substring(0, p.length - 1);
  }
  final i = p.lastIndexOf('/');
  if (i < 0) return '';
  return i == 0 ? '/' : p.substring(0, i);
}

/// 自然序比较（数字段按数值，目录页/选集共用口径）
int panNaturalCompare(String a, String b) {
  final ra = RegExp(r'\d+|\D+').allMatches(a.toLowerCase()).map((m) => m.group(0)!).toList();
  final rb = RegExp(r'\d+|\D+').allMatches(b.toLowerCase()).map((m) => m.group(0)!).toList();
  for (var i = 0; i < ra.length && i < rb.length; i++) {
    final na = int.tryParse(ra[i]);
    final nb = int.tryParse(rb[i]);
    final c = (na != null && nb != null)
        ? na.compareTo(nb)
        : ra[i].compareTo(rb[i]);
    if (c != 0) return c;
  }
  return ra.length.compareTo(rb.length);
}

/// 目录选集上限（大目录防 detail 延迟/选集爆炸；当前文件必保留）
const int panEpisodeCap = 500;

/// 拼接网盘路径（`dir` 为空/`/` 时直接返回 `/<name>`；容忍多余斜杠）
String panJoinPath(String dir, String name) {
  final d = dir.trim();
  final n = name.trim();
  if (d.isEmpty || d == '/') return '/$n';
  final base = d.endsWith('/') ? d.substring(0, d.length - 1) : d;
  return '$base/$n';
}

/// 路径末段（空路径返回空串）
String panBaseName(String path) {
  var p = path.trim();
  while (p.endsWith('/') && p.length > 1) {
    p = p.substring(0, p.length - 1);
  }
  if (p.isEmpty || p == '/') return '';
  final i = p.lastIndexOf('/');
  return i < 0 ? p : p.substring(i + 1);
}

/// 统一目录形态：以 `/` 开头，除根外不带尾斜杠；空 → [fallback]
String panNormalizeDir(String raw, {String fallback = '/'}) {
  var d = raw.trim();
  if (d.isEmpty) return fallback;
  if (!d.startsWith('/')) d = '/$d';
  while (d.length > 1 && d.endsWith('/')) {
    d = d.substring(0, d.length - 1);
  }
  return d;
}

/// 人读体积（列表副标题）
String panHumanSize(int bytes) {
  if (bytes <= 0) return '';
  if (bytes < 1024) return '$bytes B';
  final kb = bytes / 1024;
  if (kb < 1024) return '${kb.toStringAsFixed(kb < 10 ? 1 : 0)} KB';
  final mb = kb / 1024;
  if (mb < 1024) return '${mb.toStringAsFixed(mb < 10 ? 1 : 0)} MB';
  final gb = mb / 1024;
  return '${gb.toStringAsFixed(gb < 10 ? 1 : 0)} GB';
}

/// 自定义请求头解析（每行 `Key: Value`；空行/无冒号行忽略）
Map<String, String> panParseHeaders(String raw) {
  final out = <String, String>{};
  for (final line in raw.split('\n')) {
    final t = line.trim();
    if (t.isEmpty) continue;
    final i = t.indexOf(':');
    if (i <= 0) continue;
    final k = t.substring(0, i).trim();
    final v = t.substring(i + 1).trim();
    if (k.isNotEmpty && v.isNotEmpty) out[k] = v;
  }
  return out;
}

/// 播放令牌：`pan://<driveId>/<base64url(path)>`。
/// 路径里可能有 `$`/`#`/中文（T4 播放串以 `$` `#` 分段），编码后安全。
String panPlayToken(String driveId, String path) {
  final b64 = _b64UrlEncode(path);
  return 'pan://$driveId/$b64';
}

/// 反解播放令牌；非本协议令牌返回 null
String? panParsePlayToken(String playUrl) {
  const prefix = 'pan://';
  if (!playUrl.startsWith(prefix)) return null;
  final rest = playUrl.substring(prefix.length);
  final i = rest.indexOf('/');
  if (i < 0 || i == rest.length - 1) return null;
  return _b64UrlDecode(rest.substring(i + 1));
}

String _b64UrlEncode(String text) {
  final bytes = const Utf8Codec().encode(text);
  return const Base64Codec()
      .encode(bytes)
      .replaceAll('+', '-')
      .replaceAll('/', '_')
      .replaceAll('=', '');
}

String? _b64UrlDecode(String text) {
  try {
    final s = text.replaceAll('-', '+').replaceAll('_', '/');
    final pad = (4 - s.length % 4) % 4;
    final padded = pad == 0 ? s : s.padRight(s.length + pad, '=');
    return const Utf8Codec().decode(const Base64Codec().decode(padded));
  } catch (_) {
    return null;
  }
}

/// 网盘源 key（源管理/点播页桥的稳定标识）
String panSiteKeyOf(String id) => 'pan_$id';

/// 账号 → 虚拟点播源（sourceType = 'pan'，api = `pan://<id>`）
T4Site panSiteOf(PanDriveAccount account) => T4Site(
      key: panSiteKeyOf(account.id),
      name: account.name.isEmpty ? account.protocol.label : account.name,
      api: 'pan://${account.id}',
      sourceType: 'pan',
      searchable: 0,
      quickSearch: 0,
      filterable: 0,
    );