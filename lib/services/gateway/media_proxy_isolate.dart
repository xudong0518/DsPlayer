import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:ds_player/services/gateway/hls_manifest_rewriter.dart';

/// mediaProxy 独立转发 isolate（docs/infra/PERF-AUDIT-2026-09-23.md B2-1 一期）。
///
/// 根修「本地代理播放时 MB/s 级 chunk 事件与 UI 帧竞争主 isolate」：转发层
/// 在独立 isolate 自建 HttpServer（127.0.0.1 动态端口），主网关 /mediaProxy
/// 一律 302 到本层——播放器直连转发，主 isolate 彻底退出数据面（proxy 路由
/// 与三引擎调用仍留主 isolate，二期再议）。
///
/// query 协议与主网关同构（url/headers/thread），转发逻辑 = 原
/// LocalGateway._handleMediaProxy/_mediaProxyThreaded 原样搬迁（对齐
/// drpy-node mediaProxy 基本盘：Range 透传/206/白名单头 + G6 多线程分段），
/// isolate 内自持共享 HttpClient 连接池（PERF B0-2 语义）。
abstract final class MediaProxyIsolate {
  static Isolate? _isolate;
  static int? _port;
  static Future<int>? _spawning;
  static int _epoch = 0; // shutdown 自增：spawn 在途时防「关停后复活」孤儿

  /// 转发层是否已拉起（诊断/进程页展示用，懒 spawn 语义不变）
  static bool get running => _isolate != null;

  /// 转发层端口（null = 尚未拉起）
  static int? get port => _port;

  /// 转发层端口（懒 spawn：首个 mediaProxy 请求才起 isolate）
  static Future<int> ensure() async {
    final p = _port;
    if (p != null) return p;
    final inflight = _spawning;
    if (inflight != null) return inflight;
    final f = _spawn();
    _spawning = f;
    try {
      return await f;
    } catch (_) {
      // spawn 失败/超时后清在途引用，下次可重新拉起而非永久复用失败 Future
      if (identical(_spawning, f)) _spawning = null;
      rethrow;
    }
  }

  static Future<int> _spawn() async {
    final myEpoch = _epoch;
    final ready = ReceivePort();
    final exited = ReceivePort();
    final iso = await Isolate.spawn(
      _mediaProxyEntry,
      ready.sendPort,
      onExit: exited.sendPort,
      errorsAreFatal: false,
      debugName: 'mediaProxy',
    );
    // bind 失败被 isolate 吞掉时 ready 永无消息：5s 超时兜底（否则
    // _spawning 永久滞留 → 后续全部 /mediaProxy 请求挂死且无 502）
    final port = await ready.first
        .timeout(const Duration(seconds: 5))
        .onError((e, _) => throw StateError('mediaProxy isolate 启动超时'))
        as int;
    if (myEpoch != _epoch) {
      // spawn 期间发生 shutdown：立即杀掉这个「关停后出生」的孤儿
      iso.kill(priority: Isolate.immediate);
      ready.close();
      exited.close();
      throw StateError('mediaProxy isolate 已关停');
    }
    _isolate = iso;
    // 崩溃/退出自愈：清引用，下次 ensure 重新 spawn（不关 ready——
    // 关了会让在途 await 挂死，超时兜底已覆盖）
    exited.listen((_) {
      if (myEpoch == _epoch) {
        _isolate = null;
        _port = null;
        _spawning = null;
      }
      exited.close();
    });
    _port = port;
    _spawning = null;
    return port;
  }

  static void shutdown() {
    _epoch++;
    _isolate?.kill(priority: Isolate.immediate);
    _isolate = null;
    _port = null;
    _spawning = null;
  }
}

