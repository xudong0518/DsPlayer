import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:ds_player/services/plugin_center.dart';
import 'package:ds_player/utils/storage_pref.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;

/// 网关文件站（`/files`）与 WebDAV（`/dav`）——对齐 v1.3.8/v1.3.9 能力。
///
/// 设计取舍：
/// - **根固定为 `<网关前缀根>/dsplayer`**（Android = `/storage/emulated/0/dsplayer`，
///   桌面 = `<appSupport>/sdcard/dsplayer`），与本地源、插件、服务目录同构；
/// - **开关是内存态**：文件站/WebDAV 每次重启应用默认关闭（WebDAV 开着等于
///   同网段任何人可读写该目录，不能记忆）；
/// - 文件站接口统一走 MCP 访问码（`Pref.mcpToken`）：页面首次访问填一次，
///   存 localStorage；WebDAV 按参考行为匿名可读（仅建议可信局域网）；
/// - `cache/`、`.trash/` 为受保护目录：只读不可删改（回收站自身不进回收站）。
abstract final class FileStation {
  FileStation._();

  /// 文件站开关（`/files`）。重启默认关。
  static bool filesEnabled = false;

  /// WebDAV 开关（`/dav`）。重启默认关。
  static bool davEnabled = false;

  /// 根目录（由 [LocalGateway.start] 于根初始化后注入，恒带尾斜杠）
  static String root = '';

  /// 受保护目录（相对根的顶层名）：只读
  static const protectedDirs = {'cache', '.trash', 'plugins'};

  static bool matches(String path) =>
      path == '/files' || path.startsWith('/files/');

  static bool davMatches(String path) => path == '/dav' || path.startsWith('/dav/');

  // ============ 文件站 ============

  static Future<void> handle(HttpRequest req) async {
    if (!filesEnabled) {
      _text(req, 403, '文件站未开启：设置 → 网络与解析 → 局域网访问 → 网关文件管理');
      return;
    }
    final path = req.uri.path;
    if (path == '/files' || path == '/files/' || path == '/files/index.html') {
      await _servePage(req);
      return;
    }
    if (!path.startsWith('/files/api/')) {
      _text(req, 404, 'not found');
      return;
    }
    if (!_codeOk(req)) {
      _text(req, 401, '访问码错误');
      return;
    }
    final api = path.substring('/files/api/'.length);
    try {
      switch (api) {
        case 'list':
          await _apiList(req);
        case 'read':
          await _apiRead(req);
        case 'write':
          await _apiWrite(req);
        case 'mkdir':
          await _apiMkdir(req);
        case 'rename':
          await _apiRename(req);
        case 'delete':
          await _apiDelete(req);
        case 'download':
          await _apiDownload(req);
        case 'upload':
          await _apiUpload(req);
        case 'zip':
          await _apiZip(req);
        case 'install':
          await _apiInstall(req);
        case 'switch':
          await _apiSwitch(req);
        case 'state':
          _json(req, 200, {
            'files': filesEnabled,
            'dav': davEnabled,
            'root': root,
          });
        default:
          _text(req, 404, 'unknown api: $api');
      }
    } catch (e) {
      _text(req, 500, '文件站错误: $e');
    }
  }

  static Future<void> _servePage(HttpRequest req) async {
    req.response.headers.set(
      HttpHeaders.contentTypeHeader,
      'text/html; charset=utf-8',
    );
    req.response.write(await rootBundle.loadString('assets/web/files/index.html'));
  }

  /// 访问码校验：query `code` 或请求头 `x-ds-code` 等于 MCP 访问码
  static bool _codeOk(HttpRequest req) {
    final token = Pref.mcpToken;
    if (token.isEmpty) return false;
    final given = req.uri.queryParameters['code'] ??
        req.headers.value('x-ds-code') ??
        '';
    return given == token;
  }

  /// 相对路径 → 文件系统路径（栈式消解 `..`，受保护目录返回 null）
  static String? _resolve(String rel, {bool mustExist = false}) {
    final buf = <String>[];
    for (final seg in rel.replaceAll('\\', '/').split('/')) {
      if (seg.isEmpty || seg == '.') continue;
      if (seg == '..') {
        if (buf.isNotEmpty) buf.removeLast();
        continue;
      }
      buf.add(seg);
    }
    if (buf.isNotEmpty && protectedDirs.contains(buf.first)) return null;
    final full = '$root${buf.join('/')}';
    if (mustExist && !File(full).existsSync() && !Directory(full).existsSync()) {
      return null;
    }
    return full;
  }

