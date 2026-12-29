/// 源侧文本消毒（2026-12-29 真机日志：home/category 阶段大量
/// `Invalid argument(s): string is not well-formed UTF-16`）。
///
/// 根因形态：jar/源返回的标题、分类名里混有孤立代理对（源侧按 UTF-16
/// code unit 截断 emoji，或 JSON 里写了不成对的 `\ud83d` 转义）。
/// Dart 字符串本身能容纳孤立代理，但 `utf8.encode` / `Uri.encodeComponent`
/// / 图片缓存 key 哈希等一碰就抛。消毒收口在共享层：解析入口把孤立
/// 代理换成 U+FFFD，截断一律走代理安全截断，不在调用点打补丁。
library;

bool _isHighSurrogate(int c) => c >= 0xD800 && c <= 0xDBFF;
bool _isLowSurrogate(int c) => c >= 0xDC00 && c <= 0xDFFF;

/// 是否含孤立代理（快速扫描；正常文本零拷贝返回 false）
bool hasLoneSurrogate(String s) {
  for (var i = 0; i < s.length; i++) {
    final c = s.codeUnitAt(i);
    if (_isHighSurrogate(c)) {
      if (i + 1 >= s.length || !_isLowSurrogate(s.codeUnitAt(i + 1))) {
        return true;
      }
      i++;
    } else if (_isLowSurrogate(c)) {
      return true;
    }
  }
  return false;
}

/// 孤立代理 → U+FFFD；成对代理（正常 emoji）原样保留。无孤立代理时
/// 原样返回同一字符串（零拷贝）。
String sanitizeLoneSurrogates(String s) {
  if (!hasLoneSurrogate(s)) return s;
  final b = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    final c = s.codeUnitAt(i);
    if (_isHighSurrogate(c) &&
        i + 1 < s.length &&
        _isLowSurrogate(s.codeUnitAt(i + 1))) {
      b
        ..writeCharCode(c)
        ..writeCharCode(s.codeUnitAt(i + 1));
      i++;
    } else if (_isHighSurrogate(c) || _isLowSurrogate(c)) {
      b.writeCharCode(0xFFFD);
    } else {
      b.writeCharCode(c);
    }
  }
  return b.toString();
}

/// 递归消毒解析产物（Map/List/String）；只在确有孤立代理时才重建，
/// 正常大响应零额外拷贝。Map 键同样消毒。
dynamic sanitizeDecoded(dynamic v) {
  if (v is String) return sanitizeLoneSurrogates(v);
  if (v is List) {
    var changed = false;
    final out = <dynamic>[];
    for (final e in v) {
      final s = sanitizeDecoded(e);
      if (!identical(s, e)) changed = true;
      out.add(s);
    }
    return changed ? out : v;
  }
  if (v is Map) {
    var changed = false;
    final out = <String, dynamic>{};
    v.forEach((k, val) {
      final key = k is String ? sanitizeLoneSurrogates(k) : '$k';
      final s = sanitizeDecoded(val);
      if (!identical(s, val) || key != k) changed = true;
      out[key] = s;
    });
    return changed ? out : v;
  }
  return v;
}

/// 代理安全截断：最多取 [max] 个 code unit，且不把代理对切成两半
/// （切口落在高代理后则退一位）。[s] 不超长时原样返回。
String safeTruncate(String s, int max) {
  if (max <= 0) return '';
  if (s.length <= max) return s;
  var end = max;
  if (_isHighSurrogate(s.codeUnitAt(end - 1))) end--;
  return s.substring(0, end);
}

/// 代理安全省略截断（UI 标题/简介/站点名等）：超 [max] 个 code unit
/// 时安全截断并加省略号；先消毒存量孤立代理。裸
/// `substring(0, n)` 会把 emoji 代理对切半，渲染/编码随即抛
/// UTF-16 错（2026-12-29 真机残留来源之一），UI 截断一律走这里。
String safeEllipsis(String s, int max) {
  final clean = sanitizeLoneSurrogates(s);
  if (clean.length <= max) return clean;
  return '${safeTruncate(clean, max)}…';
}

/// 代理安全首字（头像字母/首字徽标）：emoji 开头取完整代理对，
/// 不切出孤立高代理。
String safeFirstChar(String s) {
  final clean = sanitizeLoneSurrogates(s);
  if (clean.isEmpty) return '';
  if (clean.length >= 2 &&
      _isHighSurrogate(clean.codeUnitAt(0)) &&
      _isLowSurrogate(clean.codeUnitAt(1))) {
    return clean.substring(0, 2);
  }
  return clean.substring(0, 1);
}
