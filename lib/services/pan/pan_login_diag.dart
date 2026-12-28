/// 网盘登录 WebView 跳转前诊断与就绪校验（2026-12-26）。
///
/// 背景：pan-driver 以 `PORT=0` 动态选端口后，登录 WebView 偶发
/// `net::ERR_CONNECTION_REFUSED` / `net::ERR_FAILED`。打开 WebView 前必须：
/// 1. 确认 ServiceManager 已完成 stdout 端口捕获 + env.PORT / TCP 探活回写；
/// 2. 核对 resolveEndpoint 与捕获端口、协议一致，且访问令牌已就绪；
/// 3. 校验 WebView URL 仅 http/https，本地回环地址端口/协议与驱动一致；
/// 4. 打印脱敏诊断（绝不打印 token / 敏感 query 值）便于真机定位。
library;

import 'dart:async';

import 'package:ds_player/services/binary_plugin/binary_plugin_model.dart'
    show BinaryPluginStatus;
import 'package:ds_player/services/binary_plugin/service_manager.dart';
import 'package:ds_player/services/binary_plugin/service_model.dart'
    show validEnvPort;
import 'package:ds_player/services/log/log_bus.dart';
import 'package:ds_player/services/log/log_level.dart';
import 'package:ds_player/services/pan/pan_driver_client.dart';
import 'package:flutter/foundation.dart' show debugPrint, visibleForTesting;

const String _panWebLogTag = 'pan-web';

/// 网盘登录诊断日志：同时写 debugPrint（logcat）与 LogBus（App 日志窗口）。
/// 调用方只允许传脱敏后的文本，禁止传 token / cookie / 密码原文。
void panLoginLog(String message, {LogLevel level = LogLevel.info}) {
  final prefix = switch (level) {
    LogLevel.warn => '[WARN] ',
    LogLevel.error => '[ERROR] ',
    _ => '',
  };
  debugPrint('[$_panWebLogTag] $prefix$message');
  try {
    LogBus.instance.log(level, _panWebLogTag, message);
  } catch (_) {
    // 日志管道不能反噬登录流程
  }
}

final RegExp _sensitiveQueryRe = RegExp(
  r'([?&](?:pwd|password|passwd|pass|token|access_token|refresh_token|'
  r'id_token|key|api_key|apikey|secret|authorization|auth|cookie|ticket|'
  r'code|signature|sig|session|sessionid|sessdata|credential|credentials)=)'
  r'[^&#\s]+',
  caseSensitive: false,
);
final RegExp _urlUserInfoRe =
    RegExp(r'(https?://)([^/@\s]+)@', caseSensitive: false);

/// 日志/诊断展示用 URL：普通登录页完整保留，只对敏感参数值打码。
String sanitizeUrlForLog(String rawUrl) {
  var s = rawUrl.trim();
  if (s.isEmpty) return '';
  s = s.replaceAllMapped(_urlUserInfoRe, (m) => '${m.group(1)}***@');
  s = s.replaceAllMapped(_sensitiveQueryRe, (m) => '${m.group(1)}***');
  return LogBus.redact(s);
}

/// WebView 登录地址校验结果
class PanWebUrlCheck {
  const PanWebUrlCheck({
    required this.ok,
    required this.rawUrl,
    required this.logUrl,
    required this.scheme,
    required this.host,
    required this.port,
    required this.reason,
    required this.loopback,
  });

  final bool ok;
  final String rawUrl;
  final String logUrl;
  final String scheme;
  final String host;
  final int? port;
  final String reason;
  final bool loopback;
}

bool _isLoopbackHost(String host) {
  final h = host.toLowerCase();
  return h == 'localhost' ||
      h.startsWith('127.') ||
      h == '::1' ||
      h == '[::1]' ||
      h.endsWith('.localhost');
}

