import 'package:ds_player/services/t4/danmaku_service.dart';

/// 弹幕描述符种类（2026-12 实时弹幕 / Web 源随集推送弹幕）
enum DanmakuSpecKind {
  /// 显式声明「本集/本线路没有弹幕」：跳过自动匹配，避免按片名硬塞别的剧集
  none,

  /// 普通弹幕文件地址（XML / JSON，走 DanmakuService 解析 + 时间轴）
  url,

  /// 实时弹幕订阅（直播无时间轴）：ws/wss 端点或 `web://` 直播弹幕页，
  /// 由 DanmakuLiveService 长连接推屏
  live,

  /// 内联弹幕内容（源直接给条目数组，免二次请求）
  inline,
}

/// 源侧弹幕描述符：`danmaku` 字段的归一解析结果（纯数据，可离线单测）。
///
/// **接口约定（壳子侧自定，QJS/Web 源侧后续同步同一形态）**：
/// - 缺省 / `null` → 无描述符（宿主回落「按片名自动匹配」）；
/// - `false` / `"none"` / `"no"` / `"-"` / `""` → [DanmakuSpecKind.none]
///   （显式声明没有弹幕，**不再自动匹配**）；
/// - 字符串 → 按 scheme 分流：`ws://`/`wss://`/`web://` → [live]，
///   `http(s)://` → [url]；
/// - 数组 → [inline]（元素为字符串或 `{text,time,color,mode}`）；
/// - 对象 → 键优先序：`none:true` → none；`live|ws|subscribe` → live；
///   `items|inline|list` → inline（可与 `url` 并存）；`url` → 普通地址或
///   `web://` 直播弹幕页；`protocol` 显式 `ws|live` 时 `url` 按 live 处理。
///   另认 `headers`（请求头）与 `name`（展示名）。
///
/// 三种挂载粒度（整部 / 线路 / 单集）在源侧展开成同一字段——解析只认形态，
/// 不关心它挂在哪一层。
class DanmakuSpec {
  final DanmakuSpecKind kind;

  /// [DanmakuSpecKind.url] = 弹幕文件地址；
  /// [DanmakuSpecKind.live] = 订阅地址（ws/wss，或 `web://` 剥前缀后的页面）
  final String url;

  /// 订阅/下载附加请求头（可选）
  final Map<String, String> headers;

  /// 内联条目（[DanmakuSpecKind.inline]，可与 [url] 并存）
  final List<DanmakuItem> inline;

  /// 展示名（弹幕面板/连接状态提示用，可空）
  final String label;

  const DanmakuSpec({
    required this.kind,
    this.url = '',
    this.headers = const {},
    this.inline = const [],
    this.label = '',
  });

  bool get isEmpty => kind == DanmakuSpecKind.none
      ? true
      : url.isEmpty && inline.isEmpty;

  /// 普通地址形态（兼容 T4PlayResult.danmakuUrl 单字段消费点）
  String get plainUrl => kind == DanmakuSpecKind.url && inline.isEmpty ? url : '';

  static const DanmakuSpec none = DanmakuSpec(kind: DanmakuSpecKind.none);

  /// 解析源侧 `danmaku` 字段。返回 null = 未提供（走自动匹配）。
  static DanmakuSpec? parse(dynamic raw) {
    if (raw == null) return null;
    if (raw == false) return none;
    if (raw is List) {
      final items = parseItems(raw);
      return items.isEmpty ? none : DanmakuSpec(
        kind: DanmakuSpecKind.inline,
        inline: items,
      );
    }
    if (raw is String) return _parseString(raw);
    if (raw is Map) return _parseMap(raw);
    return null;
  }

  static DanmakuSpec? _parseString(String raw) {
    final s = raw.trim();
    if (s.isEmpty) return null; // 空串 = 未提供（历史引擎默认值）
    final lower = s.toLowerCase();
    if (lower == 'none' || lower == 'no' || lower == '-' || lower == 'null') {
      return none;
    }
    return _byScheme(s, protocol: '');
  }

