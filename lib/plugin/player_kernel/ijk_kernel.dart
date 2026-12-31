import 'dart:async' show StreamSubscription, Timer, unawaited;
import 'dart:ui' as ui show Image;

import 'package:ds_player/models/video/play/url.dart' show Volume;
import 'package:ds_player/plugin/player_kernel/kernel_id.dart';
import 'package:ds_player/plugin/player_kernel/player_kernel.dart';
import 'package:ds_player/services/media/shot_service.dart';
import 'package:ds_player/plugin/mpv_kernel/models/data_source.dart';
import 'package:ds_player/plugin/mpv_kernel/models/data_status.dart';
import 'package:ds_player/plugin/mpv_kernel/models/play_status.dart';
import 'package:ds_player/services/diag/play_diag.dart';
import 'package:ds_player/services/player/kernel_bridge.dart';
import 'package:ds_player/services/log/log_bus.dart';
import 'package:ds_player/services/log/log_level.dart';
import 'package:ds_player/services/player/fs_kernel.dart' show FsKernelManager;
import 'package:ds_player/utils/storage_pref.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:flutter/foundation.dart'
    show VoidCallback, debugPrint, kDebugMode;
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:get/get.dart';
import 'package:material_ui/material_ui.dart';

/// seek 读数守卫判定：seek 发出后到完成前，position tick 读数不可信
///（IJK demuxer 迁移/HTTP reopen 窗口 getCurrentPosition 会回落旧位甚至 0，
/// 覆盖 seekTo 乐观值 → 进度条先跳回再回目标，真机实锤；Exo 的
/// getCurrentPosition 在 seek pending 期间返回目标位置故天然免疫）。
/// 只接受接近目标（±2s）的读数；[guardAgeMs] 超 5s 兜底解封，
/// 防 seek 失败（流不支持 seek 回原位）时进度永久冻结。
bool seekTickAcceptable(int rawMs, int targetMs, int guardAgeMs) =>
    (rawMs - targetMs).abs() <= 2000 || guardAgeMs >= 5000;

/// seek 落点验证（2026-12-31 主人真机 v1.3.53：FS 自动下一集已好、
/// 快进仍无反应）。宿主 seek 链与 IJK 共用且 IJK 真机 seek 全通，
/// FS 桥 seekTo 在插件 APK 内（不在本仓）静默失效时宿主此前无从
/// 感知：channel 错误被吞、position 守卫 5s 后进度跳回原位。
/// 改为可验证：seek 后 2.5s 以原始 tick 判定落点（±2s，同守卫
/// 容差），未落点按 pause→seek→play 时序重试（上限 2 次，第二次
/// 先重绑 Surface——FS 尺寸握手历史与 seek 无反应同源），仍失败
/// 打 W 级日志留痕（导出日志可定性插件侧形态）。
bool bridgeSeekVerified(int rawMs, int targetMs) =>
    (rawMs - targetMs).abs() <= 2000;

/// seek 重试判定：已重试次数未达上限才重试（attempts 为已重试数）
bool bridgeSeekRetryDue(int attempts) => attempts < 2;

/// FS 桥倍速上限（2026-12-31 主人真机纠正 v1.3.55/56 口径：底栏
/// 倍速 2.0 可以、3.0 不行，长按 3.0 同理——FS 桥 setSpeed 不是
/// 空实现，而是上限 2x，>2 被拒绝/钳制且 channel 不报错）。
/// 宿主统一绕法：目标倍速 >2 时桥只下发 2x，每 200ms 以锚点（v1.3.59 由 500ms 加密，单跳约 600ms@3x 减跳跃感）
/// 期望位置校准步进 seek 补足等效 target 倍速（v1.3.58 起直
/// seek 不 pause、全量期望+实际增量校准，见 bridgeSpeedStepMs）；
/// 目标 <=2 直下发真倍速、不步进（画面顺滑）。
/// 菜单倍速与长按倍速共用同一台状态机（见 _applyFsTargetSpeed），
/// 长按目标按菜单基准算（自动双倍=基准×2，否则 longPressSpeed），
/// 松手恢复菜单基准；长按中菜单变速互斥——长按结束、新速为基准。
const double bridgeFsMaxSpeed = 2.0;

/// FS 倍速步进间隔（v1.3.59）：500→200ms，3x 单跳 1500→600ms，
/// 画面跳跃感减弱；锚点期望按真实流逝校准，间隔只影响粒度不
/// 影响等效倍速。seek 未返回时跳过本 tick 自适应防堆积（见
/// _fsStepSeekInFlight），跳过后下 tick 期望自动追赶。
const int bridgeFsStepIntervalMs = 200;

/// FS 桥实际下发倍速：目标钳到上限 2x
double bridgeFsAppliedSpeed(double targetSpeed) =>
    targetSpeed > bridgeFsMaxSpeed ? bridgeFsMaxSpeed : targetSpeed;

/// 倍速步进全量步长：每 interval 期望位置前进 target*interval
///（3x 每 200ms 期望 +600ms；v1.3.58 为 500ms/+1500ms，真机 effective 已达 2.89x 但跳跃感强）。v1.3.57 差值步长
/// (target-applied)*interval 真机实锤无效速：步进 seek 走
/// pause→seek→play 时序把 FS 播放打停，seek 间 position 不前进
///（from=上次 target），长按 4.75s 只进 5s、菜单 3.0 11.9s 只进
/// 12.5s，均 ≈1x。故改锚点校准（见 bridgeSpeedDesiredMs）：
/// 期望位置按目标倍速全量推进，实际 tick 已到期望就不跳（桥
/// 2x 正常前进时只补差值、不叠加过速），没到才直 seek 到期望
///（播放被打停时步进独力贡献全量倍速）。钳 [0,4000]ms 防极端
/// 倍速一跳过头（单跳钳 4000ms 仅作 seek 持续失败/跳过 tick 后的追赶上限，正常单跳 target*200ms）。
int bridgeSpeedStepMs({
  required double targetSpeed,
  required double appliedSpeed,
  required int intervalMs,
}) {
  if (targetSpeed <= appliedSpeed) return 0;
  return (targetSpeed * intervalMs).round().clamp(0, 4000);
}

/// 长按步长（兼容旧名）：全量步长，如 3x 每 200ms 期望 +600ms。
int bridgeLongPressStepMs(double speed, int intervalMs) => bridgeSpeedStepMs(
      targetSpeed: speed,
      appliedSpeed: bridgeFsAppliedSpeed(speed),
      intervalMs: intervalMs,
    );

/// 倍速锚点期望位置：锚点位置 + 目标倍速×锚点以来流逝时间。
/// 每 tick 以实际 position 增量校准：实际 >= 期望-容差说明桥
/// 播放已贡献足量、本 tick 不 seek；实际落后才 seek 到期望。
/// 两种极端都等效目标倍速——播放冻结（实际=上次目标）时每
/// 200ms seek +600ms=3x；播放 2x 前进（实际每 tick +400ms）
/// 时只 seek 补 +200ms，合计仍 3x 不过速。
int bridgeSpeedDesiredMs({
  required int anchorPosMs,
  required int anchorAtMs,
  required int nowMs,
  required double targetSpeed,
}) =>
    anchorPosMs + (targetSpeed * (nowMs - anchorAtMs)).round();

