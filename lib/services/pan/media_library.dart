import 'dart:async';

import 'package:ds_player/services/log/log_bus.dart';
import 'package:ds_player/services/log/log_level.dart';
import 'package:ds_player/services/pan/pan_drive.dart';
import 'package:ds_player/services/pan/pan_drive_client.dart';
import 'package:ds_player/utils/json_utils.dart';
import 'package:ds_player/utils/storage.dart';
import 'package:get/get.dart';

/// 网盘媒体库（v1.3.64 MVP 缩略图方案）：文件夹名作影视名分组分季（v1.3.67）+
/// 网盘缩略图当海报，无外部刮削源。TV 焦点专项下包。

// ===== 纯解析逻辑（离线可单测） =====

const _cnNums = {
  '零': 0, '一': 1, '二': 2, '两': 2, '三': 3, '四': 4,
  '五': 5, '六': 6, '七': 7, '八': 8, '九': 9, '十': 10,
};

/// 中文数字（十以内组合：一..九十九）→ int；失败 null
int? cnNum(String s) {
  if (s.isEmpty) return null;
  final d = int.tryParse(s);
  if (d != null) return d;
  if (s.length == 1) return _cnNums[s];
  final i = s.indexOf('十');
  if (i < 0) return null;
  final tens = i == 0 ? 1 : _cnNums[s.substring(0, i)];
  final ones = i == s.length - 1 ? 0 : _cnNums[s.substring(i + 1)];
  if (tens == null || ones == null) return null;
  return tens * 10 + ones;
}

/// 清洗剧名尾巴：字幕组/来源/画质/编码/括号噪音
String cleanTitle(String raw) {
  var t = raw;
  t = t.replaceAll(RegExp(r'\[[^\]]*\]'), ' ');
  t = t.replaceAll(RegExp(r'【[^】]*】'), ' ');
  t = t.replaceAll(
      RegExp(
          r'(AC-Xunlei|Xunlei|WEB-?DL|BluRay|HDRip|HDTV|x26[45]|H\.?26[45]|HEVC|AAC|DTS|1080[pi]|720[pi]|2160[pi]|4K|国语中字|中字|字幕组|高清|超清|蓝光|完整版|未删减)',
          caseSensitive: false),
      ' ');
  t = t.replaceAll(RegExp(r'[._\-]+'), ' ');
  t = t.replaceAll(RegExp(r'\s+'), ' ').trim();
  t = t.replaceAll(RegExp(r'[·:：,，、\s]+$'), '').trim();
  return t;
}

class ParsedName {
  const ParsedName({required this.title, this.season, this.episode, this.year});
  final String title;
  final int? season;
  final int? episode;
  final int? year;
}

