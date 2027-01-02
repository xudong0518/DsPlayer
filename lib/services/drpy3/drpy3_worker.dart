/// drpy3 引擎 worker isolate（2026-09-30 架构改造：引擎执行搬离主 isolate）。
///
/// 背景：QuickjsEngine 是同步泵模型（FFI 直调，纯 CPU 段如 wasm 解密一次
/// 跑完）——此前 Drpy3Host 全部在主 isolate 创建执行，央视频 wasm 代理
/// 每段解密同步占死 UI 线程，壳子卡慢（cat 版跑在 qjs worker isolate 无
/// 此问题）。本文件把引擎池整体搬进独立 isolate：wasm 解密满载 worker
/// 线程，主 isolate 只做 SendPort 收发，执行模型与 cat 对齐。
///
/// 结构：worker 内保留「每源一个 Drpy3Host」的池（per-engine 回调表
/// （qjs_ultra DsPlayer 补丁）下多实例并存安全，线上既有形态），LRU 淘汰、
/// store 快照、后台错误排空全部内化；主 isolate 通过 [Drpy3Service] 门面
/// 发消息，协议见 [_handle]。
///
/// isolate 边界约束（逐项核过）：
/// - rootBundle / platform channel 不可用 → bundle 源码、bytecode 缓存目录
///   由主 isolate 解析后经 spawn 参数传入；
/// - LocalGatewayPort 是主 isolate 静态 → 网关端口经 spawn 参数初值 +
///   `setGatewayPort` 消息动态更新（端口 9978..9998 漂移 + 网关重启）；
/// - dart:io（loadAsset/bytecode 缓存）/ Timer（drain）/ debugPrint 均可
///   isolate 内使用；print 走共享 stdout → logcat I/flutter。
library;

import 'dart:async';
import 'dart:convert' show jsonDecode;
import 'dart:isolate' show ReceivePort, SendPort;
import 'dart:io' show File;

import 'package:ds_player/services/drpy3/drpy3_host.dart';
import 'package:flutter/foundation.dart';

/// spawn 参数（全为可跨 isolate 的纯值）。
class Drpy3WorkerConfig {
  final SendPort sendPort;
  final String bundleSource;
  final String libPath;
  final String fjsVersion;
  final String? bytecodeCacheDir;
  final String? bytecodeCacheTag;
  final int? gatewayPort;

  /// 引擎池上限 = 用户的 qjs 并发设置（Pref.qjsEngineConcurrency，默认 8，
  /// 1-32）。此前写死 4：源检测/聚合搜索按 8 并发派发 dr3 源时，池容量
  /// 小于在途数 → LRU 边跑边逐出在途引擎（「源未装载」/重复冷建）。
  final int poolLimit;

  const Drpy3WorkerConfig({
    required this.sendPort,
    required this.bundleSource,
    required this.libPath,
    required this.fjsVersion,
    this.bytecodeCacheDir,
    this.bytecodeCacheTag,
    this.gatewayPort,
    this.poolLimit = 8,
  });
}

/// 池上限（spawn 时由 config 注入，见 [Drpy3WorkerConfig.poolLimit]）。
int _poolLimit = 8;

/// 源 key → 独立引擎宿主。插入序即 LRU 序（touch = 摘除重插）。
final _hosts = <String, Drpy3Host>{};
final _creating = <String, Future<Drpy3Host>>{};
final _sourceDirs = <String, String>{};

/// 主 isolate 随 load 直传的内置本地模块（归一名→源码）。文件播种到
/// 源目录在真机未生效（evalModule 宿主未注册模块多次）——内容直传
/// 不依赖源目录可写/引擎进程读 sdcard，loadAsset 优先命中此处。
final _localModules = <String, Map<String, String>>{};
int? _gatewayPort;
late SendPort _main;
late String _bundleSource;
late String _libPath;
late String _fjsVersion;
late String? _bytecodeCacheDir;
late String? _bytecodeCacheTag;
Timer? _drainTimer;
bool _soChecked = false;

