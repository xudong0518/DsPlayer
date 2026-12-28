import 'dart:async';
import 'dart:io' show WebSocket;

import 'package:ds_player/services/t4/danmaku_service.dart';
import 'package:ds_player/services/t4/danmaku_spec.dart';
import 'package:ds_player/utils/json_utils.dart';
import 'package:flutter/foundation.dart' show debugPrint;

/// 实时弹幕连接状态（直播无时间轴场景：连接态直接提示，不上时间轴）
enum DanmakuLiveStatus {
  connecting,
  connected,
  reconnecting,
  failed,
  stopped,
}

/// 实时弹幕订阅（2026-12，docs 见 DanmakuSpec 注释）。
///
/// 适用场景：drpy3 等 JS 规则 / Web 源在**直播**这类没有时间轴的内容上声明
/// `danmaku` 订阅（ws/wss 端点或 `web://` 弹幕页）——收到即上屏，不走
/// 时间轴游标。生命周期由宿主（播放页）持有：起播 start、换台/退出 stop
/// （stop 幂等，清连接、退避计时器与订阅，防退出后仍回调 UI）。
///
/// 重连策略：掉线自动退避重连最多 [maxRetries] 次，状态经 [onStatus] 上报
/// 供宿主显示「连接中/已连接/重连中/失败」提示；stop 后不再重连。
class DanmakuLiveService {
  DanmakuLiveService({required this.onItem, required this.onStatus});

  /// 单条弹幕回调（已解析，禁止在此做重活）
  final void Function(DanmakuItem item) onItem;

  /// 状态回调（UI 提示连接状态用）
  final void Function(DanmakuLiveStatus status, String message) onStatus;

  static const int maxRetries = 3;

  WebSocket? _socket;
  StreamSubscription<dynamic>? _sub;
  Timer? _retryTimer;
  bool _stopped = true;
  int _attempt = 0;

  bool get running => _socket != null;

  /// 开始订阅（幂等：先停旧连接）。[url] 支持 ws/wss 与 http(s)（自动换
  /// scheme）；不可识别直接 failed。
  Future<void> start(
    String url, {
    Map<String, String> headers = const {},
  }) async {
    await stop(notify: false);
    _stopped = false;
    _attempt = 0;
    _lastUrl = url;
    _lastHeaders = headers;
    await _connect(url, headers);
  }

  Future<void> _connect(String url, Map<String, String> headers) async {
    final wsUrl = normalizeWsUrl(url);
    if (wsUrl == null) {
      onStatus(DanmakuLiveStatus.failed, '弹幕订阅地址无效：$url');
      return;
    }
    onStatus(
      _attempt == 0 ? DanmakuLiveStatus.connecting : DanmakuLiveStatus.reconnecting,
      _attempt == 0 ? '弹幕连接中…' : '弹幕重连中（第 $_attempt 次）…',
    );
    try {
      final ws = await WebSocket.connect(
        wsUrl,
        headers: headers,
      ).timeout(const Duration(seconds: 10));
      if (_stopped) {
        await ws.close();
        return;
      }
      _socket = ws;
      _attempt = 0;
      onStatus(DanmakuLiveStatus.connected, '弹幕已连接');
      _sub = ws.listen(
        _onFrame,
        onError: (Object e) {
          debugPrint('[DanmakuLive] socket error: $e');
          _onDrop('弹幕连接中断');
        },
        onDone: () => _onDrop('弹幕连接已断开'),
        cancelOnError: true,
      );
    } catch (e) {
      debugPrint('[DanmakuLive] connect failed: $e');
      _socket = null;
      _scheduleReconnect(url, headers, '连接失败：$e');
    }
  }

  void _onFrame(dynamic raw) {
    final text = raw is String ? raw : raw?.toString() ?? '';
    final items = parseFrames(text);
    for (final item in items) {
      onItem(item);
    }
  }

  void _onDrop(String reason) {
    _socket = null;
    unawaited(_sub?.cancel());
    _sub = null;
    if (_stopped) return;
    _scheduleReconnect(_lastUrl, _lastHeaders, reason);
  }

  String _lastUrl = '';
  Map<String, String> _lastHeaders = const {};

  void _scheduleReconnect(
    String url,
    Map<String, String> headers,
    String reason,
  ) {
    _lastUrl = url;
    _lastHeaders = headers;
    if (_stopped) return;
    if (_attempt >= maxRetries) {
      onStatus(DanmakuLiveStatus.failed, '$reason（已重试 $maxRetries 次）');
      return;
    }
    _attempt++;
    onStatus(DanmakuLiveStatus.reconnecting, '$reason，正在重连…');
    _retryTimer?.cancel();
    _retryTimer = Timer(
      Duration(milliseconds: 800 * _attempt),
      () {
        if (_stopped) return;
        unawaited(_connect(url, headers));
      },
    );
  }

  /// 停止并清理（换台/退出播放必调；幂等）
  Future<void> stop({bool notify = true}) async {
    _stopped = true;
    _retryTimer?.cancel();
    _retryTimer = null;
    await _sub?.cancel();
    _sub = null;
    final ws = _socket;
    _socket = null;
    if (ws != null) {
      try {
        await ws.close();
      } catch (_) {}
    }
    if (notify) onStatus(DanmakuLiveStatus.stopped, '弹幕已停止');
    _attempt = 0;
  }

  /// 订阅地址归一：ws/wss 原样；http(s) → ws(s)；其余不可识别返回 null。
  /// `web://` 剥前缀后若不是 ws 端点同样按 http(s) 处理（页面地址转 ws 尝试
  /// 订阅，失败由状态提示兜底——不在壳子侧猜页面结构）。
  static String? normalizeWsUrl(String raw) {
    var s = raw.trim();
    if (s.isEmpty) return null;
    if (s.toLowerCase().startsWith('web://')) {
      s = s.substring('web://'.length);
    }
    final lower = s.toLowerCase();
    if (lower.startsWith('ws://') || lower.startsWith('wss://')) return s;
    if (lower.startsWith('https://')) return 'wss://${s.substring(8)}';
    if (lower.startsWith('http://')) return 'ws://${s.substring(7)}';
    return null;
  }

  /// 帧解析（纯函数，单测直调）：
  /// - JSON 对象/数组 → 条目（`{text,...}` / `{data:{...}}` / `[{...}]`）；
  ///   解析成功但无文本条目 = 控制帧（心跳/订阅回执），返回空表；
  /// - 其余按纯文本一条弹幕处理（弹幕协议的简写形态）。
  static List<DanmakuItem> parseFrames(String raw) {
    final s = raw.trim();
    if (s.isEmpty) return const [];
    if (s.startsWith('{') || s.startsWith('[')) {
      dynamic v;
      try {
        v = JsonUtils.parse(s);
      } catch (_) {
        return const []; // JSON 坏帧丢弃，不把原文当弹幕刷屏
      }
      final target = _unwrap(v);
      final list = target is List ? target : (target is Map ? [target] : null);
      if (list == null) return const [];
      return DanmakuSpec.parseItems(list);
    }
    return [DanmakuItem(time: 0, text: s)];
  }

  /// 常见包裹键解一层（data/danmaku/danmu/msg/list/items）
  static dynamic _unwrap(dynamic v) {
    if (v is Map) {
      for (final k in const [
        'data',
        'danmaku',
        'danmu',
        'msg',
        'list',
        'items',
      ]) {
        final inner = v[k];
        if (inner is List || inner is Map) return inner;
      }
    }
    return v;
  }
}