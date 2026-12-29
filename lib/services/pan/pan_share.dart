import 'dart:convert' show base64, utf8;
import 'dart:math' show min;

import 'package:ds_player/services/pan/pan_provider.dart';

/// 一条可识别的网盘分享（v1.3.10 对照骨架）：纯数据，可离线单测。
class PanShareLink {
  const PanShareLink({
    required this.provider,
    required this.url,
    required this.pwd,
  });

  final PanProvider provider;

  /// 规范化后的分享链接（去掉粘贴文本里的中文标点尾巴）
  final String url;

  /// 提取码（空串 = 未在文本里找到，解析阶段应就地询问）
  final String pwd;

  bool get hasPwd => pwd.isNotEmpty;

  @override
  String toString() =>
      'PanShareLink(${provider.key}, $url, pwd=${pwd.isEmpty ? '-' : pwd})';
}

/// URL 字面量（遇空白/中英文标点即止，防把「提取码:abcd」粘进链接）
final RegExp _urlRe = RegExp(r'''https?://[^\s，,。、；;"'）)】\]】>》]+''');

/// 无 scheme 的裸域名链接（`pan.quark.cn/s/xxxx`）：聚合源集地址常见
/// 形态，补 https:// 后再按登记域名判定，非网盘域名自然落空。
final RegExp _bareHostRe = RegExp(
    r'''(?:[A-Za-z0-9-]+\.)+(?:cn|com|net|cc|io|me|top|xyz)(?:/[^\s，,。、；;"'）)】\]】>》]*)?''');

/// 链接内嵌提取码：`?pwd=abcd` / `#pwd=abcd` / `&passcode=abcd`
final RegExp _pwdInUrl =
    RegExp(r'[?&#](?:pwd|passcode|code)=([0-9A-Za-z]{1,8})');

/// 文本内提取码：「提取码: abcd」「访问码 abcd」「密码：abcd」
final RegExp _pwdInText =
    RegExp(r'(?:提取码|访问码|密码|pwd)\s*[:：=]?\s*([0-9A-Za-z]{4,8})');

/// base64/base64url 长串（push content 把整条分享链接编码一层的形态）
final RegExp _b64Re = RegExp(r'[A-Za-z0-9+/=_-]{24,}');

String _decodeSafe(String s) {
  try {
    return Uri.decodeFull(s);
  } catch (_) {
    return s;
  }
}

/// 识别候选文本：原文 + URL 解码（至多两层，防双重编码）+ 反斜杠转义
/// 还原（JSON 残留的 `https:\/\/pan.quark.cn...`）。
List<String> _candidates(String text) {
  final out = <String>[text];
  var cur = text;
  for (var i = 0; i < 2; i++) {
    final decoded = _decodeSafe(cur).replaceAll(r'\/', '/');
    if (decoded == cur) break;
    out.add(decoded);
    cur = decoded;
  }
  return out;
}

PanShareLink? _matchIn(String text, String wholeText) {
  // 逐个 URL 试：文本里第一个链接可能是跳转/说明页，分享在后面
  // （旧实现只看第一个，2026-12-29 真机未识别的候选根因之一）。
  for (final m in _urlRe.allMatches(text)) {
    var url = m.group(0) ?? '';
    url = url.replaceAll(RegExp(r'[.,;:!?。，；：！？]+$'), '');
    final provider = panProviderOfUrl(url);
    if (provider == null) continue;
    return PanShareLink(
      provider: provider,
      url: url,
      pwd: _pwdOf(url, wholeText),
    );
  }
  // 无 scheme 裸域名：补 https:// 后按登记域名判定
  for (final m in _bareHostRe.allMatches(text)) {
    var bare = m.group(0) ?? '';
    bare = bare.replaceAll(RegExp(r'[.,;:!?。，；：！？]+$'), '');
    final url = 'https://$bare';
    final provider = panProviderOfUrl(url);
    if (provider == null) continue;
    return PanShareLink(
      provider: provider,
      url: url,
      pwd: _pwdOf(url, wholeText),
    );
  }
  return null;
}

String _pwdOf(String url, String wholeText) {
  final fromUrl = _pwdInUrl.firstMatch(url)?.group(1) ?? '';
  if (fromUrl.isNotEmpty) return fromUrl;
  return _pwdInText.firstMatch(wholeText)?.group(1) ?? '';
}

/// 从任意粘贴文本里识别网盘分享（多行/带说明/带提取码都能吃）。
///
/// 扩围（2026-12-29 真机日志：推送内容未识别 → 源配置中心）：URL 编码
/// （含双重编码）、无 scheme 裸域名、文本中多链接逐个试、base64 编码
/// 的整条链接、提取码在 query/hash/文本三种位置。返回 null = 不是已
/// 登记的网盘分享（调用方按原链路交给 push_agent / 源配置中心）。
PanShareLink? parsePanShare(String text) => _parsePanShare(text, 0);

PanShareLink? _parsePanShare(String text, int depth) {
  final trimmed = text.trim();
  if (trimmed.isEmpty) return null;
  for (final candidate in _candidates(trimmed)) {
    final hit = _matchIn(candidate, candidate);
    if (hit != null) return hit;
  }
  // base64 一层：解出文本里再识别（只递归一层防环）
  if (depth == 0) {
    for (final m in _b64Re.allMatches(trimmed)) {
      final token = (m.group(0) ?? '').replaceAll('-', '+').replaceAll('_', '/');
      final padded = token.padRight((token.length + 3) ~/ 4 * 4, '=');
      try {
        final decoded = utf8.decode(base64.decode(padded));
        if (!decoded.contains('://') && !decoded.contains('.cn/')) continue;
        final hit = _parsePanShare(decoded, depth + 1);
        if (hit != null) return hit;
      } catch (_) {
        // 不是 base64 文本，继续试下一个
      }
    }
  }
  return null;
}