/// isolate 顶层入口（Isolate.spawn 用；debugName 'drpy3_worker'）。
/// 协议简化：worker 全部回包/主动消息走 config.sendPort（主侧 ready 端口
/// 不关闭持续接收）；主侧发来的独立回包端口（可选）收到后切换——此前
/// ready 端口被主侧 close 后响应全丢、且本侧把端口消息当非 Map 静默
/// 丢弃，双端死锁（2026-09-30 真机实锤）。
@pragma('vm:entry-point')
void drpy3WorkerMain(Drpy3WorkerConfig config) {
  _main = config.sendPort;
  _bundleSource = config.bundleSource;
  _libPath = config.libPath;
  _fjsVersion = config.fjsVersion;
  _bytecodeCacheDir = config.bytecodeCacheDir;
  _bytecodeCacheTag = config.bytecodeCacheTag;
  _gatewayPort = config.gatewayPort;
  _poolLimit = config.poolLimit.clamp(1, 32);
  final recv = ReceivePort();
  _main.send({'type': 'ready', 'port': recv.sendPort});
  recv.listen(_onMessage);
}

void _onMessage(dynamic raw) {
  if (raw is SendPort) {
    _main = raw; // 主侧回包端口切换（优先用它，避开 ready 端口关闭态）
    return;
  }
  if (raw is! Map) return;
  final op = raw['op']?.toString() ?? '';
  switch (op) {
    case 'webviewFetchResult':
      final c = _webviewPending.remove(raw['wfId']?.toString());
      if (c != null && !c.isCompleted) {
        if (raw['ok'] == true) {
          c.complete(Map<String, dynamic>.from(raw['result'] as Map));
        } else {
          c.completeError(StateError(raw['error']?.toString() ?? '过盾失败'));
        }
      }
      return;
    case 'setGatewayPort':
      _gatewayPort = raw['port'] as int?;
      return;
    case 'load':
      _run(raw, () async {
        await loadSource(
            raw['code'].toString(), raw['key'].toString(),
            extend: raw['extend'], localDir: raw['localDir']?.toString(),
            localModules: raw['localModules'] is Map
                ? {
                    for (final e in (raw['localModules'] as Map).entries)
                      e.key.toString(): e.value.toString()
                  }
                : null,
            snapshot: raw['snapshot']?.toString());
        return null;
      });
      return;
    case 'call':
      _run(raw, () =>
          call(raw['key'].toString(), raw['method'].toString(),
              (raw['args'] as List?) ?? const []));
      return;
    case 'callDynamic':
      _run(raw, () async {
        final r = await callDynamic(raw['key'].toString(),
            raw['method'].toString(), (raw['args'] as List?) ?? const []);
        return r; // 五元组 List / 其他 dynamic 原样过 isolate
      });
      return;
    case 'evict':
      _run(raw, () => evict(raw['key'].toString()));
      return;
    case 'storeImport':
      _run(raw, () async {
        await storeImport(raw['key'].toString(), raw['json'].toString());
        return null;
      });
      return;
    case 'shutdownAll':
      _run(raw, () async {
        for (final key in _hosts.keys.toList()) {
          await _retire(key);
        }
        return null;
      });
      return;
    case 'diag':
      // 诊断分层（2026-09-30 worker 内 callAsync 卡死定位）：engine 基本
      // 求值 → capabilities（callAsync 全链）逐级打点，回传每步耗时
      _run(raw, () async {
        final steps = <String, Object?>{};
        final host = await _hostFor('__diag');
        final sw = Stopwatch()..start();
        final one = await host.engine.evaluateAsync('1+1');
        steps['eval'] = '$one (${sw.elapsedMilliseconds}ms)';
        sw.reset();
        final caps = await host.capabilities();
        steps['caps'] = '${caps.keys.toList()} (${sw.elapsedMilliseconds}ms)';
        sw.reset();
        await host.loadSource(
            "export default { meta: { title: 'd', host: 'http://127.0.0.1:9' } };",
            '__diag_src');
        steps['load'] = '${sw.elapsedMilliseconds}ms';
        sw.reset();
        final home = await host.callSource('__diag_src', 'home', ['']);
        steps['home'] = '${home.keys.toList()} (${sw.elapsedMilliseconds}ms)';
        // 第二实例对照（多实例并存 + 后续实例装载健康度）
        sw.reset();
        final host2 = await _hostFor('__diag2');
        await host2.loadSource(
            "export default { meta: { title: 'd2', host: 'http://127.0.0.1:9' } };",
            '__diag2_src');
        final home2 = await host2.callSource('__diag2_src', 'home', ['']);
        steps['second'] =
            '${home2.keys.toList()} (${sw.elapsedMilliseconds}ms)';
        await evict('__diag');
        await evict('__diag_src');
        await evict('__diag2');
        await evict('__diag2_src');
        return steps;
      });
      return;
    default:
      final id = raw['id'];
      if (id is int) {
        _main.send({'id': id, 'ok': false, 'err': {'kind': 'state', 'msg': '未知 op: $op'}});
      }
  }
}

