import 'dart:io' show Platform;

import 'package:ds_player/services/vpm_plugin/vpm_plugin_model.dart';
import 'package:flutter/foundation.dart'
    show ValueNotifier, debugPrint, visibleForTesting;
import 'package:flutter/services.dart' show MethodChannel;

export 'package:ds_player/services/vpm_plugin/vpm_plugin_model.dart';

/// 通道调用签名（测试注入用；生产走 MethodChannel）
typedef VpmChannelInvoker = Future<Object?> Function(
  String method,
  Map<String, Object?> arguments,
);

/// VPM 模块宿主 Dart 侧管理器（第一期，L2 运行时适配层，与
/// binary_plugin 同层；禁止反向依赖 pages，UI 编排在插件中心模块 tab）。
///
/// 形态仿 BinaryPluginManager 的静态管理器：全部静态方法 + 状态广播。
/// 本类用 [modules] ValueNotifier 广播已装模块列表（模块 tab 订阅重建），
/// 另有 [loading] / [lastError] 供 UI 呈现刷新态与最近一次失败。
///
/// 平台纪律：VPM 模块仅 Android 支持。非 Android 平台所有方法诚实返回
/// `{ok:false, errorKind:unsupportedPlatform}` 风格的 [VpmResult]，
/// 不抛异常、不近似模拟。通道异常（未注册/原生崩溃/返回形态异常）同样
/// 归一为失败结果，绝不抛穿 UI。
abstract final class VpmPluginManager {
  static const MethodChannel _channel =
      MethodChannel(VpmBridgeContract.channelName);

  /// 已装模块列表（listModules 成功后刷新；安装/卸载/启停后自动重查）
  static final ValueNotifier<List<VpmModuleInfo>> modules =
      ValueNotifier<List<VpmModuleInfo>>(const []);

  /// listModules 进行中（模块 tab 刷新按钮/空态 loading 呈现）
  static final ValueNotifier<bool> loading = ValueNotifier<bool>(false);

  /// 最近一次失败的展示文案（成功后清空；模块 tab 错误横幅数据源）
  static final ValueNotifier<String?> lastError = ValueNotifier<String?>(null);

  /// 当前平台是否支持 VPM 模块（仅 Android）
  static bool get isSupported => debugSupportedOverride ?? Platform.isAndroid;

  /// 测试注入：覆盖平台判定（null = 按真实平台）
  @visibleForTesting
  static bool? debugSupportedOverride;

  /// 测试注入：覆盖通道调用（null = 走真实 MethodChannel）
  @visibleForTesting
  static VpmChannelInvoker? debugInvokerOverride;

  /// 测试注入：重置全部静态状态（契约测试 setUp/tearDown 用）
  @visibleForTesting
  static void debugReset() {
    debugSupportedOverride = null;
    debugInvokerOverride = null;
    modules.value = const [];
    loading.value = false;
    lastError.value = null;
  }

  /// 刷新已装模块列表。成功更新 [modules] 并清空 [lastError]；
  /// 失败保留旧列表（不把「读不到」伪装成「0 个模块」）。
  static Future<VpmResult<List<VpmModuleInfo>>> listModules() async {
    loading.value = true;
    try {
      final r = await _call(VpmBridgeContract.listModules);
      if (!r.ok) return _fail(r);
      final raw = r.value?['modules'];
      if (raw is! List) {
        return _fail(const VpmResult.failure(
          errorKind: VpmErrorKind.channelUnavailable,
          error: 'listModules 返回缺少 modules 列表',
        ));
      }
      final list = <VpmModuleInfo>[
        for (final e in raw)
          if (e is Map && VpmModuleInfo.fromMap(e) != null)
            VpmModuleInfo.fromMap(e)!,
      ];
      modules.value = List.unmodifiable(list);
      lastError.value = null;
      return VpmResult.success(modules.value);
    } finally {
      loading.value = false;
    }
  }

