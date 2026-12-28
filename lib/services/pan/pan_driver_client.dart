/// 本机 pan-driver 服务 HTTP 客户端（市场服务 svc-mkt-pan-driver）。
///
/// 契约与 `pan-driver 1.0.1` 对齐：`/health` 公开；其余接口带
/// `Authorization: Bearer <token>`（令牌由服务启动时写到
/// `<PAN_DRIVER_DATA>/token`，环境变量 `PAN_DRIVER_TOKEN` 优先）。
/// 凭据只在内存/本机 setting box 流转，错误信息与日志不打印 token。
library;

import 'dart:async';
import 'dart:convert' show utf8;
import 'dart:io';

import 'package:ds_player/services/binary_plugin/service_manager.dart';
import 'package:ds_player/services/binary_plugin/service_model.dart';
import 'package:ds_player/utils/json_utils.dart';

/// 市场网盘驱动服务在 [ServiceManager] 里的固定 id
const String panDriverServiceId = 'svc-mkt-pan-driver';
const int panDriverDefaultPort = 5870;

class PanDriverEndpoint {
  const PanDriverEndpoint({
    required this.baseUrl,
    required this.token,
    required this.port,
  });

  final String baseUrl;
  final String token;
  final int port;
}

class PanDriverException implements Exception {
  const PanDriverException(
    this.message, {
    this.code = '',
    this.statusCode = 0,
    this.web,
  });

  final String message;
  final String code;
  final int statusCode;

  /// HTTP 409 NeedWeb 时服务端带回的 web descriptor（含 flowId）
  final Map<String, dynamic>? web;

  bool get needWeb => web != null;

  @override
  String toString() => message;
}

/// 驱动元数据（`/drives` 返回项）
class PanDriverDrive {
  const PanDriverDrive({
    required this.id,
    required this.label,
    this.version = '',
    this.loginModes = const [],
    this.supportsShare = true,
    this.probeable = false,
    this.webLogin,
  });

  final String id;
  final String label;
  final String version;
  final List<String> loginModes;
  final bool supportsShare;
  final bool probeable;

  /// 网页登录描述符（url / allowedHosts / capture / readyWhen / script ...）
  final Map<String, dynamic>? webLogin;

  static PanDriverDrive? fromMap(Map<String, dynamic> map) {
    final id = map['id'];
    if (id is! String || id.isEmpty) return null;
    final modes = map['loginModes'];
    final web = map['webLogin'];
    return PanDriverDrive(
      id: id,
      label: map['label'] is String ? map['label'] as String : id,
      version: map['version'] is String ? map['version'] as String : '',
      loginModes: modes is List
          ? [for (final m in modes) if (m is String) m]
          : const [],
      supportsShare: map['supportsShare'] != false,
      probeable: map['probeable'] == true,
      webLogin: web is Map ? Map<String, dynamic>.from(web) : null,
    );
  }
}

/// 登录状态机的一步（login/start 或 login/poll 返回）
class PanLoginStep {
  const PanLoginStep({
    required this.kind,
    this.flowId = '',
    this.message = '',
    this.web,
    this.credentials = const {},
    this.accountName = '',
    this.mobile = '',
    this.content = '',
    this.image = '',
    this.expiresAt = 0,
    this.pollMs = 2000,
    this.pending = false,
    this.raw = const {},
  });

  /// done / web / sms / qrcode / password / captcha
  final String kind;
  final String flowId;
  final String message;
  final Map<String, dynamic>? web;
  final Map<String, dynamic> credentials;
  final String accountName;
  final String mobile;
  final String content;
  final String image;
  final int expiresAt;
  final int pollMs;
  final bool pending;
  final Map<String, dynamic> raw;

  bool get isDone => kind == 'done';
  bool get isWeb => kind == 'web';
  bool get isQr => kind == 'qrcode';
  bool get isSms => kind == 'sms';
  bool get isPassword => kind == 'password';
  bool get isCaptcha => kind == 'captcha';