/// 本 tick 步进 seek 目标：实际已到期望（容差 200ms 内）返回
/// null 不跳；落后返回期望位置，单跳钳实际+4000ms 防 seek
/// 持续失败时期望跑远一跳过头（汇总日志 effective 可定性）。
int? bridgeSpeedStepTargetMs({
  required int desiredMs,
  required int actualMs,
}) {
  if (actualMs >= desiredMs - 200) return null;
  final capped = actualMs + 4000;
  return desiredMs < capped ? desiredMs : capped;
}

/// 桥接内核（IJK/FS）播完兜底判定（2026-12-31 主人真机 v1.3.52 实锤：
/// FS 桥播完不发 completed，position 151s 超 duration 137s 还在走、
/// 不连播）。原生 completed 不再是唯一入口，对齐 Exo 两段 tick 兜底：
/// ①精确到点 position>=duration（调用方再叠 1s 确认窗防 duration
/// 假值偏短误杀）；②片尾停住（position 停在 duration-2s 窗口内
/// 不再前进，2.5s 复查）。时长下限 2s 防实时流亚秒假 duration
/// 秒杀（同 Exo）；直播无播完语义恒不触发。
bool bridgeEndReached({
  required int positionMs,
  required int durationMs,
  required bool isLive,
}) =>
    !isLive && durationMs >= 2000 && positionMs >= durationMs;

/// 片尾停住窗口判定（②）：未到点但停在最后 2s 内、非缓冲、非人为
/// 暂停。调用方 2.5s 后复查 position 未前进才收口（慢倍速正常播放
/// 穿过窗口时 position 在前进，不误杀）。
bool bridgeEndStalled({
  required int positionMs,
  required int durationMs,
  required bool isLive,
  required bool heldByPause,
  required bool isBuffering,
}) =>
    !isLive &&
    !heldByPause &&
    !isBuffering &&
    durationMs >= 2000 &&
    positionMs < durationMs &&
    durationMs - positionMs <= 2000;

/// seek 目标到尾判定：快进/拖尾提交即按播完收口（FS 桥 seek 到 EOF
/// 不发 completed，停末帧感知为「快进无反应」，同根因）。
bool bridgeSeekToEnd({
  required int targetMs,
  required int durationMs,
  required bool isLive,
}) =>
    !isLive && durationMs >= 2000 && targetMs >= durationMs;

/// state 值域里的播完形态：completed 直接认；stopped 只在片尾附近
/// （最后 5s 内）认——中途 stopped 是停播/切源，不是播完，
/// 误认会无故跳下一集。
bool bridgeStateIsCompleted(
  String? state, {
  required int positionMs,
  required int durationMs,
  required bool isLive,
}) {
  if (isLive) return false;
  if (state == 'completed') return true;
  if (state == 'stopped') {
    return durationMs >= 2000 && positionMs >= durationMs - 5000;
  }
  return false;
}

/// IJK 内核（CarGuo 修正版 ijkplayer，桥接式插件——docs/player/BRIDGE-KERNEL-DESIGN.md）。
/// 播放器实例跑本体进程（DexClassLoader 加载插件桥类），FFmpeg 全协议自动
/// 嗅探（无 Exo 的容器推断↔对立格式重试链）；播完事件走原生 completion
/// 回调（非 video_player 的 tick 补丁）。能力位缺省全关（无超分/截图/网速），
/// 控制栏按能力位自动收敛。
class IjkKernel extends PlayerKernel with WidgetsBindingObserver {
  IjkKernel() {
    // 锁屏/退后台中断语义自管（didChangeAppLifecycleState）：构造仅在
    // getInstance 的 _instance ??= 处发生一次，注册/注销与 dispose 对称
    WidgetsBinding.instance.addObserver(this);
  }

  static IjkKernel? _instance;
  int _playerCount = 0;

  /// 当前承载的桥接内核身份（2026-12：IJK / FS 共用同一桥内核实现，
  /// 由 KernelFactory 在创建时赋值）——kernelIdOf 与控制栏标签据此区分，
  /// 避免 FS 会话被显示成 IJK
  KernelId pluginKernelId = KernelId.ijk;

  static IjkKernel getInstance() {
    _instance ??= IjkKernel();
    _instance!._playerCount += 1;
    PlayerKernel.currentKernel = _instance;
    return _instance!;
  }

  static void updatePlayCount() {
    final inst = _instance;
    if (inst == null) return;
    if (inst._playerCount <= 1) {
      inst.dispose();
    } else {
      inst._playerCount -= 1;
    }
  }

  @override
  void releasePlayCount() => updatePlayCount();

  StreamSubscription<KernelBridgeEvent>? _eventSub;

  /// 画面纹理（桥 createTexture 产物，内核会话间复用；dispose 释放）
  int? textureId;

  /// 初始 seek 目标（setDataSource 传入，prepared 后执行——IJK prepared 前
  /// seek 不保证生效）
  Duration? _pendingSeek;

  /// 本源已通知宿主演完（连播幂等依据，同 Exo 的 _completedNotified 语义：
  /// 不用 playerStatus 做判据——它会被外部写坏）
  bool _completedNotified = false;

  /// 人为暂停态（pause() 置位、play() 清除，同 Exo _heldByPause）：
  /// 片尾停住兜底只认自然停住，人为暂停在片尾不切集
  bool _heldByPause = false;

  /// 精确到点 1s 确认窗 / 片尾停住 2.5s 复查定时器（恒单实例）
  Timer? _preciseConfirmTimer;
  Timer? _stallConfirmTimer;

  /// 最近一次 position tick 现场（确认窗/复查时以最新读数判定，
  /// duration 假值被后续 tick 修正时不误杀）
  int _lastTickPositionMs = 0;
  int _lastTickDurationMs = 0;

  /// seek 到尾已收口标记：步进快进提交是 seekTo().whenComplete(play)，
  /// 紧随的 play() 若照常重置 _completedNotified+原生 play，旧源 EOF
  /// tick 会二次收口（防重复切集）；play() 见此标记且仍在片尾则跳过。
  /// setDataSource/非到尾 seek/重播时清除
  bool _seekEndCompleted = false;

  /// 未知桥事件日志去重（每集每形态一行，插件事件形态变化可定性）
  final Set<String> _loggedUnknownEvents = {};

  /// seek 读数守卫目标（毫秒，null=无 seek 进行中；判定见
  /// [seekTickAcceptable]）。解封只靠读数接近目标或超时——不挂 seekComplete
  ///（它与内核内部位置更新存在一拍竞态，解封后首 tick 仍可能读到旧值）
  int? _seekGuardMs;
  int _seekGuardAt = 0;

