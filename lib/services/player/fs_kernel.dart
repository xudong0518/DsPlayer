import 'package:ds_player/services/plugin_center/plugin_descriptor.dart';
import 'package:ds_player/services/player/kernel_bridge.dart';
import 'package:ds_player/utils/platform_utils.dart';
import 'package:ds_player/utils/storage_pref.dart';

/// FS 内核（FSPlayer，Android 第四播放内核）探测与加载入口。
///
/// **物料形态**：官方市场条目 `fs`（arm64）/ `fs-arm32`（v7a）为 APK 直装
/// 的桥接式插件——包名 `com.dsplayer.plugin.fs`，桥类
/// `com.dsplayer.plugin.fs.FsKernelBridge`（与 IJK 同实现 IKernelBridge 接口），
/// so `libfsplayer.so`（arm64 包另带 bv2C 软解）。因此判定/加载链与 IJK 同构：
/// 平台门 → ABI 门 → 停用开关 → APK 探测 → 桥加载。
///
/// 判定收敛在本单点（内核面板/设置页/工厂/切换链统一引用），身份常量以
/// [FsPluginDescriptor] 为唯一事实源，禁止另写裸字符串。
abstract final class FsKernelManager {
  static const pkg = FsPluginDescriptor.pkg;
  static const so = FsPluginDescriptor.so;
  static const bridgeClass = FsPluginDescriptor.bridgeClass;

  /// 插件支持的进程 ABI（arm64 / arm32 两条目覆盖）
  static Set<String> get supportedAbis => FsPluginDescriptor.id.supportedAbis;

  static Map<String, dynamic>? _info;

  /// 插件元数据（libDir/versionName/...）；未装/非 Android 返回 null
  static Future<Map<String, dynamic>?> pluginInfo() async {
    if (_info != null) return _info;
    if (!PlatformUtils.isAndroid) return null;
    _info = await const FsPluginDescriptor().probe().then((s) => s.apkMeta);
    return _info;
  }

  /// 已装插件版本（null = 未装）；设置页/卡片副标题用
  static Future<String?> version() async =>
      (await pluginInfo())?['versionName']?.toString();

  /// 失效探测缓存（装/卸插件后重查）
  static void invalidateInfo() {
    _info = null;
    const FsPluginDescriptor().invalidate();
  }

  /// 可用性单点判定（内核面板/设置页/工厂统一消费）
  static Future<({bool usable, String? reason})> availability() async {
    if (!PlatformUtils.isAndroid) {
      return (usable: false, reason: 'FS 内核仅 Android 支持');
    }
    if (!DeviceAbis.supported(supportedAbis)) {
      return (
        usable: false,
        reason: DeviceAbis.unsupportedReason(supportedAbis),
      );
    }
    if (!Pref.pluginFsEnabled) {
      return (usable: false, reason: '已在设置中停用 FS 内核插件');
    }
    final st = await const FsPluginDescriptor().probe();
    if (st.usable) return (usable: true, reason: null);
    if (st.apkUntrusted) {
      return (usable: false, reason: 'FS 内核插件签名未受信任，请在「插件」页信任并启用');
    }
    return (usable: false, reason: '未安装 FS 内核插件，可在「插件」页安装');
  }

  /// 加载插件桥（幂等；桥 = 进程内单例，内核会话间复用）。
  /// 成功返回 null；失败返回用户可读原因（调用方 toast/回退）。
  static Future<String?> ensureLoaded() async {
    if (!PlatformUtils.isAndroid) return 'FS 内核仅 Android 支持';
    if (!Pref.pluginFsEnabled) return 'FS 内核插件已停用，请在插件页开启';
    return KernelBridgeManager.ensureBridgeLoadedFor(
      pkg: pkg,
      lib: so,
      className: bridgeClass,
    );
  }

  /// 切换守卫（KernelSwitcher/设置页消费）：null = 可切，非 null = 原因
  static Future<String?> loadCheck() async {
    final avail = await availability();
    if (!avail.usable) return avail.reason;
    return ensureLoaded();
  }
}