/// 校验 WebView 登录页 URL：
/// - 必须是合法 http / https 地址且带主机名（拒绝 file/javascript/ftp 等错配）；
/// - 若指向本地回环地址，其协议与端口必须与 pan-driver 当前端点一致，
///   避免再次命中「驱动跑 9978、WebView 访问 5870」的拒绝连接错误。
PanWebUrlCheck validatePanWebUrl(
  String rawUrl, {
  int? driverPort,
  String? driverScheme,
}) {
  final raw = rawUrl.trim();
  final safeLog = sanitizeUrlForLog(raw);
  PanWebUrlCheck bad(
    String reason, {
    String scheme = '',
    String host = '',
    int? port,
    bool loopback = false,
  }) =>
      PanWebUrlCheck(
        ok: false,
        rawUrl: raw,
        logUrl: safeLog,
        scheme: scheme,
        host: host,
        port: port,
        reason: reason,
        loopback: loopback,
      );

  if (raw.isEmpty) return bad('登录页地址为空');
  final uri = Uri.tryParse(raw);
  if (uri == null) return bad('登录页地址格式无效');
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https') {
    return bad(
      '登录页地址协议不受支持：${scheme.isEmpty ? '缺少 http/https 协议' : scheme}',
      scheme: scheme,
    );
  }
  final host = uri.host;
  if (host.isEmpty) return bad('登录页地址缺少主机名', scheme: scheme);
  final port = uri.hasPort ? uri.port : (scheme == 'https' ? 443 : 80);
  final loop = _isLoopbackHost(host);
  if (loop) {
    final ds = (driverScheme ?? '').trim().toLowerCase();
    if (ds.isNotEmpty && scheme != ds) {
      return bad(
        '登录页本地地址协议 $scheme 与网盘驱动协议 $ds 不匹配',
        scheme: scheme,
        host: host,
        port: port,
        loopback: true,
      );
    }
    if (driverPort != null && driverPort > 0 && port != driverPort) {
      return bad(
        '登录页本地地址端口 $port 与网盘驱动端口 $driverPort 不一致（协议 $scheme）',
        scheme: scheme,
        host: host,
        port: port,
        loopback: true,
      );
    }
  }
  return PanWebUrlCheck(
    ok: true,
    rawUrl: raw,
    logUrl: safeLog,
    scheme: scheme,
    host: host,
    port: port,
    reason: '',
    loopback: loop,
  );
}

/// 打开 WebView 前读取到的 pan-driver 运行时快照
class PanDriverRuntimeState {
  const PanDriverRuntimeState({
    required this.installed,
    required this.status,
    required this.capturedPort,
    required this.portSource,
    required this.capturedScheme,
    required this.envPortRaw,
    required this.envPort,
    required this.healthType,
    required this.healthPort,
    required this.endpointBaseUrl,
    required this.endpointPort,
    required this.endpointScheme,
    required this.hasToken,
  });

  final bool installed;
  final String status;
  final int? capturedPort;
  final String? portSource;
  final String? capturedScheme;
  final String? envPortRaw;
  final int? envPort;
  final String? healthType;
  final int? healthPort;
  final String? endpointBaseUrl;
  final int? endpointPort;
  final String? endpointScheme;
  final bool hasToken;

  static Future<PanDriverRuntimeState> read() async {
    await ServiceManager.ensureLoaded();
    final c = ServiceManager.byId(panDriverServiceId);
    final ep = await PanDriverClient.resolveEndpoint();
    final envPortRaw = c?.env['PORT'];
    final base = ep?.baseUrl ?? '';
    final epUri = base.isEmpty ? null : Uri.tryParse(base);
    return PanDriverRuntimeState(
      installed: c != null,
      status: ServiceManager.statusOf(panDriverServiceId).name,
      capturedPort: ServiceManager.portOf(panDriverServiceId),
      portSource: ServiceManager.portSourceOf(panDriverServiceId),
      capturedScheme: ServiceManager.capturedSchemeOf(panDriverServiceId),
      envPortRaw: envPortRaw,
      envPort: validEnvPort(envPortRaw),
      healthType: c?.healthType,
      healthPort: c?.healthPort,
      endpointBaseUrl: ep?.baseUrl,
      endpointPort: ep?.port,
      endpointScheme: epUri?.scheme.toLowerCase(),
      hasToken: ep != null && ep.token.isNotEmpty,
    );
  }
}

/// 端口捕获 / 配置回写 / 端点 / 协议的纯逻辑校验结果
class PanLoginReadiness {
  const PanLoginReadiness({
    required this.ok,
    required this.error,
    required this.portConsistent,
    required this.protocolMatch,
    required this.fallbackDetected,
    required this.driverPort,
    required this.driverScheme,
  });