  void _guardSeekTo(int ms) {
    _seekGuardMs = ms;
    _seekGuardAt = DateTime.now().millisecondsSinceEpoch;
  }

  /// seek 落点验证状态（见 bridgeSeekVerified）：目标/已重试次数/
  /// seek 前是否在播（重试时序据此决定是否补 play）/最近原始 tick
  /// （守卫丢弃的 tick 也记录——验证判定的事实源）
  Timer? _seekVerifyTimer;
  int _seekAttempts = 0;
  bool _seekWasPlaying = false;
  int _lastRawTickMs = 0;
  int _lastRawTickAt = 0;

  /// FS 倍速锚点校准步进状态（菜单倍速与长按共用，见
  /// bridgeFsAppliedSpeed）：定时器 + 上次步进目标（position 只有
  /// 秒粒度，tick 滞后时以目标为基准续跳不原地打转）+ 长按基准
  /// 快照（非空=长按中或刚到尾收口待宿主取基准，basePlaybackSpeed
  /// 据此不把临时倍速带进下一集）+ 步进 seek 自身标记（手动 seek
  /// 时清步进目标，防跳回旧目标）。
  Timer? _fsSpeedTimer;
  int _fsSpeedTargetMs = 0;
  bool _fsSpeedStepping = false;

  /// 倍速锚点校准状态（v1.3.58）：锚点位置/时刻 + 步进计数与
  /// 起点（停表汇总日志算等效速率，步进 seek 本身不逐条打日志
  /// 防刷屏）+ 步进 seek 待 seekComplete 标记（抑制其日志）。
  int _fsSpeedAnchorPosMs = 0;
  int _fsSpeedAnchorAtMs = 0;
  int _fsSpeedSteps = 0;
  int _fsSpeedStartPosMs = 0;
  int _fsSpeedStartAtMs = 0;
  bool _fsStepSeekPending = false;
  bool _fsStepSeekInFlight = false;
  int _fsStepSeekFails = 0;
  int _fsStepSkips = 0;
  bool _fsLongPressActive = false;
  double? _fsLongPressBaseSpeed;

  bool get _isFs => pluginKernelId == KernelId.fsplayer;

  @override
  double get basePlaybackSpeed =>
      _fsLongPressBaseSpeed ?? super.basePlaybackSpeed;

  void _stopFsSpeedTimer() {
    final wasActive = _fsSpeedTimer != null;
    _fsSpeedTimer?.cancel();
    _fsSpeedTimer = null;
    _fsSpeedTargetMs = 0;
    _fsStepSeekPending = false;
    _fsStepSeekInFlight = false;
    if (wasActive && _fsSpeedSteps > 0) {
      // 步进汇总（开始行在 _armFsSpeedTimer）：等效速率=
      // 实际位置增量/流逝时间，日志可直接核倍速是否真生效
      final now = DateTime.now().millisecondsSinceEpoch;
      final elapsed = now - _fsSpeedStartAtMs;
      final advanced = _lastRawTickMs - _fsSpeedStartPosMs;
      final eff = elapsed > 0
          ? (advanced / elapsed).toStringAsFixed(2)
          : '-';
      LogBus.instance.log(LogLevel.info, _kernelTag,
          '倍速步进汇总 target=${_playbackSpeed.value}x '
          'steps=$_fsSpeedSteps fails=$_fsStepSeekFails '
          'skips=$_fsStepSkips pos=$_fsSpeedStartPosMs->'
          '${_lastRawTickMs}ms elapsed=${elapsed}ms effective=${eff}x');
    }
    _fsSpeedSteps = 0;
    _fsStepSeekFails = 0;
    _fsStepSkips = 0;
  }

  /// 步进专用直 seek：不 pause（pause→seek→play 时序把 FS 播放
  /// 打停是 v1.3.57 无效速根因）、不挂落点验证（验证重试走
  /// pause 时序同病）、不逐条打日志（汇总见 _stopFsSpeedTimer）。
  /// 到尾走 seekTo 收口连播。channel 失败计数进汇总 fails=。
  void _stepSeek(int targetMs) {
    if (durationInMilliseconds > 0 &&
        targetMs >= durationInMilliseconds) {
      _stopFsSpeedTimer();
      unawaited(seekTo(Duration(milliseconds: durationInMilliseconds),
          isSeek: false));
      return;
    }
    _clearSeekVerify();
    _seekGuardMs = null;
    _fsSpeedTargetMs = targetMs;
    _fsSpeedSteps += 1;
    _fsStepSeekPending = true;
    _fsStepSeekInFlight = true;
    position.value = targetMs ~/ 1000;
    unawaited(KernelBridgeManager.seekTo(targetMs).then((ok) {
      _fsStepSeekInFlight = false;
      // 200ms 加密后失败不逐条刷 W，计数进停表汇总 fails=
      if (!ok) _fsStepSeekFails += 1;
    }));
  }

  /// 按当前目标倍速（_playbackSpeed 显示值）启停锚点校准步进：
  /// 目标 >2 且播放中非直播才步进；暂停时停表、play() 再启。
  /// 每 200ms 算期望位置（锚点+目标倍速×流逝），实际 tick 已到
  /// 不跳、落后直 seek 到期望——播放冻结与 2x 前进都等效目标。
  void _armFsSpeedTimer() {
    _stopFsSpeedTimer();
    if (!_isFs || isLive) return;
    final target = _playbackSpeed.value;
    final applied = bridgeFsAppliedSpeed(target);
    if (bridgeSpeedStepMs(
            targetSpeed: target, appliedSpeed: applied,
            intervalMs: bridgeFsStepIntervalMs) <=
        0) {
      return;
    }
    if (playerStatus.value != PlayerStatus.playing || _heldByPause) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    _fsSpeedAnchorPosMs =
        _lastRawTickMs > 0 ? _lastRawTickMs : positionInMilliseconds;
    _fsSpeedAnchorAtMs = now;
    _fsSpeedStartPosMs = _fsSpeedAnchorPosMs;
    _fsSpeedStartAtMs = now;
    _fsSpeedTargetMs = _fsSpeedAnchorPosMs;
    LogBus.instance.log(LogLevel.info, _kernelTag,
        '倍速步进开始 target=${target}x applied=${applied}x '
        'pos=${_fsSpeedAnchorPosMs}ms');
    _fsSpeedTimer = Timer.periodic(
        const Duration(milliseconds: bridgeFsStepIntervalMs), (_) {
      if (playerStatus.value != PlayerStatus.playing || _heldByPause) {
        _stopFsSpeedTimer();
        return;
      }
      if (isBuffering.value) {
        // 缓冲中不跳且锚点时钟暂停，恢复后不追赶式大跳
        _fsSpeedAnchorAtMs += bridgeFsStepIntervalMs;
        _fsSpeedStartAtMs += bridgeFsStepIntervalMs;
        return;
      }
      if (_fsStepSeekInFlight) {
        // 上一跳 channel 未返回：跳过本 tick 防 seek 堆积打爆 FS，
        // 锚点期望继续按真实流逝推进，下 tick 一跳追赶（钳 4000）
        _fsStepSkips += 1;
        return;
      }
      final desired = bridgeSpeedDesiredMs(
        anchorPosMs: _fsSpeedAnchorPosMs,
        anchorAtMs: _fsSpeedAnchorAtMs,
        nowMs: DateTime.now().millisecondsSinceEpoch,
        targetSpeed: target,
      );
      final next = bridgeSpeedStepTargetMs(
          desiredMs: desired, actualMs: _lastRawTickMs);
      if (next != null) _stepSeek(next);
    });
  }