/// 转发 isolate 入口：bind 回环动态端口 → 回传端口 → 逐请求转发
void _mediaProxyEntry(SendPort mainPort) {
  unawaited(() async {
    // 绑 0.0.0.0（非回环）：主网关语义含 LAN 设备消费（__mediaProxy 按
    // 请求 Host 拼基址），转发层必须同样 LAN 可达
    final server = await HttpServer.bind(InternetAddress.anyIPv4, 0);
    mainPort.send(server.port);
  // 连接池（PERF B0-2 语义搬迁）：HLS/分段每段复用，闲置 60s 回收
  final client = HttpClient()..idleTimeout = const Duration(seconds: 60);
    server.listen((req) {
      unawaited(() async {
        try {
          await _proxy(req, client);
        } catch (e) {
          _text(req, 502, 'mediaProxy failed: $e');
        }
      }());
    }, onError: (Object e) {
      // server 级错误：进程内日志面在主 isolate，这里静默（请求级已兜 502）
    });
  }());
}

Future<void> _proxy(HttpRequest req, HttpClient client) async {
  final q = req.uri.queryParameters;
  final url = q['url'] ?? '';
  if (url.isEmpty) return _text(req, 400, 'missing url');
  Map<String, String> baseHeaders = {};
  // 兼容外部 Go 协议的单数 `header` 参数（旧极速播放接口形态）与现有
  // 复数 `headers`（内置收口统一写复数）
  final rawHeaders = q['headers'] ?? q['header'];
  if (rawHeaders != null && rawHeaders.isNotEmpty) {
    try {
      final decoded = jsonDecode(rawHeaders);
      if (decoded is Map) {
        baseHeaders =
            decoded.map((k, v) => MapEntry(k.toString(), v.toString()));
      }
    } catch (_) {}
  }
  // UA 兜底 + 键归一（回归修复，原主网关 putIfAbsent 语义）：headers JSON
  // 里可能是大写 'User-Agent'（大小写敏感 Map），threaded 的非空断言靠
  // 小写键——统一剥大写键注入小写，缺省给移动 UA（Dart 默认 UA 会被
  // 不少 CDN 403）
  final ua = _firstHeader(baseHeaders, 'user-agent') ??
      'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 (KHTML, like '
          'Gecko) Chrome/120.0.0.0 Mobile Safari/537.36';
  baseHeaders
    ..removeWhere((k, _) => k.toLowerCase() == 'user-agent')
    ..['user-agent'] = ua;
  // 客户端 Range 透传（回归修复：原主网关实现有，迁移时丢失——缺它
  // seek/续播退化为整段重拉，严格播放器对「请求 206 收 200」直接报错）
  final upstreamHeaders = Map<String, String>.of(baseHeaders);
  final range = req.headers.value(HttpHeaders.rangeHeader);
  if (range != null) upstreamHeaders['Range'] = range;
  final hlsHint = q['hls'] == '1' || looksLikeHls(url: url);

  // HLS 清单：先拉取完整清单并改写分片/子清单地址（直链仍走下方分段链路）。
  // 显式 hls=1 / 网址含 m3u8 / 响应 Content-Type 含 mpegurl 任一命中即
  // 尝试；正文不是 #EXTM3U 时按普通响应原样回写。
  if (await _tryManifest(req, client, url, baseHeaders, hlsHint)) return;

  final thread = (int.tryParse(q['thread'] ?? '') ?? 1).clamp(1, 16);
  // 分块大小（字节）：单段 Range 长度上限；缺省/非法 = 按并发均分全长
  final chunk = int.tryParse(q['chunk'] ?? '') ?? 0;
  if (thread > 1) {
    final ok =
        await _threaded(req, url, upstreamHeaders, thread, client, chunk);
    if (ok) return;
    // 探测/分段失败（不支持 Range 等）→ 落回单线程 pipe
  }

  try {
    final rq = await client
        .openUrl('get', Uri.parse(url))
        .timeout(const Duration(seconds: 30));
    upstreamHeaders.forEach((k, v) => rq.headers.set(k, v));
    final resp = await rq.close();
    await _pipeResponse(req, resp);
  } catch (e) {
    _text(req, 502, 'mediaProxy failed: $e');
  }
}

