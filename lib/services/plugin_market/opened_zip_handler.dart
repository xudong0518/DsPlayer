import 'dart:io';

import 'package:ds_player/pages/backup/restore_preview_page.dart'
    show showRestorePreview;
import 'package:ds_player/pages/plugins/widgets/vpm_import_flow.dart'
    show importVpmPackage;
import 'package:ds_player/services/agent/agent_ui_manager.dart';
import 'package:ds_player/services/backup/backup_service.dart';
import 'package:ds_player/services/binary_plugin/binary_plugin_manager.dart';
import 'package:ds_player/services/binary_plugin/binary_plugin_model.dart'
    show BinaryPluginStatus;
import 'package:ds_player/services/binary_plugin/service_manager.dart';
import 'package:ds_player/services/plugin_center.dart';
import 'package:ds_player/services/plugin_market/market_manager.dart';
import 'package:ds_player/services/player/kernel_plugin.dart';
import 'package:ds_player/services/qjs_plugin/qjs_plugin_manager.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/widgets.dart' show BuildContext;
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart';

/// 「用 DsPlayer 打开」zip 包的分流（2026-12）。
///
/// 历史行为：.zip 一律当**备份包**进恢复预览（BACKUP-RESTORE §5.5）——插件
/// zip 与整合包被误判成"损坏的备份"，用户只看到恢复页报错。现在按包内容
/// 判定身份，四类给出各自的明确出口：
/// - **插件包**（so 组件 / binary / agent-ui / 源码包 / 电视源包 / 服务包）→
///   直接安装（与插件页「导入」同源识别与安装通道）
/// - **VPM 模块包**（根三件套）→ 预检→首装信任确认→安装（与模块 tab
///   同流程，签名信任不可跳过；无 UI 上下文时提示去模块页导入）
/// - **备份包**（根 manifest.json）→ 恢复预览
/// - **整合包**（assets/plugins/*.apk 特征）→ 明确提示走 APK 安装
/// - **无效包** → 明确提示"既不是插件包，也不是备份包"
///
/// 识别单一事实源 = [PluginCenter.inspectImport]（与插件页导入共用），本类
/// 只负责「无 UI 上下文」的分流与 toast，不复制包结构判定。
abstract final class OpenedZipHandler {
  static bool _busy = false;

  /// 处理一次「用 DsPlayer 打开」的 zip（[path] = Kotlin 已拷好的缓存文件）。
  /// 返回 null = 已接管（成功或已给出提示）；非 null = 调用方自行兜底的
  /// 文案（当前恒 null，保留给未来分支）
  static Future<void> handle({required String name, required String path}) async {
    if (_busy) {
      SmartDialog.showToast('正在处理上一个 zip 包，请稍候');
      return;
    }
    _busy = true;
    try {
      await _dispatch(name: name, path: path);
    } catch (e) {
      debugPrint('[ZipOpen] handle failed: $e');
      SmartDialog.showToast('打开「$name」失败：$e');
    } finally {
      _busy = false;
    }
  }

  static Future<void> _dispatch({
    required String name,
    required String path,
  }) async {
    final info = await PluginCenter.inspectImport(path);
    if (info != null) {
      await _installPlugin(name: name, path: path, info: info);
      return;
    }
    // 非插件包：备份包（根 manifest.json）→ 恢复预览
    if (BackupService.readManifest(File(path)) != null) {
      debugPrint('[ZipOpen] backup zip → restore preview: $path');
      await showRestorePreview(path);
      return;
    }
    SmartDialog.showToast(
      '「$name」无法识别：既不是插件包，也不是 DsPlayer 备份包（包可能已损坏）',
    );
  }

  /// 按包种类分流安装（通道与插件页导入一致，只是无二次确认弹窗）
  static Future<void> _installPlugin({
    required String name,
    required String path,
    required PluginImportInspect info,
  }) async {
    switch (info.kind) {
      case PluginImportKind.sourcePack:
        SmartDialog.showLoading(msg: '正在导入源码包…');
        try {
          final roots = await ServiceManager.resolveRoots();
          final n = await MarketManager.extractSourcePackage(
            path,
            Directory('${roots.sdcard}/dsplayer/spider'),
          );
          SmartDialog.showToast(n > 0
              ? '源码包「$name」已导入（$n 个文件），点播页本地源可见'
              : '源码包「$name」内无可导入文件');
        } finally {
          SmartDialog.dismiss(status: SmartStatus.loading);
        }
        return;
      case PluginImportKind.livePack:
        final raw = await File(path).readAsString();
        await MarketManager.installLivePackageLocal(raw, name: name);
        SmartDialog.showToast('电视源包「$name」已导入并启用，切到电视页生效');
        return;
      case PluginImportKind.serverPack:
        SmartDialog.showLoading(msg: '正在导入服务包…');
        try {
          await MarketManager.installServerPackageLocal(path, name: name);
        } finally {
          SmartDialog.dismiss(status: SmartStatus.loading);
        }
        SmartDialog.showToast('服务包「$name」已导入，服务页已创建服务');
        return;
      case PluginImportKind.apkOnly:
        SmartDialog.showToast(
          '「$name」为 APK 直装型插件（内含运行时组件），请下载 APK 直接安装',
        );
        return;
      case PluginImportKind.bundlePack:
        SmartDialog.showToast(
          '「$name」是插件整合包（安装器壳），请直接安装 APK 使用，不支持从插件导入',
        );
        return;
      case PluginImportKind.vpmPack:
        // VPM 模块：走与模块 tab 相同的预检→信任确认→install 流程。
        // 本类无 UI 上下文，借 Get.context 弹信任确认；拿不到上下文
        // （极端启动序）时诚实提示去模块页导入，绝不跳过信任直装。
        final BuildContext? ctx = Get.context;
        if (ctx == null || !ctx.mounted) {
          SmartDialog.showToast(
            '「$name」是 VPM 模块包，请在插件中心「模块」页导入（需确认签名信任）',
          );
          return;
        }
        await importVpmPackage(ctx, path);
        return;
      case PluginImportKind.binary:
      case PluginImportKind.agentUi:
      case PluginImportKind.dexPack:
      case PluginImportKind.soPack:
        break; // 组件包：走下方安装链
    }
    // 运行中的 binary 插件先停（覆盖安装会锁 bin/ 目录，errno 5 用户实锤）
    var wasRunning = false;
    if (info.kind == PluginImportKind.binary && info.meta.name.isNotEmpty) {
      final st = BinaryPluginManager.statusOf(info.meta.name);
      if (st == BinaryPluginStatus.running ||
          st == BinaryPluginStatus.starting ||
          st == BinaryPluginStatus.unhealthy) {
        wasRunning = true;
        await BinaryPluginManager.stop(info.meta.name);
      }
    }
    SmartDialog.showLoading(msg: '正在安装「$name」…');
    final result = await PluginCenter.installFromFile(path);
    // 装完即失效：插件中心/设置页探测重查（与插件页导入同口径）
    KernelPluginManager.invalidateInfo();
    QjsPluginManager.instance.invalidateInfo();
    await AgentUiManager.instance.invalidate();
    BinaryPluginManager.invalidateScan();
    SmartDialog.dismiss(status: SmartStatus.loading);
    final verText = result.version.isEmpty ? '' : '（版本 ${result.version}）';
    SmartDialog.showToast(
      wasRunning
          ? '插件「$name」已更新$verText，原服务已自动停止，请手动启动服务'
          : '插件「$name」已安装 $verText，共 ${result.installed} 个组件',
    );
  }
}