  /// FS 目标倍速下发收口：显示值先行（OSD/菜单恒显目标倍速），
  /// 桥下发钳 2x，锚点校准步进随启停。
  Future<void> _applyFsTargetSpeed(double target) async {
    _playbackSpeed.value = target;
    final applied = bridgeFsAppliedSpeed(target);
    final ok = await KernelBridgeManager.setSpeed(applied);
    LogBus.instance.log(LogLevel.info, _kernelTag,
        '倍速 target=${target}x applied=${applied}x ok=$ok live=$isLive');
    _armFsSpeedTimer();
  }

  /// 结束 FS 长按并恢复菜单基准（松手/暂停/cancel 共用）；
  /// 基准 >2 时恢复后锚点校准步进自动续上。
  Future<void> _endFsLongPress({bool log = false}) async {
    if (!_fsLongPressActive) return;
    final restore = _fsLongPressBaseSpeed ?? Pref.playSpeedDefault;
    _fsLongPressActive = false;
    _fsLongPressBaseSpeed = null;
    longPressStatus.value = false;
    if (log) {
      LogBus.instance.log(LogLevel.info, _kernelTag,
          '长按快进结束 restore=${restore}x pos=${positionInMilliseconds}ms');
    }
    await _applyFsTargetSpeed(restore);
  }

  void _clearSeekVerify() {
    _seekVerifyTimer?.cancel();
    _seekVerifyTimer = null;
    _seekAttempts = 0;
  }

  String get _kernelTag =>
      pluginKernelId == KernelId.fsplayer ? 'fs' : 'ijk';

  /// 锁屏时被本 observer 暂停的标记：回前台只恢复自己暂停的
  bool _pausedByLifecycle = false;

  final Rx<DataStatus> _dataStatus = Rx(.none);

  @override
  Rx<DataStatus> get dataStatus => _dataStatus;

  @override
  final playerStatus = MpvPlayerStatus(.playing);

  @override
  final RxInt position = RxInt(0);

  @override
  final RxInt buffered = RxInt(0);

  @override
  final RxInt duration = RxInt(0);

  @override
  int durationInMilliseconds = 0;

  @override
  final RxBool isBuffering = true.obs;

  /// 纯音频流（无视频轨）：播放 2 秒后仍无视频尺寸即判定（保护窗同 Exo）
  @override
  final RxBool isAudioTrack = false.obs;

  @override
  final RxBool onlyPlayAudio = false.obs;

  @override
  DataSource get dataSource => _dataSource;
  late DataSource _dataSource;

  int? width;
  int? height;

  final RxDouble _playbackSpeed = Pref.playSpeedDefault.obs;

  @override
  double get playbackSpeed => _playbackSpeed.value;

  @override
  bool get isCompleted =>
      playerStatus.value == PlayerStatus.completed ||
      (durationInMilliseconds > 0 &&
          position.value * 1000 >= durationInMilliseconds);

  @override
  int get positionInMilliseconds => position.value * 1000;

  @override
  KernelCapabilities get capabilities =>
      // videoFit（画面比例）视图层经共享 scaled_video_box 消费；
      // 原始档无分辨率通道回退自动（helper 内注释）。
      // playerVolume：与 MPV/Exo 同口径——移动端音量统一系统媒体音量
      //（基类 setVolume，kernelSetVolume 为 no-op），三点面板条目三内核一致
      // screenshot：MediaMetadataRetriever 抽帧（shot_service）
      const KernelCapabilities(
          videoFit: true, playerVolume: true, screenshot: true);

  /// 最近一次播放的 headers（截图抽帧防盗链用）
  Map<String, String> _lastHttpHeaders = const {};

  @override
  Future<ui.Image?> captureVideoFrame() => ShotService.captureAt(
      dataSource.videoSource, positionInMilliseconds, _lastHttpHeaders);

  /// 画面比例（Rx）：videoSize 事件驱动更新，视图层 Obx 必须订阅它——
  /// 裸 Texture 无内建比例监听（video_player/media_kit 的渲染 widget 自带），
  /// 不订阅则详情页预览停在 videoSize 到达前的 16:9 兜底，竖屏源被拉伸
  ///（真机实锤：全屏路由重建视图后正常、详情页预览持续拉伸）
  final Rxn<double> videoAspectRx = Rxn<double>();

  @override
  double? get videoAspect => videoAspectRx.value;

  // ---- 事件入口（KernelBridgeManager.events 分发）----

  void _ensureEventSub() {
    _eventSub ??= KernelBridgeManager.events.listen(_onBridgeEvent);
  }