/// 网盘分享里的一个条目（骨架期字段够选集排序用）
class PanFile {
  const PanFile({
    required this.name,
    required this.path,
    this.isDir = false,
    this.size = 0,
    this.raw,
  });

  final String name;

  /// 网盘内路径（取直链时的入参；pan-driver 适配下为文件 id）
  final String path;

  final bool isDir;
  final int size;

  /// pan-driver 返回的原始文件对象（`share/file_url` 需要原样回传）
  final Map<String, dynamic>? raw;

  @override
  String toString() => 'PanFile($path, dir=$isDir)';
}

/// 视频后缀白名单（对照版语义：只要视频，字幕与图片不进选集）
const Set<String> panVideoExts = {
  'mp4',
  'mkv',
  'avi',
  'flv',
  'mov',
  'wmv',
  'ts',
  'm2ts',
  'webm',
  'rmvb',
  'rm',
  'm4v',
  'mpg',
  'mpeg',
  '3gp',
  'vob',
  'iso',
};

/// 字幕/图片后缀（显式排除，便于阅读与回归）
const Set<String> panNonVideoExts = {
  'srt',
  'ass',
  'ssa',
  'vtt',
  'sub',
  'idx',
  'nfo',
  'txt',
  'jpg',
  'jpeg',
  'png',
  'webp',
  'gif',
  'bmp',
  'heic',
};

String _extOf(String name) {
  final i = name.lastIndexOf('.');
  if (i <= 0 || i == name.length - 1) return '';
  return name.substring(i + 1).toLowerCase();
}

/// 「第 12 集」「S01E12」「EP12」三种显式集号（EP 前面不能粘字母数字，
/// 否则 "movie 2019" 里的 e 会被当成 EP 抓到 2019）
final List<RegExp> _epPatterns = [
  RegExp(r'第\s*(\d{1,4})\s*[集话話期]'),
  RegExp(r'[Ss]\d{1,2}\s*[Ee]\s*(\d{1,4})'),
  RegExp(r'(?<![A-Za-z0-9])[Ee][Pp]?\s*(\d{1,4})'),
];

/// 文件名里的集号（无显式集号 → 取最后一串数字；再没有 → null）
int? panEpisodeNo(String name) {
  final base = _extOf(name).isEmpty
      ? name
      : name.substring(0, name.length - _extOf(name).length - 1);
  for (final re in _epPatterns) {
    final m = re.firstMatch(base);
    if (m != null) {
      final n = int.tryParse(m.group(1) ?? '');
      if (n != null) return n;
    }
  }
  final numbers = RegExp(r'\d{1,4}').allMatches(base).toList();
  if (numbers.isEmpty) return null;
  return int.tryParse(numbers.last.group(0) ?? '');
}

/// 自然序比较（数字段按数值比：`第9集` < `第10集`；中文按码点稳定排序）
int naturalCompare(String a, String b) {
  final ra = RegExp(r'\d+');
  var i = 0;
  var j = 0;
  while (i < a.length && j < b.length) {
    final ma = ra.matchAsPrefix(a, i);
    final mb = ra.matchAsPrefix(b, j);
    if (ma != null && mb != null) {
      final na = int.tryParse(ma.group(0)!) ?? 0;
      final nb = int.tryParse(mb.group(0)!) ?? 0;
      if (na != nb) return na.compareTo(nb);
      i = ma.end;
      j = mb.end;
      continue;
    }
    final ca = a.codeUnitAt(i);
    final cb = b.codeUnitAt(j);
    if (ca != cb) return ca.compareTo(cb);
    i++;
    j++;
  }
  return (a.length - i).compareTo(b.length - j);
}

/// 分享根目录里挑出**整部选集**：只要视频，按集号排序，可连播。
/// 目录项剔除；无集号的文件排在带集号之后（自然序兜底），不丢不重。
List<PanFile> pickEpisodeFiles(List<PanFile> files) {
  final videos = [
    for (final f in files)
      if (!f.isDir && panVideoExts.contains(_extOf(f.name))) f,
  ];
  final ranked = <({PanFile file, int? ep})>[
    for (final f in videos) (file: f, ep: panEpisodeNo(f.name)),
  ]..sort((a, b) {
      final ea = a.ep;
      final eb = b.ep;
      if (ea != null && eb != null && ea != eb) return ea.compareTo(eb);
      if (ea != null && eb == null) return -1;
      if (ea == null && eb != null) return 1;
      return naturalCompare(a.file.name, b.file.name);
    });
  // 同集号重复（同一集的多版本）按自然序稳定排列，取前 min 数量无意义——
  // 保留全部，交给详情页让用户看到重复集（宁可多不可漏）
  return [for (final r in ranked) r.file];
}

/// 分享根目录只有一个文件夹时，取该文件夹（多个文件夹时返回 null，由
/// 调用方让用户点选）；返回顶层视频为空时也返回 null
PanFile? singleRootFolder(List<PanFile> files) {
  final dirs = [
    for (final f in files)
      if (f.isDir) f,
  ];
  final videos = [
    for (final f in files)
      if (!f.isDir && panVideoExts.contains(_extOf(f.name))) f,
  ];
  if (videos.isNotEmpty || dirs.length != 1) return null;
  return dirs.first;
}

/// 选集数量上限保护（异常分享里混入成百上千个视频时只放行前 [limit] 集，
/// 防详情页一次建队过重）；返回 (保留列表, 是否被截断)
({List<PanFile> files, bool truncated}) capEpisodes(
  List<PanFile> files, {
  int limit = 500,
}) {
  if (files.length <= limit) return (files: files, truncated: false);
  return (files: files.sublist(0, min(limit, files.length)), truncated: true);
}