/// HLS 清单抓取 + 改写；返回 true 表示已完整响应（含非清单原样回写）
Future<bool> _tryManifest(
  HttpRequest req,
  HttpClient client,
  String url,
  Map<String, String> baseHeaders,
  bool hlsHint,
) async {
  final uri = Uri.tryParse(url);
  if (uri == null || !uri.hasScheme) return false;
  var committed = false;
  HttpClientResponse? resp;
  try {
    final rq = await client
        .openUrl('get', uri)
        .timeout(const Duration(seconds: 30));
    baseHeaders.forEach((k, v) => rq.headers.set(k, v));
    resp = await rq.close().timeout(const Duration(seconds: 30));
    final ct = resp.headers.contentType?.mimeType ?? '';
    final candidate = hlsHint || looksLikeHls(url: url, contentType: ct);
    if (!candidate) {
      committed = true;
      await _pipeResponse(req, resp);
      return true;
    }
    final bytes =
        await _readBounded(resp, 8 * 1024 * 1024).timeout(const Duration(seconds: 30));
    var text = utf8.decode(bytes, allowMalformed: true);
    if (text.startsWith('\uFEFF')) text = text.substring(1);
    if (!text.trimLeft().startsWith('#EXTM3U')) {
      committed = true;
      req.response
        ..statusCode = resp.statusCode
        ..headers.set(
          HttpHeaders.contentTypeHeader,
          ct.isEmpty ? 'application/octet-stream' : ct,
        )
        ..contentLength = bytes.length
        ..add(bytes);
      await req.response.close();
      return true;
    }
    // 重定向后的最终清单地址作为相对引用基准
    var base = uri;
    for (final r in resp.redirects) {
      base = base.resolveUri(r.location);
    }
    var authority = req.headers.host ?? '127.0.0.1';
    final localPort = req.connectionInfo?.localPort;
    if (!authority.contains(':') && localPort != null) {
      authority = '$authority:$localPort';
    }
    final headerJson = jsonEncode(baseHeaders);
    final rewritten = rewriteHlsManifest(text, base, (absolute, hls) {
      final qs = 'url=${Uri.encodeComponent(absolute.toString())}'
          '&headers=${Uri.encodeComponent(headerJson)}'
          '&thread=1${hls ? '&hls=1' : ''}';
      return 'http://$authority/mediaProxy?$qs';
    });
    final out = utf8.encode(rewritten);
    committed = true;
    req.response
      ..statusCode = 200
      ..headers.set(
          HttpHeaders.contentTypeHeader, 'application/vnd.apple.mpegurl')
      ..headers.set(HttpHeaders.cacheControlHeader, 'no-store')
      ..headers.set(HttpHeaders.contentLengthHeader, '${out.length}')
      ..add(out);
    await req.response.close();
    return true;
  } catch (_) {
    // 已开始回写（pipe/响应提交后断开）不再让上层重复写同一响应
    if (committed) return true;
    return false; // 清单路径失败交给下方常规链路/错误处理
  }
}

/// 单线程直通：复制状态码与内容头后 pipe
Future<void> _pipeResponse(HttpRequest req, HttpClientResponse resp) async {
  final res = req.response..statusCode = resp.statusCode;
  for (final k in const [
    HttpHeaders.contentTypeHeader,
    HttpHeaders.contentLengthHeader,
    HttpHeaders.contentRangeHeader,
    HttpHeaders.acceptRangesHeader,
  ]) {
    final v = resp.headers.value(k);
    if (v != null) res.headers.set(k, v);
  }
  res.headers.set(
      HttpHeaders.acceptRangesHeader,
      resp.headers.value(HttpHeaders.acceptRangesHeader) ?? 'bytes');
  await resp.pipe(res);
}

/// 读取响应体（带上限，防异常大响应占满内存）
Future<List<int>> _readBounded(HttpClientResponse resp, int maxBytes) async {
  final out = <int>[];
  await for (final chunk in resp) {
    out.addAll(chunk);
    if (out.length >= maxBytes) break;
  }
  return out;
}