  void _onBridgeEvent(KernelBridgeEvent e) {
    if (_instance == null) return;
    switch (e.type) {
      case 'prepared':
        updateDurationMs(e.durationMs);
        dataStatus.value = DataStatus.loaded;
        isBuffering.value = false;
        final seek = _pendingSeek;
        _pendingSeek = null;
        if (seek != null && seek > Duration.zero) {
          _guardSeekTo(seek.inMilliseconds);
          unawaited(KernelBridgeManager.seekTo(seek.inMilliseconds));
          position.value = seek.inSeconds;
        }
        if (kDebugMode) {
          debugPrint('[DSDEBUG] ijk prepared dur=${e.durationMs}ms');
        }
      case 'position':
        // 原始 tick 先记录（守卫丢弃的也算）：seek 落点验证的事实源
        _lastRawTickMs = e.positionMs;
        _lastRawTickAt = DateTime.now().millisecondsSinceEpoch;
        // seek 进行中的 tick 读数不可信（见 _seekGuardMs），保持 seekTo
        // 的乐观值不覆盖；listeners（弹幕逐秒/进度记忆/跳片尾）一并跳过
        // ——旧值/0 不该驱动它们
        final guardMs = _seekGuardMs;
        if (guardMs != null) {
          final age = DateTime.now().millisecondsSinceEpoch - _seekGuardAt;
          if (seekTickAcceptable(e.positionMs, guardMs, age)) {
            if (bridgeSeekVerified(e.positionMs, guardMs) &&
                _seekVerifyTimer != null) {
              LogBus.instance.log(LogLevel.info, _kernelTag,
                  'seek 落点确认 target=${guardMs}ms tick=${e.positionMs}ms '
                  '重试=$_seekAttempts');
            }
            _seekGuardMs = null;
            _clearSeekVerify();
          } else {
            break;
          }
        }
        position.value = e.positionMs ~/ 1000;
        // 位置事件必须广播：宿主 positionListeners 驱动弹幕逐秒 emit /
        // 每 5s 进度记忆 / 跳片尾到点续播（契约同 Exo/MPV）
        final d = Duration(milliseconds: e.positionMs);
        for (final element in positionListeners) {
          element(d);
        }
        if (e.durationMs > 0) updateDurationMs(e.durationMs);
        // 屏幕常亮跟随播放态（position tick 是 IJK 的状态事实源）
        final playing = playerStatus.value == PlayerStatus.playing &&
            !_completedNotified;
        WakelockPlus.toggle(enable: playing);
        _checkBridgeEnd(e.positionMs);
      case 'state':
        switch (e.state) {
          case 'started':
            playerStatus.value = PlayerStatus.playing;
          case 'paused':
            playerStatus.value = PlayerStatus.paused;
          case 'bufferingStart':
            isBuffering.value = true;
          case 'bufferingEnd':
            isBuffering.value = false;
          case 'stopped':
          case 'completed':
            // FS 桥可能以 state 形态报播完（旧代码静默吞掉=连播断链
            // 候选根因）；stopped 只认片尾附近（见 bridgeStateIsCompleted）
            final posMs =
                e.positionMs > 0 ? e.positionMs : _lastTickPositionMs;
            if (bridgeStateIsCompleted(e.state,
                positionMs: posMs,
                durationMs: durationInMilliseconds,
                isLive: isLive)) {
              _fireCompleted(
                  posMs ~/ 1000, durationInMilliseconds ~/ 1000);
            } else {
              _logUnknownEvent('state=${e.state} pos=${posMs}ms '
                  'dur=${durationInMilliseconds}ms live=$isLive');
            }
          default:
            _logUnknownEvent('state=${e.state}');
        }
      case 'buffering':
        buffered.value =
            (e.percent.clamp(0, 100) / 100 * duration.value).round();
      case 'completed':
        // 原生 completion（IJK FFmpeg eof）；FS 桥可能不发，兜底见
        // _checkBridgeEnd。双到只触发一次（_fireCompleted 幂等）
        _fireCompleted(
            e.positionMs ~/ 1000, e.durationMs ~/ 1000);
      case 'error':
        _stopFsSpeedTimer();
        LogBus.instance.log(LogLevel.error, 'ijk', 'IJK 播放错误: ${e.message}');
        PlayDiag.event('init.error', 'ijk ${e.message}');
        _dataStatus.value = DataStatus.error;
        isBuffering.value = false;
        PlayDiag.sessionEnd('error');
      case 'videoSize':
        width = e.width;
        height = e.height;
        isAudioTrack.value = false;
        // 比例 Rx 化（视图 Obx 订阅消费，见 videoAspectRx 注释）
        videoAspectRx.value =
            (e.width > 0 && e.height > 0) ? e.width / e.height : null;
        notifyFirstFrame(); // 有尺寸即渲染管线已通（幂等，首帧信号）
        final vertical = e.height > e.width;
        isVertical.value = vertical;
        if (isFullScreen.value) {
          changeOrientation(isVertical: vertical);
        }
        resolutionLabel.value = resolutionTextOf(e.width, e.height);
      case 'firstFrame':
        notifyFirstFrame();
      case 'seekComplete':
        // 只留痕不解守卫（与位置更新一拍竞态，见 _seekGuardMs 注释）；
        // FS 若发此事件而 tick 不到点，日志可区分「桥报完成但没跳」
        // 与「桥根本没响应」。步进 seek 的 seekComplete 不打（每
        // 200ms 一条刷屏，步进只打开始/汇总）
        if (_fsStepSeekPending) {
          _fsStepSeekPending = false;
        } else {
          LogBus.instance.log(LogLevel.info, _kernelTag,
              'seekComplete 事件 tick=${_lastRawTickMs}ms '
              'target=${_seekGuardMs}ms');
        }
        isSeeking.value = false;
        onSeekEnd();
      default:
        _logUnknownEvent('type=${e.type}');
    }
  }

  void _logUnknownEvent(String what) {
    if (!_loggedUnknownEvents.add(what)) return;
    LogBus.instance
        .log(LogLevel.warn, 'ijk', '桥接内核未知事件（未处理）: $what');
  }

  void _clearEndTimers() {
    _preciseConfirmTimer?.cancel();
    _preciseConfirmTimer = null;
    _stallConfirmTimer?.cancel();
    _stallConfirmTimer = null;
  }

  /// 播完兜底（position tick 驱动，对齐 Exo 两段判定）：
  /// ①精确到点：position>=duration 后开 1s 确认窗，窗内最新读数
  /// 仍到点才收口（duration 假值偏短被后续 tick 修正时不误杀；
  /// tick 停发也靠定时器收口）。②片尾停住：停在最后 2s 窗口内
  /// 2.5s 且 position 未前进才收口。seek 守卫丢弃的 tick 不进此
  /// 函数（守卫在 position 分支前段 break），seek 中不误判。
  void _checkBridgeEnd(int positionMs) {
    _lastTickPositionMs = positionMs;
    _lastTickDurationMs = durationInMilliseconds;
    if (_completedNotified) return;
    if (bridgeEndReached(
        positionMs: positionMs,
        durationMs: durationInMilliseconds,
        isLive: isLive)) {
      _stallConfirmTimer?.cancel();
      _stallConfirmTimer = null;
      _preciseConfirmTimer ??= Timer(const Duration(seconds: 1), () {
        _preciseConfirmTimer = null;
        if (bridgeEndReached(
            positionMs: _lastTickPositionMs,
            durationMs: _lastTickDurationMs,
            isLive: isLive)) {
          _fireCompleted(_lastTickPositionMs ~/ 1000,
              _lastTickDurationMs ~/ 1000);
        }
      });
      return;
    }
    _preciseConfirmTimer?.cancel();
    _preciseConfirmTimer = null;
    if (bridgeEndStalled(
        positionMs: positionMs,
        durationMs: durationInMilliseconds,
        isLive: isLive,
        heldByPause: _heldByPause,
        isBuffering: isBuffering.value)) {
      if (_stallConfirmTimer == null) {
        final startPosMs = positionMs;
        _stallConfirmTimer =
            Timer(const Duration(milliseconds: 2500), () {
          _stallConfirmTimer = null;
          // 复查：仍在窗口内且 position 未前进（慢倍速穿越不误杀）
          if (_lastTickPositionMs <= startPosMs + 250 &&
              bridgeEndStalled(
                  positionMs: _lastTickPositionMs,
                  durationMs: _lastTickDurationMs,
                  isLive: isLive,
                  heldByPause: _heldByPause,
                  isBuffering: isBuffering.value)) {
            _fireCompleted(_lastTickPositionMs ~/ 1000,
                _lastTickDurationMs ~/ 1000);
          }
        });
      }
    } else {
      _stallConfirmTimer?.cancel();
      _stallConfirmTimer = null;
    }
  }

