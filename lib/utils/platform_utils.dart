import 'dart:io' show Platform;

import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter/widgets.dart'
    show FocusHighlightStrategy, FocusManager;

/// 设备形态（docs/ui/TV-FOCUS-NAV-DESIGN.md §三）：系统判定，决定输入
/// 方式与 TV 专属行为（焦点体系/键位）。与用户可调的界面模式 UiForm
/// （models/common/ui_form.dart）正交——横屏模式 ≠ isTv，勿搅。
enum FormFactor { phone, tablet, tv, desktop }

abstract final class PlatformUtils {
  @pragma("vm:platform-const")
  static final bool isAndroid = Platform.isAndroid;
  static final bool isMobile = Platform.isAndroid || Platform.isIOS;

  @pragma("vm:platform-const")
  static final bool isWindows = Platform.isWindows;

  @pragma("vm:platform-const")
  static final bool isDesktop =
      Platform.isWindows || Platform.isMacOS || Platform.isLinux;

  @pragma("vm:platform-const")
  static final bool isDarwin = Platform.isIOS || Platform.isMacOS;

  /// 原生 TV 判定结果（[initFormFactor] 写入；不含强制开关）
  static bool _isTv = false;

  /// 强制 TV 模式内存镜像（Pref.forceTvMode 的运行期副本）：本类不直读
  /// Hive——isTv 可能在 GStorage.init 前被读（早期 fatal 通道等），直读
  /// late box 会二次炸。镜像由 main 在 GStorage.init 后回填、实验室页
  /// 开关经 Pref setter 双写更新（定式同 filterDisplayNotifier）。
  static bool _forceTvMode = false;

  /// 原生判定是否为 TV/盒子（不含强制开关）。真 TV 上强制开关无副作用
  /// 的判据、以及「关强制后恢复 automatic」的边界都看它。
  static bool get isNativeTv => _isTv;

  /// 强制 TV 模式开关当前值（内存镜像，持久化真值在 Pref.forceTvMode）
  static bool get forceTvMode => _forceTvMode;

  /// TV/盒子形态判定汇口：原生判定 || 强制 TV 模式（实验室页开关，
  /// 手机上按电视遥控口径走焦点测试）。全仓只读本 getter，勿在调用点
  /// 再散写 `|| Pref.forceTvMode`。桌面恒不吃强制开关（桌面走 tvLike
  /// 对齐 TV，实验室页亦隐藏该行；备份恢复把 true 带到桌面也不误判）。
  ///
  /// 原生判定（main 启动时 [initFormFactor] 初始化，未完成前为 false），
  /// 优先级（任一命中即 TV）：
  /// 1. 原生信号（最准）：UiModeManager.getCurrentModeType() ==
  ///    UI_MODE_TYPE_TELEVISION，经 MethodChannel 暴露（P4 落地原生实现，
  ///    缺实现时 MissingPluginException → 落信号 3 兜底）；
  /// 2. 输入信号（无触摸屏 = 非触摸输入设备，遥控/键鼠导航）：**已落地**
  ///    （2026-10-17 CM311 实锤——国内盒子固件常把 UiMode 报成 NORMAL，
  ///    仅看信号 1 致遥控盒子拿不到焦点视觉「遥控不知道在哪」；手机/平板/
  ///    模拟器恒有 touchscreen feature 不受影响）；
  /// 3. 纯 Dart 兜底恒 false——不按屏幕尺寸判定（投屏大屏手机不能被当 TV）。
  static bool get isTv => _isTv || (_forceTvMode && !isDesktop);

  /// 应用强制 TV 模式（main 启动回填 + Pref.forceTvMode setter 双写
  /// 共用）：更新镜像并同步焦点高亮策略，运行中切换即时生效（已构建
  /// 页面的形态分叉靠调用方 bumpRevision 全树重建刷新，实验室页已做）。
  static void applyForceTvMode(bool v) {
    _forceTvMode = v;
    _applyHighlightStrategy();
  }

  /// 焦点高亮策略唯一落点：TV（含强制）/桌面恒 alwaysTraditional
  /// （纯键盘环境 automatic 高亮时有时无，设计稿 §四）；关强制且非真
  /// TV、非桌面时恢复 automatic，触摸形态不被焦点劫持（红线 8）。
  static void _applyHighlightStrategy() {
    FocusManager.instance.highlightStrategy = (isTv || isDesktop)
        ? FocusHighlightStrategy.alwaysTraditional
        : FocusHighlightStrategy.automatic;
  }

  /// TV 式体验形态（TV 或桌面，2026-10-08 用户拍板 PC 体验对齐 TV 版）：
  /// 焦点视觉/键位提示/控制栏时长等**交互语义**消费它；布局形态不归它
  /// 管（走 wide_layout.isLandscapeUiForm）。桌面有物理键盘，TV 自绘
  /// 键盘语义（isTvKeyboardSemantics）刻意不含桌面
  static bool get tvLike => isTv || isDesktop;

  static Future<void> initFormFactor() async {
    if (isDesktop) {
      // 桌面对齐 TV（tvLike）：键盘导航的焦点高亮走传统策略（automatic
      // 在纯键盘环境高亮时有时无，TV 同款处理）
      _applyHighlightStrategy();
      return;
    }
    if (!Platform.isAndroid) {
      // iOS 等无原生 TV 信号：形态只可能来自强制开关（main 已回填
      // 镜像），高亮策略按汇口现值落一次即可
      _applyHighlightStrategy();
      return;
    }
    try {
      _isTv = await const MethodChannel('com.dsplayer/kernel_plugin')
              .invokeMethod<bool>('isTvMode') ??
          false;
    } catch (_) {}
    // 面板自然方向快照（启动一次性）：运行中被方向锁旋转后 metrics 污染，
    // 重读会误判（原生侧同款注释）。通道缺失/异常安全回落 false
    try {
      _isLandscapePanel =
          await const MethodChannel('com.dsplayer/kernel_plugin')
                  .invokeMethod<bool>('naturalLandscape') ??
              false;
    } catch (_) {}
    // 原生判定落定后按汇口（原生 || 强制）落高亮策略：纯键盘环境
    // （遥控）下 automatic 高亮时有时无（设计稿 §四）；触摸形态保持
    // automatic，勿全局改（红线：触摸不被焦点劫持）
    _applyHighlightStrategy();
  }

  static bool _isLandscapePanel = false;

  /// 面板自然方向横屏（tv34/横屏平板等「物理横屏但非 TV 判定」设备，
  /// main 启动时 [initFormFactor] 一次性快照，未完成前 false）。仅作
  /// 「跟随设备」auto→横屏 的布局方向信号；**勿混入 isTv**（那是输入
  /// 方式语义，键盘/焦点策略不能被横屏触摸设备误伤）
  static bool get isLandscapePanel => _isLandscapePanel;

  static bool _isEmulator = false;

  /// 模拟器探测（原生 Build.FINGERPRINT 特征，main 启动时异步初始化；
  /// 未完成前为 false）。仅用于选 MPV 内核时的提示，不做强制拦截
  static bool get isEmulator => _isEmulator;

  static Future<void> initEmulatorCheck() async {
    if (!Platform.isAndroid) return;
    try {
      _isEmulator = await const MethodChannel('com.dsplayer/kernel_plugin')
              .invokeMethod<bool>('isEmulator') ??
          false;
    } catch (_) {}
  }
}
