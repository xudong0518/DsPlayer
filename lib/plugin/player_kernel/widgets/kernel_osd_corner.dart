import 'package:ds_player/plugin/player_kernel/player_kernel.dart';
import 'package:ds_player/plugin/player_kernel/player_scene.dart';
import 'package:ds_player/services/media/net_speed.dart';
import 'package:ds_player/utils/storage_pref.dart';
import 'package:get/get.dart' show Obx;
import 'package:material_ui/material_ui.dart';

/// OSD 四角是否显示（纯判定，契约测试直调）：开关关闭 / 控制栏可见 /
/// 已超过所选分钟档位三者任一成立即不显示，避免与顶底栏信息重复或长期
/// 压画面
bool osdCornerVisible({
  required bool enabled,
  required bool controlsVisible,
  required int elapsedSeconds,
  required int limitMinutes,
}) {
  if (!enabled) return false;
  if (controlsVisible) return false;
  return elapsedSeconds < limitMinutes * 60;
}

/// 屏显左上角集标题（纯函数，契约测试直调）：片名 · 第 N 集；N 从 1 起，
/// 非法/缺省集号只回片名。合并播放时片名跟随当前条目变化。
String formatOsdEpisodeTitle(String name, int? episodeNumber) {
  final n = name.trim();
  if (episodeNumber == null || episodeNumber < 1) {
    return n;
  }
  final ep = '第 $episodeNumber 集';
  return n.isEmpty ? ep : '$n · $ep';
}

/// 时钟文本：不足一小时 `mm:ss`，超过一小时 `h:mm:ss`；负数按 0 处理
String osdClockText(int seconds) {
  final s = seconds < 0 ? 0 : seconds;
  final h = s ~/ 3600;
  final m = (s % 3600) ~/ 60;
  final ss = (s % 60).toString().padLeft(2, '0');
  if (h > 0) return '$h:${m.toString().padLeft(2, '0')}:$ss';
  return '${m.toString().padLeft(2, '0')}:$ss';
}

/// 播放屏显 OSD 四角常驻（控制栏隐藏时显示）：
/// 左上标题 / 右上分辨率·帧率 / 左下播放时间·总时长 / 右下实时网速。
/// 帧率暂无内核上报源（Exo/media_kit/桥接内核均未暴露），留空不造假数据。
/// 显示时长由 [Pref.osdCornerMinutes] 三档控制，进播（本层挂载）起算。
class KernelOsdCorner extends StatefulWidget {
  const KernelOsdCorner({
    super.key,
    required this.kernel,
    required this.title,
    this.titleBuilder,
    this.scene = PlayerScene.vod,
  });

  final PlayerKernel kernel;
  final String title;

  /// 动态标题（如「片名 · 第 N 集」）：在 Obx 同步段调用，内部读取的 Rx
  /// 自动注册依赖——换集/合并条目切换时 OSD 随之刷新；返回 null/空回退
  /// 静态 [title]
  final String? Function()? titleBuilder;
  final PlayerScene scene;

  @override
  State<KernelOsdCorner> createState() => _KernelOsdCornerState();
}

class _KernelOsdCornerState extends State<KernelOsdCorner> {
  /// 常驻计时的起算点（本层挂载即进播/换集重建）
  final DateTime _enteredAt = DateTime.now();

  static const _textStyle = TextStyle(
    color: Color(0xF0FFFFFF),
    fontSize: 12,
    height: 1.25,
    leadingDistribution: TextLeadingDistribution.even,
    shadows: [
      Shadow(offset: Offset(0, 1), blurRadius: 3, color: Color(0xB3000000)),
    ],
  );

  static const _subStyle = TextStyle(
    color: Color(0xC4FFFFFF),
    fontSize: 11,
    height: 1.25,
    leadingDistribution: TextLeadingDistribution.even,
    shadows: [
      Shadow(offset: Offset(0, 1), blurRadius: 3, color: Color(0xB3000000)),
    ],
  );

  /// 统一行盒（iOS 中文字体 fallback 行高与 Android 不一致，会让标题与
  /// 右侧分辨率/底行上下错位）：强制所有 OSD 文本使用同一行盒高度
  static const _strut = StrutStyle(
    fontSize: 12,
    height: 1.25,
    leadingDistribution: TextLeadingDistribution.even,
    forceStrutHeight: true,
  );

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      // 先无条件读 Rx 注册依赖（position 每秒变异即本层刷新时钟）：
      // 提前 return 空盒会让 Obx 零依赖直接红屏
      final position = widget.kernel.position.value;
      final duration = widget.kernel.duration.value;
      final speed = NetSpeedMonitor.speed.value;
      final res = widget.kernel.resolutionLabel.value;
      // 动态标题在同步段调用 builder，其内部 Rx 依赖注册到本 Obx
      final dynamicTitle = widget.titleBuilder?.call();
      final title = (dynamicTitle == null || dynamicTitle.trim().isEmpty)
          ? widget.title
          : dynamicTitle;
      // 仅全屏生效：详情页内嵌预览是小窗，四角小字会挤压画面
      final fullScreen = widget.kernel.isFullScreen.value;
      final controlsVisible =
          widget.kernel.showControls.value || widget.kernel.controlsLock.value;
      final enabled = Pref.osdCornerEnabled && fullScreen;
      final minutes = Pref.osdCornerMinutes;
      final elapsed = DateTime.now().difference(_enteredAt).inSeconds;
      if (!osdCornerVisible(
        enabled: enabled,
        controlsVisible: controlsVisible,
        elapsedSeconds: elapsed,
        limitMinutes: minutes,
      )) {
        return const SizedBox.shrink();
      }
      final clock = duration > 0
          ? '${osdClockText(position)} / ${osdClockText(duration)}'
          : osdClockText(position);
      return IgnorePointer(
        // SafeArea 对齐 iOS 刘海/灵动岛与 Home Indicator（横屏左右安全区）；
        // Android 沉浸全屏安全区为 0 时退化为原 16/10/16/12 边距
        child: SafeArea(
          minimum: const EdgeInsets.fromLTRB(16, 10, 16, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(
                    child: Text(
                      title,
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis,
                      style: _textStyle,
                      strutStyle: _strut,
                    ),
                  ),
                  if (res.isNotEmpty) ...[
                    const SizedBox(width: 12),
                    Text(res, style: _subStyle, strutStyle: _strut),
                  ],
                ],
              ),
              const Spacer(),
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Text(clock, style: _textStyle, strutStyle: _strut),
                  const Spacer(),
                  if (speed.isNotEmpty)
                    Text(speed, style: _subStyle, strutStyle: _strut),
                ],
              ),
            ],
          ),
        ),
      );
    });
  }
}