/// 执行 op 并回包：异常分类序列化（Drpy3Exception 保结构字段，其余转消息）。
void _run(Map req, Future<Object?> Function() body) {
  final id = req['id'] as int;
  body().then((result) {
    _main.send({'id': id, 'ok': true, 'result': result});
  }).catchError((Object e, StackTrace st) {
    _main.send({'id': id, 'ok': false, 'err': _serializeError(e)});
  });
}

Map<String, dynamic> _serializeError(Object e) {
  if (e is Drpy3Exception) {
    return {
      'kind': 'drpy3',
      'stage': e.stage,
      'error': e.error,
      'hint': e.hint,
      'rule': e.rule,
    };
  }
  return {'kind': 'other', 'msg': e.toString()};
}

// ────────── 引擎池（原 Drpy3Service 私有实现整体内化） ──────────

Future<void> loadSource(String code, String key,
    {Object? extend,
    String? localDir,
    Map<String, String>? localModules,
    String? snapshot}) async {
  if (localDir != null) _sourceDirs[key] = localDir;
  if (localModules != null && localModules.isNotEmpty) {
    _localModules[key] = localModules;
  }
  if (_hosts.containsKey(key)) await _retire(key); // 重建 = 快照+close 旧实例
  final h = await _hostFor(key);
  // 快照恢复：门面随 load 携带（Pref 在主 isolate），建好引擎立即导入
  if (snapshot != null && snapshot.isNotEmpty) {
    try {
      await h.storeImport(snapshot);
    } catch (e) {
      debugPrint('[drpy3/$key] store 恢复失败（忽略）: $e');
    }
  }
  try {
    await h.loadSource(code, key, extend: extend);
  } catch (e, st) {
    // 诊断（worker load ReferenceError 排查）：全量后台错误 + Dart 堆栈
    for (final err in h.drainJobErrors()) {
      debugPrint('[drpy3-worker] load bg error: $err');
    }
    debugPrint('[drpy3-worker] load $key failed: $e\n$st');
    _main.send({'type': 'log', 'msg': 'dr3 load $key 失败: $e'});
    rethrow;
  }
}

Future<Map<String, dynamic>> call(
    String key, String method, List<dynamic> args) async {
  final h = await _hostFor(key);
  try {
    return await h.callSource(key, method, args);
  } catch (e, st) {
    // 诊断（worker ReferenceError 排查）：全量后台错误 + Dart 堆栈
    for (final err in h.drainJobErrors()) {
      debugPrint('[drpy3-worker] bg error: $err');
    }
    debugPrint('[drpy3-worker] call $key.$method failed: $e\n$st');
    _main.send({'type': 'log', 'msg': 'dr3 call $key.$method 失败: $e'});
    rethrow;
  }
}

Future<dynamic> callDynamic(
    String key, String method, List<dynamic> args) async {
  final h = await _hostFor(key);
  return h.callSourceDynamic(key, method, args);
}

/// 主动销毁某源 runtime（本地源热更：源文件变化后销毁，下次访问重装）。
Future<void> evict(String key) => _retire(key);

Future<void> storeImport(String key, String json) async {
  final h = await _hostFor(key);
  await h.storeImport(json);
}

