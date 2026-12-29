/// 内置网盘网页登录页（pan-driver `capture` 采集器）。
///
/// 支持四种采集方式（与服务端 web descriptor 对齐）：
/// - `cookie`：清空 clearCookieDomains → 打开官方页 → Cookie 就绪提交；
/// - `localStorage`：打开官方页 → 读取 storageKeys 非空提交；
/// - `script`：按 scriptIntervalMs 持续执行脚本并把非空返回值提交
///   （百度等状态机允许/需要多次提交，不能只提交一次）；
/// - `manual`：只由用户点「我已完成登录」提交当前 url/cookies（迅雷/光鸭验证页）。
///
/// 服务端 `login/poll` 再次返回 `web` step 时在**本页原地更新**（不新开路由、
/// 同 host 不 reload），以保留百度等脚本登录所需的页面 JS/sessionStorage 状态；
/// 最终非 web 的 step（done / sms / captcha ...）pop 回登录面板继续处理。
library;

import 'dart:async';

import 'package:ds_player/http/browser_ua.dart';
import 'package:ds_player/services/log/log_level.dart' show LogLevel;
import 'package:ds_player/services/pan/pan_driver_client.dart';
import 'package:ds_player/services/pan/pan_login_diag.dart';
import 'package:ds_player/services/pan/pan_provider.dart';
import 'package:ds_player/utils/app_background.dart';
import 'package:ds_player/utils/app_colors.dart';
import 'package:ds_player/utils/json_utils.dart';
import 'package:ds_player/utils/text_sanitize.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart' as iaw;
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

typedef _WebCollected = ({
  String cookies,
  Map<String, String> storage,
  String value,
  String url,
});

List<String> _stringList(Object? raw) {
  if (raw is! List) return const [];
  return [
    for (final item in raw)
      if (item is String && item.trim().isNotEmpty) item.trim(),
  ];
}

String _urlOf(Map<String, dynamic> web) {
  final raw = web['url'];
  return raw is String ? raw.trim() : '';
}

String _captureOf(Map<String, dynamic> web) {
  final raw = web['capture'];
  if (raw is String && raw.trim().isNotEmpty) return raw.trim();
  return 'manual';
}

List<String> _readyCookieNames(Map<String, dynamic> web) {
  final rw = web['readyWhen'];
  if (rw is Map && rw['type'] == 'cookie_has') {
    return _stringList(rw['names']);
  }
  return const [];
}

String _userAgentOf(Map<String, dynamic> web) {
  final raw = web['userAgent'];
  if (raw is String && raw.trim().isNotEmpty) return raw.trim();
  if (web['desktopMode'] == true) return BrowserUa.winChrome;
  return '';
}

/// 只有确实需要回传请求头的驱动（天翼云盘的 Browser-Id 指纹）才开
/// `useShouldInterceptRequest`。
///
/// flutter_inappwebview Android 侧对每个子资源都会 **同步等待** Dart 回调
/// （`invokeMethodAndWaitResult`）：像夸克这种只需 Cookie 采集的登录页，
/// 无谓开启拦截会把整页加载压在跨线程等待上，实测表现为进度条卡住、
/// 页面一片空白（2026-12-25 图2「打不开登录页」）。按 cookieDomains /
/// allowedHosts 命中 189.cn 精确启用，其余一律零拦截。
bool _needsRequestHeaders(Map<String, dynamic> web) {
  final domains = <String>[
    ..._stringList(web['cookieDomains']),
    ..._stringList(web['allowedHosts']),
  ];
  return domains.any((d) => d.toLowerCase().contains('189.cn'));
}

String _normalizeJsString(Object? raw) {
  if (raw == null) return '';
  String s;
  if (raw is String) {
    s = raw.trim();
  } else if (raw is Map || raw is List) {
    s = JsonUtils.encode(raw);
  } else {
    s = '$raw'.trim();
  }
  if (s.isEmpty || s == 'null' || s == 'undefined') return '';
  // 部分平台把 JS 字符串结果再 JSON 编码一次（"\"abc\""），解一层
  if (s.length >= 2 && s.startsWith('"') && s.endsWith('"')) {
    final decoded = JsonUtils.parse(s);
    if (decoded is String) return decoded.trim();
  }
  return s;
}

class PanWebLoginPage extends StatefulWidget {
  const PanWebLoginPage({
    super.key,
    required this.provider,
    required this.driveId,
    required this.flowId,
    required this.web,
    this.message = '',
    this.client,
  });