  /// 播完收口（幂等依据 = [_completedNotified]，同 Exo 断链实锤语义）
  void _fireCompleted(int posSec, int durSec) {
    _stopFsSpeedTimer();
    if (_fsLongPressActive) {
      // 到尾收口：长按结束但保留基准快照，宿主取 basePlaybackSpeed
      // 带进下一集的是菜单基准而非临时倍速；setDataSource 清快照
      _fsLongPressActive = false;
      longPressStatus.value = false;
    }
    _clearEndTimers();
    _clearSeekVerify();
    _seekGuardMs = null;
    if (_completedNotified) {
      debugPrint('[DSDEBUG] ijk 播完收口幂等跳过(pos=$posSec/dur=$durSec)');
      return;
    }
    _completedNotified = true;
    debugPrint('[DSDEBUG] ijk 播完收口(pos=$posSec/dur=$durSec)');
    playerStatus.value = .completed;
    WakelockPlus.toggle(enable: false);
    PlayDiag.sessionEnd('ended');
    for (final element in statusListeners) {
      element(.completed);
    }
  }

  void updateDurationMs(int ms) {
    duration.value = ms ~/ 1000;
    durationInMilliseconds = ms;
  }

  @override
  Future<void> setDataSource(
    DataSource dataSource, {
    bool isLive = false,
    bool autoplay = true,
    Duration? seekTo,
    double speed = 1.0,
    int? width,
    int? height,
    Duration? duration,
    bool? isVertical,
    VoidCallback? onInit,
    Volume? volume,
    bool autoFullScreenFlag = false,
    Map<String, String> httpHeaders = const {},
  }) async {
    // 截图帧服务消费（captureVideoFrame override → MediaMetadataRetriever）
    _lastHttpHeaders = httpHeaders;
    // 新会话不继承长按加压态（换集/切内核时手势事件已断）
    resetLongPressBoostState();
    _stopFsSpeedTimer();
    _fsLongPressActive = false;
    _fsLongPressBaseSpeed = null;
    this.isLive = isLive;
    this.width = width;
    this.height = height;
    _dataSource = dataSource;
    // 必须重置：上一轮播完的状态卡 completed 会挡住后续流转（Exo 实锤同款）
    playerStatus.value = PlayerStatus.paused;
    this.isVertical.value = isVertical ?? false;
    // 注意：videoAspectRx 此处**不能重置**——切集瞬间 Texture 上还是上一集
    // 的最后一帧，比例打回 16:9 兜底会让竖屏旧帧拉伸（真机实锤：切集首帧
    // 拉伸、起播后正常）。保留旧比例显示旧帧，新源 videoSize 到达后自然
    // 切换；仅首次播放（无旧值）走 16:9 兜底且 videoSize 在 prepare 阶段
    // 早已到达，窗口极小
    dataStatus.value = DataStatus.loading;
    isBuffering.value = true;
    isAudioTrack.value = false;
    _pausedByLifecycle = false;
    _completedNotified = false;
    _heldByPause = false;
    _seekEndCompleted = false;
    _clearEndTimers();
    _clearSeekVerify();
    _seekGuardMs = null;
    _lastTickPositionMs = 0;
    _lastTickDurationMs = 0;
    _loggedUnknownEvents.clear();
    _pendingSeek = seekTo;
    danmakuController?.clear();
    // 播放诊断会话：一次 setDataSource 一会话
    firstFrameAt = null;
    PlayDiag.sessionStart(
      dataSource.videoSource,
      kernel: pluginKernelId.name,
      isLive: isLive,
      headers: httpHeaders,
    );

    if (_playerCount == 0) {
      PlayDiag.event('race.abort', 'setDataSource 入口：宿主已销毁(count=0)');
      return;
    }

    // 加载桥（幂等）——**按当前内核身份**加载：FS 会话此前硬编码调
    // `ensureBridgeLoaded()`（目标恒为 IJK），起播瞬间把原生桥从 FS 换成
    // IJK（旧 FS 桥被 release）——FS 内核名存实亡：IJK 未装则直接报错回退，
    // 装了则播放/seek 全落到 IJK 桥上，"FS 快进无反应"即此（2026-12 实锤）。
    final loadErr = pluginKernelId == KernelId.fsplayer
        ? await FsKernelManager.ensureLoaded()
        : await KernelBridgeManager.ensureBridgeLoaded();
    if (loadErr != null) {
      LogBus.instance.log(LogLevel.error, 'ijk', '桥加载失败: $loadErr');
      dataStatus.value = DataStatus.error;
      PlayDiag.sessionEnd('error');
      return;
    }
    _ensureEventSub();

    // 画面纹理：首次创建，之后复用（换集不重建——textureId 恒定，
    // vcEpoch 只在 texture 就绪/释放时推进）
    if (textureId == null) {
      textureId = await KernelBridgeManager.createTexture();
      if (textureId == null) {
        dataStatus.value = DataStatus.error;
        PlayDiag.sessionEnd('error');
        return;
      }
      vcEpoch.value++; // 视图层（含全屏页）换绑 Texture
    }
    await KernelBridgeManager.attachSurface();

    try {
      await KernelBridgeManager.setDataSource(
        url: dataSource.videoSource,
        headers: httpHeaders,
        options: {
          'hwDecode': true,
          'isLive': isLive,
          // ffmpeg 编译协议白名单默认不含 rtmp 系（ijkplayer 安全机制，
          // 真机实锤 `Protocol 'rtmp' not on whitelist`→ Invalid argument
          // 黑屏）——电视常用协议全量放行，默认项照抄内核白名单
          'protocol_whitelist': 'async,cache,crypto,file,http,https,'
              'ijkhttphook,ijkinject,ijklivehook,ijklongurl,ijksegment,'
              'ijktcphook,pipe,rtp,rtmp,rtmps,rtsp,srt,tcp,tls,udp,'
              'ijkurlhook,data',
        },
      );
    } catch (e) {
      LogBus.instance.log(LogLevel.error, 'ijk', 'IJK 起播失败: $e');
      dataStatus.value = DataStatus.error;
      PlayDiag.sessionEnd('error');
      return;
    }

    // 竖屏初始判定（videoSize 事件会持续校正）。2026-10-17 根修：旧式
    // `(height ?? 1) <= (width ?? 0)` 与语义相反（对照下方 videoSize 事件
    // 校正点 `e.height > e.width`）——一旦调用方传宽高，横屏会被误判竖屏；
    // 当前调用方不传（缺省 0>0=false，待事件校正）行为不变。
    this.isVertical.value = isVertical ?? (height ?? 0) > (width ?? 0);
    if (autoplay) {
      await play();
    } else {
      playerStatus.value = PlayerStatus.paused;
    }
    // 应用倍速：走 setPlaybackSpeed 同步 _playbackSpeed（目标 1x 时也要
    // 纠正长按加压残留的 UI 值）
    await setPlaybackSpeed(speed);
    onInit?.call();
  }