  final bool ok;
  final String error;
  final bool portConsistent;
  final bool protocolMatch;
  final bool fallbackDetected;
  final int? driverPort;
  final String? driverScheme;
}

/// 校验「端口捕获完成 + 配置写入完成 + 端点/协议一致 + 令牌就绪」。
/// 兜底 5870 会标记 [PanLoginReadiness.fallbackDetected]（便于排查误回退），
/// 只要配置/探活/端点仍一致则不算硬失败。
@visibleForTesting
PanLoginReadiness evaluatePanDriverReadiness(PanDriverRuntimeState s) {
  final issues = <String>[];
  final fallback = s.portSource == ServiceManager.portSourceFallback;
  if (!s.installed) issues.add('未安装网盘驱动服务');
  if (s.status == BinaryPluginStatus.stopped.name ||
      s.status == BinaryPluginStatus.crashed.name) {
    issues.add('网盘驱动服务未运行（状态 ${s.status}）');
  }
  final captured = s.capturedPort;
  if (captured == null) issues.add('尚未捕获到网盘驱动监听端口');
  if (s.portSource == null || s.portSource!.isEmpty) {
    issues.add('端口捕获尚未完成（无端口来源标记）');
  }
  var portConsistent = captured != null;
  if (captured != null) {
    if (s.envPort == null) {
      portConsistent = false;
      issues.add('服务配置 env.PORT 缺失或非法：${s.envPortRaw ?? '-'}');
    } else if (s.envPort != captured) {
      portConsistent = false;
      issues.add('服务配置 env.PORT=${s.envPort} 与捕获端口 $captured 不一致');
    }
    final hType = (s.healthType ?? '').toLowerCase();
    if (s.healthPort != captured || hType != 'tcp') {
      portConsistent = false;
      issues.add(
        'TCP 探活配置（healthType=${s.healthType ?? '-'} '
        'healthPort=${s.healthPort ?? '-'}）与捕获端口 $captured 不一致',
      );
    }
  }
  final epScheme = (s.endpointScheme ?? '').toLowerCase();
  if (s.endpointBaseUrl == null || s.endpointBaseUrl!.isEmpty) {
    portConsistent = false;
    issues.add('resolveEndpoint 未返回有效地址');
  } else if (epScheme != 'http' && epScheme != 'https') {
    portConsistent = false;
    issues.add('resolveEndpoint 协议无效：${s.endpointBaseUrl}');
  }
  if (s.endpointPort == null) {
    portConsistent = false;
    issues.add('resolveEndpoint 端口缺失');
  } else if (captured != null && s.endpointPort != captured) {
    portConsistent = false;
    issues.add('resolveEndpoint 端口 ${s.endpointPort} 与捕获端口 $captured 不一致');
  }
  if (!s.hasToken) issues.add('网盘驱动访问令牌尚未就绪');
  var protocolMatch = true;
  final capturedScheme = (s.capturedScheme ?? '').toLowerCase();
  if (capturedScheme.isNotEmpty &&
      (epScheme == 'http' || epScheme == 'https') &&
      capturedScheme != epScheme) {
    protocolMatch = false;
    issues.add(
      'pan-driver 监听协议 $capturedScheme 与客户端端点协议 $epScheme 不匹配',
    );
  }
  return PanLoginReadiness(
    ok: issues.isEmpty,
    error: issues.join('；'),
    portConsistent: portConsistent,
    protocolMatch: protocolMatch,
    fallbackDetected: fallback,
    driverPort: captured,
    driverScheme: (epScheme == 'http' || epScheme == 'https') ? epScheme : null,
  );
}

/// 登录跳转前检查结果
class PanLoginWebReport {
  const PanLoginWebReport({
    required this.ok,
    required this.error,
    required this.url,
    required this.state,
    required this.readiness,
    required this.healthy,
  });

  final bool ok;
  final String error;
  final PanWebUrlCheck url;
  final PanDriverRuntimeState state;
  final PanLoginReadiness readiness;
  final bool healthy;

  int? get driverPort => readiness.driverPort ?? state.capturedPort;
  String? get driverScheme => readiness.driverScheme;
}

