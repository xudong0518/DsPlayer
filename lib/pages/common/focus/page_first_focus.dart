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
        FocusManager,
        FocusNode,
        FocusScope,
        FocusScopeNode,
        Intent,
        KeyEventResult,
        MediaQuery,
        ModalRoute,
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

  /// 域边界逃逸 + 行序遍历（2026-12-29 插件中心真机两轮：body
  /// 独立 scope 与 AppBar/TabBar 不互通；随后几何逃逸/顶栏 SDK
  /// 全局几何又把焦点送到路由下层壳子与相邻 tab——「左右移到
  /// 上一层看不到光标、上下对不到也出去」）：true 时本页方向键
  /// 全走行序遍历——左右只在同行内逐格、行边停住不跳层；上下
  /// 按行序对位（AppBar↔TabBar↔横幅↔卡片行）；候选只限本路由
  /// 顶栏/FAB + 本域（相邻 tab 与下层壳子节点不参与）。弹层类
  /// （登录弹窗）保持 false，焦点不逃出弹层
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

  /// 行序遍历早期拦截（2026-12-29 真机两轮）：方向键须在键链
  /// 最前端接管（挂 Actions 层会被途中绑定先消费，#11 实锤），
  /// 且本页全部方向键统一行序（顶栏焦点也不放行 SDK 全局几何，
  /// 否则跳下层壳子/相邻 tab 看不见光标）。仅 escapeToOutside
  /// 域（插件中心五 tab）启用，弹层不逃逸口径不变。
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
    if (cur == null || cur.context == null) {
      return KeyEventResult.ignored;
    }
    // 本页不是顶层路由（弹层/对话框在上）不抢键
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) {
      return KeyEventResult.ignored;
    }
    final inScope = _scope.descendants.contains(cur);
    if (!inScope) {
      final curRoute = ModalRoute.of(cur.context!);
      if (curRoute != null && !identical(curRoute, route)) {
        // 焦点已逃到下层壳子（上一层看不见光标）：方向键先救回
        // 本域首项，不再任其在下层游走
        for (final c in _candidates()) {
          if (c.inScope) {
            c.node.requestFocus();
            break;
          }
        }
        return KeyEventResult.handled;
      }
      // 同路由顶栏/FAB 焦点：落入下方行序遍历统一管辖
    }
    // 域内项自带 onDirection（DsFocusable 早期处理器）时让它先行：
    // 本处理器只兜底无显式方向语义的原生按钮（横幅刷新/导入等）
    if (_hasDirectionHandler(cur)) return KeyEventResult.ignored;
    // 输入框（tab 内搜索条）同样走行序：ClearableTextField 自身
    // 兜底限最近 scope，搜索条按上到不了 TabBar；行序候选含
    // 输入框节点，左右同行、上下对位与其它项同口径。编辑键盘
    // 弹层打开时本页非顶层路由，上面已放行不抢
    // 行序遍历接管（含顶栏/FAB 焦点：cur 不在本域但同路由时同样
    // 走行序，防顶栏 SDK 全局几何跳到下层壳子/相邻 tab）。
    // 无落点（行边/首末行）也 handled 停住，绝不放行几何乱跳
    _orderedMove(dir);
    return KeyEventResult.handled;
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

  /// 域边界逃逸（注册表回调，DsFocusable onDirection 项到边界时
  /// 通知）：只许上下跨行对位，左右到行边停住不逃逸——旧几何
  /// 逃逸左右也逃、且候选含下层壳子，是「移到上一层」的根源
  bool _escape(TraversalDirection direction) {
    if (direction == TraversalDirection.left ||
        direction == TraversalDirection.right) {
      return false;
    }
    return _orderedMove(direction);
  }

  /// 行序遍历候选：本域节点 + 同路由顶栏/FAB 节点。相邻 tab
  /// （其它 PageFirstFocus 域内）与下层路由（壳子）节点一律排除；
  /// 同心重复节点（Tab InkWell 与内层 DsFocusBox 等）只留
  /// DsFocusable 可见框一份，防落点看不见
  List<_OrderedCandidate> _candidates() {
    final route = ModalRoute.of(context);
    final view = MediaQuery.maybeOf(context)?.size ?? Size.zero;
    final raw = <_OrderedCandidate>[];
    for (final n in FocusManager.instance.rootScope.traversalDescendants) {
      if (!n.canRequestFocus || n.skipTraversal || n.context == null) {
        continue;
      }
      // 最近 PageFirstFocus 祖先定归属：是本域 = tab 内容；是
      // 其它域 = 相邻 tab 预构建，排除；无 = 顶栏/FAB（须同路由，
      // 下层壳子节点路由不同排除）
      PageFirstFocus? owner;
      n.context!.visitAncestorElements((e) {
        if (e.widget is PageFirstFocus) {
          owner = e.widget as PageFirstFocus;
          return false;
        }
        return true;
      });
      final inScope = identical(owner, widget);
      if (owner != null && !inScope) continue;
      if (!inScope &&
          route != null &&
          !identical(ModalRoute.of(n.context!), route)) {
        continue;
      }
      final r = _rectOf(n);
      if (r == null || r.isEmpty) continue;
      // 顶栏/FAB 须在视口内；域内滚动内容允许屏外（横向 chips /
      // 纵向 cache 行，获焦滚入视野），但横向不得漂到相邻页位置
      if (view != Size.zero) {
        if (!inScope &&
            (r.right <= 0 ||
                r.bottom <= 0 ||
                r.left >= view.width ||
                r.top >= view.height)) {
          continue;
        }
        if (inScope &&
            (r.center.dx < -view.width || r.center.dx > view.width * 2)) {
          continue;
        }
      }
      raw.add(_OrderedCandidate(n, r, inScope, _isDsFocusableNode(n)));
    }
    // 同心去重：中心距 <12 的重复节点留 DsFocusable 份
    raw.sort((a, b) => (b.visible ? 1 : 0).compareTo(a.visible ? 1 : 0));
    final kept = <_OrderedCandidate>[];
    for (final c in raw) {
      final dup = kept.any((k) =>
          (k.rect.center - c.rect.center).distance < 12 &&
          k.inScope == c.inScope);
      if (!dup) kept.add(c);
    }
    kept.sort((a, b) {
      final dy = a.rect.center.dy.compareTo(b.rect.center.dy);
      return dy != 0 ? dy : a.rect.center.dx.compareTo(b.rect.center.dx);
    });
    return kept;
  }

  /// 行分组：纵向重叠过半或中心距 ≤18 视为同行，行内按 x 排序
  List<List<_OrderedCandidate>> _rows(List<_OrderedCandidate> cands) {
    final rows = <List<_OrderedCandidate>>[];
    for (final c in cands) {
      var placed = false;
      for (final row in rows) {
        final ref = row.first.rect;
        final overlap = (ref.bottom < c.rect.bottom ? ref.bottom : c.rect.bottom) -
            (ref.top > c.rect.top ? ref.top : c.rect.top);
        final minH = ref.height < c.rect.height ? ref.height : c.rect.height;
        if (overlap > minH * 0.5 ||
            (ref.center.dy - c.rect.center.dy).abs() <= 18) {
          row.add(c);
          placed = true;
          break;
        }
      }
      if (!placed) rows.add([c]);
    }
    for (final row in rows) {
      row.sort((a, b) => a.rect.center.dx.compareTo(b.rect.center.dx));
    }
    rows.sort((a, b) =>
        a.first.rect.center.dy.compareTo(b.first.rect.center.dy));
    return rows;
  }

  /// 行序移动：左右同行逐格（行边停住）；上下到相邻行内横向
  /// 最对位项（首末行停住）。返回是否真的移了焦
  bool _orderedMove(TraversalDirection dir) {
    if (!mounted || !widget.active) return false;
    final cur = FocusManager.instance.primaryFocus;
    if (cur == null) return false;
    final cands = _candidates();
    if (cands.isEmpty) return false;
    final rows = _rows(cands);
    // 当前项定位：本身在候选内取之；被去重的同心节点取同心份；
    // 都不在（顶栏裸项等）按最近中心锚定行列
    var rowIdx = -1;
    var colIdx = -1;
    for (var i = 0; i < rows.length && rowIdx < 0; i++) {
      for (var j = 0; j < rows[i].length; j++) {
        if (identical(rows[i][j].node, cur)) {
          rowIdx = i;
          colIdx = j;
          break;
        }
      }
    }
    final curRect = _rectOf(cur);
    if (rowIdx < 0) {
      if (curRect == null) return false;
      var bestDist = double.infinity;
      for (var i = 0; i < rows.length; i++) {
        for (var j = 0; j < rows[i].length; j++) {
          final d = (rows[i][j].rect.center - curRect.center).distance;
          if (d < bestDist) {
            bestDist = d;
            rowIdx = i;
            colIdx = j;
          }
        }
      }
      // 锚点不是当前焦点本身时，本次先落锚点（看得见的落点）
      rows[rowIdx][colIdx].node.requestFocus();
      return true;
    }
    final row = rows[rowIdx];
    final curCenter = row[colIdx].rect.center;
    _OrderedCandidate? target;
    switch (dir) {
      case TraversalDirection.left:
        if (colIdx > 0) target = row[colIdx - 1];
      case TraversalDirection.right:
        if (colIdx < row.length - 1) target = row[colIdx + 1];
      case TraversalDirection.up:
      case TraversalDirection.down:
        final next = dir == TraversalDirection.up ? rowIdx - 1 : rowIdx + 1;
        if (next >= 0 && next < rows.length) {
          var bestDx = double.infinity;
          for (final c in rows[next]) {
            final dx = (c.rect.center.dx - curCenter.dx).abs();
            if (dx < bestDx) {
              bestDx = dx;
              target = c;
            }
          }
        }
    }
    if (target == null) return false;
    target.node.requestFocus();
    debugPrint('[DSDEBUG] pageFirstFocus ordered dir=$dir '
        'to=${target.node.debugLabel}');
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
      // scope 级 Actions 兜底（自动化 Actions.invoke 派发不经早期
      // 键处理器）：同样走行序遍历，不回落 SDK 几何乱跳
      scope = Actions(
        actions: <Type, Action<Intent>>{
          DirectionalFocusIntent: _EscapeDirectionalAction(_orderedMove),
        },
        child: scope,
      );
    }
    return scope;
  }
}

/// 方向移动 Actions 兜底：行序遍历（左右同行、上下对位）
class _EscapeDirectionalAction extends DirectionalFocusAction {
  _EscapeDirectionalAction(this.onMove);

  final bool Function(TraversalDirection) onMove;

  @override
  void invoke(DirectionalFocusIntent intent) {
    onMove(intent.direction);
  }
}

/// 行序遍历候选（节点 + 全局 rect + 是否本域 + 是否可见焦点框）
class _OrderedCandidate {
  const _OrderedCandidate(this.node, this.rect, this.inScope, this.visible);

  final FocusNode node;
  final Rect rect;
  final bool inScope;
  final bool visible;
}
