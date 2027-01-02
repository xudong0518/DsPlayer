import 'dart:io' show Platform;

import 'package:flutter/services.dart' show MethodChannel;

import 'package:ds_player/services/qjs_plugin/qjs_plugin_manager.dart'
    show LocalGatewayPort;
import 'package:ds_player/services/log/log_bus.dart';
import 'package:ds_player/services/log/log_level.dart';
import 'package:ds_player/utils/storage_pref.dart';

/// 后台播放前台服务桥：锁屏/切后台保活（听歌场景）。
/// 开关在播放器设置（默认关）；播放页打开时 [startIfEnabled]，关闭时 [stop]。
/// 网关在跑时通知文案升级为「网关运行中 + 地址」（带复制按钮，2026-10-13
/// 用户要求）——地址在 start 时快照传入（组装走 [LocalGatewayPort.lanUrl]
/// 单一事实源）；端口漂移不做动态刷新（onPortChanged 单播槽位已被 drpy3
/// 占用），detail 页每次进入幂等重建通知自然刷新，足够用。
abstract final class BackgroundPlay {
  static const _channel = MethodChannel('com.dsplayer/background');

  /// 音乐播放持有：音乐起播置位、停止/清队列释放。详情页关闭调 [stop]
  /// 时若音乐仍在播（接管态退详情听歌），不得摘前台服务——此前详情
  /// onClose 无条件 stop，退后台进程被国产 ROM 回收 = 后台播放中断。
  static bool _musicHold = false;

  static void holdForMusic() {
    _musicHold = true;
    startIfEnabled();
  }

  static void releaseMusicHold() {
    _musicHold = false;
    stop();
  }

  static Future<void> startIfEnabled() async {
    if (!Platform.isAndroid) return;
    if (!Pref.backgroundPlay) {
      LogBus.instance.log(LogLevel.warn, 'music',
          '后台保活未启动: 后台播放开关关（设置→播放器→后台播放）');
      return;
    }
    try {
      final ok = await _channel.invokeMethod<bool>(
        'start',
        {'gw': await LocalGatewayPort.lanUrl()},
      );
      LogBus.instance
          .log(LogLevel.info, 'music', '后台保活前台服务 start=$ok hold=$_musicHold');
    } catch (e) {
      LogBus.instance
          .log(LogLevel.warn, 'music', '后台保活前台服务启动失败: $e');
    }
  }

  static Future<void> stop() async {
    if (_musicHold) return; // 音乐仍在播：保活服务由音乐持有，详情页不摘
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<bool>('stop');
    } catch (_) {}
  }
}