  @override
  Future<void> play({bool repeat = false, bool hideControls = true}) async {
    controls = !hideControls;
    // seek 到尾刚收口时紧随的 whenComplete(play)：跳过——重置幂等
    // 标志+原生 play 旧源会让 EOF tick 二次收口（防重复切集）；
    // 宿主连播的 setDataSource 会清标记并正常起播下一集
    if (!repeat &&
        _seekEndCompleted &&
        bridgeEndReached(
            positionMs: position.value * 1000,
            durationMs: durationInMilliseconds,
            isLive: isLive)) {
      debugPrint('[DSDEBUG] ijk seek到尾收口后 play() 跳过（防二次收口）');
      return;
    }
    _seekEndCompleted = false;
    _heldByPause = false;
    _clearEndTimers();
    // 重新播放（含 seekend 重播/焦点恢复）：允许下次 EOF 重新通知宿主
    _completedNotified = false;
    if (repeat) {
      await seekTo(Duration.zero, isSeek: false);
    }
    await KernelBridgeManager.play();
    playerStatus.value = PlayerStatus.playing;
    WakelockPlus.toggle(enable: true);
    _armFsSpeedTimer(); // 菜单 >2x 暂停恢复后锚点校准步进续上
  }

  @override
  Future<void> pause({bool notify = true, bool isInterrupt = false}) async {
    await _endFsLongPress(); // 长按中暂停：恢复菜单基准再停
    _stopFsSpeedTimer(); // 菜单 >2x 步进暂停，play() 再启
    _heldByPause = true;
    _clearEndTimers();
    // 人为暂停作废 seek 验证：tick 冻结在旧位会被误判未落点，
    // 重试的补 play 会把用户刚暂停的播放又拉起来
    _clearSeekVerify();
    await KernelBridgeManager.pause();
    playerStatus.value = PlayerStatus.paused;
    WakelockPlus.toggle(enable: false);
  }

