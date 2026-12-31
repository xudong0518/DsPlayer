import 'dart:convert' show jsonEncode, utf8, base64Encode, Utf8Decoder;
import 'dart:io';

import 'package:ds_player/services/pan/pan_drive.dart';
import 'package:ds_player/utils/json_utils.dart';
import 'package:xml/xml.dart';

/// 网盘通道异常（消息直接用于 toast 文案）
class PanDriveException implements Exception {
  const PanDriveException(this.message, {this.unreachable = false});

  final String message;

  /// 服务连不上（连接拒绝/DNS/超时）：预期内故障，日志降 W 不刷 E
  final bool unreachable;

  @override
  String toString() => message;
}

/// 网盘里的一个条目
class PanEntry {
  const PanEntry({
    required this.name,
    required this.path,
    this.isDir = false,
    this.size = 0,
    this.thumb = '',
  });

  final String name;

  /// 协议内标识：WebDAV/Alist = 服务端绝对路径；Emby = item id
  final String path;

  final bool isDir;
  final int size;

  /// 缩略图 URL（Alist thumb / Emby Primary；WebDAV 无，媒体库占位）
  final String thumb;
}

/// 取流产物（直链 + 防盗链头）
class PanPlay {
  const PanPlay({required this.url, this.headers = const {}});

  final String url;
  final Map<String, String> headers;
}

/// 三协议网盘通道
abstract class PanDriveClient {
  factory PanDriveClient.of(PanDriveAccount account) =>
      switch (account.protocol) {
        PanDriveProtocol.webdav => WebDavPanClient(account),
        PanDriveProtocol.alist => AlistPanClient(account),
        PanDriveProtocol.emby => EmbyPanClient(account),
      };

  /// 起始目录（list 传空串时用它）
  String get rootPath;

  /// 连接测试（失败抛 [PanDriveException]）
  Future<void> test();

  Future<List<PanEntry>> list(String dir);

  Future<PanPlay> play(PanEntry entry);
}

/// HTTP 公共段：自签证书容忍、自定义请求头、UTF-8 容错解码
abstract class _HttpBase implements PanDriveClient {
  _HttpBase(this.account);

  final PanDriveAccount account;

  String get _origin {
    final uri = Uri.parse(_baseUrl);
    return '${uri.scheme}://${uri.authority}';
  }

  /// 服务地址（去掉尾部斜杠；WebDAV 的 dav 路径保留）
  String get _baseUrl {
    final t = account.url.trim();
    return t.endsWith('/') ? t.substring(0, t.length - 1) : t;
  }

  Map<String, String> get _headers {
    final h = <String, String>{
      'accept': '*/*',
      ...panParseHeaders(account.headers),
    };
    if (account.user.isNotEmpty) {
      final raw = '${account.user}:${account.pass}';
      h['authorization'] = 'Basic ${base64Encode(utf8.encode(raw))}';
    }
    return h;
  }

  Future<({int status, String body})> send(
    String method,
    Uri uri, {
    Map<String, String> headers = const {},
    String? body,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 12)
      // 局域网自签名 HTTPS：账号级开关（默认开）
      ..badCertificateCallback =
          account.allowSelfSigned ? (cert, host, port) => true : null;
    try {
      final req = await client.openUrl(method, uri).timeout(timeout);
      _headers.forEach(req.headers.set);
      headers.forEach(req.headers.set);
      if (body != null) {
        // HttpClientRequest 默认 latin1 编码，中文路径 JSON 直接 write 抛
        // Invalid argument (string): Contains invalid characters。
        // 一律 UTF-8 字节下发并钉 content-length。
        final bytes = utf8.encode(body);
        req.headers.contentLength = bytes.length;
        req.add(bytes);
      }
      final res = await req.close().timeout(timeout);
      final text = await res
          .transform(const Utf8Decoder(allowMalformed: true))
          .join()
          .timeout(timeout);
      return (status: res.statusCode, body: text);
    } on SocketException catch (e) {
      throw PanDriveException(_unreachableMessage(e), unreachable: true);
    } on HandshakeException {
      throw const PanDriveException('HTTPS 证书校验失败（可开启「容忍自签证书」）');
    } finally {
      client.close(force: true);
    }
  }

  /// 连不上友好提示（纯函数可测）：地址只留 scheme://host:port 防凭据入日志
  String _unreachableMessage(SocketException e) =>
      panUnreachableMessage(e.message, account.url);