/// 解析文件名/目录名 → 剧名/季/集/年份。
/// 覆盖：S01E02、EP12、E01、第29集、第1话、第三季、Season 2、
/// 剧名：第1话 集名、剧名 (2023)、纯序号 01。
ParsedName parseMediaName(String rawName) {
  var name = rawName.trim();
  final ext = panExtOf(name);
  if (ext.isNotEmpty && panMediaExts.contains(ext)) {
    name = name.substring(0, name.length - ext.length - 1);
  }
  int? season, episode, year;

  final yearM = RegExp(r'[(（\s]((?:19|20)\d{2})[)）\s]').firstMatch(' $name ');
  if (yearM != null) year = int.tryParse(yearM.group(1)!);

  final se = RegExp(r'[Ss](\d{1,2})[Ee](\d{1,3})').firstMatch(name);
  if (se != null) {
    season = int.tryParse(se.group(1)!);
    episode = int.tryParse(se.group(2)!);
    name = name.replaceFirst(se.group(0)!, ' ');
  }
  if (episode == null) {
    final ep = RegExp(r'第\s*([0-9一二两三四五六七八九十]{1,4})\s*[集话回]').firstMatch(name);
    if (ep != null) {
      episode = cnNum(ep.group(1)!);
      // 冒号形态「剧名：第1话 集名」剧名取冒号前
      final colon = name.indexOf(RegExp(r'[:：]'));
      if (colon > 0 && colon < ep.start) {
        name = name.substring(0, colon);
      } else {
        name = name.replaceFirst(ep.group(0)!, ' ');
      }
    }
  }
  if (episode == null) {
    final ep = RegExp(r'(?:^|[\s._\-])(?:EP|E)\s*(\d{1,3})(?:$|[\s._\-])',
            caseSensitive: false)
        .firstMatch(name);
    if (ep != null) {
      episode = int.tryParse(ep.group(1)!);
      name = name.replaceFirst(ep.group(0)!, ' ');
    }
  }
  final seasonM =
      RegExp(r'第\s*([0-9一二两三四五六七八九十]{1,4})\s*季').firstMatch(name);
  if (seasonM != null) {
    season ??= cnNum(seasonM.group(1)!);
    name = name.replaceFirst(seasonM.group(0)!, ' ');
  } else {
    final s2 = RegExp(r'(?:Season|S)\s*(\d{1,2})(?:$|[\s._\-])',
            caseSensitive: false)
        .firstMatch(name);
    if (s2 != null && season == null) {
      season = int.tryParse(s2.group(1)!);
      name = name.replaceFirst(s2.group(0)!, ' ');
    }
  }
  if (year != null) {
    name = name.replaceAll(RegExp(r'[(（]?(?:19|20)\d{2}[)）]?'), ' ');
  }
  if (episode == null) {
    // 纯序号尾巴「剧名 01」/「01」
    final tail = RegExp(r'(?:^|\s)(\d{1,3})$').firstMatch(name.trim());
    if (tail != null && name.trim().length > tail.group(1)!.length) {
      episode = int.tryParse(tail.group(1)!);
      name = name.trim().substring(0, tail.start);
    }
  }
  var title = cleanTitle(name);
  if (title.isEmpty) title = cleanTitle(rawName);
  return ParsedName(title: title, season: season, episode: episode, year: year);
}

/// 分类粗分：路径关键词优先，多集=电视剧，单文件=电影
String mediaCategoryOf(String path, {required bool multiEpisode}) {
  for (final kw in ['动漫', '动画', '番剧', '儿歌', '儿童', '少儿']) {
    if (path.contains(kw)) return '动漫';
  }
  if (path.contains('电视剧') || path.contains('剧集')) return '电视剧';
  if (path.contains('电影')) return '电影';
  if (path.contains('综艺')) return '综艺';
  return multiEpisode ? '电视剧' : '电影';
}

// ===== 模型 =====

class LibraryEpisode {
  const LibraryEpisode({required this.name, required this.path, this.epNo = 0});
  final String name;
  final String path;
  final int epNo;
  Map<String, dynamic> toJson() => {'n': name, 'p': path, 'e': epNo};
  static LibraryEpisode fromJson(Map j) => LibraryEpisode(
      name: '${j['n'] ?? ''}', path: '${j['p'] ?? ''}', epNo: j['e'] is int ? j['e'] as int : 0);
}

class LibrarySeason {
  LibrarySeason({required this.seasonNo, required this.episodes});
  final int seasonNo;
  final List<LibraryEpisode> episodes;
  Map<String, dynamic> toJson() =>
      {'s': seasonNo, 'eps': [for (final e in episodes) e.toJson()]};
  static LibrarySeason fromJson(Map j) => LibrarySeason(
        seasonNo: j['s'] is int ? j['s'] as int : 1,
        episodes: [
          for (final e in (j['eps'] as List? ?? []))
            if (e is Map) LibraryEpisode.fromJson(e),
        ],
      );
}

class LibraryItem {
  const LibraryItem({
    required this.id,
    required this.accountId,
    required this.title,
    required this.category,
    required this.seasons,
    this.poster = '',
    this.year,
    this.rootPath = '',
  });
  final String id;
  final String accountId;
  final String title;
  final String category;
  final List<LibrarySeason> seasons;

  /// 网盘缩略图 URL（空 = 占位图）
  final String poster;
  final int? year;
  final String rootPath;

  int get episodeCount =>
      seasons.fold(0, (a, s) => a + s.episodes.length);
  String get subtitle => seasons.length > 1
      ? '共 ${seasons.length} 季 · $episodeCount 集'
      : (episodeCount > 1 ? '共 $episodeCount 集' : (year?.toString() ?? '电影'));