/// G6：多线程分段拉取（对齐 drpy-node chunk.js 语义；原样搬迁自主网关）。
/// [thread] = 并发窗口（同时在途的段请求数）；[chunkBytes] = 单段大小
/// 上限（>0 时按此切段、段数可多于并发，窗口滑动补发；<=0 时全长均分）。
Future<bool> _threaded(
  HttpRequest req,
  String url,
  Map<String, String> upstreamHeaders,
  int thread,
  HttpClient client,
  int chunkBytes,
) async {
  final uri = Uri.tryParse(url);
  if (uri == null || !uri.hasScheme) return false;
  try {
    // 1) 0-0 探测总长
    final probe = await client.openUrl('get', uri).timeout(const Duration(seconds: 15));
    probe.headers.set(HttpHeaders.userAgentHeader, upstreamHeaders['user-agent']!);
    probe.headers.set(HttpHeaders.rangeHeader, 'bytes=0-0');
    final probeResp = await probe.close();
    final probeRange = probeResp.headers.value(HttpHeaders.contentRangeHeader);
    await probeResp.listen(null).cancel();
    if (probeResp.statusCode != 206 || probeRange == null) {
      return false;
    }
    final total = int.tryParse(probeRange.split('/').last);
    if (total == null || total <= 0) return false;

    // 2) 计算本次范围（客户端 Range 起点/终点，缺省整个文件）
    final range = req.headers.value('range');
    var start = 0;
    var end = total - 1;
    if (range != null) {
      final m = RegExp(r'bytes=(\d*)-(\d*)').firstMatch(range);
      if (m != null) {
        if (m.group(1)!.isNotEmpty) start = int.parse(m.group(1)!);
        if (m.group(2)!.isNotEmpty) end = int.parse(m.group(2)!);
      }
    }
    if (end < start) return false;
    final length = end - start + 1;
    final segSize = chunkBytes > 0 ? chunkBytes : length ~/ thread;
    if (segSize < 1) return false;
    final segCount = (length + segSize - 1) ~/ segSize;

    // 3) 并发窗口发起段请求（响应头到达即挂起 body），按序消费：
    // 先填满窗口，消费一段补发一段，段数多于并发时也不全量挂起连接
    final inflight = <Future<HttpClientResponse>>[];
    var nextSeg = 0;
    Future<HttpClientResponse> launch(int i) async {
      final segStart = start + i * segSize;
      final segEnd =
          i == segCount - 1 ? end : segStart + segSize - 1;
      final rq = await client
          .openUrl('get', uri)
          .timeout(const Duration(seconds: 15));
      upstreamHeaders.forEach((k, v) => rq.headers.set(k, v));
      rq.headers.set(HttpHeaders.rangeHeader, 'bytes=$segStart-$segEnd');
      return rq.close();
    }

    try {
      while (nextSeg < segCount && inflight.length < thread) {
        inflight.add(launch(nextSeg++));
      }
      final first = await inflight.first;
      final res = req.response
        ..statusCode = 206
        ..headers.set(HttpHeaders.contentTypeHeader,
            first.headers.value(HttpHeaders.contentTypeHeader) ??
                'application/octet-stream')
        ..headers.set(HttpHeaders.contentRangeHeader, 'bytes $start-$end/$total')
        ..headers.set(HttpHeaders.acceptRangesHeader, 'bytes')
        ..contentLength = length;
      while (inflight.isNotEmpty) {
        final resp = await inflight.removeAt(0);
        if (nextSeg < segCount) inflight.add(launch(nextSeg++));
        await for (final chunk in resp) {
          res.add(chunk);
        }
      }
      await res.flush();
      await res.close();
      return true;
    } catch (e) {
      // 中途失败：断开已挂起的段连接，交给外层回退单线程
      for (final f in inflight) {
        f.then((r) => r.detachSocket())
            .then((s) => s.destroy())
            .catchError((_) {});
      }
      return false;
    }
  } catch (_) {
    return false;
  }
}

void _text(HttpRequest req, int status, String body) {
  req.response
    ..statusCode = status
    ..headers.contentType = ContentType.text
    ..write(body);
  unawaited(req.response.close());
}

/// 大小写不敏感取首个命中的头（Map 键精确匹配，JS 侧惯用大写驼峰）
String? _firstHeader(Map<String, String> headers, String lowerName) {
  for (final e in headers.entries) {
    if (e.key.toLowerCase() == lowerName) return e.value;
  }
  return null;
}
