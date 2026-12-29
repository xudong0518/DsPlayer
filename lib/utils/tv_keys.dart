import 'dart:async' show Timer;

import 'package:flutter/foundation.dart' show VoidCallback;
import 'package:flutter/services.dart' show LogicalKeyboardKey;

/// TV 遥控键位映射（docs/ui/TV-FOCUS-NAV-DESIGN.md §七）。
///
/// 盒子碎片化实锤：OK 键不同 ROM 可能发 select / enter / gameButtonA
/// 任意一种，**三者一律同义处理**，不要只判一个。方向/菜单/返回同理
/// 收敛为集合判定。音量键系统接管，不处理。
abstract final class TvKeys {
  /// OK/确认：KEYCODE_DPAD_CENTER(23) / KEYCODE_ENTER(66) / 部分盒子
  /// gameButtonA（盒子差异，三者同义）
  static final Set<LogicalKeyboardKey> ok = {
    LogicalKeyboardKey.select,
    LogicalKeyboardKey.enter,
    LogicalKeyboardKey.gameButtonA,
  };

  /// 返回：KEYCODE_BACK(4)（Flutter 引擎转路由 pop，多数场景不经 KeyEvent；
  /// 键盘形态的 escape/goBack/browserBack 归这里）
  static final Set<LogicalKeyboardKey> back = {
    LogicalKeyboardKey.escape,
    LogicalKeyboardKey.goBack,
    LogicalKeyboardKey.browserBack,
  };

  /// 菜单：KEYCODE_MENU(82) → contextMenu / F10（部分遥控）
  static final Set<LogicalKeyboardKey> menu = {
    LogicalKeyboardKey.contextMenu,
    LogicalKeyboardKey.f10,
  };

  static final Set<LogicalKeyboardKey> up = {LogicalKeyboardKey.arrowUp};
  static final Set<LogicalKeyboardKey> down = {LogicalKeyboardKey.arrowDown};
  static final Set<LogicalKeyboardKey> left = {LogicalKeyboardKey.arrowLeft};
  static final Set<LogicalKeyboardKey> right = {LogicalKeyboardKey.arrowRight};

  /// 播放/暂停：KEYCODE_MEDIA_PLAY_PAUSE(85)
  static final Set<LogicalKeyboardKey> playPause = {
    LogicalKeyboardKey.mediaPlayPause,
  };

  /// 快进/快退：KEYCODE_MEDIA_FAST_FORWARD(90) / REWIND(89)
  static final Set<LogicalKeyboardKey> fastForward = {
    LogicalKeyboardKey.mediaFastForward,
  };
  static final Set<LogicalKeyboardKey> rewind = {
    LogicalKeyboardKey.mediaRewind,
  };

  /// 换台键：KEYCODE_CHANNEL_UP(166)/DOWN(167)（带数字键的电视遥控常见；
  /// 直播=上一/下一台，点播=上一/下一集）
  static final Set<LogicalKeyboardKey> channelUp = {
    LogicalKeyboardKey.channelUp,
  };
  static final Set<LogicalKeyboardKey> channelDown = {
    LogicalKeyboardKey.channelDown,
  };

  /// 媒体下一/上一曲：KEYCODE_MEDIA_NEXT(87)/PREVIOUS(88)，语义同换台键
  static final Set<LogicalKeyboardKey> mediaNext = {
    LogicalKeyboardKey.mediaTrackNext,
  };
  static final Set<LogicalKeyboardKey> mediaPrevious = {
    LogicalKeyboardKey.mediaTrackPrevious,
  };

  /// 数字键（主键盘 digit0-9 + 小键盘 numpad0-9）：直播数字选台用。
  /// 全仓此前无数字键占用（2026-12-29 核对），与其它功能无冲突
  static final Map<LogicalKeyboardKey, int> _digits = {
    LogicalKeyboardKey.digit0: 0,
    LogicalKeyboardKey.digit1: 1,
    LogicalKeyboardKey.digit2: 2,
    LogicalKeyboardKey.digit3: 3,
    LogicalKeyboardKey.digit4: 4,
    LogicalKeyboardKey.digit5: 5,
    LogicalKeyboardKey.digit6: 6,
    LogicalKeyboardKey.digit7: 7,
    LogicalKeyboardKey.digit8: 8,
    LogicalKeyboardKey.digit9: 9,
    LogicalKeyboardKey.numpad0: 0,
    LogicalKeyboardKey.numpad1: 1,
    LogicalKeyboardKey.numpad2: 2,
    LogicalKeyboardKey.numpad3: 3,
    LogicalKeyboardKey.numpad4: 4,
    LogicalKeyboardKey.numpad5: 5,
    LogicalKeyboardKey.numpad6: 6,
    LogicalKeyboardKey.numpad7: 7,
    LogicalKeyboardKey.numpad8: 8,
    LogicalKeyboardKey.numpad9: 9,
  };

  /// 数字键 → 0-9；非数字键返回 null
  static int? digitOf(LogicalKeyboardKey k) => _digits[k];

  static bool isOk(LogicalKeyboardKey k) => ok.contains(k);
  static bool isBack(LogicalKeyboardKey k) => back.contains(k);
  static bool isMenu(LogicalKeyboardKey k) => menu.contains(k);
  static bool isUp(LogicalKeyboardKey k) => up.contains(k);
  static bool isDown(LogicalKeyboardKey k) => down.contains(k);
  static bool isLeft(LogicalKeyboardKey k) => left.contains(k);
  static bool isRight(LogicalKeyboardKey k) => right.contains(k);
  static bool isPlayPause(LogicalKeyboardKey k) => playPause.contains(k);
  static bool isFastForward(LogicalKeyboardKey k) => fastForward.contains(k);
  static bool isRewind(LogicalKeyboardKey k) => rewind.contains(k);
  static bool isChannelUp(LogicalKeyboardKey k) => channelUp.contains(k);
  static bool isChannelDown(LogicalKeyboardKey k) => channelDown.contains(k);
  static bool isMediaNext(LogicalKeyboardKey k) => mediaNext.contains(k);
  static bool isMediaPrevious(LogicalKeyboardKey k) =>
      mediaPrevious.contains(k);
}

/// 遥控长按连续进退计时器（设计稿 §七 坑 2）：Flutter 的 KeyRepeatEvent
/// 在部分 ROM 上不发/延迟大——长按连续进退要**自己计时**：按下
/// [repeatAfter] 后进入连续模式并触发一次 [onRepeat]，之后每 [interval]
/// 步进一次，直到 [onKeyUp]/[cancel]。
class TvLongPressStepper {
  TvLongPressStepper({
    required this.onRepeat,
    this.repeatAfter = const Duration(milliseconds: 400),
    this.interval = const Duration(milliseconds: 200),
  });

  final VoidCallback onRepeat;
  final Duration repeatAfter;
  final Duration interval;

  Timer? _delay;
  Timer? _periodic;
  bool _repeating = false;

  /// 是否已进入连续模式（[onKeyUp] 返回值可据此让调用方跳过单击语义）
  bool get repeating => _repeating;

  void onKeyDown() {
    cancel();
    _delay = Timer(repeatAfter, () {
      _repeating = true;
      onRepeat();
      _periodic = Timer.periodic(interval, (_) => onRepeat());
    });
  }

  /// 返回 true = 曾进入连续模式（调用方可据此跳过松开时的单击语义）
  bool onKeyUp() {
    final wasRepeating = _repeating;
    cancel();
    return wasRepeating;
  }

  void cancel() {
    _delay?.cancel();
    _delay = null;
    _periodic?.cancel();
    _periodic = null;
    _repeating = false;
  }
}
