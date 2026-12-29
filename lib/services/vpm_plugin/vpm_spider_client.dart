import 'dart:convert' show jsonEncode;
import 'dart:io' show Platform;

import 'package:ds_player/models/t4/t4.dart';
import 'package:ds_player/services/vpm_plugin/vpm_plugin_manager.dart';
import 'package:ds_player/utils/extension/num_ext.dart' show toIntOrNull;
import 'package:ds_player/utils/json_utils.dart';

/// VPM 模块站源客户端（第二期业务映射）：与 JarSpiderClient 六方法
/// 同构，执行链 Dart → MethodChannel spiderCall → VpmHostBridge →
/// 模块 entry.engine().create(SourceRequest) 的 catvod Spider。
/// 模块后端（如本地 HTTP 服务）冷启动由原生侧就绪等待 + 本层 60s
/// 超时（manager.spiderCall）兜底。
class VpmSpiderClient {
  VpmSpiderClient(this.site, {this._androidOverride});
  final T4Site site;

  /// 单测注入的平台判定覆盖
  final bool? _androidOverride;

  bool get supported => _androidOverride ?? Platform.isAndroid;

  Future<
      ({
        List<T4Category> classes,
        Map<String, List<T4FilterGroup>> filters,
        List<T4Vod> list
      })> home() async {
    final homeJson = await _invokeMap('home', const ['1']);
    final classes = (homeJson?['class'] as List? ?? [])
        .map((e) => T4Category.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
    final filters = <String, List<T4FilterGroup>>{};
    final rawFilters = homeJson?['filters'];
    if (rawFilters is Map) {
      rawFilters.forEach((tid, groups) {
        if (groups is List) {
          filters[tid.toString()] = groups
              .map((g) =>
                  T4FilterGroup.fromJson(Map<String, dynamic>.from(g as Map)))
              .toList();
        }
      });
    }
    var list = _parseVodList(homeJson?['list']);
    if (list.isEmpty) {
      final vodJson = await _invokeMap('homeVideo', const []);
      list = _parseVodList(vodJson?['list']);
    }
    return (classes: classes, filters: filters, list: list);
  }

  Future<T4Page> category({
    required String tid,
    int pg = 1,
    Map<String, String> ext = const {},
  }) async {
    final extJson = ext.isEmpty ? '' : jsonEncode(ext);
    final json = await _invokeMap('category', [tid, '$pg', 'true', extJson]);
    final list = _parseVodList(json?['list']);
    return T4Page(list: list, page: pg, hasNext: _resolveHasNext(json, list, pg));
  }

  Future<T4Vod?> detail(String vodId) async {
    final json = await _invokeMap('detail', [vodId]);
    final rawList = json?['list'];
    if (rawList is List) {
      for (final raw in rawList) {
        if (raw is Map && (raw['vod_id'] == null || raw['vod_id'] == '')) {
          raw['vod_id'] = vodId;
        }
      }
    }
    final list = _parseVodList(rawList);
    for (final vod in list) {
      if (vod.vodId == vodId) return vod;
    }
    return list.isEmpty ? null : list.first;
  }

  Future<T4Page> search(String keyword, {int pg = 1}) async {
    final json = await _invokeMap('search', [keyword, '$pg']);
    final list = _parseVodList(json?['list']);
    return T4Page(list: list, page: pg, hasNext: _resolveHasNext(json, list, pg));
  }

  /// 播放：playerContent 原始 JSON 进 PlayResolver。参数顺序同 jar 桥
  /// 约定 args[0]=flag（线路名）、args[1]=集播放串。
  Future<Map<String, dynamic>?> playRaw({
    required String playUrl,
    String flag = '',
  }) =>
      _invokeMap('play', [flag, playUrl]);

  Future<dynamic> action(String action) async {
    final data = await _call('action', [action]);
    if (data == null || data.isEmpty) return null;
    return JsonUtils.parse(data) ?? data;
  }

  /// 播放会话上报（详情页进度节流点调用，失败静默）。
  Future<void> reportPlayback({
    required String itemId,
    required String reference,
    required String event,
    required int positionMs,
    bool paused = false,
  }) async {
    if (!supported || site.vpmModuleId.isEmpty) return;
    await VpmPluginManager.playbackReport(
      id: site.vpmModuleId,
      instanceId: site.vpmInstanceId,
      itemId: itemId,
      reference: reference,
      event: event,
      positionMs: positionMs,
      paused: paused,
    );
  }

  Future<Map<String, dynamic>?> _invokeMap(
    String method,
    List<String> args,
  ) async {
    final data = await _call(method, args);
    if (data == null || data.isEmpty) return null;
    return JsonUtils.parseMap(data);
  }

  Future<String?> _call(String method, List<String> args) async {
    if (!supported) {
      throw StateError('VPM 模块站源仅 Android 支持');
    }
    if (site.vpmModuleId.isEmpty) {
      throw StateError('VPM 站源 key 非法：${site.key}');
    }
    final r = await VpmPluginManager.spiderCall(
      id: site.vpmModuleId,
      instanceId: site.vpmInstanceId,
      method: method,
      args: args,
    );
    if (!r.ok) {
      // 模块停用/卸载后收藏历史回放等场景：文案明确，不装空数据
      throw StateError(r.displayError);
    }
    return r.value;
  }

  List<T4Vod> _parseVodList(dynamic raw) {
    if (raw is! List) return [];
    return raw
        .map((e) => T4Vod.fromJson(Map<String, dynamic>.from(e as Map)))
        .where((v) => v.isValid)
        .toList();
  }

  bool _resolveHasNext(Map<String, dynamic>? json, List<T4Vod> list, int pg) {
    if (json == null) return false;
    final pagecount =
        toIntOrNull(json['pagecount']) ?? toIntOrNull(json['totalPages']);
    if (pagecount != null) return pg < pagecount;
    if (list.isEmpty) return false;
    final limit = toIntOrNull(json['limit']) ?? toIntOrNull(json['pagesize']);
    final total = toIntOrNull(json['total']);
    if (limit != null && limit > 0 && total != null) return pg * limit < total;
    return true;
  }
}