  static DanmakuSpec? _parseMap(Map raw) {
    final m = Map<String, dynamic>.from(raw);
    if (m['none'] == true) return none;
    final headers = <String, String>{
      if (m['headers'] is Map)
        for (final e in (m['headers'] as Map).entries)
          e.key.toString(): e.value.toString(),
    };
    final label = (m['name'] ?? m['label'])?.toString().trim() ?? '';
    final items = parseItems(m['items'] ?? m['inline'] ?? m['list']);
    final protocol = (m['protocol'] ?? m['type'])?.toString().toLowerCase() ?? '';
    final liveUrl = (m['live'] ?? m['ws'] ?? m['subscribe'])?.toString().trim();
    final rawUrl = liveUrl?.isNotEmpty == true
        ? liveUrl!
        : (m['url'] ?? m['src'])?.toString().trim() ?? '';
    if (rawUrl.isEmpty) {
      if (items.isNotEmpty) {
        return DanmakuSpec(
          kind: DanmakuSpecKind.inline,
          inline: items,
          headers: headers,
          label: label,
        );
      }
      return m.isEmpty ? null : none; // `{danmaku:{}}` 视作未提供（走自动匹配）
    }
    final spec = _byScheme(rawUrl, protocol: liveUrl?.isNotEmpty == true ? 'live' : protocol);
    if (spec == null) {
      // 地址形态不认识但带内联条目：仍按内联弹幕投递（不丢用户数据）
      return items.isEmpty
          ? null
          : DanmakuSpec(
              kind: DanmakuSpecKind.inline,
              inline: items,
              headers: headers,
              label: label,
            );
    }
    if (headers.isEmpty && items.isEmpty && label.isEmpty) return spec;
    return DanmakuSpec(
      kind: spec.kind,
      url: spec.url,
      headers: headers.isEmpty ? spec.headers : headers,
      inline: items.isEmpty ? spec.inline : items,
      label: label,
    );
  }

  /// scheme → 种类。`web://` 直播弹幕页按 live（剥前缀，宿主按 ws 订阅尝试）；
  /// `protocol` 显式 ws/live 时 http(s) 也按 live。
  static DanmakuSpec? _byScheme(String url, {required String protocol}) {
    final lower = url.toLowerCase();
    if (lower.startsWith('web://')) {
      return DanmakuSpec(
        kind: DanmakuSpecKind.live,
        url: url.substring('web://'.length),
      );
    }
    if (lower.startsWith('ws://') || lower.startsWith('wss://')) {
      return DanmakuSpec(kind: DanmakuSpecKind.live, url: url);
    }
    if (lower.startsWith('http://') || lower.startsWith('https://')) {
      final live = protocol == 'ws' || protocol == 'live';
      return DanmakuSpec(
        kind: live ? DanmakuSpecKind.live : DanmakuSpecKind.url,
        url: url,
      );
    }
    return null; // 未知形态不猜（保持自动匹配）
  }

  /// 内联条目解析（也供实时弹幕帧解析复用）：字符串（文本，时间 0）/
  /// 对象（text|content + time|t, color, mode）
  static List<DanmakuItem> parseItems(dynamic raw) {
    if (raw is! List) return const [];
    final out = <DanmakuItem>[];
    for (final e in raw) {
      if (e is String) {
        final t = e.trim();
        if (t.isNotEmpty) out.add(DanmakuItem(time: 0, text: t));
        continue;
      }
      if (e is! Map) continue;
      String text = '';
      var time = 0.0;
      var mode = 1;
      var color = 0xFFFFFF;
      try {
        final v = Map<String, dynamic>.from(e);
        text = (v['text'] ?? v['content'] ?? v['body'] ?? '').toString().trim();
        final t = v['time'] ?? v['t'] ?? v['progress'];
        final parsed = t is num ? t.toDouble() : double.tryParse('$t');
        if (parsed != null) time = parsed > 10000 ? parsed / 1000 : parsed;
        final mo = v['mode'];
        mode = mo is int ? mo : int.tryParse('$mo') ?? 1;
        final co = v['color'];
        if (co is int) {
          color = co & 0xFFFFFF;
        } else if (co is String && co.isNotEmpty) {
          final hex = co.startsWith('#') ? co.substring(1) : co;
          color = (int.tryParse(hex, radix: 16) ?? 0xFFFFFF) & 0xFFFFFF;
        }
      } catch (_) {
        continue;
      }
      if (text.isEmpty) continue;
      out.add(DanmakuItem(time: time, text: text, mode: mode, color: color));
    }
    return out;
  }
}