  final PanProvider provider;
  final String driveId;
  final String flowId;
  final Map<String, dynamic> web;
  final String message;
  final PanDriverClient? client;

  @override
  State<PanWebLoginPage> createState() => _PanWebLoginPageState();
}

class _PanWebLoginPageState extends State<PanWebLoginPage> {
  late final PanDriverClient _client;
  late Map<String, dynamic> _web;
  late String _flowId;
  late String _message;
  late String _initialUrl;
  late bool _needHeaders;
  late bool _desktopMode;

  final Map<String, String> _requestHeaders = <String, String>{};
  iaw.InAppWebViewController? _webController;

  Timer? _timer;
  Timer? _watchdog;
  String _currentUrl = '';
  double _progress = 0;
  bool _ready = false;
  bool _loaded = false;
  bool _submitting = false;
  bool _restarting = false;
  bool _autoPaused = false;
  bool _ticking = false;
  String _error = '';
  String _lastAutoSig = '';
  // 登录页加载前的网盘驱动就绪快照（端口捕获/协议校验/诊断日志）
  int? _driverPort;
  String? _driverScheme;
  String _preflightError = '';
  // 网页真正打不开时给可见出口（对照图2：进度条卡住 + 空白页，无任何提示）
  bool _failed = false;
  String _failReason = '';

  // ── 加载自愈（2026-12-25 实机「登录页又打不开」）────────────────
  // 旧实现用 initialUrlRequest + useShouldOverrideUrlLoading:true，首载会被
  // 插件先拦截、再异步等 Dart 返回 ALLOW 后 loadUrl 重放；一旦回调没回来，
  // 就表现为「indeterminate 进度条 + 透明空白 WebView」，且看门狗只在
  // onLoadStart 重启、永远不会触发。现在改为创建后显式 loadUrl + 绝对时钟
  // 看门狗 + DOM 空白检测 + UA 降级重试。
  int _uaFallback = 0; // 0=服务 UA、1=通用桌面 Chrome、2=移动 UA
  int _attempt = 0;
  DateTime? _firstStartAt;
  DateTime? _attemptStartAt;
  DateTime? _lastLoadStopAt;
  bool _domChecked = false;
  bool _contentSeen = false;
  String _diag = '';
  String _lastConsoleError = '';

  String get _capture => _captureOf(_web);

  /// UA 档位。部分站点识别到「QuarkPC/…」这类 PC 客户端标识后，会等待
  /// 客户端注入的 JS bridge 才渲染，普通 WebView 里就是一片空白；加载停滞
  /// 时自动降为通用桌面 / 移动 UA 重放（见 [_tryFallback]）。
  String _effectiveUa() {
    final service = _userAgentOf(_web);
    return switch (_uaFallback) {
      1 => BrowserUa.winChrome,
      2 => BrowserUa.mob,
      _ => service.isNotEmpty ? service : BrowserUa.winChrome,
    };
  }

  bool get _desktopViewport => _desktopMode && _uaFallback < 2;

  /// WebView 设置单点生成：创建时与降级重试时共用，避免 initialSettings
  /// 只在创建生效、之后 setSettings 漏改造成两套口径。
  iaw.InAppWebViewSettings _settings() => iaw.InAppWebViewSettings(
        mixedContentMode: iaw.MixedContentMode.MIXED_CONTENT_ALWAYS_ALLOW,
        javaScriptEnabled: true,
        domStorageEnabled: true,
        databaseEnabled: true,
        supportZoom: true,
        useWideViewPort: _desktopViewport,
        loadWithOverviewMode: _desktopViewport,
        javaScriptCanOpenWindowsAutomatically: true,
        // 关掉导航拦截闭环：登录页不需要外部 scheme 判定，开着会让
        // 首载先进 shouldOverrideUrlLoading 再异步 loadUrl 重放。
        useShouldOverrideUrlLoading: false,
        // 关掉多窗口：onCreateWindow 时 action.request.url 常为 null，
        // 返回 true 会让插件不建窗口、登录弹窗彻底消失。
        supportMultipleWindows: false,
        transparentBackground: false,
        thirdPartyCookiesEnabled: true,
        sharedCookiesEnabled: true,
        useShouldInterceptRequest: _needHeaders,
        userAgent: _effectiveUa(),
      );