  /// JSON 请求（content-type 由调用方给）
  Future<({int status, String body})> sendJson(
    String method,
    Uri uri, {
    Map<String, dynamic>? payload,
    Map<String, String> headers = const {},
  }) =>
      send(
        method,
        uri,
        headers: {
          'content-type': 'application/json; charset=utf-8',
          ...headers,
        },
        body: payload == null ? null : jsonEncode(payload),
      );

  /// 协议通用：`<base><apiPath>` 并保留 api_key 等 query
  Uri? uriOf(String apiPath, [Map<String, String> query = const {}]) {
    final uri = Uri.tryParse('$_origin$apiPath');
    if (uri == null) return null;
    if (query.isEmpty) return uri;
    return uri.replace(queryParameters: {...uri.queryParameters, ...query});
  }
}

// ===== WebDAV =====

class WebDavPanClient extends _HttpBase {
  WebDavPanClient(super.account);

  /// 服务端根路径 = 地址里的 dav 路径 + 起始目录
  @override
  String get rootPath {
    final base = Uri.parse(account.url).path;
    return _joinServerPath(base, account.root);
  }

  static String _joinServerPath(String base, String sub) {
    var b = base.trim();
    while (b.length > 1 && b.endsWith('/')) {
      b = b.substring(0, b.length - 1);
    }
    if (b == '/') b = '';
    var s = sub.trim();
    while (s.length > 1 && s.endsWith('/')) {
      s = s.substring(0, s.length - 1);
    }
    if (s == '/') s = '';
    if (s.isNotEmpty && !s.startsWith('/')) s = '/$s';
    final joined = '$b$s';
    return joined.isEmpty ? '/' : joined;
  }

  /// 服务端路径 → 带百分号编码的完整 URL
  Uri _uriOf(String path, {bool dir = false}) {
    var p = path.trim();
    if (p.isEmpty) p = '/';
    final encoded = p
        .split('/')
        .where((s) => s.isNotEmpty)
        .map(Uri.encodeComponent)
        .join('/');
    final tail = dir && encoded.isNotEmpty ? '/' : '';
    return Uri.parse('$_origin/$encoded$tail');
  }

  @override
  Future<void> test() async {
    final res = await send(
      'PROPFIND',
      _uriOf(rootPath, dir: true),
      headers: {'depth': '0', 'content-type': 'application/xml; charset=utf-8'},
      body: _propfindBody,
    );
    if (res.status != 207 && res.status != 200) {
      throw PanDriveException('WebDAV 返回 ${res.status}（检查地址与账号密码）');
    }
  }

  @override
  Future<List<PanEntry>> list(String dir) async {
    final target = dir.trim().isEmpty ? rootPath : dir.trim();
    final res = await send(
      'PROPFIND',
      _uriOf(target, dir: true),
      headers: {'depth': '1', 'content-type': 'application/xml; charset=utf-8'},
      body: _propfindBody,
    );
    if (res.status == 401) {
      throw const PanDriveException('用户名或密码错误（401）');
    }
    if (res.status != 207 && res.status != 200) {
      throw PanDriveException('WebDAV 目录读取失败（${res.status}）');
    }
    return parseWebDavMultiStatus(res.body, selfPath: target);
  }

  @override
  Future<PanPlay> play(PanEntry entry) async => PanPlay(
        url: _uriOf(entry.path).toString(),
        headers: {
          for (final e in _headers.entries)
            if (e.key == 'authorization') e.key: e.value,
        },
      );

  static const String _propfindBody = '<?xml version="1.0" encoding="utf-8"?>'
      '<d:propfind xmlns:d="DAV:"><d:prop>'
      '<d:resourcetype/><d:getcontentlength/>'
      '</d:prop></d:propfind>';
}

/// WebDAV 207 响应解析（纯函数，离线可测）。
/// [selfPath] = 本次请求目录（服务端绝对路径），用于剔除自身条目。
List<PanEntry> parseWebDavMultiStatus(
  String xmlText, {
  required String selfPath,
}) {
  if (xmlText.trim().isEmpty) return const [];
  XmlDocument doc;
  try {
    doc = XmlDocument.parse(xmlText);
  } catch (_) {
    throw const PanDriveException('WebDAV 返回内容无法解析（非 207 多状态）');
  }
  final self = _normPath(selfPath);
  final out = <PanEntry>[];
  for (final el in doc.descendants.whereType<XmlElement>()) {
    if (el.localName != 'response') continue;
    String href = '';
    var isDir = false;
    var size = 0;
    for (final child in el.descendants.whereType<XmlElement>()) {
      switch (child.localName) {
        case 'href':
          if (href.isEmpty) href = child.innerText.trim();
        case 'collection':
          isDir = true;
        case 'getcontentlength':
          size = int.tryParse(child.innerText.trim()) ?? size;
      }
    }
    if (href.isEmpty) continue;
    var path = href;
    if (href.startsWith('http')) {
      path = Uri.tryParse(href)?.path ?? '';
    }
    path = _decodePath(path);
    final norm = _normPath(path);
    if (norm.isEmpty || norm == self) continue;
    final name = panBaseName(norm);
    if (name.isEmpty) continue;
    out.add(PanEntry(name: name, path: norm, isDir: isDir, size: size));
  }
  return out;
}

