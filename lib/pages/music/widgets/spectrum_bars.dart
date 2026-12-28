import 'package:ds_player/services/music/music_spectrum.dart';
import 'package:ds_player/utils/app_colors.dart';
import 'package:get/get.dart';
import 'package:material_ui/material_ui.dart';

/// 音乐频谱柱条（对照版 v1.3.9/v1.3.10「Android 真实频谱」）：
/// 24 根圆角柱随能量律动；全 0（无数据 / 已清除 / 非 Android）时整体收起，
/// 不占位也不留空框。
class MusicSpectrumBars extends StatelessWidget {
  const MusicSpectrumBars({super.key, this.height = 28});

  final double height;

  @override
  Widget build(BuildContext context) {
    final s = MusicSpectrum.instance;
    return Obx(() {
      // 同步段快照（itemBuilder/闭包内读 Rx 不注册依赖的铁律）
      final values = s.bars.value;
      var top = 0.0;
      for (final v in values) {
        if (v > top) top = v;
      }
      if (top <= 0.01) return const SizedBox.shrink();
      return SizedBox(
        height: height,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            for (final v in values)
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 1.2),
                  child: Align(
                    alignment: Alignment.bottomCenter,
                    child: Container(
                      height: (2 + v * (height - 2)).clamp(2.0, height),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(2),
                        color: AppColors.primary
                            .withValues(alpha: 0.4 + 0.6 * v),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      );
    });
  }
}