  Map<String, dynamic> toJson() => {
        'id': id, 'a': accountId, 't': title, 'c': category,
        'poster': poster, 'y': year, 'root': rootPath,
        'seasons': [for (final s in seasons) s.toJson()],
      };
  static LibraryItem? fromJson(Map j) {
    if (j['id'] == null || j['t'] == null) return null;
    return LibraryItem(
      id: '${j['id']}', accountId: '${j['a'] ?? ''}', title: '${j['t']}',
      category: '${j['c'] ?? '未分类'}', poster: '${j['poster'] ?? ''}',
      year: j['y'] is int ? j['y'] as int : null,
      rootPath: '${j['root'] ?? ''}',
      seasons: [
        for (final s in (j['seasons'] as List? ?? []))
          if (s is Map) LibrarySeason.fromJson(s),
      ],
    );
  }
}

/// 通用分类/容器文件夹名：其下散文件不以文件夹名为剧名（防全组「电影」一锅）。
const _genericFolders = {
  '电影', '电视剧', '剧集', '动漫', '动画', '番剧', '综艺', '纪录片',
  '儿童', '少儿', '儿歌', '影视', '视频', '影片', '媒体库', '资源库',
  '天翼云盘', '夸克', '百度网盘', '阿里云盘', '115', '123云盘',
  'movies', 'movie', 'tv', 'shows', 'anime', 'videos', 'media',
};

/// 文件夹名清洗作影视名：去年份/季/画质/来源后缀，保留可读名
/// （「海尔兄弟 1995」→海尔兄弟+year；「Blue Planet 2」尾数保留）。
({String title, int? season, int? year}) parseFolderTitle(String folder) {
  var name = folder.trim();
  int? season, year;
  final yearM = RegExp(r'[(（\s]((?:19|20)\d{2})[)）\s]').firstMatch(' $name ');
  if (yearM != null) {
    year = int.tryParse(yearM.group(1)!);
    name = name.replaceAll(RegExp(r'[(（]?(?:19|20)\d{2}[)）]?'), ' ');
  }
  final seasonM =
      RegExp(r'第\s*([0-9一二两三四五六七八九十]{1,4})\s*季').firstMatch(name);
  if (seasonM != null) {
    season = cnNum(seasonM.group(1)!);
    name = name.replaceFirst(seasonM.group(0)!, ' ');
  } else {
    final s2 = RegExp(r'(?:Season|S)\s*(\d{1,2})(?:$|[\s._\-])',
            caseSensitive: false)
        .firstMatch(name);
    if (s2 != null) {
      season = int.tryParse(s2.group(1)!);
      name = name.replaceFirst(s2.group(0)!, ' ');
    }
  }
  // 集数标记在文件夹名里是噪音（季已单独取）
  name = name.replaceAll(
      RegExp(r'第\s*[0-9一二两三四五六七八九十]{1,4}\s*[集话回]'), ' ');
  var title = cleanTitle(name);
  // 清洗后只剩纯数字/符号 → 无可读名，交上层回退
  if (RegExp(r'^[\d\s]+$').hasMatch(title)) title = '';
  return (title: title, season: season, year: year);
}

String _normDir(String d) {
  var v = d.trim();
  if (v.isEmpty) return '/';
  if (!v.startsWith('/')) v = '/$v';
  while (v.length > 1 && v.endsWith('/')) {
    v = v.substring(0, v.length - 1);
  }
  return v;
}

