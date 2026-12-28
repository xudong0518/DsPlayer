import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ds_player/models/common/fast_play_backend.dart';
import 'package:ds_player/services/binary_plugin/binary_plugin_manager.dart';
import 'package:ds_player/services/binary_plugin/service_manager.dart';
import 'package:ds_player/services/gateway/media_proxy_isolate.dart';
import 'package:ds_player/utils/local_path.dart'
    show isLocalFileRef, isLoopbackUrl;
import 'package:ds_player/utils/storage_pref.dart';

/// 极速播放跳过原因（弹窗状态行据此给出可读文案）
enum FastPlaySkip {
  /// 本地文件（file:// 或裸绝对路径）：代理只能拉 http，包了必失败
  localFile,

  /// m3u8/HLS 清单：仅外部 Go 后端跳过（内置代理已支持 HLS 点播改写）
  hls,

  /// 本机回环地址（/fixad、/file 等已改写地址）：再经本机代理零收益
  loopback,
}

/// 一次起播的极速播放包装结果：详情页据此判定是否走了代理，供代理失败
/// 时「一次直连回退」与状态展示使用。
class FastPlayResolution {
  const FastPlayResolution({
    required this.playUrl,
    required this.directUrl,
    required this.proxied,
    required this.backend,
    required this.hls,
    this.port,
  });

  /// 实际交给播放器的地址（代理地址或原始直连）
  final String playUrl;
  final String directUrl;
  final bool proxied;
  final FastPlayBackend backend;
  final bool hls;
  final int? port;
}

/// 极速播放（2026-12-24 内置代理重构）：
/// - **内置后端（默认）**：应用内置 `MediaProxyIsolate` 代理（直链分段 +
///   HLS 点播清单改写），无需安装任何插件；
/// - **外部 Go 后端**：沿用 mediaProxy 插件/服务方式（需安装并启动服务）。
///
/// 开关打开后点播起播前把直链包成代理地址；外部后端探活通过才包，探活结果
/// 短 TTL 缓存（起播收口同步读，网络探测异步刷新）。本地文件/回环地址一律
/// 豁免；HLS 仅外部 Go 豁免（内置代理支持 HLS 改写）。
abstract final class FastPlayService {
  /// 外部 mediaProxy 插件 1.1.1 默认端口
  static const defaultPort = 5575;

  /// 历史版本插件默认端口（1.1.0 及更早 / 部分市场包）：未读取到实际配置时
  /// 一同尝试，修复「按错误端口探活导致不起作用」
  static const legacyDefaultPort = 57574;

  /// 探活 TTL：短窗——代理挂了尽快失效回直连
  static const _ttl = Duration(seconds: 8);
  static const _timeout = Duration(milliseconds: 1500);

  static bool _alive = false;
  static int? _alivePort;
  static DateTime? _checkedAt;
  static Future<bool>? _inflight;

  /// 最近一次异步解析出的候选端口（供同步 portOf 展示兜底）
  static List<int> _knownPorts = const [];

  /// 当前后端
  static FastPlayBackend get backend => Pref.fastPlayBackend;

