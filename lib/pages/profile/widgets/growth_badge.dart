import 'dart:math' as math;

import 'package:ds_player/common/widgets/app_sheet.dart';
import 'package:ds_player/services/profile/growth_level.dart';
import 'package:ds_player/services/profile/growth_tracker.dart';
import 'package:material_ui/material_ui.dart';

/// 「我的」页右上角大神徽标（2026-12-24，按参考版 1.3.10 口径）：
/// 六边形奖牌 + 底部缎带段位名，点击打开「本机成长记录」面板。
class GrowthBadge extends StatelessWidget {
  const GrowthBadge({super.key, required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final xp = GrowthTracker.instance.snapshot().xp;
    final rank = growthRankOf(xp);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: SizedBox(
        width: 64,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CustomPaint(
              size: const Size(58, 58),
              painter: MedalPainter(rankIndex: rank.index),
            ),
            Transform.translate(
              offset: const Offset(0, -8),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(4),
                  gradient: const LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Color(0xFFB98450), Color(0xFF6E4218)],
                    stops: [0.0, 1.0],
                  ),
                ),
                child: Text(
                  rank.name,
                  maxLines: 1,
                  overflow: TextOverflow.clip,
                  style: const TextStyle(
                    fontSize: 8.5,
                    height: 1.1,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFFFFE9C8),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 六边形奖牌（青铜底 + 内圈 + 中心徽记）：段位越高铜色越亮
class MedalPainter extends CustomPainter {
  const MedalPainter({required this.rankIndex});

  final int rankIndex;

  static const _light = Color(0xFFE7BE8B);
  static const _mid = Color(0xFFB07A42);
  static const _dark = Color(0xFF5F3714);

  @override
  void paint(Canvas canvas, Size size) {
    final cx = size.width / 2;
    final cy = size.height / 2;
    final r = size.width / 2;

    Path hex(double radius, {double rotate = 0}) {
      final p = Path();
      for (var i = 0; i < 6; i++) {
        final a = -1.5707963267948966 + rotate + i * 1.0471975511965976;
        final x = cx + radius * _cos(a);
        final y = cy + radius * _sin(a);
        if (i == 0) {
          p.moveTo(x, y);
        } else {
          p.lineTo(x, y);
        }
      }
      return p..close();
    }

    // 外六边形：青铜渐变
    final outer = hex(r);
    canvas.drawPath(
      outer,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [_light, _mid, _dark],
          stops: [0.0, 0.55, 1.0],
        ).createShader(Rect.fromCircle(center: Offset(cx, cy), radius: r)),
    );
    // 内凹六边形：深色底
    final inner = hex(r * 0.74);
    canvas.drawPath(
      inner,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.bottomRight,
          end: Alignment.topLeft,
          colors: [_dark, _mid],
          stops: [0.0, 1.0],
        ).createShader(Rect.fromCircle(center: Offset(cx, cy), radius: r)),
    );
    // 内圈描边
    final innerStroke = hex(r * 0.74);
    canvas.drawPath(
      innerStroke,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..color = _light.withValues(alpha: 0.85),
    );
    // 中心徽记：小六边形 + 菱形
    final emblem = hex(r * 0.42);
    canvas.drawPath(
      emblem,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
        ..color = const Color(0xFFF3D6AC),
    );
    final diamond = Path()
      ..moveTo(cx, cy - r * 0.22)
      ..lineTo(cx + r * 0.16, cy)
      ..lineTo(cx, cy + r * 0.22)
      ..lineTo(cx - r * 0.16, cy)
      ..close();
    canvas.drawPath(diamond, Paint()..color = const Color(0xFFF3D6AC));
  }

  double _cos(double a) => math.cos(a);

  double _sin(double a) => math.sin(a);

  @override
  bool shouldRepaint(covariant MedalPainter old) => old.rankIndex != rankIndex;
}

/// 打开「本机成长记录」面板；[onChanged] 在数据被清空/开关切换后回调，
/// 供调用页刷新徽标
Future<void> showGrowthSheet(
  BuildContext context, {
  VoidCallback? onChanged,
}) {
  return showAppSheetBox(
    context,
    builder: (sheetContext) => SafeArea(
      child: _GrowthSheet(
        onChanged: onChanged,
      ),
    ),
  );
}

class _GrowthSheet extends StatefulWidget {
  const _GrowthSheet({this.onChanged});

  final VoidCallback? onChanged;