  static String _rel(String full) =>
      full.startsWith(root) ? '/${full.substring(root.length)}' : '/';

  static Future<Map<String, dynamic>> _body(HttpRequest req) async {
    final raw = await utf8.decoder.bind(req).join();
    if (raw.isEmpty) return const {};
    final v = jsonDecode(raw);
    return v is Map ? v.cast<String, dynamic>() : const {};
  }

  static Future<void> _apiList(HttpRequest req) async {
    final rel = req.uri.queryParameters['path'] ?? '/';
    final full = _resolve(rel, mustExist: true);
    if (full == null) {
      _text(req, 404, '路径不存在或受保护');
      return;
    }
    final dir = Directory(full);
    if (!dir.existsSync()) {
      _text(req, 400, '不是目录');
      return;
    }
    final entries = <Map<String, dynamic>>[];
    for (final e in dir.listSync(followLinks: false)) {
      final name = e.path.split(Platform.pathSeparator).last;
      final isDir = e is Directory;
      final st = e.statSync();
      entries.add({
        'name': name,
        'dir': isDir,
        'size': isDir ? 0 : st.size,
        'mtime': st.modified.millisecondsSinceEpoch,
      });
    }
    entries.sort((a, b) {
      final ad = a['dir'] == true ? 0 : 1;
      final bd = b['dir'] == true ? 0 : 1;
      if (ad != bd) return ad - bd;
      return (a['name'] as String)
          .toLowerCase()
          .compareTo((b['name'] as String).toLowerCase());
    });
    _json(req, 200, {'path': _rel(full), 'entries': entries});
  }

  static Future<void> _apiRead(HttpRequest req) async {
    final full = _resolve(req.uri.queryParameters['path'] ?? '', mustExist: true);
    if (full == null || !File(full).existsSync()) {
      _text(req, 404, '文件不存在');
      return;
    }
    final f = File(full);
    if (f.lengthSync() > 2 << 20) {
      _text(req, 413, '文件超过 2MB，请下载后编辑');
      return;
    }
    _json(req, 200, {'path': _rel(full), 'content': await f.readAsString()});
  }

  static Future<void> _apiWrite(HttpRequest req) async {
    final body = await _body(req);
    final rel = (body['path'] ?? '').toString();
    final full = _resolve(rel);
    if (full == null) {
      _text(req, 403, '路径受保护');
      return;
    }
    await File(full).writeAsString((body['content'] ?? '').toString());
    _text(req, 200, 'ok');
  }

  static Future<void> _apiMkdir(HttpRequest req) async {
    final body = await _body(req);
    final full = _resolve((body['path'] ?? '').toString());
    if (full == null) {
      _text(req, 403, '路径受保护');
      return;
    }
    Directory(full).createSync(recursive: true);
    _text(req, 200, 'ok');
  }

  static Future<void> _apiRename(HttpRequest req) async {
    final body = await _body(req);
    final from = _resolve((body['path'] ?? '').toString(), mustExist: true);
    final to = _resolve((body['to'] ?? '').toString());
    if (from == null || to == null) {
      _text(req, 403, '路径受保护或不存在');
      return;
    }
    if (FileSystemEntity.isDirectorySync(from)) {
      Directory(from).renameSync(to);
    } else {
      File(from).renameSync(to);
    }
    _text(req, 200, 'ok');
  }

  /// 删除 = 移入 `.trash/<时间戳>/<原名>`（30 天保留由用户在文件站清空）
  static Future<void> _apiDelete(HttpRequest req) async {
    final body = await _body(req);
    final from = _resolve((body['path'] ?? '').toString(), mustExist: true);
    if (from == null) {
      _text(req, 403, '路径受保护或不存在');
      return;
    }
    final trash =
        Directory('$root.trash/${DateTime.now().millisecondsSinceEpoch}')
          ..createSync(recursive: true);
    final name = from.split(Platform.pathSeparator).last;
    if (FileSystemEntity.isDirectorySync(from)) {
      Directory(from).renameSync('${trash.path}/$name');
    } else {
      File(from).renameSync('${trash.path}/$name');
    }
    _text(req, 200, 'ok');
  }