Future<Drpy3Host> _hostFor(String key) {
  final existing = _hosts.remove(key);
  if (existing != null) {
    _hosts[key] = existing; // 重插 = 移到 LRU 尾（最新）
    return Future.value(existing);
  }
  return _creating[key] ??= _createHost(key);
}

Future<Drpy3Host> _createHost(String key) async {
  try {
    final host = await Drpy3Host.create(
      bundleSource: _bundleSource,
      handlers: _WorkerHandlers(key),
      fjsVersion: _fjsVersion,
      libPath: _libPath,
      bytecodeCacheDir: _bytecodeCacheDir,
      bytecodeCacheTag: _bytecodeCacheTag,
    );
    _hosts[key] = host;
    if (!_soChecked) {
      _soChecked = true;
      final fresh = host.engine.hasStackTopRefresh;
      debugPrint('[drpy3-worker] so stack-top refresh: $fresh'
          '${fresh ? '' : '（QJS 插件 so 过旧 <1.0.5，建议升级）'}');
      _main.send({'type': 'soOutdated', 'outdated': !fresh});
    }
    _evictOverflow();
    _drainTimer ??= Timer.periodic(const Duration(seconds: 30), (_) {
      for (final h in _hosts.values) {
        for (final e in h.drainJobErrors()) {
          debugPrint('[drpy3] background js error: $e');
        }
      }
    });
    return host;
  } finally {
    _creating.remove(key);
  }
}

/// 上次快照占位（worker 侧不落盘；主 isolate 持久化到 Pref——create 时
/// 需要恢复的快照由门面随 `load` 消息携带，见 loadSource 的 snapshot 参数）。

void _evictOverflow() {
  while (_hosts.length > _poolLimit) {
    final oldest = _hosts.keys.first;
    unawaited(_retire(oldest)); // _retire 内部 remove+快照+close
  }
}

/// 销毁前导出 store 快照回传主 isolate 落盘（Pref 在主 isolate），再 close。
/// remove 也在此统一（调用方只给 key）。
Future<void> _retire(String key) async {
  final h = _hosts.remove(key);
  if (h == null) return;
  try {
    final snap = await h.storeExport();
    if (snap.isNotEmpty && snap != '{}') {
      _main.send({'type': 'snapshot', 'key': key, 'json': snap});
    }
  } catch (e) {
    debugPrint('[drpy3/$key] store 导出失败: $e');
  }
  try {
    await h.close();
  } catch (e) {
    debugPrint('[drpy3/$key] close 失败: $e');
  }
  _main.send({'type': 'evicted', 'key': key});
}

/// 桥处理器（原 _SourceHandlers 内化）：loadAsset 按 worker 内 _sourceDirs；
/// getProxy 用动态端口拼三引擎统一代理形态。
/// webview 过盾回环挂起表（worker 无 UI，请求转主 isolate 真 WebView）
final _webviewPending = <String, Completer<Map<String, dynamic>>>{};
int _webviewSeq = 0;

class _WorkerHandlers extends Drpy3IoHandlers {
  _WorkerHandlers(this.key);
  final String key;

  /// request({webview:true})：过盾取页，回传 content +
  /// headers(cookie/user-agent) 供源复用。失败走 req 契约出错不抛
  /// （content 空 + headers.error 明示原因），不挂死。
  ///
  /// 通道选择：优先主进程网关回环端点 /webviewFetch（与 py 源
  /// self.webview_fetch 同一端点，仅 loopback）——本进程 isolate 与
  /// IPC 引擎进程（:qjs）两种模式都通。原 _main.send 事件回环只在
  /// isolate 模式成立：IPC 模式下事件只能随 dr3Call 响应捎带、而响应
  /// 要等本次 home 调用完成才发出，worker 等回包与主进程等响应互锁，
  /// home 必吃满超时（真机实锤过盾示例源首页恒空）。网关端口未注入时
  /// （网关未起）才回落事件回环。
  @override
  Future<Map<String, dynamic>> req(
      String url, Map<String, dynamic> options) async {
    if (options['webview'] != true) return super.req(url, options);
    final timeoutMs = (options['timeout'] as num?)?.toInt() ?? 45000;
    final port = _gatewayPort;
    if (port != null) return _webviewViaGateway(url, options, port, timeoutMs);
    final wfId = 'wf${_webviewSeq++}';
    final c = Completer<Map<String, dynamic>>();
    _webviewPending[wfId] = c;
    _main.send({
      'type': 'webviewFetch',
      'wfId': wfId,
      'url': url,
      'headers': options['headers'] ?? const {},
      'timeoutMs': timeoutMs,
    });
    try {
      final r = await c.future
          .timeout(Duration(milliseconds: timeoutMs + 10000));
      return {
        'content': r['content'] ?? '',
        'headers': {
          'status': 'HTTP/1.1 200',
          ...Map<String, dynamic>.from((r['headers'] as Map?) ?? const {}),
        },
      };
    } catch (e) {
      return {
        'content': '',
        'headers': {'error': 'webview 过盾失败: $e'},
      };
    } finally {
      _webviewPending.remove(wfId);
    }
  }

