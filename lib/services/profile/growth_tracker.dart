import 'dart:async';

import 'package:ds_player/services/music/music_controller.dart'
    show MusicController;
import 'package:ds_player/services/profile/growth_level.dart';
import 'package:ds_player/utils/json_utils.dart';
import 'package:ds_player/utils/storage_pref.dart';
import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter/widgets.dart'
    show AppLifecycleState, WidgetsBinding, WidgetsBindingObserver;
import 'package:get/get.dart';

export 'package:ds_player/services/profile/growth_level.dart' show GrowthScene;

/// 成长数据快照（面板渲染用，一次性取值，不做实时刷新订阅）
class GrowthSnapshot {
  const GrowthSnapshot({
    required this.foregroundSeconds,
    required this.backgroundSeconds,
    required this.todaySeconds,
    required this.sceneSeconds,
    required this.activeDays,
  });

  final int foregroundSeconds;
  final int backgroundSeconds;
  final int todaySeconds;
  final Map<GrowthScene, int> sceneSeconds;
  final int activeDays;

  int get totalSeconds => foregroundSeconds + backgroundSeconds;

  int get xp => xpOfSeconds(totalSeconds);

  int get todayXp => xpOfSeconds(todaySeconds);

  int sceneSecondsOf(GrowthScene scene) => sceneSeconds[scene] ?? 0;
}

/// 本机成长记录（2026-12-24，按参考版 1.3.10 口径重做）：
/// 每秒计一次「有效使用」，分前台/后台与七个场景；每满 1 分钟折算 1 XP。
/// **全部本机统计，不联网、不上传**；开关关闭后停止累计、保留既有数据。
///
/// 场景由页面显式上报（[pushScene]/[popScene]），页面没上报时归「工具操作」；
/// 后台只在音乐仍在播放时计入（听歌/听书是唯一的后台有效使用场景）。
class GrowthTracker with WidgetsBindingObserver {
  GrowthTracker._();

  static final GrowthTracker instance = GrowthTracker._();

  static const _tickInterval = Duration(seconds: 1);

  /// 落盘节流：每累计 30 秒写一次 setting 箱（避免每秒写 Hive）
  static const _flushEverySeconds = 30;

  Timer? _timer;
  bool _started = false;
  bool _foreground = true;

  int _fgSeconds = 0;
  int _bgSeconds = 0;
  int _todaySeconds = 0;
  String _today = '';
  final Map<GrowthScene, int> _sceneSeconds = {
    for (final s in GrowthScene.values) s: 0,
  };
  final Set<String> _activeDays = {};

  /// 场景栈：页面进入 push、离开 pop；空栈 = 工具操作
  final List<GrowthScene> _sceneStack = [];

  int _unsaved = 0;

  /// 数据变更信号（面板 / 徽标可监听后重取快照）
  final ValueNotifier<int> revision = ValueNotifier<int>(0);

  bool get enabled => Pref.growthTrackingEnabled;

  set enabled(bool v) {
    Pref.growthTrackingEnabled = v;
    revision.value++;
  }

  void start() {
    if (_started) return;
    _started = true;
    _load();
    WidgetsBinding.instance.addObserver(this);
    _timer = Timer.periodic(_tickInterval, (_) => _onTick());
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
    if (_started) {
      WidgetsBinding.instance.removeObserver(this);
      _started = false;
    }
    _flush(force: true);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (!_foreground) _flush(force: true);
  }

  // ── 场景上报 ────────────────────────────────────────────────

  void pushScene(GrowthScene scene) {
    _sceneStack.add(scene);
    revision.value++;
  }

  void popScene(GrowthScene scene) {
    final i = _sceneStack.lastIndexOf(scene);
    if (i >= 0) _sceneStack.removeAt(i);
    revision.value++;
  }

  GrowthScene get currentScene =>
      _sceneStack.isEmpty ? GrowthScene.tools : _sceneStack.last;

  // ── 计 tick ────────────────────────────────────────────────