  /// 预检 .vpm 包（不落盘）：身份 + 首装/降级/换钥判定，UI 据此分流。
  static Future<VpmResult<VpmInspectResult>> inspectPackage(String path) async {
    final r = await _call(VpmBridgeContract.inspectPackage, {'path': path});
    if (!r.ok) return _fail(r);
    final inspect = VpmInspectResult.fromMap(r.value);
    if (inspect == null) {
      return _fail(const VpmResult.failure(
        errorKind: VpmErrorKind.invalidPackage,
        error: '预检结果缺少模块 id',
      ));
    }
    lastError.value = null;
    return VpmResult.success(inspect);
  }

  /// 安装 .vpm 包。[trusted] 仅在用户确认首装信任弹窗后传 true；
  /// 升级同签名者传 false 即可（原生侧按已信任指纹放行）。
  /// 成功后自动刷新 [modules]。
  static Future<VpmResult<VpmModuleInfo?>> install(
    String path, {
    required bool trusted,
  }) async {
    final r = await _call(VpmBridgeContract.install, {
      'path': path,
      'trusted': trusted,
    });
    if (!r.ok) return _fail(r);
    lastError.value = null;
    final module = _moduleOf(r.value);
    await _refreshQuietly();
    return VpmResult.success(module);
  }

  /// 启停模块。成功后刷新列表；刷新失败时本地回写开关态保 UI 一致。
  static Future<VpmResult<VpmModuleInfo?>> setEnabled(
    String id, {
    required bool enabled,
  }) async {
    final r = await _call(VpmBridgeContract.setEnabled, {
      'id': id,
      'enabled': enabled,
    });
    if (!r.ok) return _fail(r);
    lastError.value = null;
    final module = _moduleOf(r.value);
    if (!await _refreshQuietly()) {
      modules.value = List.unmodifiable([
        for (final m in modules.value)
          if (m.id == id) m.copyWith(enabled: enabled) else m,
      ]);
    }
    return VpmResult.success(module);
  }

  /// 卸载模块。成功后自动刷新 [modules]。
  static Future<VpmResult<void>> uninstall(String id) async {
    final r = await _call(VpmBridgeContract.uninstall, {'id': id});
    if (!r.ok) return _fail(r);
    lastError.value = null;
    if (!await _refreshQuietly()) {
      modules.value = List.unmodifiable([
        for (final m in modules.value)
          if (m.id != id) m,
      ]);
    }
    return const VpmResult.success(null);
  }

  /// 打开模块页面（原生侧拉起模块 Activity/页面）。[route] 为模块内
  /// 路由，缺省不传（打开模块默认页）。
  static Future<VpmResult<void>> openPage(String id, {String? route}) async {
    final r = await _call(VpmBridgeContract.openPage, {
      'id': id,
      if (route != null && route.isNotEmpty) 'route': route,
    });
    if (!r.ok) return _fail(r);
    lastError.value = null;
    return const VpmResult.success(null);
  }

  /// 读取模块日志行。原生侧回 `logs: [String]` 为主形态，兼容
  /// `{time, level, message}` Map 条目（拼成一行展示）。
  static Future<VpmResult<List<String>>> moduleLogs(String id) async {
    final r = await _call(VpmBridgeContract.moduleLogs, {'id': id});
    if (!r.ok) return _fail(r);
    final raw = r.value?['logs'];
    if (raw is! List) {
      return _fail(const VpmResult.failure(
        errorKind: VpmErrorKind.channelUnavailable,
        error: 'moduleLogs 返回缺少 logs 列表',
      ));
    }
    lastError.value = null;
    return VpmResult.success([
      for (final e in raw) _logLine(e),
    ]);
  }

  /// 置顶/取消置顶（原生持久化，列表置顶排前）。
  static Future<VpmResult<void>> setPinned(String id, {required bool pinned}) async {
    final r = await _call(VpmBridgeContract.setPinned, {'id': id, 'pinned': pinned});
    if (!r.ok) return _fail(r);
    lastError.value = null;
    await _refreshQuietly();
    return const VpmResult.success(null);
  }