String _decodePath(String raw) {
  try {
    return Uri.decodeFull(raw);
  } catch (_) {
    return raw;
  }
}

String _normPath(String raw) {
  var p = raw.trim();
  if (p.isEmpty) return '';
  if (!p.startsWith('/')) p = '/$p';
  while (p.length > 1 && p.endsWith('/')) {
    p = p.substring(0, p.length - 1);
  }
  return p;
}

// ===== Alist =====

class AlistPanClient extends _HttpBase {
  AlistPanClient(super.account);

  @override
  String get rootPath => panNormalizeDir(account.root);

  Map<String, String> get _authHeaders =>
      account.token.isEmpty ? const {} : {'authorization': account.token};

  @override
  Future<void> test() async {
    final uri = uriOf('/api/fs/list');
    if (uri == null) throw const PanDriveException('地址格式不正确');
    final res = await sendJson(
      'POST',
      uri,
      headers: _authHeaders,
      payload: {
        'path': rootPath,
        'password': account.dirPassword,
        'page': 1,
        'per_page': 1,
        'refresh': false,
      },
    );
    _ensureOk(res, 'Alist');
  }

  @override
  Future<List<PanEntry>> list(String dir) async {
    final target = dir.trim().isEmpty ? rootPath : dir.trim();
    final uri = uriOf('/api/fs/list');
    if (uri == null) throw const PanDriveException('地址格式不正确');
    final res = await sendJson(
      'POST',
      uri,
      headers: _authHeaders,
      payload: {
        'path': target,
        'password': account.dirPassword,
        'page': 1,
        'per_page': 0,
        'refresh': false,
      },
    );
    final json = _ensureOk(res, 'Alist');
    final data = json['data'];
    final content = data is Map ? data['content'] : null;
    if (content is! List) return const [];
    final out = <PanEntry>[];
    for (final item in content) {
      if (item is! Map) continue;
      final name = item['name']?.toString() ?? '';
      if (name.isEmpty) continue;
      final isDir = item['is_dir'] == true;
      final size = item['size'] is num ? (item['size'] as num).toInt() : 0;
      final thumbRaw = item['thumb']?.toString() ?? '';
      out.add(PanEntry(
        name: name,
        path: panJoinPath(target, name),
        isDir: isDir,
        size: size,
        thumb: thumbRaw.isEmpty
            ? ''
            : (thumbRaw.startsWith('http') ? thumbRaw : '$_origin$thumbRaw'),
      ));
    }
    return out;
  }

  @override
  Future<PanPlay> play(PanEntry entry) async {
    final uri = uriOf('/api/fs/get');
    if (uri == null) throw const PanDriveException('地址格式不正确');
    final res = await sendJson(
      'POST',
      uri,
      headers: _authHeaders,
      payload: {'path': entry.path, 'password': account.dirPassword},
    );
    final json = _ensureOk(res, 'Alist');
    final data = json['data'];
    final raw = data is Map ? data['raw_url']?.toString() ?? '' : '';
    if (raw.isEmpty) {
      throw const PanDriveException('Alist 未返回直链（目录密码或令牌可能不正确）');
    }
    final url = raw.startsWith('http') ? raw : '$_origin$raw';
    return PanPlay(url: url, headers: _authHeaders);
  }

  /// 统一校验 `code == 200`，失败按 message 抛
  Map<String, dynamic> _ensureOk(
    ({int status, String body}) res,
    String label,
  ) {
    final json = JsonUtils.parse(res.body);
    final code = json is Map ? json['code'] : null;
    final codeNum = code is num ? code.toInt() : int.tryParse('$code');
    if (res.status != 200 || codeNum != 200) {
      final msg = json is Map ? json['message']?.toString() ?? '' : '';
      throw PanDriveException(
        '$label 返回异常：${msg.isEmpty ? 'HTTP ${res.status}' : msg}',
      );
    }
    return Map<String, dynamic>.from(json as Map);
  }
}

// ===== Emby =====

class EmbyPanClient extends _HttpBase {
  EmbyPanClient(super.account);

