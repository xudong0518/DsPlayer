import 'package:ds_player/pages/common/focus/ds_focus_scope.dart';
import 'package:ds_player/pages/common/focus/ds_focusable.dart';
import 'package:ds_player/utils/tv_keys.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/services.dart'
    show KeyDownEvent, KeyEvent, KeyRepeatEvent;
import 'package:ds_player/utils/platform_utils.dart';
import 'package:flutter/widgets.dart'
    show
        Action,
        Actions,
        BuildContext,
        DirectionalFocusAction,
        DirectionalFocusIntent,
        EditableText,
        FocusManager,
        FocusNode,
        FocusScope,
        FocusScopeNode,
        Intent,
        KeyEventResult,
        MediaQuery,
        Offset,
        Rect,
        RenderBox,
        Size,
        State,
        StatefulWidget,
        TraversalDirection,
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
  const PageFirstFocus({
    super.key,
    required this.child,
    this.active = true,
    this.escapeToOutside = false,
  });

  final Widget child;

  /// TabBarView 相邻页会被预构建：非当前 tab 传 false 防预构建抢焦，
  /// 切到本 tab（false→true）时才落首焦
  final bool active;

  /// 域边界逃逸（2026-12-29 插件中心真机：body 独立 scope 与
  /// AppBar/TabBar 不互通，列表顶再按上回不到 tab 栏、右上工具图标
  /// 也到不了）：true 时方向移动在域内无候选 → 按几何找域外最近
  /// 可聚焦项接管（仅视口内候选，TabBarView 相邻预构建页在屏外
  /// 不误选）。弹层类（登录弹窗）保持 false，焦点不逃出弹层
  final bool escapeToOutside;

  @override
  State<PageFirstFocus> createState() => _PageFirstFocusState();
}

class _PageFirstFocusState extends State<PageFirstFocus> {
  final FocusScopeNode _scope = FocusScopeNode(debugLabel: 'pageFirstFocus');

  /// 异步内容等待上限：600 帧 ≈10s。插件中心探测是全 descriptor
  /// 串行 probe，真机可超旧上限 90 帧（1.5s）——首焦放弃后焦点
  /// 停在 AppBar 图标、列表选择不了（2026-12-29 真机实锤）。
  /// 重试期间用户主动移焦即放弃（见 _tryFocus），长窗不抢焦；
  /// 超时仍放弃（方向键首按走 SDK 默认落焦，不焊死）
  static const int _maxRetryFrames = 600;

  /// 武装时刻的焦点快照：重试期间焦点被用户主动移走（与快照不同且
  /// 落在域外）即放弃，避免内容迟到时抢走用户已选定的控件
  FocusNode? _focusAtArm;
  int _armSeq = 0;

  @override
  void initState() {
    super.initState();
    if (widget.escapeToOutside) {
      DsFocusBoundary.register(_scope, _escape);
      FocusManager.instance.addEarlyKeyEventHandler(_earlyEscapeKey);
    }
    if (widget.active) _arm();
  }

