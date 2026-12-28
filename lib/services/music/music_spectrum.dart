import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show debugPrint, kIsWeb;
import 'package:flutter/services.dart' show MethodChannel;
import 'package:get/get.dart';

/// 音乐播放页真实频谱（对照版 v1.3.9/v1.3.10）：
/// Android 原生侧只抓**本 App 自己**播放会话的 FFT（不加 RECORD_AUDIO 权限，
/// 见 `SpectrumTap.kt`），按 [barCount] 根柱子回传 0..1 能量。
///
/// 降级纪律：桌面端 / 原生 attach 失败 / 低版本 Android 一律永远无数据，
/// UI 侧 `bars` 全 0 → 自然不画，播放链路零影响。
class MusicSpectrum {
  MusicSpectrum._();

  static final MusicSpectrum instance = MusicSpectrum._();

  /// 柱体数量（与原生 BAR_COUNT 对齐：原生按对数分桶给等长数组）
  static const int barCount = 24;

  static const MethodChannel _channel = MethodChannel('com.dsplayer/spectrum');

  /// 柱体能量（0..1）。UI 直接 Obx 订阅；更新必须换新 List 实例
  /// （Rx 用 == 判等，原地改不通知）
  final bars = Rx<List<double>>(List<double>.filled(barCount, 0));

  bool _bound = false;
  int _refs = 0;
  bool _active = false;

  bool get supported => !kIsWeb && Platform.isAndroid;

  /// 进入播放页：引用计数式启动（多入口共存不互相打断）
  void start() {
    if (!supported) return;
    _refs++;
    if (_refs > 1) return;
    _bind();
    _channel.invokeMethod<void>('start').catchError((Object e) {
      // 原生未注册（非 Android 构建/旧包）：静默降级
      debugPrint('[spectrum] start failed: $e');
    });
  }

  /// 离开播放页
  void stop() {
    if (!supported || _refs == 0) return;
    _refs--;
    if (_refs > 0) return;
    _active = false;
    _channel.invokeMethod<void>('stop').catchError((Object e) {
      debugPrint('[spectrum] stop failed: $e');
    });
  }

  /// 播放态开关（暂停/缓冲/解析中 = false）：false 时冻结最后一帧
  /// （对照版语义「暂停、缓冲时相应静止」）
  void setActive(bool on) {
    _active = on;
  }

  /// 切歌/离页：清空柱体（对照版语义「切歌、离页时清除」）
  void clear() {
    if (bars.value.any((v) => v > 0)) {
      bars.value = List<double>.filled(barCount, 0);
    }
  }

  void _bind() {
    if (_bound) return;
    _bound = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method != 'bars' || !_active) return null;
      final raw = call.arguments;
      if (raw is! List || raw.isEmpty) return null;
      bars.value = [
        for (final v in raw)
          if (v is num) v.toDouble().clamp(0.0, 1.0) else 0.0,
      ];
      return null;
    });
  }
}