  factory PanLoginStep.fromMap(
    Map<String, dynamic> map, {
    String fallbackFlowId = '',
  }) {
    final webRaw = map['web'];
    final credRaw = map['credentials'];
    final accRaw = map['account'];
    final flow = map['flowId'];
    return PanLoginStep(
      kind: map['kind'] is String ? map['kind'] as String : '',
      flowId: flow is String && flow.isNotEmpty ? flow : fallbackFlowId,
      message: map['message'] is String ? map['message'] as String : '',
      web: webRaw is Map ? Map<String, dynamic>.from(webRaw) : null,
      credentials:
          credRaw is Map ? Map<String, dynamic>.from(credRaw) : const {},
      accountName: accRaw is Map && accRaw['name'] is String
          ? accRaw['name'] as String
          : '',
      mobile: map['mobile'] is String ? map['mobile'] as String : '',
      content: map['content'] is String ? map['content'] as String : '',
      image: map['image'] is String ? map['image'] as String : '',
      expiresAt: map['expiresAt'] is int ? map['expiresAt'] as int : 0,
      pollMs: map['pollMs'] is int && (map['pollMs'] as int) > 0
          ? map['pollMs'] as int
          : 2000,
      pending: map['pending'] == true,
      raw: Map<String, dynamic>.from(map),
    );
  }
}

class PanProbeResult {
  const PanProbeResult({
    required this.ok,
    this.accountName = '',
    this.authPatch = const {},
  });

  final bool ok;
  final String accountName;
  final Map<String, dynamic> authPatch;
}

class PanDriverClient {
  PanDriverClient({PanDriverEndpoint? endpoint}) : _fixed = endpoint;

  /// 生产默认客户端：每次请求按 service 配置解析端口与令牌文件
  static final PanDriverClient instance = PanDriverClient();

  final PanDriverEndpoint? _fixed;

  static Future<PanDriverEndpoint?> resolveEndpoint() async {
    try {
      await ServiceManager.ensureLoaded();
      final c = ServiceManager.byId(panDriverServiceId);
      if (c == null) return null;
      final roots = await ServiceManager.resolveRoots();
      final env = <String, String>{
        for (final e in c.env.entries)
          e.key: expandPlaceholders(e.value, roots),
      };
      final port = int.tryParse(env['PORT'] ?? '') ??
          c.resolvePort() ??
          panDriverDefaultPort;
      final dataDir = env['PAN_DRIVER_DATA'] ?? '${roots.filesDir}/pan-driver';
      var token = (env['PAN_DRIVER_TOKEN'] ?? '').trim();
      if (token.isEmpty) {
        try {
          final f = File('$dataDir/token');
          if (f.existsSync()) token = f.readAsStringSync().trim();
        } catch (_) {}
      }
      return PanDriverEndpoint(
        baseUrl: 'http://127.0.0.1:$port',
        token: token,
        port: port,
      );
    } catch (_) {
      return null;
    }
  }

  Future<PanDriverEndpoint?> _endpoint() async =>
      _fixed ?? await resolveEndpoint();

