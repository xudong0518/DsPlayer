import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show debugPrint, kDebugMode;
import 'package:flutter/services.dart'
    show MethodChannel, PlatformException;

import 'package:ds_player/services/log/log_bus.dart';
import 'package:ds_player/services/log/log_level.dart';
import 'package:ds_player/services/plugin_center/plugin_descriptor.dart';
import 'package:ds_player/services/player/kernel_plugin.dart';
import 'package:ds_player/utils/platform_utils.dart';
import 'package:ds_player/utils/storage_pref.dart';

/// 桥接事件（原生 KernelBridgeHost 'event' 回包的轻封装）。
/// [type] ∈ prepared / position / state / buffering / completed / error /
/// videoSize / firstFrame（与 IKernelBridge.kt 注释约定一致）。
class KernelBridgeEvent {
  final String type;
  final Map<Object?, Object?> raw;
  const KernelBridgeEvent(this.type, this.raw);

  static KernelBridgeEvent of(Map<Object?, Object?> args) =>
      KernelBridgeEvent(args['type']?.toString() ?? '', args);

  int get positionMs => (raw['ms'] as num?)?.toInt() ?? 0;
  int get durationMs => (raw['duration'] as num?)?.toInt() ?? 0;
  int get width => (raw['w'] as num?)?.toInt() ?? 0;
  int get height => (raw['h'] as num?)?.toInt() ?? 0;
  int get percent => (raw['percent'] as num?)?.toInt() ?? 0;
  String get message => raw['msg']?.toString() ?? '';

  /// state 事件的值：prepared/started/paused/stopped（对齐 IMediaPlayer 状态）
  String get state => raw['value']?.toString() ?? '';
}

/// 桥接式内核插件管理（docs/player/BRIDGE-KERNEL-DESIGN.md）。
///
/// 适用播放器 API 在 Java 层的内核（IJK）：插件 APK 提供 dex + so，
/// 本体 PathClassLoader 同进程加载桥类（KernelBridgeHost），视频帧经
/// SurfaceProducer 进 Flutter Texture。与 so-dlopen 型（KernelPluginManager）
/// 的本质差异：桥接插件必须 APK 安装（dex 载体），**无 files 导入通道**。
abstract final class KernelBridgeManager {
  static const MethodChannel _channel =
      MethodChannel('com.dsplayer/kernel_bridge');

  static final StreamController<KernelBridgeEvent> _events =
      StreamController.broadcast();

  static Map<String, dynamic>? _info;
  static bool _loaded = false;
  static bool _listening = false;

  /// 当前已加载的桥目标（2026-12 多桥接插件：IJK / FS 共用本通道，
  /// 一次只能驻留一个桥——切换内核时按目标重新 load，原生侧按包名重建）
  static String _activePkg = IjkPluginDescriptor.pkg;
  static String _activeLib = IjkPluginDescriptor.so;
  static String _activeBridgeClass = IjkPluginDescriptor.bridgeClass;

  static String get activePkg => _activePkg;
  static String get activeLib => _activeLib;
  static String get activeBridgeClass => _activeBridgeClass;

  /// 插件事件流（broadcast；IjkKernel 订阅）
  static Stream<KernelBridgeEvent> get events => _events.stream;

  static bool get bridgeLoaded => _loaded;

  static void invalidateInfo() => _info = null;

  /// 插件元数据（libDir/versionName/pluginVersion/componentVersion），
  /// 未装/非 Android 返回 null。探测目标 = 当前已加载/待加载的插件
  static Future<Map<String, dynamic>?> pluginInfo() async {
    if (_info != null) return _info;
    if (!Platform.isAndroid) return null;
    _info = await KernelPluginManager.queryPluginInfoOf(_activePkg, lib: _activeLib);
    return _info;
  }

  /// IJK 可用性单点判定（内核面板/设置页统一消费；判定序与
  /// [ensureBridgeLoaded] 一致：桌面不可用（桥仅 Android）→ ABI 门控 →
  /// 停用开关 → APK 探测）
  static Future<({bool usable, String? reason})> ijkAvailability() async {
    if (PlatformUtils.isDesktop) {
      return (usable: false, reason: 'IJK 内核仅 Android 支持');
    }
    if (!DeviceAbis.supported(IjkPluginDescriptor.id.supportedAbis)) {
      return (
        usable: false,
        reason: DeviceAbis.unsupportedReason(
            IjkPluginDescriptor.id.supportedAbis),
      );
    }
    if (!Pref.pluginIjkEnabled) {
      return (usable: false, reason: '已在设置中停用 IJK 插件');
    }
    if (await KernelPluginManager.queryPluginInfoOf(
          IjkPluginDescriptor.pkg,
          lib: IjkPluginDescriptor.so,
        ) !=
        null) {
      return (usable: true, reason: null);
    }
    return (usable: false, reason: '未安装 IJK 插件，可在「插件」页安装');
  }