/// 聚合扫描到的文件 → 条目（纯函数，v1.3.67 文件夹优先）。
/// [files] 每项 (path, name, thumb)；[root] 扫描根目录。
/// 规则：父文件夹名（清洗后）为影视名、同文件夹视频全作集数自然序；
/// 纯季文件夹（第X季/Season X）归并上级剧名；分类容器文件夹与
/// 根目录散文件才用文件名解析。
List<LibraryItem> aggregateLibrary(
    String accountId, List<({String path, String name, String thumb})> files,
    {String root = '/'}) {
  final rootDir = _normDir(root);
  final byTitle =
      <String, List<({ParsedName p, String path, String name, String thumb, String itemRoot})>>{};
  for (final f in files) {
    final parent = _normDir(panParentDir(f.path));
    final folder = panBaseName(parent);
    final fileParsed = parseMediaName(f.name);
    ParsedName p;
    var itemRoot = parent;
    final isLoose = parent == rootDir ||
        folder.isEmpty ||
        _genericFolders.contains(folder.toLowerCase());
    if (isLoose) {
      p = fileParsed;
    } else {
      final fp = parseFolderTitle(folder);
      if (fp.title.isNotEmpty) {
        p = ParsedName(
          title: fp.title,
          season: fp.season ?? fileParsed.season,
          episode: fileParsed.episode,
          year: fp.year ?? fileParsed.year,
        );
      } else {
        // 纯季/无可读名文件夹 → 上级文件夹作剧名
        final grand = _normDir(panParentDir(parent));
        final gp = parseFolderTitle(panBaseName(grand));
        if (gp.title.isNotEmpty &&
            grand != rootDir &&
            !_genericFolders.contains(panBaseName(grand).toLowerCase())) {
          itemRoot = grand;
          p = ParsedName(
            title: gp.title,
            season: fp.season ?? gp.season ?? fileParsed.season,
            episode: fileParsed.episode,
            year: gp.year ?? fp.year ?? fileParsed.year,
          );
        } else {
          p = fileParsed;
        }
      }
    }
    if (p.title.isEmpty) {
      p = ParsedName(
          title: panEpisodeName(f.name),
          season: p.season,
          episode: p.episode,
          year: p.year);
    }
    byTitle
        .putIfAbsent(p.title, () => [])
        .add((p: p, path: f.path, name: f.name, thumb: f.thumb, itemRoot: itemRoot));
  }
  final items = <LibraryItem>[];
  byTitle.forEach((title, list) {
    final seasonMap = <int, List<({LibraryEpisode ep, String name})>>{};
    for (final f in list) {
      final s = f.p.season ?? 1;
      seasonMap.putIfAbsent(s, () => []).add((
        ep: LibraryEpisode(
            name: panEpisodeName(f.name), path: f.path, epNo: f.p.episode ?? 0),
        name: f.name,
      ));
    }
    final seasons = seasonMap.entries.map((e) {
      // 同文件夹集数按文件名自然序（01/02/…/10），不用解析集号防误判
      final raw = e.value
        ..sort((a, b) => panNaturalCompare(a.name, b.name));
      final eps = [
        for (var i = 0; i < raw.length; i++)
          LibraryEpisode(
            name: raw[i].ep.name,
            path: raw[i].ep.path,
            epNo: raw[i].ep.epNo > 0 ? raw[i].ep.epNo : i + 1,
          ),
      ];
      return LibrarySeason(seasonNo: e.key, episodes: eps);
    }).toList()
      ..sort((a, b) => a.seasonNo.compareTo(b.seasonNo));
    final poster = list.map((f) => f.thumb).firstWhere((t) => t.isNotEmpty, orElse: () => '');
    items.add(LibraryItem(
      id: '$accountId|${title.toLowerCase()}',
      accountId: accountId,
      title: title,
      category: mediaCategoryOf(list.first.path, multiEpisode: list.length > 1),
      seasons: seasons,
      poster: poster,
      year: list.map((f) => f.p.year).whereType<int>().fold<int?>(null, (a, y) => a ?? y),
      rootPath: list.first.itemRoot,
    ));
  });
  items.sort((a, b) => panNaturalCompare(a.title, b.title));
  return items;
}

// ===== 存储 + 扫描 =====

class MediaLibraryStore {
  MediaLibraryStore._();
  static final MediaLibraryStore instance = MediaLibraryStore._();
  static const _key = 'mediaLibraryV1';
  // 指纹键升版：旧库指纹作废，升级后首次重扫强制按新分组重聚合覆盖旧库
  static const _fpKey = 'mediaLibraryFpV2';

  final items = <LibraryItem>[].obs;
  final scanning = false.obs;
  final scanStatus = ''.obs;
  bool _loaded = false;
  bool _cancel = false;