  void _onTick() {
    if (!enabled) return;
    _rollDayIfNeeded();
    if (_foreground) {
      _fgSeconds++;
      _todaySeconds++;
      _sceneSeconds[currentScene] = (_sceneSeconds[currentScene] ?? 0) + 1;
    } else {
      // 后台只认「音乐仍在播」：锁屏听歌/听书才算有效使用，避免待机刷时长
      if (!_backgroundAudioPlaying) return;
      _bgSeconds++;
      _todaySeconds++;
      _sceneSeconds[GrowthScene.audio] =
          (_sceneSeconds[GrowthScene.audio] ?? 0) + 1;
    }
    if (_todaySeconds > 0) _activeDays.add(_today);
    _unsaved++;
    if (_unsaved >= _flushEverySeconds) _flush();
    revision.value++;
  }

  bool get _backgroundAudioPlaying {
    try {
      // 音乐控制器未注册（启动早期）时 find 抛错，按未播放处理
      return Get.find<MusicController>().isPlaying;
    } catch (_) {
      return false;
    }
  }

  String _dayKey([DateTime? at]) {
    final d = at ?? DateTime.now();
    return '${d.year}-${d.month.toString().padLeft(2, '0')}-'
        '${d.day.toString().padLeft(2, '0')}';
  }

  void _rollDayIfNeeded() {
    final today = _dayKey();
    if (_today.isEmpty) {
      _today = today;
      return;
    }
    if (today == _today) return;
    _today = today;
    _todaySeconds = 0;
  }

  // ── 读取 / 持久化 ───────────────────────────────────────────

  GrowthSnapshot snapshot() {
    _rollDayIfNeeded();
    return GrowthSnapshot(
      foregroundSeconds: _fgSeconds,
      backgroundSeconds: _bgSeconds,
      todaySeconds: _todaySeconds,
      sceneSeconds: Map<GrowthScene, int>.from(_sceneSeconds),
      activeDays: _activeDays.length,
    );
  }

  void clear() {
    _fgSeconds = 0;
    _bgSeconds = 0;
    _todaySeconds = 0;
    _today = _dayKey();
    _sceneSeconds.updateAll((_, _) => 0);
    _activeDays.clear();
    _unsaved = 0;
    _flush(force: true);
    revision.value++;
  }

  void _load() {
    final raw = Pref.growthStats;
    if (raw.isEmpty) {
      _today = _dayKey();
      return;
    }
    try {
      final v = JsonUtils.parseStrict(raw);
      if (v is! Map) {
        _today = _dayKey();
        return;
      }
      _fgSeconds = _intOf(v['fg']);
      _bgSeconds = _intOf(v['bg']);
      _today = (v['day'] as String?) ?? _dayKey();
      _todaySeconds = _intOf(v['today']);
      final scenes = v['scenes'];
      if (scenes is Map) {
        for (final entry in scenes.entries) {
          final scene = growthSceneOf(entry.key as String?);
          _sceneSeconds[scene] = _intOf(entry.value);
        }
      }
      final days = v['days'];
      if (days is List) {
        for (final d in days) {
          if (d is String && d.isNotEmpty) _activeDays.add(d);
        }
      }
      _rollDayIfNeeded();
    } catch (_) {
      // 快照损坏：从零起算，不影响其它设置
      _today = _dayKey();
    }
  }

  int _intOf(Object? v) => v is int ? v : (v is num ? v.toInt() : 0);

  void _flush({bool force = false}) {
    if (!force && _unsaved == 0) return;
    _unsaved = 0;
    try {
      Pref.growthStats = JsonUtils.encode({
        'fg': _fgSeconds,
        'bg': _bgSeconds,
        'day': _today,
        'today': _todaySeconds,
        'scenes': {
          for (final e in _sceneSeconds.entries) e.key.name: e.value,
        },
        'days': _activeDays.toList(),
      });
    } catch (_) {
      // 写盘失败忽略：下次 tick 再写，不打断使用
    }
  }
}