  /// 锁屏/退后台中断语义（「后台播放」开关，与 ExoKernel 同构）：
  /// 开关开 → 不干预；关 → 退后台暂停、回前台恢复
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (Pref.backgroundPlay) return;
    if (textureId == null) return;
    if (const <AppLifecycleState>[.paused, .detached].contains(state)) {
      if (playerStatus.value == PlayerStatus.playing) {
        _pausedByLifecycle = true;
        _heldByPause = true;
        unawaited(_endFsLongPress());
        _stopFsSpeedTimer();
        _clearEndTimers();
        debugPrint('[DSDEBUG] ijk lifecycle: 退后台($state)→暂停');
        unawaited(KernelBridgeManager.pause());
        playerStatus.value = PlayerStatus.paused;
      }
    } else if (_pausedByLifecycle) {
      _pausedByLifecycle = false;
      _heldByPause = false;
      debugPrint('[DSDEBUG] ijk lifecycle: 回前台→恢复播放');
      unawaited(KernelBridgeManager.play());
      playerStatus.value = PlayerStatus.playing;
      _armFsSpeedTimer();
    }
  }

  @override
  Future<void> replayOrToggle() async {
    if (textureId == null) return;
    if (!isLive && isCompleted) {
      _completedNotified = false; // 手动重播：允许下次 EOF 重新通知宿主
      _seekEndCompleted = false;
      _heldByPause = false;
      _clearEndTimers();
      await seekTo(Duration.zero, isSeek: false);
      await KernelBridgeManager.play();
      playerStatus.value = PlayerStatus.playing;
      _armFsSpeedTimer();
    } else if (playerStatus.value == PlayerStatus.playing) {
      await pause();
    } else {
      await play();
    }
  }

  @override
  Future<void> seekTo(Duration position, {bool isSeek = true}) async {
    if (_playerCount == 0) {
      // 静默 return 会让「快进无反应」零日志不可定性（v1.3.54 日志教训）
      LogBus.instance.log(LogLevel.warn, _kernelTag,
          'seek 被拒：playerCount=0 target=${position.inMilliseconds}ms');
      return;
    }
    if (!_fsSpeedStepping && _fsSpeedTimer != null) {
      // 手动 seek 后锚点重置到新位，步进期望从新位续算不跳回旧位
      _fsSpeedAnchorPosMs = position.inMilliseconds;
      _fsSpeedAnchorAtMs = DateTime.now().millisecondsSinceEpoch;
      _fsSpeedTargetMs = position.inMilliseconds;
    }
    if (position < Duration.zero) position = Duration.zero;
    // seek 到尾即播完收口：不真 seek（FS 桥 seek 到 EOF 不发
    // completed、停末帧=「快进无反应」），直接走连播状态机；
    // 直播/时长未知不触发。紧随的 whenComplete(play) 由
    // _seekEndCompleted 守卫防二次收口
    if (dataStatus.value == DataStatus.loaded &&
        bridgeSeekToEnd(
        targetMs: position.inMilliseconds,
        durationMs: durationInMilliseconds,
        isLive: isLive)) {
      _seekEndCompleted = true;
      this.position.value = duration.value;
      isSeeking.value = false;
      _fireCompleted(duration.value, duration.value);
      return;
    }
    _seekEndCompleted = false;
    _clearEndTimers();
    if (isSeek) isSeeking.value = true;
    final targetMs = position.inMilliseconds;
    _guardSeekTo(targetMs);
    this.position.value = position.inSeconds;
    _seekWasPlaying = playerStatus.value == PlayerStatus.playing;
    LogBus.instance.log(LogLevel.info, _kernelTag,
        'seek target=${targetMs}ms from=${_lastRawTickMs}ms '
        'dur=${durationInMilliseconds}ms playing=$_seekWasPlaying '
        'live=$isLive');
    _seekAttempts = 0;
    await _bridgeSeek(targetMs, first: true);
    _armSeekVerify(targetMs);
    if (isSeek) {
      // seekComplete 事件复位 isSeeking 并回调 onSeekEnd；此处只做超时
      // 保险（事件丢失时 1.5s 后复位，避免进度条永久卡 seeking 态）
      Future<void>.delayed(const Duration(milliseconds: 1500), () {
        if (isSeeking.value) {
          isSeeking.value = false;
          onSeekEnd();
        }
      });
    }
  }

  /// 桥 seek 时序：FS 播放中先 pause 再 seek 后 play（播放中 seek
  /// 被 demuxer flush 吞掉是 FFmpeg 系播放器常见形态；pause/play
  /// 直调桥不经 Dart 状态机，playerStatus 保持 playing 不闪暂停
  /// 态）。IJK 播放中 seek 真机已验证全通，保持直 seek 不回归；
  /// 重试轮（first=false）两桥统一走 pause 时序。暂停态 seek
  /// （拖条预览）不补 play，不擅自起播。
  Future<void> _bridgeSeek(int targetMs, {required bool first}) async {
    final pauseFirst = !isLive &&
        _seekWasPlaying &&
        (!first || pluginKernelId == KernelId.fsplayer);
    if (pauseFirst) await KernelBridgeManager.pause();
    final ok = await KernelBridgeManager.seekTo(targetMs);
    if (!ok) {
      LogBus.instance.log(LogLevel.warn, _kernelTag,
          'seek channel 失败 target=${targetMs}ms（桥未驻留或插件抛错）');
    }
    if (pauseFirst) await KernelBridgeManager.play();
  }

  /// seek 落点验证定时器：2.5s 后原始 tick 仍不在目标 ±2s 内
  /// （或 tick 已停发）→ 重试；重试耗尽打 W 日志并解守卫，
  /// 进度回真实位置（不再假装已快进）。
  void _armSeekVerify(int targetMs) {
    _seekVerifyTimer?.cancel();
    _seekVerifyTimer = Timer(const Duration(milliseconds: 2500), () {
      _seekVerifyTimer = null;
      if (_seekGuardMs != targetMs) return; // 已确认/已被新 seek 取代
      final tickAge =
          DateTime.now().millisecondsSinceEpoch - _lastRawTickAt;
      if (bridgeSeekVerified(_lastRawTickMs, targetMs) &&
          tickAge < 2500) {
        _seekGuardMs = null;
        _clearSeekVerify();
        return;
      }
      if (!bridgeSeekRetryDue(_seekAttempts)) {
        LogBus.instance.log(LogLevel.warn, _kernelTag,
            'seek 未落点 target=${targetMs}ms tick=${_lastRawTickMs}ms '
            'tickAge=${tickAge}ms 重试=$_seekAttempts 已耗尽'
            '（插件桥 seekTo 疑似未生效）');
        _seekGuardMs = null;
        _clearSeekVerify();
        isSeeking.value = false;
        return;
      }
      _seekAttempts += 1;
      LogBus.instance.log(LogLevel.warn, _kernelTag,
          'seek 未落点重试#$_seekAttempts target=${targetMs}ms '
          'tick=${_lastRawTickMs}ms tickAge=${tickAge}ms');
      _guardSeekTo(targetMs);
      unawaited(() async {
        // 第二次重试先重绑 Surface：FS 尺寸握手未回执时视频管线
        // 停在等确认态、seek 看不到变化（宿主历史实锤同症状）
        if (_seekAttempts >= 2) {
          await KernelBridgeManager.attachSurface();
        }
        await _bridgeSeek(targetMs, first: false);
        _armSeekVerify(targetMs);
      }());
    });
  }

  /// 长按倍速：IJK 走基类加压（桥 setSpeed 真实现无上限）；
  /// FS 走统一倍速状态机——目标按菜单基准算（自动双倍=基准×2，
  /// 否则 longPressSpeed），桥下发钳 2x + 锚点校准步进补足，OSD 显
  /// 目标倍速（_playbackSpeed 同步），松手恢复菜单基准（基准 >2
  /// 步进续上）。菜单倍速与长按叠加口径即此；长按中菜单变速
  /// 互斥（见 setPlaybackSpeed）。
  @override
  Future<void> setLongPressStatus(bool val) async {
    if (!_isFs) {
      return super.setLongPressStatus(val);
    }
    if (!val) {
      await _endFsLongPress(log: true);
      return;
    }
    if (isLive ||
        controlsLock.value ||
        _fsLongPressActive ||
        playerStatus.value != PlayerStatus.playing) {
      return;
    }
    final base = playbackSpeed;
    final target = enableAutoLongPressSpeed ? base * 2 : longPressSpeed;
    _fsLongPressActive = true;
    _fsLongPressBaseSpeed = base;
    longPressStatus.value = true;
    HapticFeedback.lightImpact();
    LogBus.instance.log(LogLevel.info, _kernelTag,
        '长按快进开始 base=${base}x target=${target}x '
        'applied=${bridgeFsAppliedSpeed(target)}x '
        'pos=${positionInMilliseconds}ms dur=${durationInMilliseconds}ms');
    await _applyFsTargetSpeed(target);
  }

  @override
  Future<void> cancelLongPressBoost() async {
    if (!_isFs) {
      await super.cancelLongPressBoost();
      return;
    }
    if (_fsLongPressActive) {
      await _endFsLongPress();
    } else {
      // 到尾收口后的基准快照一并清；菜单 >2x 步进不归长按管，不停表
      _fsLongPressBaseSpeed = null;
      longPressStatus.value = false;
    }
  }

  /// 倍速下发：IJK 直下发；FS 桥上限 2x——目标 >2 下发 2x +
  /// 锚点校准步进等效目标倍速，<=2 直下发停步进。显示值恒
  /// 目标倍速（菜单/OSD）。长按中外部变速互斥：长按结束，
  /// 新速成为菜单基准（防松手把用户刚选的倍速恢复掉）。
  @override
  Future<void> setPlaybackSpeed(double speed) async {
    lastPlaybackSpeed = playbackSpeed;
    if (!_isFs) {
      await KernelBridgeManager.setSpeed(speed);
      _playbackSpeed.value = speed;
      return;
    }
    if (_fsLongPressActive) {
      _fsLongPressActive = false;
      longPressStatus.value = false;
      LogBus.instance.log(LogLevel.info, _kernelTag,
          '长按中菜单变速，长按结束 newBase=${speed}x');
    }
    _fsLongPressBaseSpeed = null;
    await _applyFsTargetSpeed(speed);
  }

  @override
  Future<void> kernelSetVolume(double volume) async {
    // Android 侧走系统音量（FlutterVolumeController），桌面恒 MPV 不经此内核
  }

  @override
  void cancelLongPressTimer() {}

  @override
  void dispose() {
    if (kDebugMode) {
      debugPrint('[DSDEBUG] IjkKernel.dispose: count=$_playerCount');
    }
    if (!isFullScreen.value) resetScreenRotation();
    if (!isCloseAll && _playerCount > 1) {
      _playerCount -= 1;
      return;
    }
    _playerCount = 0;
    _stopFsSpeedTimer();
    _fsLongPressActive = false;
    _fsLongPressBaseSpeed = null;
    _clearEndTimers();
    _clearSeekVerify();
    kernelCommonDispose();
    statusListeners.clear();
    positionListeners.clear();
    _eventSub?.cancel();
    _eventSub = null;
    unawaited(KernelBridgeManager.release());
    unawaited(KernelBridgeManager.releaseTexture());
    textureId = null;
    WidgetsBinding.instance.removeObserver(this);
    _instance = null;
    super.dispose();
  }
}