  /// 清除模块数据与缓存（保留安装与已分配配置）。
  static Future<VpmResult<void>> clearData(String id) async {
    final r = await _call(VpmBridgeContract.clearData, {'id': id});
    if (!r.ok) return _fail(r);
    lastError.value = null;
    return const VpmResult.success(null);
  }

  /// 导入 JSON 配置文件为模块已分配配置。
  static Future<VpmResult<void>> importConfig(String id, String path) async {
    final r = await _call(VpmBridgeContract.importConfig, {'id': id, 'path': path});
    if (!r.ok) return _fail(r);
    lastError.value = null;
    await _refreshQuietly();
    return const VpmResult.success(null);
  }

  /// 分配/编辑配置文本（合法 JSON，原生校验后原子落盘）。
  static Future<VpmResult<void>> assignConfig(String id, String content) async {
    final r = await _call(VpmBridgeContract.assignConfig, {'id': id, 'content': content});
    if (!r.ok) return _fail(r);
    lastError.value = null;
    await _refreshQuietly();
    return const VpmResult.success(null);
  }

  /// 读取已分配配置文本（未分配返回空串）。
  static Future<VpmResult<String>> getConfig(String id) async {
    final r = await _call(VpmBridgeContract.getConfig, {'id': id});
    if (!r.ok) return _fail(r);
    lastError.value = null;
    return VpmResult.success(r.value?['content']?.toString() ?? '');
  }

  /// 敏感能力授权开关（grant 目前仅 configTakeover，默认关）。
  static Future<VpmResult<void>> setSensitiveGrant(
    String id, {
    required String grant,
    required bool granted,
  }) async {
    final r = await _call(VpmBridgeContract.setSensitiveGrant, {
      'id': id,
      'grant': grant,
      'granted': granted,
    });
    if (!r.ok) return _fail(r);
    lastError.value = null;
    await _refreshQuietly();
    return const VpmResult.success(null);
  }

  /// 添加桌面快捷方式（原生 ShortcutManager，桌面可能弹确认）。
  static Future<VpmResult<void>> createShortcut(String id) async {
    final r = await _call(VpmBridgeContract.createShortcut, {'id': id});
    if (!r.ok) return _fail(r);
    lastError.value = null;
    return const VpmResult.success(null);
  }

  /// 打开站源：已注册回说明文案，未注册失败 noSource。
  /// 站源业务映射已接入（第二期）：UI 侧据 [openSourceSites] 跳点播页。
  static Future<VpmResult<String>> openSource(String id) async {
    final r = await _call(VpmBridgeContract.openSource, {'id': id});
    if (!r.ok) return _fail(r);
    lastError.value = null;
    return VpmResult.success(r.value?['message']?.toString() ?? '站源已注册');
  }

  /// 查模块已注册站源全字段（openSource 通道回 sources 数组）。
  static Future<VpmResult<List<VpmSourceInfo>>> openSourceSites(
    String id,
  ) async {
    final r = await _call(VpmBridgeContract.openSource, {'id': id});
    if (!r.ok) return _fail(r);
    lastError.value = null;
    final raw = r.value?['sources'];
    return VpmResult.success([
      if (raw is List)
        for (final e in raw)
          if (e is Map && VpmSourceInfo.fromMap(id, e) != null)
            VpmSourceInfo.fromMap(id, e)!,
    ]);
  }

  /// 站源 Spider 调用（VpmSpiderClient 专用）：method/args 与 jar 桥
  /// 同构，返回业务 JSON 原文（data 可为 null）。超时 60s 仿 jar 桥，
  /// 防模块后端（本地 HTTP 服务等）冷启动/挂死拖住点播链。
  static Future<VpmResult<String?>> spiderCall({
    required String id,
    required String instanceId,
    required String method,
    required List<String> args,
  }) async {
    final r = await _call(
      VpmBridgeContract.spiderCall,
      {'id': id, 'instanceId': instanceId, 'method': method, 'args': args},
      timeout: const Duration(seconds: 60),
    );
    if (!r.ok) return _fail(r);
    return VpmResult.success(r.value?['data']?.toString());
  }

