import 'package:ds_player/pages/common/focus/ds_focusable.dart';
import 'package:flutter/widgets.dart';

/// TV 焦点视觉补适器：给「没接焦点视觉体系的手写控件」（裸 InkWell /
/// IconButton / GestureDetector 按钮群——头部功能钮、chips 行尾钮等）
/// 统一挂 DsFocusable 焦点色描边+光晕+OK 激活，颜色走全局 focusRing。
///
/// 与 [DsFocusable] 的差异只是参数预设：徽章关（密集小控件不挤出位）、
/// 缩放默认关（1.0，行内按钮群缩放易互相叠压）、OK 键接 [onActivate]
/// （触摸 onTap 原样保留给 child）。
class DsFocusBox extends StatelessWidget {
  const DsFocusBox({
    super.key,
    required this.child,
    this.onActivate,
    this.borderRadius = 6,
    this.focusScale = 1.0,
    this.focusNode,
    this.onDirection,
  });

  final VoidCallback? onActivate;
  final Widget child;
  final double borderRadius;
  final double focusScale;

  /// 外部焦点节点 / 方向键拦截（透传 DsFocusable）：行内逐格显式
  /// 移焦（如「我的」快捷卡左右逐格，几何遍历顺序不稳时用）
  final FocusNode? focusNode;
  final bool? Function(TraversalDirection direction)? onDirection;

  @override
  Widget build(BuildContext context) {
    return DsFocusable(
      onActivate: onActivate,
      focusNode: focusNode,
      onDirection: onDirection,
      showBadge: false,
      focusScale: focusScale,
      borderRadius: borderRadius,
      child: child,
    );
  }
}