/// 打开登录 WebView 前的就绪门控：等待端口捕获 + 配置回写完成，核对
/// resolveEndpoint/协议/令牌与 WebView URL，并打印脱敏诊断日志。
Future<PanLoginWebReport> ensurePanWebLoginReady({
  required String rawUrl,
  PanDriverClient? client,
  Duration waitTimeout = const Duration(milliseconds: 2500),
  Future<PanDriverRuntimeState> Function()? stateReader,
  Future<bool> Function()? healthChecker,
  String stage = '登录跳转前',
}) async {
  final read = stateReader ?? PanDriverRuntimeState.read;
  final basicUrl = validatePanWebUrl(rawUrl);
  var state = await read();
  var readiness = evaluatePanDriverReadiness(state);
  if (basicUrl.ok) {
    final sw = Stopwatch()..start();
    while (!readiness.ok &&
        sw.elapsed < waitTimeout &&
        state.installed &&
        state.status != BinaryPluginStatus.stopped.name &&
        state.status != BinaryPluginStatus.crashed.name) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      state = await read();
      readiness = evaluatePanDriverReadiness(state);
    }
  }
  final url = basicUrl.ok
      ? validatePanWebUrl(
          rawUrl,
          driverPort: readiness.driverPort ?? state.capturedPort,
          driverScheme: readiness.driverScheme,
        )
      : basicUrl;
  final errors = <String>[
    if (!url.ok) url.reason,
    if (!readiness.ok) readiness.error,
  ];
  var healthy = false;
  if (errors.isEmpty) {
    final checkHealth = healthChecker ??
        () => (client ?? PanDriverClient.instance).isHealthy();
    try {
      healthy = await checkHealth();
    } catch (_) {
      healthy = false;
    }
    if (!healthy) {
      errors.add('网盘驱动健康检查未通过（${state.endpointBaseUrl ?? '未解析到端点'}）');
    }
  }
  final report = PanLoginWebReport(
    ok: errors.isEmpty,
    error: errors.join('；'),
    url: url,
    state: state,
    readiness: readiness,
    healthy: healthy,
  );
  _logWebReport(report, stage);
  return report;
}

void _logWebReport(PanLoginWebReport r, String stage) {
  final s = r.state;
  final rd = r.readiness;
  panLoginLog(
    '$stage 捕获端口=${rd.driverPort ?? s.capturedPort ?? '-'}'
    '（来源=${s.portSource ?? 'unknown'}，协议=${s.capturedScheme ?? '-'}，'
    '回退5870=${rd.fallbackDetected}，服务状态=${s.status}）',
    level: rd.fallbackDetected ? LogLevel.warn : LogLevel.info,
  );
  panLoginLog(
    '$stage 写入env.PORT=${s.envPortRaw ?? '-'}（解析=${s.envPort ?? '-'}）'
    ' healthType=${s.healthType ?? '-'} healthPort=${s.healthPort ?? '-'}',
  );
  panLoginLog(
    '$stage resolveEndpoint baseUrl=${s.endpointBaseUrl ?? '-'}'
    ' port=${s.endpointPort ?? '-'} hasToken=${s.hasToken}',
  );
  panLoginLog(
    '$stage WebView完整加载URL=${r.url.logUrl.isEmpty ? '-' : r.url.logUrl}'
    ' scheme=${r.url.scheme.isEmpty ? '-' : r.url.scheme}'
    ' host=${r.url.host.isEmpty ? '-' : r.url.host}'
    ' port=${r.url.port ?? '-'} valid=${r.url.ok}',
  );
  if (rd.fallbackDetected) {
    panLoginLog(
      '$stage 警告：pan-driver stdout 未捕获到监听端口，已进入兜底 5870 分支，'
      '请核对进程日志与实际监听端口是否一致',
      level: LogLevel.warn,
    );
  }
  if (!r.ok) {
    panLoginLog('$stage 检查未通过：${r.error}', level: LogLevel.warn);
  } else {
    panLoginLog(
      '$stage 检查通过：portConsistent=${rd.portConsistent}'
      ' protocolMatch=${rd.protocolMatch} healthCheck=ok',
    );
  }
}
