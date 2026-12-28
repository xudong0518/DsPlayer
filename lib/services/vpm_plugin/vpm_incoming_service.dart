import 'dart:async' show unawaited;

import 'package:flutter/services.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart';
import 'package:material_ui/material_ui.dart';

import 'package:ds_player/pages/plugins/widgets/vpm_import_flow.dart'
    show importVpmPackage;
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
}