  /// 播放会话上报（CrawlerEngine.playback）：失败静默，不打扰播放。
  static Future<void> playbackReport({
    required String id,
    required String instanceId,
    required String itemId,
    required String reference,
    required String event,
    required int positionMs,
    required bool paused,
  }) async {
    await _call(VpmBridgeContract.playbackReport, {
      'id': id,
      'instanceId': instanceId,
      'itemId': itemId,
      'reference': reference,
      'event': event,
      'positionMs': positionMs,
      'paused': paused,
    });
  }

  // —— 内部 ——

  static VpmModuleInfo? _moduleOf(Map<String, dynamic>? map) {
    final nested = map?['module'];
    if (nested is Map) return VpmModuleInfo.fromMap(nested);
    return null;
  }

  static String _logLine(Object? e) {
    if (e is Map) {
      final parts = [
        if ((e['time']?.toString() ?? '').isNotEmpty) e['time'].toString(),
        if ((e['level']?.toString() ?? '').isNotEmpty)
          '[${e['level']}]',
        e['message']?.toString() ?? e.toString(),
      ];
      return parts.join(' ');
    }
    return e?.toString() ?? '';
  }

  /// 装/卸/启停后的静默刷新：失败不掩盖主操作成功，返回是否刷新成功。
  static Future<bool> _refreshQuietly() async {
    final r = await listModules();
    if (!r.ok) {
      debugPrint('[vpm] refresh after mutation failed: ${r.displayError}');
      // 主操作已成功，刷新失败的错误横幅会误导用户以为安装失败——清掉，
      // 下次手动刷新/进 tab 再暴露真实列表状态
      lastError.value = null;
    }
    return r.ok;
  }

  static VpmResult<T> _fail<T>(VpmResult<Object?> r) {
    final failure = VpmResult<T>.failure(
      errorKind: r.errorKind,
      error: r.error,
    );
    lastError.value = failure.displayError;
    return failure;
  }

  /// 通道调用归一：平台不支持 / 异常 / 返回非 Map / ok!=true 全部转
  /// 失败 [VpmResult]；成功返回顶层 Map（键归一为 String）。
  static Future<VpmResult<Map<String, dynamic>>> _call(
    String method, [
    Map<String, Object?> arguments = const {},
    Duration? timeout,
  ]) async {
    if (!isSupported) {
      return const VpmResult.failure(
        errorKind: VpmErrorKind.unsupportedPlatform,
        error: 'VPM 模块仅 Android 支持',
      );
    }
    final Object? raw;
    try {
      final invoker = debugInvokerOverride;
      final future = invoker != null
          ? invoker(method, arguments)
          : _channel.invokeMethod<Object?>(method, arguments);
      raw = timeout == null ? await future : await future.timeout(timeout);
    } catch (e) {
      debugPrint('[vpm] channel $method failed: $e');
      return VpmResult.failure(
        errorKind: VpmErrorKind.channelUnavailable,
        error: '$e',
      );
    }
    if (raw is! Map) {
      return VpmResult.failure(
        errorKind: VpmErrorKind.channelUnavailable,
        error: '$method 返回形态异常（期望 Map，实际 ${raw.runtimeType}）',
      );
    }
    final map = <String, dynamic>{
      for (final e in raw.entries) e.key.toString(): e.value,
    };
    if (map['ok'] != true) {
      return VpmResult.failure(
        errorKind: map['errorKind']?.toString() ?? VpmErrorKind.unknown,
        error: map['error']?.toString(),
      );
    }
    return VpmResult.success(map);
  }
}