  void ensureLoaded() {
    if (_loaded) return;
    _loaded = true;
    try {
      final raw = GStorage.setting.get(_key);
      final list = JsonUtils.parse(raw is String ? raw : '[]');
      if (list is List) {
        items.assignAll([
          for (final j in list)
            if (j is Map && LibraryItem.fromJson(j) != null)
              LibraryItem.fromJson(j)!,
        ]);
      }
    } catch (_) {}
  }

  LibraryItem? byId(String id) {
    ensureLoaded();
    for (final i in items) {
      if (i.id == id) return i;
    }
    return null;
  }

  void cancelScan() => _cancel = true;

  Map<String, String> _fingerprints() {
    try {
      final raw = GStorage.setting.get(_fpKey);
      final m = JsonUtils.parse(raw is String ? raw : '{}');
      if (m is Map) return m.map((k, v) => MapEntry('$k', '$v'));
    } catch (_) {}
    return {};
  }

  /// 扫描全部启用账号的媒体库目录（默认起始目录）。
  /// BFS 递归、深度≤6、目录≤2000 熔断、串行限速（请求间隔 60ms）、
  /// 指纹未变目录跳过文件收集但仍下钻子目录；可取消。
  Future<void> scan() async {
    ensureLoaded();
    if (scanning.value) return;
    scanning.value = true;
    _cancel = false;
    final oldFp = _fingerprints();
    final newFp = <String, String>{};
    final all = <LibraryItem>[];
    try {
      for (final account in PanDriveStore.instance.drives.where((a) => a.enabled)) {
        if (_cancel) break;
        if (account.protocol == PanDriveProtocol.emby) continue; // Emby 下期映射
        final client = PanDriveClient.of(account);
        final root = account.mediaRoot.isEmpty ? account.root : account.mediaRoot;
        final files = <({String path, String name, String thumb})>[];
        final queue = <({String dir, int depth})>[(dir: root, depth: 0)];
        var dirs = 0;
        while (queue.isNotEmpty && !_cancel && dirs < 2000) {
          final cur = queue.removeAt(0);
          dirs++;
          scanStatus.value = '${account.name} 扫描中… 已扫 $dirs 个目录 · 发现 ${files.length} 个视频';
          List<PanEntry> entries;
          try {
            entries = await client.list(cur.dir);
          } catch (e) {
            LogBus.instance.log(LogLevel.warn, 'pan', '媒体库扫描目录失败 ${cur.dir}: $e');
            continue;
          }
          await Future<void>.delayed(const Duration(milliseconds: 60));
          final fp = '${entries.length}|${entries.fold<int>(0, (a, e) => a + e.size)}|${entries.map((e) => e.name).join(',').hashCode}';
          newFp['${account.id}|${cur.dir}'] = fp;
          for (final e in entries) {
            if (e.isDir) {
              if (cur.depth < 6) queue.add((dir: e.path, depth: cur.depth + 1));
            } else if (panIsMediaName(e.name) &&
                !const {'mp3','flac','m4a','aac','wav','ape','ogg','opus','wma','mka','dts','alac','amr','mid','midi'}
                    .contains(panExtOf(e.name))) {
              files.add((path: e.path, name: e.name, thumb: e.thumb));
            }
          }
        }
        // 增量：指纹全同且已有条目 → 保留旧条目不重聚合
        final unchanged = oldFp.isNotEmpty &&
            newFp.entries
                .where((e) => e.key.startsWith('${account.id}|'))
                .every((e) => oldFp[e.key] == e.value);
        if (unchanged && items.any((i) => i.accountId == account.id)) {
          all.addAll(items.where((i) => i.accountId == account.id));
        } else {
          all.addAll(aggregateLibrary(account.id, files, root: root));
        }
      }
      if (!_cancel) {
        items.assignAll(all);
        try {
          GStorage.setting.put(_key, JsonUtils.encode([for (final i in all) i.toJson()]));
          GStorage.setting.put(_fpKey, JsonUtils.encode(newFp));
        } catch (_) {}
        scanStatus.value = '扫描完成 · ${all.length} 部';
        LogBus.instance.log(LogLevel.info, 'pan', '媒体库扫描完成 条目=${all.length}');
      } else {
        scanStatus.value = '扫描已取消';
      }
    } finally {
      scanning.value = false;
    }
  }
}
