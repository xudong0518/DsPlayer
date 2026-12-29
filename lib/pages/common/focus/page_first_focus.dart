import 'package:ds_player/utils/platform_utils.dart';
import 'package:flutter/widgets.dart'
    show
        BuildContext,
        FocusManager,
        FocusNode,
        FocusScope,
        FocusScopeNode,
        State,
        StatefulWidget,
        Widget,
        WidgetsBinding;

/// 页级首焦作用域（TV-FOCUS-NAV-DESIGN.md §六/§十三：OK 进页焦点落
/// 第一个可聚焦元素；本线最小实现，A 线 FocusMemory 落地后可收编）。
///
/// 挂载（或 [active] 由 false 变 true，如 TabBarView 切到本 tab）后，
/// 把焦点确定性交给域内**遍历序第一个**可聚焦元素（同 settings_page
/// `_focusFirstOfContent` 口径）。内容异步到达（插件探测/市场拉取）时
/// 逐帧重试至多 [_maxRetryFrames] 帧；重试期间用户已主动把焦点移到
/// 域外控件（AppBar/TabBar）则放弃，不抢焦。
///
/// gate 在 [PlatformUtils.tvLike]（TV/桌面键盘语义，DsFocusable 既有
/// 口径）：触摸形态（含手机横屏调试）完全不参与，零行为变化。
class PageFirstFocus extends StatefulWidget {
  const PageFirstFocus({super.key, required this.child, this.active = true});

  final Widget child;

  /// TabBarView 相邻页会被预构建：非当前 tab 传 false 防预构建抢焦，
  /// 切到本 tab（false→true）时才落首焦
  final bool active;

  @override
  State<PageFirstFocus> createState() => _PageFirstFocusState();
}

class _PageFirstFocusState extends State<PageFirstFocus> {
  final FocusScopeNode _scope = FocusScopeNode(debugLabel: 'pageFirstFocus');

  /// 异步内容等待上限：90 帧 ≈1.5s，覆盖插件探测/市场缓存加载；
  /// 超时放弃（方向键首按走 SDK 默认落焦，不焊死）
  static const int _maxRetryFrames = 90;

  /// 武装时刻的焦点快照：重试期间焦点被用户主动移走（与快照不同且
  /// 落在域外）即放弃，避免内容迟到时抢走用户已选定的控件
  FocusNode? _focusAtArm;
  int _armSeq = 0;

  @override
  void initState() {
    super.initState();
    if (widget.active) _arm();
  }

  @override
  void didUpdateWidget(covariant PageFirstFocus oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active) _arm();
  }

  void _arm() {
    if (!PlatformUtils.tvLike) return;
    final seq = ++_armSeq;
    _focusAtArm = FocusManager.instance.primaryFocus;
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _tryFocus(seq, 0),
    );
  }

  void _tryFocus(int seq, int frame) {
    if (!mounted || seq != _armSeq || !widget.active) return;
    if (!PlatformUtils.tvLike) return;
    final nodes = _scope.traversalDescendants
        .where((n) => n.canRequestFocus && !n.skipTraversal && n.context != null)
        .toList();
    if (nodes.isNotEmpty) {
      nodes.first.requestFocus();
      return;
    }
    if (frame >= _maxRetryFrames) return;
    // 用户已主动移焦到域外（快照外的新焦点）→ 放弃重试不抢
    final cur = FocusManager.instance.primaryFocus;
    if (cur != null &&
        !identical(cur, _focusAtArm) &&
        cur.context != null &&
        !_scope.descendants.contains(cur)) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _tryFocus(seq, frame + 1),
    );
  }

  @override
  void dispose() {
    _armSeq++;
    _scope.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      FocusScope(node: _scope, child: widget.child);
}
