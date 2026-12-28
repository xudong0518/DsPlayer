import 'dart:io' show Platform;

import 'package:ds_player/services/infra/path_picker.dart';
import 'package:ds_player/services/py_plugin/py_plugin_manager.dart';
import 'package:flutter/foundation.dart' show debugPrint;

/// sdcard 存储权限（app 级基础能力）：检查与引导授权。
///
/// 归属说明：权限是壳子通用功能（外部打开 py 文件、订阅深链落盘、
/// 本地源扫描都依赖），不绑定任何插件；底层 MethodChannel 通道暂由
/// py 插件桥承载（历史原因，其 Kotlin 侧实现本就是 app 级 appops/
/// 系统页跳转），通道重构前调用侧一律走本层与 py 插件解耦。
abstract final class StoragePermission {
  /// 已授予「所有文件访问」（11+）/ WRITE（legacy）返回 true。
  /// 11+ 判据是**实写测试**（sdcard/dsplayer 建删探测文件）+ 开关/SAF
  /// 机制位——厂商 ROM 存在「开关已开但 FUSE 实际拒绝」的幽灵态
  /// （荣耀 Android 16 实锤：appops allow 但 run-as Permission denied），
  /// 只看开关会误判，能写才是真有权限。
  static Future<bool> has() => PyPluginManager.hasStoragePermission();

  /// 引导授权：11+ 直接跳系统「所有文件访问」页。返回 null=已授权或
  /// 系统页已拉起（用户开启后返回由调用方重新检查）；非 null 为失败原因。
  static Future<String?> ensure() => PyPluginManager.ensureStoragePermission();

  /// 完整授权流程（有交互，阻塞至完成/取消）。兼容三级现实：
  /// ①「所有文件访问」开关已开但实际不可写（幽灵态）→ 直接拉 SAF
  ///   文件夹授权（阻塞至用户选择，Android 11+ tree grant 同步放行
  ///   dart:io 直接路径）；
  /// ② 开关未开 → 跳系统页（用户开启返回后**重新进入业务流程**，
  ///   再次调用本方法时 has() 已通过或进入①）。
  /// 返回 null=已具备写权限；非 null=提示文案（调用方 toast 后终止）。
  static Future<String?> ensureCompatible() async {
    if (await has()) return null;
    if (!await PyPluginManager.needsFolderAccess()) {
      final err = await ensure();
      return err ?? '请在系统页开启「所有文件访问」后重试';
    }
    final phys = await PathPicker.pickDirectory();
    if (phys == null) return '未完成文件夹授权'; // 取消或解析失败（后者封装已 toast）
    if (await has()) return null;
    return '文件夹授权后仍无法写入，请选择 dsplayer 文件夹重试';
  }

  /// 一次性守卫：null = 本进程尚未尝试过（每次冷启动各一次，热重载不重置）
  static Future<void>? _startupPrompt;

  /// 冷启动兜底引导「所有文件访问」（用户诉求：打开软件就弹）。
  ///
  /// 场景：sdcard/dsplayer 本地源目录（含 spider/html 内置源释放）在未授权
  /// 时静默失败，而此前只有 py 插件链路与源页面会主动引导——没装 py 插件的
  /// 用户冷启动永远拿不到授权机会。
  ///
  /// 语义（与 [ensureCompatible] 的差异，故独立成型）：
  /// - 仅 Android 生效：iOS/Windows 无「所有文件访问」概念，直接跳过；
  /// - 每个进程只尝试一次（复用同一个 Future）：用户从系统页返回后不会
  ///   被反复弹；
  /// - [has] 为 true（含 SAF 已授权）时零动作；
  /// - 幽灵态（开关已开但实写被拒）不跳系统页——那边开关本来就是开的，
  ///   跳过去无意义；冷启动也不拉 SAF 目录选择器（交互重且此时用户没有
  ///   上下文），留给页面级 [ensureCompatible] 处理；
  /// - 全程 try/catch：失败只 debugPrint `[storage_permission] …`，不抛、
  ///   不阻塞启动（调用方 unawaited）。
  static Future<void> promptOnStartup() =>
      _startupPrompt ??= _promptOnStartup();

  static Future<void> _promptOnStartup() async {
    try {
      if (!Platform.isAndroid) return;
      if (await has()) return;
      if (await PyPluginManager.needsFolderAccess()) {
        debugPrint('[storage_permission] 开关已开但实写被拒（幽灵态），启动不跳系统页');
        return;
      }
      // 11+ 直接拉系统「所有文件访问」页（含三级跳转兜底）；返回值非 null
      // 多为「页已拉起、尚未授权」，实为预期路径，按日志如实记录
      final err = await ensure();
      debugPrint('[storage_permission] 冷启动引导：未授权，已尝试拉起系统页（$err）');
    } catch (e) {
      debugPrint('[storage_permission] 冷启动引导失败: $e');
    }
  }
}