  /// 网关回环过盾：POST /webviewFetch {url, headers, timeout(秒)}，
  /// 响应 {content, final_url, cookie, user_agent, headers} 或
  /// {error}（local_gateway._handleWebviewFetch 契约，与 py 基类同款）。
  Future<Map<String, dynamic>> _webviewViaGateway(String url,
      Map<String, dynamic> options, int port, int timeoutMs) async {
    final r = await super.req('http://127.0.0.1:$port/webviewFetch', {
      'method': 'POST',
      'headers': {'content-type': 'application/json'},
      'data': {
        'url': url,
        'headers': options['headers'] ?? const {},
        'timeout': (timeoutMs / 1000).ceil(),
      },
      // 网关侧过盾上限 timeout 秒，本侧多等 10s 收尾（同 py 基类 +15 口径）
      'timeout': timeoutMs + 10000,
    });
    final raw = r['content']?.toString() ?? '';
    Map<String, dynamic>? m;
    try {
      final d = jsonDecode(raw);
      if (d is Map) m = d.cast<String, dynamic>();
    } catch (_) {}
    if (m == null || m['error'] != null) {
      final err = m?['error']?.toString() ??
          (r['headers'] as Map?)?['error']?.toString() ??
          'webviewFetch 响应异常';
      return {
        'content': '',
        'headers': {'error': 'webview 过盾失败: $err'},
      };
    }
    return {
      'content': m['content'] ?? '',
      'headers': {
        'status': 'HTTP/1.1 200',
        ...Map<String, dynamic>.from((m['headers'] as Map?) ?? const {}),
      },
    };
  }

  @override
  Future<Object?> loadAsset(String path) async {
    final bundled = _localModules[key]?[path] ??
        _localModules[key]?[path.replaceFirst(RegExp(r'^\./'), '')];
    if (bundled != null && bundled.isNotEmpty) return bundled;
    final dir = _sourceDirs[key];
    if (dir == null) return null;
    final rel = path.replaceFirst(RegExp(r'^\./'), '');
    // 逃逸守卫：归一后最多越到源目录上一级（../ 合法），再深拒绝
    final parts = rel.split('/');
    var depth = 0;
    for (final seg in parts) {
      if (seg == '..') {
        depth--;
        if (depth < -1) return null;
      } else if (seg.isNotEmpty && seg != '.') {
        depth++;
      }
    }
    final f = File('$dir/$rel');
    if (f.existsSync()) return f.readAsStringSync();
    // 回退：源在子目录、lib/ 在 dr3 根目录时逐级向上找（最多两级，
    // 覆盖 spider/dr3/<子目录>/源 + spider/dr3/lib/ 布局）
    var parent = File(dir).parent.path;
    for (var i = 0; i < 2; i++) {
      final up = File('$parent/$rel');
      if (up.existsSync()) return up.readAsStringSync();
      final next = File(parent).parent.path;
      if (next == parent) break;
      parent = next;
    }
    return null;
  }

  @override
  Future<String?> getProxy(bool isPublic) async {
    final port = _gatewayPort;
    if (port == null) return null;
    return 'http://127.0.0.1:$port/api/${Uri.encodeComponent(key)}/'
        'proxy?do=drpy3&siteKey=${Uri.encodeComponent(key)}';
  }
}
