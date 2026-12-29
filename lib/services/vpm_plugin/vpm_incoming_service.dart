import 'dart:async' show unawaited;

import 'package:flutter/services.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart';
import 'package:material_ui/material_ui.dart';

import 'package:ds_player/models/t4/t4.dart' show T4Vod;
import 'package:ds_player/pages/detail/detail_controller.dart'
    show DetailArgs;
import 'package:ds_player/pages/plugins/widgets/vpm_import_flow.dart'
    show importVpmPackage;
import 'package:ds_player/router/app_pages.dart' show Routes;
import 'package:ds_player/services/site/site_service.dart'
    show SiteController;
import 'package:ds_player/services/vpm_plugin/vpm_plugin_manager.dart'
    show VpmPluginManager;
import 'package:ds_player/services/vpm_plugin/vpm_plugin_model.dart'
    show VpmBridgeContract;

/// 外部 .vpm 打开接收端（VPM-HOST-DESIGN 第一期）：ImportGateActivity 把
/// .vpm 流拷贝到 cacheDir/vpm_import/ 后经 VpmHostBridge.dispatchOpenedVpm
/// 暂存，Dart markReady 后以 openedVpm{name,path} 补发。本服务在 main()
/// 里 put，首帧后 markReady（与 PyIncomingService 同款闭环：首帧前补发会
/// 让信任弹窗落在 overlay 未挂载窗口静默失效）。
class VpmIncomingService extends GetxService {
  static const MethodChannel _channel =
      MethodChannel(VpmBridgeContract.channelName);

  @override
  void onInit() {
    super.onInit();
    _channel.setMethodCallHandler(_handle);
    unawaited(_markReady());
  }

  Future<void> _markReady() async {
    await WidgetsBinding.instance.endOfFrame;
    try {
      await _channel.invokeMethod<bool>(VpmBridgeContract.markReady);
    } catch (_) {
      // 非 Android/桥不可用静默（桌面无 VPM 宿主）
    }
  }

  Future<dynamic> _handle(MethodCall call) async {
    if (call.method == VpmBridgeContract.playRequest) {
      await _handlePlay(call.arguments);
      return null;
    }
    if (call.method == VpmBridgeContract.openDetailRequest) {
      await _handleOpenDetail(call.arguments);
      return null;
    }
    if (call.method != VpmBridgeContract.openedVpm) return null;
    final args = call.arguments;
    final name = args is Map ? args['name']?.toString() ?? '' : '';
    final path = args is Map ? args['path']?.toString() ?? '' : '';
    if (path.isEmpty) {
      SmartDialog.showToast('模块包「$name」读取失败：缓存文件缺失');
      return null;
    }
    final context = Get.context;
    if (context == null) {
      // 无 UI 上下文绝不跳过信任直装，引导手动导入
      SmartDialog.showToast('请在插件中心「模块」页导入模块包「$name」');
      return null;
    }
    unawaited(importVpmPackage(context, path));
    return null;
  }

  /// 模块页 host.play：组预置选集详情（集串原样进 playUrl，详情页
  /// 起播时经站源 Spider playerContent 解析 dlv://，http 直链直播）。
  /// 站源未注入先刷新模块列表再查，仍无给明确提示不静默。
  Future<void> _handlePlay(dynamic raw) async {
    final args = raw is Map ? raw : const {};
    final moduleId = args['moduleId']?.toString() ?? '';
    final instanceId = args['instanceId']?.toString() ?? '';
    final url = args['url']?.toString() ?? '';
    final title = args['title']?.toString() ?? '';
    if (url.isEmpty) {
      SmartDialog.showToast('播放失败：播放地址为空');
      return;
    }
    final siteKey = await _ensureSiteKey(moduleId, instanceId);
    if (siteKey == null) return;
    final name = title.isEmpty ? '播放' : title;
    // 集名清洗 $/# 防 playUrl 分隔符冲突（同 Web 桥口径）
    final epName = name.replaceAll(RegExp(r'[$#]'), ' ').trim();
    final vod = T4Vod(
      vodId: 'vpm_${moduleId}_$url'.hashCode.toString(),
      vodName: name,
      playFrom: '默认线路',
      playUrl: '${epName.isEmpty ? '播放' : epName}\$$url',
    );
    _routeDetail(siteKey, vod, presetEpisodes: true);
  }

  /// 模块页 host.openDetail：占位 vod 进原生详情链现拉全量。
  Future<void> _handleOpenDetail(dynamic raw) async {
    final args = raw is Map ? raw : const {};
    final moduleId = args['moduleId']?.toString() ?? '';
    final instanceId = args['instanceId']?.toString() ?? '';
    final sourceKey = args['sourceKey']?.toString() ?? '';
    final mediaId = args['mediaId']?.toString() ?? '';
    if (mediaId.isEmpty) {
      SmartDialog.showToast('打开详情失败：媒体 id 为空');
      return;
    }
    final siteKey = sourceKey.isNotEmpty
        ? await _ensureSiteKey(moduleId, instanceId, preferred: sourceKey)
        : await _ensureSiteKey(moduleId, instanceId);
    if (siteKey == null) return;
    final vod = T4Vod(
      vodId: mediaId,
      vodName: args['title']?.toString() ?? '',
      vodPic: args['poster']?.toString() ?? '',
    );
    _routeDetail(siteKey, vod);
  }

  /// 站源 key 确认：优先 preferred，次 module:`id`:`instance`，
  /// 未注入先刷新模块列表触发派生注入再查；仍无 toast 说明。
  Future<String?> _ensureSiteKey(
    String moduleId,
    String instanceId, {
    String? preferred,
  }) async {
    final candidates = <String>[
      if (preferred != null && preferred.isNotEmpty) preferred,
      if (moduleId.isNotEmpty)
        'module:$moduleId:${instanceId.isEmpty ? 'main' : instanceId}',
    ];
    for (final key in candidates) {
      if (SiteController.to.byKey(key) != null) return key;
    }
    await VpmPluginManager.listModules();
    for (final key in candidates) {
      if (SiteController.to.byKey(key) != null) return key;
    }
    // instanceId 未知时按模块前缀兜底找已注入站源
    if (moduleId.isNotEmpty) {
      for (final site in SiteController.to.sites) {
        if (site.key.startsWith('module:$moduleId:')) return site.key;
      }
    }
    SmartDialog.showToast('站源未注入，请确认模块已启用后重试');
    return null;
  }

  void _routeDetail(String siteKey, T4Vod vod,
      {bool presetEpisodes = false}) {
    final args = DetailArgs(
      siteKey: siteKey,
      vod: vod,
      presetEpisodes: presetEpisodes,
    );
    if (Get.currentRoute == Routes.detail) {
      Get.offNamed(Routes.detail, arguments: args, preventDuplicates: false);
    } else {
      Get.toNamed(Routes.detail, arguments: args);
    }
  }
}