  @override
  void initState() {
    super.initState();
    _client = widget.client ?? PanDriverClient.instance;
    _web = Map<String, dynamic>.from(widget.web);
    final webFlow = _web['flowId'];
    _flowId = widget.flowId.isNotEmpty
        ? widget.flowId
        : (webFlow is String ? webFlow : '');
    _message = widget.message;
    _currentUrl = _urlOf(_web);
    _initialUrl = _currentUrl;
    _needHeaders = _needsRequestHeaders(_web);
    _desktopMode = _web['desktopMode'] == true;
    unawaited(_prepare());
  }

  @override
  void dispose() {
    _timer?.cancel();
    _watchdog?.cancel();
    super.dispose();
  }

  /// 打开 WebView 前等待 pan-driver 端口捕获 + 配置回写 + 端点/令牌就绪，
  /// 并校验登录页 URL 的 http/https 协议与本地端口一致；失败时进入可见
  /// 错误页而不是带着未就绪的端点去撞 ERR_CONNECTION_REFUSED。
  Future<bool> _checkDriverReady({
    required String rawUrl,
    required String stage,
  }) async {
    PanLoginWebReport? report;
    try {
      report = await ensurePanWebLoginReady(
        rawUrl: rawUrl,
        client: _client,
        stage: stage,
      );
    } catch (e) {
      panLoginLog('$stage 检查异常：$e', level: LogLevel.warn);
    }
    if (!mounted) return false;
    if (report == null || !report.ok) {
      final err = report == null
          ? '网盘驱动检查异常，请重试'
          : report.error;
      _preflightError = err;
      _driverPort = report?.driverPort ?? _driverPort;
      _driverScheme = report?.driverScheme ?? _driverScheme;
      _showFailure(err);
      return false;
    }
    _preflightError = '';
    _driverPort = report.driverPort ?? report.state.capturedPort;
    _driverScheme = report.driverScheme;
    return true;
  }

  Future<void> _prepare() async {
    final clear = _stringList(_web['clearCookieDomains']);
    if (clear.isNotEmpty) {
      final cm = iaw.CookieManager.instance();
      for (final d in clear) {
        try {
          await cm
              .deleteCookies(url: iaw.WebUri(d))
              .timeout(const Duration(seconds: 2));
        } catch (_) {}
      }
    }
    if (!mounted) return;
    final raw = _initialUrl;
    if (raw.isEmpty) {
      _preflightError = '登录页地址为空';
    } else {
      await _checkDriverReady(rawUrl: raw, stage: 'WebView 初始化前');
    }
    if (!mounted) return;
    setState(() {
      _ready = true;
      if (_failed && _failReason.isNotEmpty) _diag = _failReason;
    });
    _restartTimer();
  }