  /// 边界逃逸早期拦截（2026-12-29 真机：模块 tab 横幅刷新钮只能
  /// 下移、上不到 TabBar/AppBar）：此前逃逸挂 scope 级 Actions，
  /// 方向键须先穿到根 Shortcuts 转 DirectionalFocusIntent 才触发，
  /// 途中被任一祖先绑定先消费就永不逃逸（与 DsFocusable
  /// onDirection 左移失效同类）。改早期处理器：焦点在本域内时
  /// 方向键先域内几何移动，移动失败（已在边界）即几何逃逸；
  /// 两者都无落点才放行原链路。仅 escapeToOutside 域（插件
  /// 中心五 tab）启用，弹层不逃逸口径不变。
  KeyEventResult _earlyEscapeKey(KeyEvent event) {
    if (!mounted || !widget.active || !PlatformUtils.tvLike) {
      return KeyEventResult.ignored;
    }
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final dir = switch (event.logicalKey) {
      _ when TvKeys.isUp(event.logicalKey) => TraversalDirection.up,
      _ when TvKeys.isDown(event.logicalKey) => TraversalDirection.down,
      _ when TvKeys.isLeft(event.logicalKey) => TraversalDirection.left,
      _ when TvKeys.isRight(event.logicalKey) => TraversalDirection.right,
      _ => null,
    };
    if (dir == null) return KeyEventResult.ignored;
    final cur = FocusManager.instance.primaryFocus;
    if (cur == null || !_scope.descendants.contains(cur)) {
      return KeyEventResult.ignored;
    }
    // 域内项自带 onDirection（DsFocusable 早期处理器）时让它先行：
    // 本处理器只兜底无显式方向语义的原生按钮（横幅刷新/导入等）
    if (_hasDirectionHandler(cur)) return KeyEventResult.ignored;
    // 输入框方向键归 ClearableTextField TV 接管早期处理器（移焦+
    // 同行兜底），本层不抢、不误逃逸到顶栏
    var inTextField = false;
    cur.context?.visitAncestorElements((e) {
      if (e.widget is EditableText) {
        inTextField = true;
        return false;
      }
      return true;
    });
    if (inTextField) return KeyEventResult.ignored;
    cur.focusInDirection(dir);
    if (!identical(cur, FocusManager.instance.primaryFocus)) {
      return KeyEventResult.handled;
    }
    if (_escape(dir)) {
      debugPrint('[DSDEBUG] pageFirstFocus escape dir=$dir '
          'to=${FocusManager.instance.primaryFocus?.debugLabel}');
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// 焦点项是否 DsFocusable 且带 onDirection（其早期处理器自理）
  bool _hasDirectionHandler(FocusNode node) {
    var found = false;
    node.context?.visitAncestorElements((e) {
      if (e.widget is DsFocusable &&
          (e.widget as DsFocusable).onDirection != null) {
        found = true;
        return false;
      }
      return true;
    });
    return found;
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

  /// 域边界逃逸：几何找域外最近可聚焦项（方向过滤 + 主轴间距 +
  /// 横轴偏移加权）。候选限视口内，防 TabBarView 相邻页屏外节点截胡
  bool _escape(TraversalDirection direction) {
    if (!mounted || !widget.active) return false;
    final cur = FocusManager.instance.primaryFocus;
    final curRect = _rectOf(cur);
    if (cur == null || curRect == null) return false;
    final view = MediaQuery.maybeOf(context)?.size ?? Size.zero;
    FocusNode? best;
    var bestScore = double.infinity;
    for (final n
        in FocusManager.instance.rootScope.traversalDescendants) {
      if (!n.canRequestFocus || n.skipTraversal || n.context == null) {
        continue;
      }
      if (_scope.descendants.contains(n)) continue;
      final r = _rectOf(n);
      if (r == null || r.isEmpty) continue;
      if (view != Size.zero &&
          (r.right <= 0 ||
              r.bottom <= 0 ||
              r.left >= view.width ||
              r.top >= view.height)) {
        continue;
      }
      final (gap, cross) = switch (direction) {
        TraversalDirection.up => (
            curRect.top - r.bottom,
            (r.center.dx - curRect.center.dx).abs(),
          ),
        TraversalDirection.down => (
            r.top - curRect.bottom,
            (r.center.dx - curRect.center.dx).abs(),
          ),
        TraversalDirection.left => (
            curRect.left - r.right,
            (r.center.dy - curRect.center.dy).abs(),
          ),
        TraversalDirection.right => (
            r.left - curRect.right,
            (r.center.dy - curRect.center.dy).abs(),
          ),
      };
      if (gap < -1) continue;
      // 可见焦点优先：TabBar 标签/AppBar 图标等原生项焦点视觉极弱，
      // 逃逸落上去主人看不见落点（表象「上不到顶部」）。同几何量级
      // 优先 DsFocusable 包裹项（描边光晕可见），原生项加罚分兜底
      final visiblePenalty = _isDsFocusableNode(n) ? 0.0 : 400.0;
      final score = gap + cross * 1.5 + visiblePenalty;
      if (score < bestScore) {
        bestScore = score;
        best = n;
      }
    }
    if (best == null) return false;
    best.requestFocus();
    return true;
  }

  bool _isDsFocusableNode(FocusNode node) {
    var found = false;
    node.context?.visitAncestorElements((e) {
      if (e.widget is DsFocusable) {
        found = true;
        return false;
      }
      return true;
    });
    return found;
  }

  Rect? _rectOf(FocusNode? node) {
    final ro = node?.context?.findRenderObject();
    if (ro is! RenderBox || !ro.hasSize || !ro.attached) return null;
    return ro.localToGlobal(Offset.zero) & ro.size;
  }

  @override
  void dispose() {
    _armSeq++;
    if (widget.escapeToOutside) {
      DsFocusBoundary.unregister(_scope, _escape);
      FocusManager.instance.removeEarlyKeyEventHandler(_earlyEscapeKey);
    }
    _scope.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    Widget scope = FocusScope(node: _scope, child: widget.child);
    if (widget.escapeToOutside) {
      // 原生按钮（Switch/TextButton/IconButton）走 SDK 默认方向移动，
      // 不经 DsFocusable 的边界通知——scope 级 Actions 兜底：移焦
      // 失败（焦点未变）即几何逃逸。DsFocusable 子项自带 Actions
      // 最近者胜、走注册表，不双发
      scope = Actions(
        actions: <Type, Action<Intent>>{
          DirectionalFocusIntent: _EscapeDirectionalAction(_escape),
        },
        child: scope,
      );
    }
    return scope;
  }
}

/// 原生焦点项的方向移动兜底：域内移动失败 → 边界逃逸接管
class _EscapeDirectionalAction extends DirectionalFocusAction {
  _EscapeDirectionalAction(this.onBoundary);

  final bool Function(TraversalDirection) onBoundary;

  @override
  void invoke(DirectionalFocusIntent intent) {
    final before = FocusManager.instance.primaryFocus;
    super.invoke(intent);
    if (identical(before, FocusManager.instance.primaryFocus)) {
      onBoundary(intent.direction);
    }
  }
}
