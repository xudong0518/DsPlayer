import 'package:ds_player/models/t4/t4.dart';
import 'package:ds_player/services/pan/pan_drive.dart';
import 'package:ds_player/services/pan/pan_drive_client.dart';

/// 网盘源 → 点播协议桥（sourceType = 'pan'）。
///
/// 目录条目 vod_tag = folder → 既有目录页逐层下钻（folder_controller 用
/// `category(tid=目录路径)`）；文件条目进详情页，play_url 承载
/// `pan://<id>/<base64 路径>` 令牌，播放时经 [playRaw] 换成直链 + 请求头。
class PanSiteClient {
  PanSiteClient(this.site);

  final T4Site site;

  /// 目录/文件名缓存（Emby 的 vodId 是 item id，详情页标题需要名字兜底）
  static final Map<String, String> _nameCache = {};

  String get driveId =>
      site.api.startsWith('pan://') ? site.api.substring('pan://'.length) : '';

  PanDriveAccount get account {
    final a = PanDriveStore.instance.byId(driveId);
    if (a == null) {
      throw StateError('网盘账号已删除（${site.name}）');
    }
    return a;
  }

  PanDriveClient get client => PanDriveClient.of(account);

  Future<
      ({
        List<T4Category> classes,
        Map<String, List<T4FilterGroup>> filters,
        List<T4Vod> list,
      })> home() async {
    final list = await _listVods('');
    return (
      // 空表必须可增长（VodController 会 clear/add）
      classes: <T4Category>[],
      filters: <String, List<T4FilterGroup>>{},
      list: list,
    );
  }

  Future<T4Page> category({required String tid, int pg = 1}) async {
    if (pg > 1) {
      return T4Page(list: <T4Vod>[], page: pg, hasNext: false);
    }
    final list = await _listVods(tid);
    return T4Page(list: list, page: pg, hasNext: false);
  }

  Future<T4Vod?> detail(String vodId) async {
    final a = account;
    final name = _nameCache['${a.id}|$vodId'] ?? panBaseName(vodId);
    if (vodId.trim().isEmpty) return null;
    return T4Vod(
      vodId: vodId,
      vodName: name.isEmpty ? '网盘视频' : name,
      playFrom: '网盘',
      playUrl: '第1集\$${panPlayToken(a.id, vodId)}',
    );
  }

  /// 播放令牌 → 直链（`parse: 0` 直链形态 + 防盗链头）
  Future<Map<String, dynamic>?> playRaw({
    required String playUrl,
    String flag = '',
  }) async {
    final path = panParsePlayToken(playUrl);
    if (path == null) return null;
    final a = account;
    final entry = PanEntry(
      name: _nameCache['${a.id}|$path'] ?? panBaseName(path),
      path: path,
    );
    final play = await client.play(entry);
    return {
      'parse': 0,
      'url': play.url,
      'headers': play.headers,
    };
  }

  Future<List<T4Vod>> _listVods(String dir) async {
    final a = account;
    final entries = await client.list(dir);
    final out = <T4Vod>[];
    for (final e in entries) {
      if (!panShowEntry(name: e.name, isDir: e.isDir, showAll: a.showAll)) {
        continue;
      }
      _nameCache['${a.id}|${e.path}'] = e.name;
      out.add(T4Vod(
        vodId: e.path,
        vodName: e.name,
        vodRemarks: e.isDir ? '目录' : panHumanSize(e.size),
        vodTag: e.isDir ? 'folder' : 'file',
      ));
    }
    // 目录优先，其后按名称自然序（数字段按数值）
    out.sort((x, y) {
      final xd = x.isFolder ? 0 : 1;
      final yd = y.isFolder ? 0 : 1;
      if (xd != yd) return xd.compareTo(yd);
      return x.vodName.toLowerCase().compareTo(y.vodName.toLowerCase());
    });
    return out;
  }
}