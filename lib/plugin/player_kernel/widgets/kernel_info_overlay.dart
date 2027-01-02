import 'package:ds_player/plugin/player_kernel/play_stats.dart';
import 'package:ds_player/plugin/player_kernel/player_kernel.dart';
import 'package:ds_player/services/media/net_speed.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart' show Obx;
import 'package:material_ui/material_ui.dart';

/// 分辨率·网速信息浮层（docs/player/CONTROLBAR-VISUAL-REWORK.md §2.4 #23）：
/// 播放区右上角、紧贴顶栏下缘右对齐的白色小字（如 `1920x1080 · 2.5 MB/s`），
/// 11.5px `rgba(255,255,255,.94)`、text-shadow `0 1px 3px rgba(0,0,0,.65)`、
/// 分隔符两侧 5px；随控制层显隐；分辨率沿用 resolutionLabel 原始 `宽x高`
/// 格式，任一段为空不渲染该段，全空整行不渲染。
class KernelInfoOverlay extends StatelessWidget {
  const KernelInfoOverlay({super.key, required this.kernel});

  final PlayerKernel kernel;

  /// mockup 文字 dim：rgba(245,246,248,.55)（分隔符）
  static const _sepColor = Color(0x8CFFFFFF);

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      // 三档：关=不渲染；简版=既有分辨率·网速；详细版=五组参数面板。
      // 读 vcEpoch 使换源（controller 重建）时面板现取重建，不串台。
      final mode = kernel.playStatsMode.value;
      if (mode == PlayStatsMode.off) return const SizedBox.shrink();
      kernel.vcEpoch.value;
      if (mode == PlayStatsMode.detail) return _detailPanel(context);
      final res = kernel.resolutionLabel.value;
      final speed = NetSpeedMonitor.speed.value;
      if (res.isEmpty && speed.isEmpty) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsets.only(top: 2, right: 10, bottom: 2),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (res.isNotEmpty) _text(res),
            if (res.isNotEmpty && speed.isNotEmpty) ...[
              const SizedBox(width: 5),
              const Text('·', style: TextStyle(color: _sepColor, fontSize: 11.5)),
              const SizedBox(width: 5),
            ],
            if (speed.isNotEmpty) _text(speed),
          ],
        ),
      );
    });
  }

  /// 详细版面板：五组字段现取现组，取不到 '-';点按复制纯文本（无源地址）。
  /// 限高为屏高 55% 并可滚动——五组全展开约 23 行，不限高盖住大半屏
  /// （真机实锤）；横屏全屏同样按屏高比例收。
  Widget _detailPanel(BuildContext context) {
    // 订阅位置/缓冲/状态变化驱动刷新（Obx 内读 Rx）
    kernel.position.value;
    kernel.buffered.value;
    kernel.isBuffering.value;
    kernel.resolutionLabel.value;
    final snap = kernel.statsSnapshot(
      netSpeed: NetSpeedMonitor.speed.value.isEmpty
          ? null
          : NetSpeedMonitor.speed.value,
    );
    return Padding(
      padding: const EdgeInsets.only(top: 2, right: 10, bottom: 2),
      child: GestureDetector(
        onTap: () async {
          await Clipboard.setData(ClipboardData(text: snap.plainText));
          SmartDialog.showToast('播放参数已复制');
        },
        child: Container(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.55,
          ),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: const BoxDecoration(
            color: Color(0x99000000),
            borderRadius: BorderRadius.all(Radius.circular(8)),
          ),
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final e in snap.groups.entries) ...[
                  Text(e.key,
                      style: const TextStyle(
                          color: Color(0xB3FFFFFF),
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600)),
                  for (final (k, v) in e.value)
                    Text('$k  $v',
                        style: const TextStyle(
                            color: Color(0xF0FFFFFF), fontSize: 11.5)),
                ],
                const Text('点按复制',
                    style:
                        TextStyle(color: Color(0x8CFFFFFF), fontSize: 10)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _text(String s) => Text(
        s,
        style: const TextStyle(
          color: Color(0xF0FFFFFF),
          fontSize: 11.5,
          letterSpacing: 0.2,
          shadows: [
            Shadow(offset: Offset(0, 1), blurRadius: 3, color: Color(0xA6000000)),
          ],
        ),
      );
}
