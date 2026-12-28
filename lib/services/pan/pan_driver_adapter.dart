/// 内置网盘取流适配：把 [PanAdapter] 契约转成本机 pan-driver 服务调用。
///
/// 登录/校验/分享解析/取直链全部走 `PanDriverClient`，凭据只经 [PanStore]
/// 读写 setting box；这里不打印 token/cookie/密码。
library;

import 'package:ds_player/services/pan/pan_driver_client.dart';
import 'package:ds_player/services/pan/pan_resolver.dart';
import 'package:ds_player/services/pan/pan_share.dart';
import 'package:ds_player/services/pan/pan_store.dart';

/// 是否为网盘侧登录失效（区别于服务自身令牌无效/网络故障）
bool isPanAuthError(PanDriverException e) =>
    e.code == 'login_required' ||
    (e.statusCode == 401 && e.code.isNotEmpty && e.code != 'unauthorized');

/// 单家内置网盘的 pan-driver 适配器
class PanDriverAdapter implements PanAdapter {
  PanDriverAdapter(this.providerKey, {PanDriverClient? client})
      : _client = client ?? PanDriverClient.instance;

  @override
  final String providerKey;

  final PanDriverClient _client;

  /// 分享链接 → 服务端会话对象（`share/list`、`share/file_url` 需要原样回传）
  final Map<String, Map<String, dynamic>> _shares = {};

  void _applyAuthPatch(Map<String, dynamic> data) {
    final raw = data['authPatch'];
    if (raw is! Map) return;
    final patch = <String, dynamic>{
      for (final e in raw.entries)
        if (e.key is String && e.value != null) e.key as String: e.value,
    };
    if (patch.isEmpty) return;
    PanStore.instance.markChecked(providerKey, authPatch: patch);
  }

  void _onFailure(PanDriverException e) {
    if (isPanAuthError(e)) {
      PanStore.instance.setInvalid(providerKey, true);
    }
  }

  @override
  Future<bool> verify(PanAccount account) async {
    if (!account.hasCredential) return false;
    try {
      final res = await _client.probe(providerKey, account.auth);
      if (res.ok) {
        PanStore.instance.markChecked(
          providerKey,
          authPatch: res.authPatch,
          displayName: res.accountName,
        );
      }
      return res.ok;
    } on PanDriverException catch (e) {
      _onFailure(e);
      return false;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<List<PanFile>> list(PanShareLink link) async {
    final account = PanStore.instance.accountOf(providerKey);
    if (account == null || !account.hasCredential) {
      throw const PanDriverException('请先登录该网盘账号', code: 'login_required');
    }
    try {
      final data = await _client.shareResolve(
        providerKey,
        link.url,
        password: link.pwd,
        auth: account.auth,
      );
      _applyAuthPatch(data);
      final shareRaw = data['share'];
      final share = shareRaw is Map
          ? Map<String, dynamic>.from(shareRaw)
          : <String, dynamic>{};
      _shares[link.url] = share;
      var files = _parseFiles(data['files']);
      final visited = <String>{};
      for (var depth = 0; depth < 4; depth++) {
        final folder = singleRootFolder(files);
        if (folder == null) break;
        final folderId = folder.path;
        if (folderId.isEmpty || !visited.add(folderId)) break;
        final page = await _client.shareList(
          providerKey,
          share: share,
          parent: folderId,
          auth: account.auth,
        );
        _applyAuthPatch(page);
        files = _parseFiles(page['files']);
      }
      return files;
    } on PanDriverException catch (e) {
      _onFailure(e);
      rethrow;
    }
  }

  @override
  Future<PanResolvedVideo?> direct(PanShareLink link, PanFile file) async {
    final account = PanStore.instance.accountOf(providerKey);
    if (account == null || !account.hasCredential) return null;
    final share = _shares[link.url];
    if (share == null) {
      throw const PanDriverException(
        '分享会话已失效，请重新推送分享链接',
        code: 'share_expired',
      );
    }
    final fileMap = file.raw != null
        ? Map<String, dynamic>.from(file.raw!)
        : <String, dynamic>{
            'id': file.path,
            'name': file.name,
            'isDirectory': file.isDir,
            'size': file.size,
          };
    try {
      final data = await _client.shareFileUrl(
        providerKey,
        share: share,
        file: fileMap,
        auth: account.auth,
      );
      _applyAuthPatch(data);
      final url = data['url'];
      if (url is! String || url.isEmpty) return null;
      final rawName = data['fileName'];
      final name = rawName is String && rawName.isNotEmpty
          ? rawName
          : file.name;
      return PanResolvedVideo(
        name: name,
        url: url,
        headers: _parseHeaders(data['headers']),
      );
    } on PanDriverException catch (e) {
      _onFailure(e);
      rethrow;
    }
  }

  static List<PanFile> _parseFiles(Object? raw) {
    if (raw is! List) return const [];
    final out = <PanFile>[];
    for (final item in raw) {
      if (item is! Map) continue;
      final map = Map<String, dynamic>.from(item);
      final display = map['displayName'];
      final plain = map['name'];
      final name = display is String && display.isNotEmpty
          ? display
          : (plain is String ? plain : '');
      if (name.isEmpty) continue;
      final idRaw = map['id'];
      final id = idRaw == null ? '' : '$idRaw';
      final sizeRaw = map['size'];
      final size = sizeRaw is int
          ? sizeRaw
          : int.tryParse('${sizeRaw ?? ''}') ?? 0;
      out.add(PanFile(
        name: name,
        path: id,
        isDir: map['isDirectory'] == true || map['isDir'] == true,
        size: size,
        raw: map,
      ));
    }
    return out;
  }

  static Map<String, String> _parseHeaders(Object? raw) {
    if (raw is! Map) return const {};
    final out = <String, String>{};
    raw.forEach((k, v) {
      if (k is String && k.isNotEmpty && v != null) {
        out[k] = '$v';
      }
    });
    return out;
  }
}