  /// 加载插件桥（幂等；桥 = 进程内单例，内核会话间复用）。
  /// 成功返回 null；失败返回用户可读原因（调用方直接 toast/回退）。
  /// IJK 缺省目标；FS 等其它桥接插件走 [ensureBridgeLoadedFor]。
  static Future<String?> ensureBridgeLoaded() async {
    if (!Pref.pluginIjkEnabled) return 'IJK 插件已停用，请在插件页开启';
    return ensureBridgeLoadedFor(
      pkg: IjkPluginDescriptor.pkg,
      lib: IjkPluginDescriptor.so,
      className: IjkPluginDescriptor.bridgeClass,
    );
  }

  /// 按指定桥接插件加载（2026-12：IJK / FS 共用本通道，一次驻留一个桥）。
  /// 目标与当前已加载不同时重新 load（原生侧按包名重建桥实例）。
  /// 成功返回 null；失败返回用户可读原因。
  static Future<String?> ensureBridgeLoadedFor({
    required String pkg,
    required String lib,
    required String className,
  }) async {
    if (_loaded && _activePkg == pkg) return null;
    if (!Platform.isAndroid) return '该内核仅 Android 支持';
    try {
      await _channel.invokeMethod<Object>('load', {
        'package': pkg,
        'lib': lib,
        'className': className,
      });
      _loaded = true;
      _activePkg = pkg;
      _activeLib = lib;
      _activeBridgeClass = className;
      _info = null; // 目标变了：元数据缓存作废
      _listenOnce();
      return null;
    } on PlatformException catch (e) {
      final reason = switch (e.code) {
        'NOT_INSTALLED' => '未安装对应内核插件，可在「插件」页安装',
        'UNTRUSTED_PLUGIN' => '插件签名未受信任，请在「插件」页信任并启用',
        _ => '内核插件加载失败：${e.message ?? e.code}',
      };
      debugPrint('[bridge] load($pkg) failed: $e');
      return reason;
    } catch (e) {
      debugPrint('[bridge] load($pkg) failed: $e');
      return '内核插件加载失败：$e';
    }
  }

  static void _listenOnce() {
    if (_listening) return;
    _listening = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'event') {
        final args = call.arguments;
        if (args is Map) {
          _events.add(KernelBridgeEvent.of(args.cast<Object?, Object?>()));
        }
      }
      return null;
    });
  }

  /// 创建画面纹理（SurfaceProducer；返回 textureId 供 Texture widget 渲染）
  static Future<int?> createTexture() async {
    try {
      final res = await _channel.invokeMethod<Object>('createTexture');
      if (res is Map) return (res['id'] as num?)?.toInt();
    } catch (e) {
      debugPrint('[bridge] createTexture failed: $e');
    }
    return null;
  }

  static Future<void> releaseTexture() async {
    try {
      await _channel.invokeMethod<Object>('releaseTexture');
    } catch (_) {}
  }

  static Future<void> attachSurface() async {
    try {
      await _channel.invokeMethod<Object>('attachSurface');
    } catch (_) {}
  }

  /// 失败抛 PlatformException（内核状态机据此置 error；与 Exo 对齐）
  static Future<void> setDataSource({
    required String url,
    Map<String, String> headers = const {},
    Map<String, Object?> options = const {},
  }) async {
    await _channel.invokeMethod<Object>('setDataSource', {
      'url': url,
      'headers': headers,
      'options': options,
    });
  }

  static Future<void> play() async {
    try {
      await _channel.invokeMethod<Object>('play');
    } catch (e) {
      if (kDebugMode) debugPrint('[bridge] play: $e');
    }
  }

  static Future<void> pause() async {
    try {
      await _channel.invokeMethod<Object>('pause');
    } catch (e) {
      if (kDebugMode) debugPrint('[bridge] pause: $e');
    }
  }

  /// seek 下发（毫秒，IKernelBridge.seekTo 约定）。返回 channel
  /// 是否成功送达：此前错误只在 debug 打一行、release 静默吞掉，
  /// FS 快进无反应无从定性（2026-12-31 真机）；失败落 W 级日志
  /// 并回 false 供内核验证/重试链消费。
  static Future<bool> seekTo(int ms) async {
    try {
      await _channel.invokeMethod<Object>('seekTo', {'ms': ms});
      return true;
    } catch (e) {
      LogBus.instance
          .log(LogLevel.warn, 'bridge', 'seekTo(${ms}ms) 下发失败: $e');
      return false;
    }
  }

  /// setSpeed 下发。返回 channel 是否送达：此前错误只在 debug
  /// 打一行、release 静默吞（FS 长按倍速无反应无从定性，
  /// 2026-12-31 真机），失败落 W 级日志同 seekTo 口径。
  /// 注意送达≠插件真生效：FS 桥 setSpeed 疑似空实现，长按已
  /// 改步进 seek 绕行（ijk_kernel bridgeLongPressStepMs）。
  static Future<bool> setSpeed(double speed) async {
    try {
      await _channel.invokeMethod<Object>('setSpeed', {'speed': speed});
      return true;
    } catch (e) {
      LogBus.instance
          .log(LogLevel.warn, 'bridge', 'setSpeed($speed) 下发失败: $e');
      return false;
    }
  }

  /// 释放桥内播放器实例（桥对象保留，下次 setDataSource 懒重建）
  static Future<void> release() async {
    try {
      await _channel.invokeMethod<Object>('release');
    } catch (_) {}
  }
}