  static Future<void> _apiDownload(HttpRequest req) async {
    final full = _resolve(req.uri.queryParameters['path'] ?? '', mustExist: true);
    if (full == null || !File(full).existsSync()) {
      _text(req, 404, '文件不存在');
      return;
    }
    final f = File(full);
    final name = full.split(Platform.pathSeparator).last;
    req.response.headers
      ..set(
        'content-disposition',
        'attachment; filename="${Uri.encodeComponent(name)}"',
      )
      ..set(HttpHeaders.contentTypeHeader, 'application/octet-stream')
      ..contentLength = f.lengthSync();
    await f.openRead().pipe(req.response);
  }

  static Future<void> _apiUpload(HttpRequest req) async {
    final dirRel = req.uri.queryParameters['dir'] ?? '/';
    final name = req.uri.queryParameters['name'] ?? '';
    if (name.isEmpty || name.contains('/') || name.contains(r'\')) {
      _text(req, 400, '文件名非法');
      return;
    }
    final dir = _resolve(dirRel);
    if (dir == null) {
      _text(req, 403, '路径受保护');
      return;
    }
    Directory(dir).createSync(recursive: true);
    final f = File('$dir/$name');
    final sink = f.openWrite();
    try {
      await sink.addStream(req);
    } finally {
      await sink.flush();
      await sink.close();
    }
    _text(req, 200, 'ok:${await f.length()}');
  }

  /// 目录打包下载（内存 zip；面板用途，单目录体积可控）
  static Future<void> _apiZip(HttpRequest req) async {
    final full = _resolve(req.uri.queryParameters['path'] ?? '', mustExist: true);
    if (full == null || !Directory(full).existsSync()) {
      _text(req, 404, '目录不存在');
      return;
    }
    final archive = Archive();
    void walk(Directory d, String prefix) {
      for (final e in d.listSync(followLinks: false)) {
        final name = e.path.split(Platform.pathSeparator).last;
        if (e is Directory) {
          walk(e, '$prefix$name/');
        } else if (e is File) {
          archive.addFile(ArchiveFile('$prefix$name', e.lengthSync(), e.readAsBytesSync()));
        }
      }
    }

    final base = full.split(Platform.pathSeparator).last;
    walk(Directory(full), '$base/');
    final bytes = ZipEncoder().encode(archive);
    req.response.headers
      ..set(HttpHeaders.contentTypeHeader, 'application/zip')
      ..set(
        'content-disposition',
        'attachment; filename="${Uri.encodeComponent(base)}.zip"',
      )
      ..contentLength = bytes.length;
    req.response.add(bytes);
    await req.response.close();
  }

  /// 快捷安装：复用插件中心预检 + 安装（zip/apk/json 首次预检再执行）
  static Future<void> _apiInstall(HttpRequest req) async {
    final body = await _body(req);
    final full = _resolve((body['path'] ?? '').toString(), mustExist: true);
    if (full == null || !File(full).existsSync()) {
      _text(req, 404, '文件不存在');
      return;
    }
    final inspect = await PluginCenter.inspectImport(full);
    if (inspect == null) {
      _text(req, 400, '无法识别的包（不是有效的插件/源/服务包）');
      return;
    }
    if (inspect.kind == PluginImportKind.apkOnly) {
      _text(req, 409, 'APK 直装型需在设备上点击安装（请用文件管理器打开）');
      return;
    }
    if (inspect.kind == PluginImportKind.bundlePack) {
      _text(req, 409, '插件整合包请解压后逐个安装，不支持整包导入');
      return;
    }
    if (inspect.kind == PluginImportKind.vpmPack) {
      // VPM 模块需设备上确认签名信任，快捷安装通道不跳过信任直装
      _text(req, 409, 'VPM 模块包需在设备上确认签名信任，请在插件中心「模块」页导入');
      return;
    }
    final r = await PluginCenter.installFromFile(full);
    _text(req, 200, '已安装：${r.name.isEmpty ? '组件' : r.name} ${r.version}');
  }

  static Future<void> _apiSwitch(HttpRequest req) async {
    final body = await _body(req);
    final files = body['files'];
    final dav = body['dav'];
    if (files is bool) filesEnabled = files;
    if (dav is bool) davEnabled = dav;
    debugPrint('[files] switch files=$filesEnabled dav=$davEnabled');
    _json(req, 200, {'files': filesEnabled, 'dav': davEnabled});
  }

  // ============ WebDAV ============

  static Future<void> handleDav(HttpRequest req) async {
    if (!davEnabled) {
      _text(req, 403, 'WebDAV 未开启（设置 → 网络与解析 → 局域网访问 → 网关 WebDAV）');
      return;
    }
    // /dav/<相对路径>；pathSegments 已解码
    final segs = req.uri.pathSegments.skip(1).toList();
    final rel = segs.join('/');
    final full = _resolve(rel);
    if (full == null) {
      _text(req, 403, '受保护目录只读');
      return;
    }
    switch (req.method) {
      case 'OPTIONS':
        req.response.headers.set('DAV', '1, 2');
        req.response.headers.set(
          'Allow',
          'OPTIONS, GET, HEAD, PUT, DELETE, PROPFIND, MKCOL, MOVE, COPY, LOCK, UNLOCK, PROPPATCH',
        );
        req.response.statusCode = 200;
        await req.response.close();
      case 'PROPFIND':
        await _davPropfind(req, full, rel);
      case 'GET':
      case 'HEAD':
        await _davGet(req, full);
      case 'PUT':
        await _davPut(req, full);
      case 'DELETE':
        await _davDelete(req, full);
      case 'MKCOL':
        Directory(full).createSync(recursive: true);
        req.response.statusCode = 201;
        await req.response.close();
      case 'MOVE':
      case 'COPY':
        await _davMoveCopy(req, full, copy: req.method == 'COPY');
      case 'LOCK':
        req.response.headers.set(
          HttpHeaders.contentTypeHeader,
          'application/xml; charset=utf-8',
        );
        req.response.write(
          '<?xml version="1.0" encoding="utf-8"?>'
          '<D:prop xmlns:D="DAV:"><D:lockdiscovery><D:activelock>'
          '<D:locktype><D:write/></D:locktype>'
          '<D:lockscope><D:exclusive/></D:lockscope>'
          '<D:depth>infinity</D:depth>'
          '<D:timeout>Second-3600</D:timeout>'
          '<D:locktoken><D:href>opaquelocktoken:dsplayer</D:href></D:locktoken>'
          '</D:activelock></D:lockdiscovery></D:prop>',
        );
        await req.response.close();
      case 'UNLOCK':
      case 'PROPPATCH':
        req.response.statusCode = 200;
        await req.response.close();
      default:
        req.response.statusCode = 405;
        await req.response.close();
    }
  }

  static String _xmlEsc(String s) => s
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;');

  static String _href(String rel, {bool dir = false}) {
    final enc = rel
        .split('/')
        .where((s) => s.isNotEmpty)
        .map(Uri.encodeComponent)
        .join('/');
    final base = '/dav${enc.isEmpty ? '' : '/$enc'}';
    return dir ? '$base/' : base;
  }

  static String _propEntry(String href, FileSystemEntity e) {
    final isDir = e is Directory;
    final st = e.statSync();
    final mtime = st.modified.toUtc().toIso8601String();
    final len = isDir ? 0 : st.size;
    return '<D:response><D:href>${_xmlEsc(href)}</D:href><D:propstat>'
        '<D:prop>'
        '<D:displayname>${_xmlEsc(e.path.split(Platform.pathSeparator).last)}</D:displayname>'
        '<D:resourcetype>${isDir ? '<D:collection/>' : ''}</D:resourcetype>'
        '<D:getcontentlength>$len</D:getcontentlength>'
        '<D:getlastmodified>$mtime</D:getlastmodified>'
        '</D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>';
  }

  static Future<void> _davPropfind(
    HttpRequest req,
    String full,
    String rel,
  ) async {
    final exists =
        File(full).existsSync() || Directory(full).existsSync();
    if (!exists) {
      _text(req, 404, 'not found');
      return;
    }
    final buf = StringBuffer(
      '<?xml version="1.0" encoding="utf-8"?><D:multistatus xmlns:D="DAV:">',
    );
    final entity = FileSystemEntity.isDirectorySync(full)
        ? Directory(full)
        : File(full);
    buf.write(_propEntry(_href(rel, dir: entity is Directory), entity));
    final depth = req.headers.value('depth') ?? '1';
    if (entity is Directory && depth != '0') {
      for (final e in entity.listSync(followLinks: false)) {
        final name = e.path.split(Platform.pathSeparator).last;
        final childRel = rel.isEmpty ? name : '$rel/$name';
        buf.write(_propEntry(_href(childRel, dir: e is Directory), e));
      }
    }
    buf.write('</D:multistatus>');
    req.response.headers.set(
      HttpHeaders.contentTypeHeader,
      'application/xml; charset=utf-8',
    );
    req.response.statusCode = 207;
    req.response.write(buf.toString());
    await req.response.close();
  }

  static Future<void> _davGet(HttpRequest req, String full) async {
    final f = File(full);
    if (!f.existsSync()) {
      _text(req, 404, 'not found');
      return;
    }
    req.response.headers.contentLength = f.lengthSync();
    if (req.method == 'HEAD') {
      await req.response.close();
      return;
    }
    await f.openRead().pipe(req.response);
  }

  static Future<void> _davPut(HttpRequest req, String full) async {
    final f = File(full);
    f.parent.createSync(recursive: true);
    final existed = f.existsSync();
    final sink = f.openWrite();
    try {
      await sink.addStream(req);
    } finally {
      await sink.flush();
      await sink.close();
    }
    req.response.statusCode = existed ? 204 : 201;
    await req.response.close();
  }

  static Future<void> _davDelete(HttpRequest req, String full) async {
    if (File(full).existsSync()) {
      File(full).deleteSync();
    } else if (Directory(full).existsSync()) {
      Directory(full).deleteSync(recursive: true);
    } else {
      req.response.statusCode = 404;
      await req.response.close();
      return;
    }
    req.response.statusCode = 204;
    await req.response.close();
  }

  static Future<void> _davMoveCopy(
    HttpRequest req,
    String full, {
    required bool copy,
  }) async {
    final dest = req.headers.value('destination');
    if (dest == null || dest.isEmpty) {
      _text(req, 400, 'missing Destination');
      return;
    }
    final uri = Uri.tryParse(dest);
    if (uri == null) {
      _text(req, 400, 'bad Destination');
      return;
    }
    final prefix = uri.pathSegments.isNotEmpty ? uri.pathSegments.first : '';
    if (prefix != 'dav') {
      _text(req, 400, 'Destination 必须在本网关 /dav 下');
      return;
    }
    final targetRel = uri.pathSegments.skip(1).join('/');
    final target = _resolve(targetRel);
    if (target == null) {
      _text(req, 403, '目标受保护');
      return;
    }
    if (!File(full).existsSync() && !Directory(full).existsSync()) {
      _text(req, 404, 'source not found');
      return;
    }
    if (!copy) {
      if (FileSystemEntity.isDirectorySync(full)) {
        Directory(full).renameSync(target);
      } else {
        File(full).renameSync(target);
      }
    } else if (FileSystemEntity.isDirectorySync(full)) {
      _copyDir(Directory(full), Directory(target));
    } else {
      File(full).copySync(target);
    }
    req.response.statusCode = 201;
    await req.response.close();
  }

  static void _copyDir(Directory src, Directory dst) {
    dst.createSync(recursive: true);
    for (final e in src.listSync(followLinks: false)) {
      final name = e.path.split(Platform.pathSeparator).last;
      if (e is Directory) {
        _copyDir(e, Directory('${dst.path}/$name'));
      } else if (e is File) {
        e.copySync('${dst.path}/$name');
      }
    }
  }

  // ============ 响应工具 ============

  static void _text(HttpRequest req, int code, String body) {
    req.response.statusCode = code;
    req.response.headers.set(
      HttpHeaders.contentTypeHeader,
      'text/plain; charset=utf-8',
    );
    req.response.write(body);
    req.response.close();
  }

  static void _json(HttpRequest req, int code, Object body) {
    req.response.statusCode = code;
    req.response.headers.set(
      HttpHeaders.contentTypeHeader,
      'application/json; charset=utf-8',
    );
    req.response.write(jsonEncode(body));
    req.response.close();
  }
}

/// 文件站/WebDAV 的根（设置页展示用；由 LocalGateway.start 注入）
String get fileStationRoot => FileStation.root;