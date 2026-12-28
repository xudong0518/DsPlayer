/// 首页浏览器自动嗅探纯逻辑（v1.3.10 对照：嗅到后显示数字红点、可推送播放）。
///
/// 只做「console 嗅探上报解析 + 候选入表（去重/限长）」；钩子脚本沿用
/// `SniffRunner.foregroundHooksJs`（不静音、不自动点播放），候选筛选沿用
/// `CandidateCollector` / `SnifferService`。
library;

/// console 上报前缀（与 SniffRunner.foregroundHooksJs 约定一致）
const String browserSniffMediaPrefix = 'DSSNIFFER ';
const String browserSniffFramePrefix = 'DSFRAME ';

/// 候选表上限（防长会话网页无限累积）
const int browserSniffHitCap = 30;

/// 从 WebView console 消息里取嗅探上报 URL；非嗅探消息返回 null。
///
/// DSSNIFFER 为钩子主动上报（fetch/XHR/媒体元素/DOM 扫描/player_aaaa 解密），
/// DSFRAME 为 iframe 地址（仅 http/https 网页，交给收集器按规则筛选）。
String? browserSniffUrlFromConsole(String message) {
  final msg = message.trim();
  if (msg.startsWith(browserSniffMediaPrefix)) {
    final u = msg.substring(browserSniffMediaPrefix.length).trim();
    return u.isEmpty ? null : u;
  }
  if (msg.startsWith(browserSniffFramePrefix)) {
    final u = msg.substring(browserSniffFramePrefix.length).trim();
    if (!u.startsWith('http://') && !u.startsWith('https://')) return null;
    return u.isEmpty ? null : u;
  }
  return null;
}

/// 单条候选入表：空串忽略、已存在不重复、满 [cap] 淘汰最旧
void addBrowserSniffHit(List<String> hits, String url, {int cap = browserSniffHitCap}) {
  final u = url.trim();
  if (u.isEmpty) return;
  if (hits.contains(u)) return;
  if (cap > 0) {
    while (hits.length >= cap) {
      hits.removeAt(0);
    }
  }
  hits.add(u);
}

/// 收集器当前候选（自定义/全局规则命中优先，其后按发现顺序）同步进候选表
void syncBrowserSniffHits(
  List<String> hits,
  Iterable<String> candidates, {
  int cap = browserSniffHitCap,
}) {
  for (final u in candidates) {
    addBrowserSniffHit(hits, u, cap: cap);
  }
}
