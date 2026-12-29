import 'dart:math';

import 'package:flutter/foundation.dart';

/// 扫码添加接口的一次性会话（设置→接口配置→扫码添加接口）。
///
/// 电视端扫码页打开时 [begin] 生成随机 token 并编码进二维码
/// （`/push?tab=2&tok=<token>`），手机直达「设定」表单提交时带 tok，
/// 网关（PushRouter）校验后 [consume] 一次性消费。无 tok 的旧 /push
/// 推送行为不变（第三方兼容）；带 tok 但过期/已消费/不匹配一律拒绝。
///
/// 安全口径：token 随机 16 字节 hex、5 分钟过期、消费或离页
/// （[invalidate]）即失效；落盘仍走电视端预填确认，不自动保存。
class QrSettingSession {
  QrSettingSession._();
  static final QrSettingSession instance = QrSettingSession._();

  /// token 有效期（扫码页倒计时同源）
  static const Duration ttl = Duration(minutes: 5);

  String? _token;
  DateTime? _expiresAt;

  /// 会话状态修订号：begin/consume/invalidate/过期判定变化时递增，
  /// 扫码页监听后刷新倒计时或自动关闭（事件驱动，不靠轮询猜状态）。
  final ValueNotifier<int> revision = ValueNotifier<int>(0);

  /// 最近一次消费是否成功（扫码页据此自动关闭并 toast）
  bool lastConsumed = false;

  String? get token => _token;
  DateTime? get expiresAt => _expiresAt;

  /// 剩余有效秒数（无会话/已过期为 0）
  int remainingSeconds([DateTime? now]) {
    final exp = _expiresAt;
    if (_token == null || exp == null) return 0;
    final left = exp.difference(now ?? DateTime.now()).inSeconds;
    return left < 0 ? 0 : left;
  }

  bool get isActive => remainingSeconds() > 0;

  /// 开新会话（扫码页进入/点刷新二维码）：旧 token 立即失效。
  /// [now]/[random] 仅供契约测试注入，生产走系统时钟与安全随机。
  String begin({DateTime? now, Random? random}) {
    final r = random ?? Random.secure();
    final bytes = List<int>.generate(16, (_) => r.nextInt(256));
    _token = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    _expiresAt = (now ?? DateTime.now()).add(ttl);
    lastConsumed = false;
    revision.value++;
    return _token!;
  }

  /// 网关校验并消费：匹配且未过期才 true，消费后 token 立即失效
  /// （防同一二维码重复提交）。不匹配/过期返回 false 且不消费现会话
  /// 的剩余机会之外的任何状态——过期会话顺手清掉。
  bool consume(String? tok, {DateTime? now}) {
    if (tok == null || tok.isEmpty || _token == null) return false;
    if (!isActiveAt(now)) {
      _clear();
      return false;
    }
    if (!_constantTimeEquals(tok, _token!)) return false;
    _clear();
    lastConsumed = true;
    revision.value++;
    return true;
  }

  bool isActiveAt(DateTime? now) {
    final exp = _expiresAt;
    if (_token == null || exp == null) return false;
    return (now ?? DateTime.now()).isBefore(exp);
  }

  /// 离开扫码页/手动关闭：token 立即失效（二维码截图转发也用不了）。
  void invalidate() {
    if (_token == null) return;
    _clear();
    revision.value++;
  }

  void _clear() {
    _token = null;
    _expiresAt = null;
  }

  /// 等长逐字比较（不短路），避免时序侧信道猜 token 前缀
  static bool _constantTimeEquals(String a, String b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return diff == 0;
  }

  /// 二维码内容：手机扫码直达设定表单（tab=2）并带一次性 token。
  static String qrUrl(String ip, int port, String token) =>
      'http://$ip:$port/push?tab=2&tok=$token';
}

/// 扫码页网络三态（无网不静默，逐态给明确文案）。
enum QrNetState {
  /// 可扫码（网关就绪 + 有局域网 IP）
  ready,

  /// 网关未就绪（LocalGatewayPort 为空）
  gatewayDown,

  /// 未连 WiFi/以太网（只有蜂窝或无网络，手机扫不到电视）
  noWifi,

  /// 已连网但拿不到局域网 IPv4（多网卡/特殊 ROM）
  noLanIp,
}

/// 纯判定（契约测试直测）：优先级 网关 > WiFi > 局域网 IP。
QrNetState qrNetStateOf({
  required int? port,
  required bool onLan,
  required String? ip,
}) {
  if (port == null) return QrNetState.gatewayDown;
  if (!onLan) return QrNetState.noWifi;
  if (ip == null || ip.isEmpty) return QrNetState.noLanIp;
  return QrNetState.ready;
}

/// 多网卡选局域网 IP：优先 wlan 接口（电视 WiFi 常态），其次 eth，
/// 再退首个私网地址。入参为 (接口名, 地址) 列表，纯逻辑可测。
String? pickLanAddress(List<(String, String)> candidates) {
  if (candidates.isEmpty) return null;
  for (final prefix in const ['wlan', 'eth', 'en']) {
    for (final (name, addr) in candidates) {
      if (name.toLowerCase().startsWith(prefix)) return addr;
    }
  }
  return candidates.first.$2;
}