  /// 看门狗按绝对时钟巡检（重定向/onLoadStart 反复触发也不会被无限续期）：
  /// - 单次导航 12s 没有 onLoadStop → 降级 UA 重放；
  /// - onLoadStop 后 1.2s 检测 DOM 是否为空 → 空则降级 UA 重放；
  /// - 40s 总上限仍无内容 → 可见错误页。
  void _startWatchdog() {
    if (_watchdog?.isActive == true) return;
    _watchdog = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted || _failed) return;
      final now = DateTime.now();
      final stop = _lastLoadStopAt;
      if (_loaded &&
          !_domChecked &&
          stop != null &&
          now.difference(stop).inMilliseconds >= 1200) {
        _domChecked = true;
        unawaited(_verifyDom());
        return;
      }
      final start = _attemptStartAt;
      if (start != null &&
          !_loaded &&
          now.difference(start).inSeconds >= 12) {
        unawaited(_tryFallback('登录页加载超时'));
        return;
      }
      final first = _firstStartAt;
      if (!_contentSeen &&
          first != null &&
          now.difference(first).inSeconds >= 40) {
        _showFailure('登录页长时间没有内容，请检查网络后重试');
      }
    });
  }

  void _setDiag(String text) {
    if (!mounted) return;
    if (_diag == text) return;
    setState(() => _diag = text);
  }

  void _showFailure(String reason) {
    if (!mounted) return;
    _watchdog?.cancel();
    setState(() {
      _failed = true;
      _failReason = reason;
    });
  }

  /// 显式发起导航：设置与 URL 一起重放，时序完全可控。
  Future<void> _navigate() async {
    final url = _urlOf(_web);
    final c = _webController;
    if (url.isEmpty || c == null) return;
    final check = validatePanWebUrl(
      url,
      driverPort: _driverPort,
      driverScheme: _driverScheme,
    );
    panLoginLog(
      'loadUrl 前 WebView完整加载URL=${check.logUrl.isEmpty ? '-' : check.logUrl}'
      ' scheme=${check.scheme.isEmpty ? '-' : check.scheme}'
      ' host=${check.host.isEmpty ? '-' : check.host}'
      ' port=${check.port ?? '-'} driverPort=${_driverPort ?? '-'}'
      ' driverScheme=${_driverScheme ?? '-'} valid=${check.ok}',
    );
    if (!check.ok) {
      panLoginLog('WebView 地址校验失败：${check.reason}', level: LogLevel.warn);
      _setDiag('登录页地址无效：${check.reason}');
      _showFailure(check.reason);
      return;
    }
    final now = DateTime.now();
    _attemptStartAt = now;
    _firstStartAt ??= now;
    _loaded = false;
    _domChecked = false;
    _contentSeen = false;
    _lastLoadStopAt = null;
    if (mounted) {
      setState(() {
        _failed = false;
        _failReason = '';
        _progress = 0;
      });
    }
    _startWatchdog();
    try {
      await c.setSettings(settings: _settings());
      await c.loadUrl(urlRequest: iaw.URLRequest(url: iaw.WebUri(check.rawUrl)));
    } catch (e) {
      _showFailure('无法启动网页视图：$e');
    }
  }

  /// 加载停滞/空白时换一档浏览器标识重放，最多三档。
  Future<void> _tryFallback(String reason) async {
    if (!mounted || _failed) return;
    if (_uaFallback >= 2 || _attempt >= 3) {
      _showFailure('$reason，且已尝试全部浏览器标识');
      return;
    }
    _uaFallback++;
    _attempt++;
    _setDiag('$reason，已切换浏览器标识（第 $_attempt 次重试）');
    await _navigate();
  }

  Future<void> _retryWithNextUa() async {
    if (_preflightError.isNotEmpty) {
      await _reload();
      return;
    }
    if (_uaFallback >= 2) {
      await _reload();
      return;
    }
    _uaFallback++;
    _attempt++;
    await _navigate();
  }

  /// onLoadStop 到了但页面仍可能是一片空白（PC 客户端 UA 等待 JS bridge、
  /// JS 报错、混合内容被拦）：读一次 DOM 文本/元素数量判空。
  Future<void> _verifyDom() async {
    if (!mounted || _failed) return;
    final c = _webController;
    if (c == null) return;
    try {
      final raw = await c
          .evaluateJavascript(
            source: '(function(){var b=document.body;'
                'return JSON.stringify({t:b?(b.innerText||"").trim().length:0,'
                'n:document.querySelectorAll("img,canvas,input,iframe,svg,button").length});})()',
          )
          .timeout(const Duration(seconds: 3));
      final s = _normalizeJsString(raw);
      final parsed = JsonUtils.parse(s);
      if (parsed is Map &&
          ((parsed['t'] is num && (parsed['t'] as num) > 0) ||
              (parsed['n'] is num && (parsed['n'] as num) > 0))) {
        // 页面有真实内容：撤掉看门狗，避免用户慢慢扫码/输入时被错误页覆盖
        _contentSeen = true;
        _watchdog?.cancel();
        _watchdog = null;
        _setDiag('页面已加载，请在下方完成登录');
        return;
      }
      await _tryFallback('页面已加载但无内容');
    } catch (_) {
      await _tryFallback('页面内容检测失败');
    }
  }

  Future<void> _reload() async {
    _uaFallback = 0;
    _attempt = 0;
    _firstStartAt = null;
    _lastConsoleError = '';
    if (_preflightError.isNotEmpty) {
      _setDiag('正在重新检查网盘驱动');
      final raw = _urlOf(_web);
      final ok = raw.isEmpty
          ? false
          : await _checkDriverReady(rawUrl: raw, stage: '重新加载前');
      if (!mounted || !ok) return;
      setState(() {
        _failed = false;
        _failReason = '';
      });
      _setDiag('正在重新加载登录页');
      if (_webController != null) await _navigate();
      return;
    }
    _setDiag('正在重新加载登录页');
    await _navigate();
  }

  Future<void> _openExternal() async {
    final url = _urlOf(_web);
    if (url.isEmpty) return;
    final check = validatePanWebUrl(
      url,
      driverPort: _driverPort,
      driverScheme: _driverScheme,
    );
    if (!check.ok) {
      panLoginLog('外部浏览器打开被拒绝：${check.reason}', level: LogLevel.warn);
      SmartDialog.showToast('登录页地址无效：${check.reason}');
      return;
    }
    try {
      final ok = await launchUrl(
        Uri.parse(check.rawUrl),
        mode: LaunchMode.externalApplication,
      );
      if (!ok) SmartDialog.showToast('无法打开外部浏览器');
    } catch (_) {
      SmartDialog.showToast('无法打开外部浏览器');
    }
  }

  Duration _pollInterval() {
    final raw = _web['scriptIntervalMs'];
    if (raw is num && raw > 0) {
      return Duration(milliseconds: raw.round().clamp(400, 5000));
    }
    return Duration(milliseconds: _capture == 'script' ? 500 : 1000);
  }

  void _restartTimer() {
    _timer?.cancel();
    _timer = null;
    if (!mounted || !_ready) return;
    if (_capture == 'manual') return;
    _timer = Timer.periodic(_pollInterval(), (_) => unawaited(_tick()));
  }

  Future<_WebCollected> _collect() async {
    final cm = iaw.CookieManager.instance();
    final seen = <String, String>{};
    Future<void> readCookies(String rawUrl) async {
      final u = rawUrl.trim();
      if (u.isEmpty) return;
      try {
        final list = await cm
            .getCookies(url: iaw.WebUri(u))
            .timeout(const Duration(seconds: 2));
        for (final c in list) {
          if (c.name.isNotEmpty) seen[c.name] = c.value;
        }
      } catch (_) {}
    }

    for (final d in _stringList(_web['cookieDomains'])) {
      await readCookies(d);
    }
    var currentUrl = _currentUrl;
    try {
      final u = await _webController
          ?.getUrl()
          .timeout(const Duration(seconds: 1));
      if (u != null && u.toString().isNotEmpty) {
        currentUrl = u.toString();
        _currentUrl = currentUrl;
      }
    } catch (_) {}
    if (currentUrl.isNotEmpty) await readCookies(currentUrl);

    final cookies =
        seen.entries.map((e) => '${e.key}=${e.value}').join('; ');
    final storage = <String, String>{};
    final keys = _stringList(_web['storageKeys']);
    if (keys.isNotEmpty && _webController != null && _loaded) {
      for (final k in keys) {
        try {
          final raw = await _webController!
              .evaluateJavascript(
                source:
                    'window.localStorage ? localStorage.getItem(${JsonUtils.encode(k)}) : null',
              )
              .timeout(const Duration(seconds: 2));
          final v = _normalizeJsString(raw);
          if (v.isNotEmpty) storage[k] = v;
        } catch (_) {}
      }
    }
    var value = '';
    final script = _web['script'];
    if (_capture == 'script' &&
        script is String &&
        script.trim().isNotEmpty &&
        _webController != null &&
        _loaded) {
      try {
        final raw = await _webController!
            .evaluateJavascript(source: script)
            .timeout(const Duration(seconds: 4));
        value = _normalizeJsString(raw);
      } catch (_) {}
    }
    return (cookies: cookies, storage: storage, value: value, url: currentUrl);
  }

  bool _cookieHasAll(List<String> names, String header) {
    if (names.isEmpty || header.isEmpty) return false;
    final map = <String, String>{};
    for (final part in header.split(';')) {
      final i = part.indexOf('=');
      if (i <= 0) continue;
      map[part.substring(0, i).trim()] = part.substring(i + 1).trim();
    }
    return names.every(map.containsKey);
  }

  bool _isReady(String capture, _WebCollected c) {
    switch (capture) {
      case 'script':
        return c.value.isNotEmpty;
      case 'localStorage':
        if (c.storage.values.any((v) => v.isNotEmpty)) return true;
        final names = _readyCookieNames(_web);
        return _cookieHasAll(names, c.cookies);
      case 'cookie':
        final names = _readyCookieNames(_web);
        if (names.isNotEmpty) return _cookieHasAll(names, c.cookies);
        return c.cookies.isNotEmpty;
      default:
        return false;
    }
  }

  Future<void> _tick() async {
    if (!mounted || !_ready || !_loaded || _submitting || _autoPaused) return;
    if (_ticking) return;
    final capture = _capture;
    if (capture == 'manual') return;
    _ticking = true;
    try {
      final c = await _collect();
      if (!mounted || _submitting || _autoPaused) return;
      if (!_isReady(capture, c)) return;
      if (capture != 'script') {
        final sig = '${c.cookies}\u0000${JsonUtils.encode(c.storage)}';
        if (sig == _lastAutoSig) return;
      }
      await _submit(collected: c, manual: false);
    } catch (_) {
      // 自动采集异常不打断页面；用户可手动点「我已完成登录」
    } finally {
      _ticking = false;
    }
  }

  Future<void> _submit({_WebCollected? collected, bool manual = false}) async {
    if (_submitting || !mounted) return;
    setState(() {
      _submitting = true;
      _error = '';
      if (manual) _autoPaused = false;
    });
    try {
      final c = collected ?? await _collect();
      if (!mounted) return;
      final capture = _capture;
      if (capture != 'script' && capture != 'manual') {
        _lastAutoSig = '${c.cookies}\u0000${JsonUtils.encode(c.storage)}';
      }
      final wr = <String, dynamic>{
        'url': c.url,
        'cookies': c.cookies,
        if (c.storage.isNotEmpty) 'storage': c.storage,
        if (c.value.isNotEmpty) 'value': c.value,
        if (_requestHeaders.isNotEmpty)
          'requestHeaders': Map<String, String>.from(_requestHeaders),
      };
      final next = await _client.loginPoll(
        widget.driveId,
        _flowId,
        input: {'webResult': wr},
      );
      if (!mounted) return;
      if (next.isWeb) {
        final web = next.web;
        if (web == null) {
          setState(() {
            _submitting = false;
            _autoPaused = true;
            _error = next.message.isNotEmpty ? next.message : '网页登录信息无效';
          });
          return;
        }
        await _applyWebStep(next, web);
        return;
      }
      setState(() => _submitting = false);
      Navigator.of(context).pop(next);
    } on PanDriverException catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _autoPaused = true;
        _error = e.message.isNotEmpty ? e.message : '登录失败，请稍后重试';
      });
      if (e.code == 'flow_expired') {
        _timer?.cancel();
        unawaited(_restartFlow());
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _autoPaused = true;
        _error = '登录失败，请稍后重试';
      });
    }
  }

  Future<void> _applyWebStep(
    PanLoginStep next,
    Map<String, dynamic> web,
  ) async {
    if (!mounted) return;
    final oldHost = Uri.tryParse(_currentUrl)?.host.toLowerCase() ?? '';
    final newUrl = _urlOf(web);
    final newHost = Uri.tryParse(newUrl)?.host.toLowerCase() ?? '';
    setState(() {
      _web = Map<String, dynamic>.from(web);
      if (next.flowId.isNotEmpty) _flowId = next.flowId;
      if (next.message.isNotEmpty) _message = next.message;
      _error = '';
      _submitting = false;
      _autoPaused = false;
    });
    _restartTimer();
    if (newUrl.isEmpty || newHost.isEmpty) return;
    final navigate = oldHost.isEmpty || newHost != oldHost;
    if (!navigate) return;
    _loaded = false;
    _setDiag('正在打开新的登录页');
    final ready =
        await _checkDriverReady(rawUrl: newUrl, stage: '打开新的登录页前');
    if (!ready || !mounted) return;
    await _navigate();
  }

  /// 过段时间再打开软件时 pan-driver 服务可能已重启，服务端内存里的登录
  /// flow 全部失效，loginPoll 返回 flow_expired；旧实现只 cancel 定时器并
  /// 把 `_autoPaused` 置 true，页面停在那里 = 用户看到「没反应」。重新
  /// loginStart 拿新 flowId / descriptor，清自动采集签名并重载页面。
  Future<void> _restartFlow() async {
    if (_restarting || !mounted) return;
    _restarting = true;
    _timer?.cancel();
    try {
      final step = await _client.loginStart(widget.driveId, 'web');
      if (!mounted) return;
      final web = step.web;
      if (web == null) {
        setState(() {
          _submitting = false;
          _error = '登录会话已过期，请返回重新选择「网页登录」';
        });
        return;
      }
      setState(() {
        _web = Map<String, dynamic>.from(web);
        if (step.flowId.isNotEmpty) _flowId = step.flowId;
        _error = '';
        _submitting = false;
        _autoPaused = false;
        _lastAutoSig = '';
      });
      _restartTimer();
      final newUrl = _urlOf(_web);
      if (newUrl.isNotEmpty) {
        final ready = await _checkDriverReady(
          rawUrl: newUrl,
          stage: '重新开始网页登录前',
        );
        if (!ready || !mounted) return;
      }
      await _navigate();
      _setDiag('登录会话已过期，已重新开始网页登录');
    } on PanDriverException catch (e) {
      if (mounted) {
        setState(() {
          _submitting = false;
          _autoPaused = true;
          _error = e.message.isNotEmpty ? e.message : '登录会话已过期，请返回重试';
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _submitting = false;
          _autoPaused = true;
          _error = '登录会话已过期，请返回重试';
        });
      }
    } finally {
      _restarting = false;
    }
  }

  Widget _buildWebArea(ColorScheme cs) {
    if (!_ready) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_initialUrl.isEmpty) {
      return Center(
        child: Text(
          '登录页地址无效，请返回重试',
          style: TextStyle(fontSize: 13, color: AppColors.text2),
        ),
      );
    }
    // 前置检查未通过时不创建 WebView：错误页（_failed）会覆盖展示原因，
    // 点击「重新加载」重新做端口捕获/协议/健康检查后再建视图。
    if (_preflightError.isNotEmpty) {
      return const SizedBox.shrink();
    }
    // 不再用 initialUrlRequest：插件在 useShouldOverrideUrlLoading 下会先
    // 拦首载再异步 loadUrl 重放，回调没回来就是「进度条空转 + 透明空白」。
    // 创建后显式 _navigate()，设置与 URL 同批下发，且可自动降级重试。
    return iaw.InAppWebView(
      initialSettings: _settings(),
      onWebViewCreated: (controller) {
        _webController = controller;
        _setDiag('正在打开 ${sanitizeUrlForLog(_initialUrl)}');
        unawaited(_navigate());
      },
      onProgressChanged: (controller, p) {
        if (mounted && p != _progress) {
          setState(() => _progress = p.toDouble());
        }
      },
      onLoadStart: (controller, url) {
        _loaded = false;
        _attemptStartAt ??= DateTime.now();
        _startWatchdog();
      },
      onLoadStop: (controller, url) {
        _loaded = true;
        _domChecked = false;
        _lastLoadStopAt = DateTime.now();
        if (url != null) _currentUrl = url.toString();
        if (mounted && _failed) {
          setState(() {
            _failed = false;
            _failReason = '';
          });
        } else if (mounted) {
          setState(() {});
        }
        unawaited(_tick());
      },
      onUpdateVisitedHistory: (controller, url, isReload) {
        if (url != null) _currentUrl = url.toString();
      },
      onReceivedError: (controller, request, error) {
        final desc = error.description.isNotEmpty
            ? error.description
            : error.type.toString();
        final isMain = request.isForMainFrame == true;
        final reqUrl = request.url.toString();
        panLoginLog(
          'onReceivedError main=$isMain url=${sanitizeUrlForLog(reqUrl)}'
          ' type=${error.type} desc=$desc',
          level: isMain ? LogLevel.warn : LogLevel.info,
        );
        // 子资源（图片/埋点/第三方脚本）失败不代表登录页打不开，只记日志，
        // 不能用「网页加载失败」覆盖主页面状态；仅主帧错误才进降级/错误页。
        if (!isMain) return;
        _setDiag('网页加载失败：$desc');
        unawaited(_tryFallback('网页加载失败：$desc'));
      },
      onConsoleMessage: (controller, message) {
        if (message.messageLevel == iaw.ConsoleMessageLevel.ERROR &&
            message.message.trim().isNotEmpty) {
          _lastConsoleError = message.message.trim();
        }
      },
      shouldInterceptRequest: _needHeaders
          ? (controller, request) async {
              final headers = request.headers;
              if (headers == null || headers.isEmpty) return null;
              for (final e in headers.entries) {
                if (e.key.toLowerCase() == 'browser-id' &&
                    e.value.trim().isNotEmpty) {
                  _requestHeaders['Browser-Id'] = e.value.trim();
                }
              }
              return null;
            }
          : null,
    );
  }

  String _uaLabel() => switch (_uaFallback) {
        1 => '通用桌面 Chrome',
        2 => '移动 Chrome',
        _ => '网盘服务标识',
      };

  /// 错误页里的可读诊断：截图能直接带出 URL / UA 档 / 页面 JS 错误，
  /// 便于下一轮精确定位，而不是只有一句「打不开」。
  String _diagnosticText() {
    String clip(String s) => safeEllipsis(s, 120);
    return <String>[
      if (_currentUrl.isNotEmpty)
        '地址：${clip(sanitizeUrlForLog(_currentUrl))}',
      if (_preflightError.isNotEmpty) '驱动检查：${clip(_preflightError)}',
      '浏览器标识：${_uaLabel()}（第 $_attempt 次重试）',
      if (_lastConsoleError.isNotEmpty) '页面错误：${clip(_lastConsoleError)}',
    ].join('\n');
  }

  /// 图2「打不开登录页」的可见兜底：不再留一片空白屏。
  Widget _buildErrorView(ColorScheme cs) {
    return Container(
      color: cs.surface,
      alignment: Alignment.center,
      padding: const EdgeInsets.fromLTRB(22, 24, 22, 24),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Icon(Icons.error_outline, size: 46, color: cs.primary),
            const SizedBox(height: 14),
            Text(
              '登录页无法打开',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w600,
                color: AppColors.text1,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              _failReason.isNotEmpty
                  ? _failReason
                  : '请检查网络后重试，或返回改用其它登录方式',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, height: 1.4, color: AppColors.text2),
            ),
            const SizedBox(height: 6),
            Text(
              '外部浏览器登录不会自动回传凭据；若仍打不开，可返回选择「扫码登录」或「直填 Cookie」。',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12, height: 1.4, color: AppColors.text3),
            ),
            if (_diagnosticText().isNotEmpty) ...[
              const SizedBox(height: 12),
              Text(
                _diagnosticText(),
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 11, height: 1.5, color: AppColors.text3),
              ),
            ],
            const SizedBox(height: 20),
            FilledButton.icon(
              onPressed: () => unawaited(_reload()),
              icon: const Icon(Icons.refresh, size: 18),
              label: const Text('重新加载'),
            ),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: () => unawaited(_retryWithNextUa()),
                icon: const Icon(Icons.public, size: 17),
                label: const Text('换浏览器标识重试'),
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () => unawaited(_openExternal()),
                    icon: const Icon(Icons.open_in_browser, size: 17),
                    label: const Text('用浏览器打开'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.arrow_back, size: 17),
                    label: const Text('返回'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final hint = _message.isNotEmpty
        ? _message
        : '请在下方页面完成登录，登录成功后会自动返回';
    final showWeb = _ready && _initialUrl.isNotEmpty && _preflightError.isEmpty;
    return Scaffold(
      backgroundColor: AppBackground.scaffoldColor,
      appBar: AppBar(
        titleSpacing: 16,
        title: Text('${widget.provider.name} · 登录'),
      ),
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            if (showWeb)
              LinearProgressIndicator(
                minHeight: 2,
                value:
                    _progress > 0 && _progress < 100 ? _progress / 100 : null,
              ),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.fromLTRB(14, 8, 12, 8),
              color: cs.primary.withValues(alpha: 0.08),
              child: Row(
                children: [
                  Icon(Icons.lock_outline, size: 16, color: cs.primary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      hint,
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.35,
                        color: AppColors.text2,
                      ),
                    ),
                  ),
                  if (_submitting)
                    const Padding(
                      padding: EdgeInsets.only(left: 8),
                      child: SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    ),
                ],
              ),
            ),
            if (_diag.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 0, 14, 6),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    _diag,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11, color: AppColors.text3),
                  ),
                ),
              ),
            Expanded(
              child: Stack(
                children: [
                  Positioned.fill(child: _buildWebArea(cs)),
                  if (_failed) Positioned.fill(child: _buildErrorView(cs)),
                ],
              ),
            ),
            if (_error.isNotEmpty)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.fromLTRB(14, 8, 14, 8),
                color: AppColors.danger.withValues(alpha: 0.1),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 1),
                      child: Icon(
                        Icons.error_outline,
                        size: 16,
                        color: AppColors.danger,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _error,
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.35,
                          color: AppColors.danger,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            Padding(
              padding: EdgeInsets.fromLTRB(
                16,
                8,
                16,
                12 + MediaQuery.paddingOf(context).bottom,
              ),
              child: SizedBox(
                width: double.infinity,
                height: 46,
                child: FilledButton.icon(
                  onPressed:
                      (_submitting ||
                              !_ready ||
                              _initialUrl.isEmpty ||
                              _preflightError.isNotEmpty)
                          ? null
                          : () => unawaited(_submit(manual: true)),
                  icon: _submitting
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.check_circle_outline, size: 18),
                  label: Text(_submitting ? '正在验证登录…' : '我已完成登录'),
                  style: FilledButton.styleFrom(
                    shape: const StadiumBorder(),
                    textStyle: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