  static bool _isMediaProxyText(String s) =>
      s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '').contains('mediaproxy');

  /// 外部 Go 后端候选端口（按优先级）：运行中插件端口 > 插件配置/包默认
  /// 端口 > 运行中服务端口 > 服务配置端口 > 两个历史默认端口
  static Future<List<int>> _externalCandidates() async {
    final ports = <int>[];
    void add(int? p) {
      if (p != null && p > 0 && p < 65536 && !ports.contains(p)) ports.add(p);
    }

    try {
      var infos = BinaryPluginManager.scanned;
      if (infos.isEmpty) infos = await BinaryPluginManager.scan();
      for (final info in infos) {
        final hit = _isMediaProxyText(info.name) ||
            _isMediaProxyText(info.title) ||
            _isMediaProxyText(info.params);
        if (!hit) continue;
        add(BinaryPluginManager.portOf(info.name));
        final cfg = await BinaryPluginManager.loadConfig(info.name, info: info);
        add(info.resolvePort(cfg.params));
        final envPort = int.tryParse(cfg.env['PORT'] ?? cfg.env['port'] ?? '');
        add(envPort);
        final m = RegExp(r'(?:^|\s)(?:-port|--port)\s+(\d+)')
            .firstMatch(cfg.params);
        add(m == null ? null : int.tryParse(m.group(1)!));
      }
    } catch (_) {}

    for (final c in ServiceManager.all) {
      final hit = _isMediaProxyText(c.executable) ||
          _isMediaProxyText(c.name) ||
          _isMediaProxyText(c.params);
      if (!hit) continue;
      add(ServiceManager.portOf(c.id));
      add(c.resolvePort());
      final envPort = int.tryParse(c.env['PORT'] ?? c.env['port'] ?? '');
      add(envPort);
    }
    add(defaultPort);
    add(legacyDefaultPort);
    _knownPorts = ports;
    return ports;
  }

  /// 外部 mediaProxy 服务端口（同步展示用）：优先已知运行/配置端口，
  /// 无则插件默认 5575
  static int portOf() {
    final alive = _alivePort;
    if (_alive && alive != null) return alive;
    final k = _knownPorts;
    if (k.isNotEmpty) return k.first;
    for (final c in ServiceManager.all) {
      if (!_isMediaProxyText(c.executable) && !_isMediaProxyText(c.name)) {
        continue;
      }
      final p = ServiceManager.portOf(c.id) ?? c.resolvePort();
      if (p != null && p > 0) return p;
    }
    for (final info in BinaryPluginManager.scanned) {
      if (!_isMediaProxyText(info.name) &&
          !_isMediaProxyText(info.title) &&
          !_isMediaProxyText(info.params)) {
        continue;
      }
      final p = BinaryPluginManager.portOf(info.name) ??
          info.resolvePort(info.params);
      if (p != null && p > 0) return p;
    }
    return defaultPort;
  }

  /// 播放地址包装（兼容旧调用）：返回最终播放地址
  static Future<String> wrapIfNeeded(
    String url,
    Map<String, String> headers, {
    String? upstream,
  }) async {
    final r = await resolveForPlay(url, headers, upstream: upstream);
    return r.playUrl;
  }

  /// 播放地址包装（详情页收口）：返回代理/直连结果与后端元数据
  static Future<FastPlayResolution> resolveForPlay(
    String url,
    Map<String, String> headers, {
    String? upstream,
    FastPlayBackend? backendOverride,
    bool? enabledOverride,
    int? threadOverride,
    int? chunkMbOverride,
  }) async {
    final backend = backendOverride ?? Pref.fastPlayBackend;
    final enabled = enabledOverride ?? Pref.fastPlay;
    final hls = isHlsUrl(url) || (upstream != null && isHlsUrl(upstream));
    FastPlayResolution direct() => FastPlayResolution(
          playUrl: url,
          directUrl: url,
          proxied: false,
          backend: backend,
          hls: hls,
        );
    if (!enabled) return direct();
    if (isLocalFileRef(url)) return direct();
    if (!url.startsWith('http')) return direct();
    if (skipReason(url, backend: backend) != null ||
        (upstream != null && skipReason(upstream, backend: backend) != null)) {
      return direct();
    }
    if (backend == FastPlayBackend.builtin) {
      final int port;
      try {
        port = await MediaProxyIsolate.ensure();
      } catch (_) {
        return direct(); // 内置代理拉起失败静默直连
      }
      // 并发/分块：面板本次调整优先，缺省取全局默认（设置页滑条维护）。
      // HLS 清单本身单线程改写，分片由播放器逐片请求，不吃分段参数。
      final thread =
          hls ? 1 : (threadOverride ?? Pref.fastPlayThread).clamp(1, 16);
      final chunkMb =
          (chunkMbOverride ?? Pref.fastPlayChunkMb).clamp(1, 64);
      final wrapped = 'http://127.0.0.1:$port/mediaProxy'
          '?url=${Uri.encodeComponent(url)}'
          '&headers=${Uri.encodeComponent(jsonEncode(headers))}'
          '&thread=$thread&chunk=${chunkMb * 1024 * 1024}'
          '${hls ? '&hls=1' : ''}';
      return FastPlayResolution(
        playUrl: wrapped,
        directUrl: url,
        proxied: true,
        backend: backend,
        hls: hls,
        port: port,
      );
    }
    final port = await _probeExternal();
    if (port == null) return direct();
    // 外部 Go 协议只认 thread（并发）；分块大小无对应参数，不下发，
    // 面板侧对外部档禁用分块滑条并明示，避免假装生效。
    final thread = (threadOverride ?? Pref.fastPlayThread).clamp(1, 16);
    final wrapped = 'http://127.0.0.1:$port/mediaProxy'
        '?url=${Uri.encodeComponent(url)}'
        '&header=${Uri.encodeComponent(jsonEncode(headers))}'
        '&thread=$thread';
    return FastPlayResolution(
      playUrl: wrapped,
      directUrl: url,
      proxied: true,
      backend: backend,
      hls: hls,
      port: port,
    );
  }

  /// 是否 HLS 地址（按全文匹配 m3u，覆盖直链/fixad 编码/源侧代理提示）
  static bool isHlsUrl(String url) => url.toLowerCase().contains('m3u');

  /// 极速播放跳过原因（纯函数）：内置后端仅豁免本地文件/回环；外部 Go
  /// 额外豁免 HLS 清单（原 Go 代理不改写清单）。
  static FastPlaySkip? skipReason(
    String url, {
    FastPlayBackend? backend,
  }) {
    if (isLocalFileRef(url)) return FastPlaySkip.localFile;
    final b = backend ?? FastPlayBackend.builtin;
    if (b == FastPlayBackend.external && isHlsUrl(url)) return FastPlaySkip.hls;
    if (isLoopbackUrl(url)) return FastPlaySkip.loopback;
    return null;
  }

  /// 极速播放豁免判定（纯函数，兼容旧调用）
  static bool exempt(String url, {FastPlayBackend? backend}) =>
      skipReason(url, backend: backend) != null;

  /// 主动预热探活（开关打开/切换后端时调用；TTL 内复用缓存）
  static Future<bool> refresh() async {
    if (Pref.fastPlayBackend == FastPlayBackend.builtin) {
      try {
        await MediaProxyIsolate.ensure();
        return true;
      } catch (_) {
        return false;
      }
    }
    return (await _probeExternal()) != null;
  }

  /// 外部后端探活（TTL 缓存 + 同刻并发去重）：有 HTTP 响应即健康
  ///（404 也证明服务在，对齐 BinaryPluginManager.probeHealth）
  static Future<int?> _probeExternal() {
    final at = _checkedAt;
    if (at != null &&
        _alive &&
        _alivePort != null &&
        DateTime.now().difference(at) < _ttl) {
      return Future.value(_alivePort);
    }
    final inflight = _inflight;
    if (inflight != null) {
      return inflight.then((_) => _alive ? _alivePort : null);
    }
    final f = _doProbeExternalInner();
    _inflight = f;
    unawaited(f.whenComplete(() {
      if (identical(_inflight, f)) _inflight = null;
    }));
    return f.then((_) => _alive ? _alivePort : null);
  }

  static Future<bool> _doProbeExternalInner() async {
    final ports = await _externalCandidates();
    for (final port in ports) {
      if (await _probePort(port)) {
        _alive = true;
        _alivePort = port;
        _checkedAt = DateTime.now();
        return true;
      }
    }
    _alive = false;
    _alivePort = null;
    _checkedAt = DateTime.now();
    return false;
  }

  static Future<bool> _probePort(int port) async {
    final client = HttpClient()
      ..connectionTimeout = _timeout
      ..idleTimeout = const Duration(seconds: 2);
    try {
      final req = await client.getUrl(Uri.parse('http://127.0.0.1:$port/'));
      final res = await req.close().timeout(_timeout);
      await res.drain<void>().timeout(_timeout);
      return res.statusCode > 0;
    } catch (_) {
      return false; // 未装/未启/无响应
    } finally {
      client.close(force: true);
    }
  }

  /// 状态探测（播放链接弹窗/设置展示）：返回当前后端的可用性与端口
  static Future<({bool ok, int? port, FastPlayBackend backend})>
      probeStatus() async {
    final b = Pref.fastPlayBackend;
    if (b == FastPlayBackend.builtin) {
      try {
        final p = await MediaProxyIsolate.ensure();
        return (ok: true, port: p, backend: b);
      } catch (_) {
        return (ok: false, port: null, backend: b);
      }
    }
    final p = await _probeExternal();
    return (ok: p != null, port: p, backend: b);
  }

  /// 测试隔离用：清空探活缓存
  static void resetProbeCache() {
    _alive = false;
    _alivePort = null;
    _checkedAt = null;
    _inflight = null;
    _knownPorts = const [];
  }
}