  @override
  State<_GrowthSheet> createState() => _GrowthSheetState();
}

class _GrowthSheetState extends State<_GrowthSheet> {
  GrowthSnapshot _snap = GrowthTracker.instance.snapshot();
  bool _enabled = GrowthTracker.instance.enabled;

  void _refresh() {
    setState(() => _snap = GrowthTracker.instance.snapshot());
    widget.onChanged?.call();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final rank = growthRankOf(_snap.xp);
    final next = nextGrowthRankOf(_snap.xp);

    Widget row(String label, String value, {bool strong = false}) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 5),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 13.5,
                    color: cs.onSurface,
                    fontWeight: strong ? FontWeight.w600 : FontWeight.w400,
                  ),
                ),
              ),
              Text(
                value,
                style: TextStyle(
                  fontSize: 13.5,
                  color: cs.onSurface,
                  fontWeight: strong ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
            ],
          ),
        );

    return Material(
      type: MaterialType.transparency,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.86,
        ),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              // 标题（炫彩） + 关闭
              Row(
                children: [
                  ShaderMask(
                    blendMode: BlendMode.srcIn,
                    shaderCallback: (rect) => const LinearGradient(
                      colors: [
                        Color(0xFF7C4DFF),
                        Color(0xFF2979FF),
                        Color(0xFF00BFA5),
                      ],
                      stops: [0.0, 0.55, 1.0],
                    ).createShader(rect),
                    child: const Text(
                      '本机成长记录',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                        color: Colors.white,
                      ),
                    ),
                  ),
                  const Spacer(),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.close, size: 20),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              // 真实段位卡
              Container(
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                decoration: BoxDecoration(
                  color: cs.primaryContainer.withValues(alpha: 0.55),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        CustomPaint(
                          size: const Size(52, 52),
                          painter: MedalPainter(rankIndex: rank.index),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '真实段位',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: cs.onPrimaryContainer
                                      .withValues(alpha: 0.7),
                                ),
                              ),
                              Text(
                                rank.name,
                                style: TextStyle(
                                  fontSize: 17,
                                  fontWeight: FontWeight.w800,
                                  color: cs.onPrimaryContainer,
                                ),
                              ),
                              Text(
                                '${_snap.xp} XP · ${_snap.activeDays} 个活跃日',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: cs.onPrimaryContainer
                                      .withValues(alpha: 0.75),
                                ),
                              ),
                            ],
                          ),
                        ),
                        Container(
                          width: 5,
                          height: 5,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: cs.onPrimaryContainer.withValues(alpha: 0.5),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Text(
                      next == null
                          ? '已达最高段位'
                          : '距${next.name}还差 ${xpToNextRank(_snap.xp)} XP',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: cs.onPrimaryContainer,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              Text(
                '有效使用 · 本机累计',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: cs.onSurface,
                ),
              ),
              const SizedBox(height: 2),
              row('有效总时长', growthDurationText(_snap.totalSeconds)),
              row('前台有效时长', growthDurationText(_snap.foregroundSeconds)),
              row('后台有效时长', growthDurationText(_snap.backgroundSeconds)),
              Divider(height: 18, color: cs.outlineVariant),
              for (final scene in GrowthScene.values)
                row(scene.label, growthDurationText(_snap.sceneSecondsOf(scene))),
              Divider(height: 18, color: cs.outlineVariant),
              row(
                '本统计日 ${growthDurationText(_snap.todaySeconds)}',
                '${_snap.todayXp} XP',
                strong: true,
              ),
              const SizedBox(height: 6),
              SwitchListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: const Text('记录本机成长', style: TextStyle(fontSize: 14)),
                subtitle: const Text(
                  '关闭后保留已累计的数据',
                  style: TextStyle(fontSize: 12),
                ),
                value: _enabled,
                onChanged: (v) {
                  GrowthTracker.instance.enabled = v;
                  setState(() => _enabled = v);
                  widget.onChanged?.call();
                },
              ),
              const SizedBox(height: 4),
              OutlinedButton(
                style: OutlinedButton.styleFrom(
                  foregroundColor: cs.error,
                  side: BorderSide(color: cs.error.withValues(alpha: 0.6)),
                ),
                onPressed: _confirmClear,
                child: const Text('清除成长记录'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _confirmClear() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清除成长记录'),
        content: const Text('本机累计的时长、活跃日与段位将被清零，且不可恢复。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('清除'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    GrowthTracker.instance.clear();
    _refresh();
  }
}