  String? _userId;

  @override
  String get rootPath => '';

  Map<String, String> get _keyQuery =>
      account.token.isEmpty ? const {} : {'api_key': account.token};

  @override
  Future<void> test() async {
    final uri = uriOf('/System/Info/Public');
    if (uri == null) throw const PanDriveException('地址格式不正确');
    final res = await send('GET', uri);
    if (res.status != 200) {
      throw PanDriveException('Emby 返回 ${res.status}（检查地址）');
    }
    if (account.token.isEmpty) return;
    final users = await _fetchUserId();
    if (users == null) throw const PanDriveException('Emby 令牌无效（api_key 校验失败）');
  }

  Future<String?> _fetchUserId() async {
    if (_userId != null) return _userId;
    final uri = uriOf('/Users', {if (account.token.isNotEmpty) 'api_key': account.token});
    if (uri == null) return null;
    final res = await send('GET', uri);
    if (res.status != 200) return null;
    final list = JsonUtils.parse(res.body);
    if (list is List) {
      for (final item in list) {
        final id = item is Map ? item['Id']?.toString() ?? '' : '';
        if (id.isNotEmpty) return _userId = id;
      }
    }
    return null;
  }

  @override
  Future<List<PanEntry>> list(String dir) async {
    final parent = dir.trim();
    final uid = await _fetchUserId();
    final apiPath = uid == null ? '/Items' : '/Users/$uid/Items';
    final uri = uriOf(apiPath, {
      'ParentId': parent,
      'Recursive': 'false',
      'Fields': 'Path',
      'Limit': '2000',
      'SortBy': 'SortName',
      ..._keyQuery,
    });
    if (uri == null) throw const PanDriveException('地址格式不正确');
    final res = await send('GET', uri);
    if (res.status == 401 || res.status == 403) {
      throw const PanDriveException('Emby 拒绝访问（api_key 可能无效）');
    }
    if (res.status != 200) {
      throw PanDriveException('Emby 目录读取失败（${res.status}）');
    }
    final json = JsonUtils.parse(res.body);
    final items = json is Map ? json['Items'] : null;
    if (items is! List) return const [];
    final out = <PanEntry>[];
    for (final item in items) {
      if (item is! Map) continue;
      final id = item['Id']?.toString() ?? '';
      final name = item['Name']?.toString() ?? '';
      if (id.isEmpty || name.isEmpty) continue;
      final type = item['Type']?.toString() ?? '';
      final isDir = item['IsFolder'] == true ||
          type == 'Folder' ||
          type == 'CollectionFolder' ||
          type == 'Series' ||
          type == 'Season' ||
          type == 'BoxSet' ||
          type == 'MusicAlbum' ||
          type == 'MusicArtist' ||
          type == 'PhotoAlbum';
      out.add(PanEntry(
        name: name,
        path: id,
        isDir: isDir,
        thumb: '$_origin/Items/$id/Images/Primary${account.token.isEmpty ? '' : '?api_key=${account.token}'}',
      ));
    }
    return out;
  }

  @override
  Future<PanPlay> play(PanEntry entry) async {
    // /Items/{id}/Download 对音视频/原文件通用，静态直出（不转码）
    final uri = uriOf('/Items/${entry.path}/Download', _keyQuery);
    if (uri == null) throw const PanDriveException('地址格式不正确');
    return PanPlay(url: uri.toString());
  }
}
/// 网盘服务连不上提示（纯函数，离线可测）。
/// [raw] = SocketException.message；[url] = 账号地址（只取 origin 防凭据外泄）。
String panUnreachableMessage(String raw, String url) {
  final uri = Uri.tryParse(url.trim());
  final origin = uri == null || uri.host.isEmpty
      ? ''
      : '（${uri.scheme}://${uri.host}${uri.hasPort ? ':${uri.port}' : ''}）';
  final lower = raw.toLowerCase();
  if (lower.contains('connection refused')) {
    return '连不上网盘服务$origin：服务未启动或地址/端口不对';
  }
  if (lower.contains('failed host lookup') ||
      lower.contains('name or service not known') ||
      lower.contains('nodename nor servname')) {
    return '连不上网盘服务$origin：域名解析失败，检查地址与网络';
  }
  if (lower.contains('timed out') || lower.contains('timeout')) {
    return '连不上网盘服务$origin：连接超时，检查服务与网络';
  }
  return '连不上网盘服务$origin：$raw';
}

/// 请求体 UTF-8 字节（纯函数）：中文路径 JSON 不走 latin1 write。
List<int> panBodyUtf8Bytes(String body) => utf8.encode(body);