  /// 公开探活：服务未安装/未启动返回 false
  Future<bool> isHealthy({Duration timeout = const Duration(seconds: 2)}) async {
    final ep = await _endpoint();
    if (ep == null) return false;
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      final req = await client
          .getUrl(Uri.parse('${ep.baseUrl}/health'))
          .timeout(timeout);
      final res = await req.close().timeout(timeout);
      await res.drain<void>();
      return res.statusCode == 200;
    } catch (_) {
      return false;
    } finally {
      client.close(force: true);
    }
  }

  Future<List<PanDriverDrive>> drives() async {
    final data = await _request('GET', '/drives');
    if (data is! List) {
      throw const PanDriverException('网盘驱动返回的网盘列表格式无效');
    }
    final out = <PanDriverDrive>[];
    for (final item in data) {
      if (item is Map) {
        final d = PanDriverDrive.fromMap(Map<String, dynamic>.from(item));
        if (d != null) out.add(d);
      }
    }
    return out;
  }

  Future<PanLoginStep> loginStart(
    String driveId,
    String mode, {
    Map<String, dynamic> input = const {},
  }) =>
      _loginCall('/drives/$driveId/login/start', {
        'mode': mode,
        'input': input,
      });

  Future<PanLoginStep> loginPoll(
    String driveId,
    String flowId, {
    Map<String, dynamic> input = const {},
  }) =>
      _loginCall('/drives/$driveId/login/poll', {
        'flowId': flowId,
        'input': input,
      });

  Future<PanLoginStep> _loginCall(
    String path,
    Map<String, dynamic> body,
  ) async {
    try {
      final data = await _request('POST', path, body: body);
      if (data is! Map) {
        throw const PanDriverException('网盘驱动返回的登录状态格式无效');
      }
      return PanLoginStep.fromMap(
        Map<String, dynamic>.from(data),
        fallbackFlowId: body['flowId'] is String ? body['flowId'] as String : '',
      );
    } on PanDriverException catch (e) {
      final web = e.web;
      if (web != null) {
        return PanLoginStep(
          kind: 'web',
          flowId: web['flowId'] is String
              ? web['flowId'] as String
              : (body['flowId'] is String ? body['flowId'] as String : ''),
          message: e.message,
          web: web,
        );
      }
      rethrow;
    }
  }

  Future<PanProbeResult> probe(
    String driveId,
    Map<String, dynamic>? auth,
  ) async {
    final data = await _request('POST', '/drives/$driveId/probe', body: {
      'auth': auth,
    });
    if (data is! Map) {
      throw const PanDriverException('网盘驱动返回的校验结果格式无效');
    }
    final acc = data['account'];
    final patch = data['authPatch'];
    return PanProbeResult(
      ok: data['ok'] != false,
      accountName: acc is Map && acc['name'] is String
          ? acc['name'] as String
          : '',
      authPatch:
          patch is Map ? Map<String, dynamic>.from(patch) : const {},
    );
  }

  /// 分享解析：返回 `{share, files, authPatch}`
  Future<Map<String, dynamic>> shareResolve(
    String type,
    String url, {
    String password = '',
    Map<String, dynamic>? auth,
    Map<String, dynamic>? webResult,
  }) =>
      _panShare('share/resolve', {
        'type': type,
        'url': url,
        'password': password,
        'auth': auth,
        'webResult': ?webResult,
      });

  /// 分享目录列表：返回 `{files, authPatch}`
  Future<Map<String, dynamic>> shareList(
    String type, {
    required Map<String, dynamic> share,
    String parent = '',
    Map<String, dynamic>? auth,
  }) =>
      _panShare('share/list', {
        'type': type,
        'share': share,
        'parent': parent,
        'auth': auth,
      });

  /// 分享单文件取直链：返回 `{url, headers, fileName, ...}`
  Future<Map<String, dynamic>> shareFileUrl(
    String type, {
    required Map<String, dynamic> share,
    required Map<String, dynamic> file,
    Map<String, dynamic>? auth,
    bool forPlayback = true,
  }) =>
      _panShare('share/file_url', {
        'type': type,
        'share': share,
        'file': file,
        'auth': auth,
        'forPlayback': forPlayback,
      });

  Future<Map<String, dynamic>> _panShare(
    String action,
    Map<String, dynamic> body,
  ) async {
    final data = await _request('POST', '/pan/$action', body: body);
    if (data is! Map) {
      throw const PanDriverException('网盘驱动返回的数据格式无效');
    }
    return Map<String, dynamic>.from(data);
  }

  /// 清理临时转存目录（失败静默：不阻断播放）
  Future<void> cleanup(String token) async {
    if (token.isEmpty) return;
    try {
      await _request('POST', '/pan/cleanup', body: {'token': token});
    } catch (_) {}
  }

  /// 传输失败自愈钩子（由 PanDriverGuard.install 注册）。
  /// 本机 pan-driver 是随 App 生死的子进程，退后台一段时间再回来常已被
  /// 系统回收：此时 `/drives`、`/login/start`、分享解析/取直链都会撞
  /// connect_failed / token_missing。回调负责把服务重新拉起，随后这里
  /// 自动重试一次，用户无感，不必先手动点「刷新 / 一键修复」。
  static Future<void> Function()? onTransportFailure;

  static bool _retryable(PanDriverException e) =>
      e.code == 'connect_failed' ||
      e.code == 'service_missing' ||
      e.code == 'token_missing' ||
      e.message.contains('响应超时');

  Future<dynamic> _request(
    String method,
    String path, {
    Map<String, dynamic>? body,
    Duration timeout = const Duration(seconds: 30),
  }) async {
    try {
      return await _requestOnce(method, path, body: body, timeout: timeout);
    } on PanDriverException catch (e) {
      final hook = onTransportFailure;
      if (hook == null || !_retryable(e)) rethrow;
      try {
        await hook().timeout(const Duration(seconds: 45));
      } catch (_) {
        // 自愈未完成也照常重试一次，失败交回调用方显示可读错误
      }
      return await _requestOnce(method, path, body: body, timeout: timeout);
    }
  }

  Future<dynamic> _requestOnce(
    String method,
    String path, {
    Map<String, dynamic>? body,
    Duration timeout = const Duration(seconds: 30),
  }) async {
    final ep = await _endpoint();
    if (ep == null) {
      throw const PanDriverException(
        '未找到网盘驱动服务，请先在插件中心安装并启动「网盘驱动」',
        code: 'service_missing',
      );
    }
    if (ep.token.isEmpty) {
      throw const PanDriverException(
        '网盘驱动服务尚未就绪（缺少访问令牌），请稍后重试或重启服务',
        code: 'token_missing',
      );
    }
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 5);
    try {
      final req = await client
          .openUrl(method, Uri.parse('${ep.baseUrl}$path'))
          .timeout(const Duration(seconds: 6));
      req.headers.set(HttpHeaders.acceptHeader, 'application/json');
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer ${ep.token}');
      if (body != null) {
        req.headers.contentType = ContentType.json;
        req.write(JsonUtils.encode(body));
      }
      final res = await req.close().timeout(timeout);
      final text = await res
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 10));
      final map = JsonUtils.parseMap(text);
      if (map == null) {
        throw PanDriverException(
          '网盘驱动返回了无法解析的响应（HTTP ${res.statusCode}）',
          statusCode: res.statusCode,
        );
      }
      final error = map['error'];
      if (map['ok'] == false) {
        final errMap = error is Map ? error : const {};
        final webRaw = map['web'];
        final web =
            webRaw is Map ? Map<String, dynamic>.from(webRaw) : null;
        throw PanDriverException(
          errMap['message'] is String && (errMap['message'] as String).isNotEmpty
              ? errMap['message'] as String
              : '网盘驱动请求失败（HTTP ${res.statusCode}）',
          code: errMap['code'] is String ? errMap['code'] as String : '',
          statusCode: res.statusCode,
          web: web,
        );
      }
      if (res.statusCode >= 400) {
        throw PanDriverException(
          '网盘驱动请求失败（HTTP ${res.statusCode}）',
          statusCode: res.statusCode,
        );
      }
      return map['data'];
    } on PanDriverException {
      rethrow;
    } on TimeoutException {
      throw const PanDriverException('网盘驱动响应超时，请稍后重试');
    } on SocketException {
      throw PanDriverException(
        '无法连接网盘驱动服务（127.0.0.1:${ep.port}），请确认服务已启动',
        code: 'connect_failed',
      );
    } on HttpException catch (e) {
      throw PanDriverException('网盘驱动请求失败：${e.message}');
    } on FormatException {
      throw const PanDriverException('网盘驱动地址无效，请检查服务端口配置');
    } finally {
      client.close(force: true);
    }
  }
}
