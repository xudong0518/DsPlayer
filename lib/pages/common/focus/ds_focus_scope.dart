import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/widgets.dart'
    show
        Actions,
        Action,
        BuildContext,
        DirectionalFocusAction,
        DirectionalFocusIntent,
        Element,
        ExcludeFocus,
        FocusManager,
        FocusNode,
        FocusScope,
        FocusScopeNode,
        IndexedStack,
        Intent,
        ModalRoute,
        Offstage,
        Offset,
        Rect,
        RenderBox,
        Size,
        State,
        StatefulWidget,
        TraversalDirection,
        Visibility,
        Widget;

/// 自有键层标记注册表（2026-12-30 #15 真机日志实锤）：
/// FocusNode.debugLabel 在 release 构建恒为 null（Flutter 文档明示），
/// tvfocus9 的「debugLabel 白名单让行」在真机 release 包永不命中——
/// Rail 项早期拦截不让行、右键被 dsDirectionalMove 几何吞掉报 none，
/// _onRailKey 的右进内容永远等不到键。键层身份改走本注册表
/// （Expando 挂节点，release 有效），debugLabel 只留作调试注释。
final _dsKeyLayerLabels = Expando<String>('dsKeyLayer');

/// 创建并标记自有键层节点（Rail/设置侧栏/播放器/阅读器/滚动区）
FocusNode dsKeyLayerNode(String label, {bool canRequestFocus = true}) {
  final node = FocusNode(canRequestFocus: canRequestFocus, debugLabel: label);
  _dsKeyLayerLabels[node] = label;
  return node;
}

/// 节点的键层标记（未标记返回 null；release 有效）
String? dsKeyLayerLabelOf(FocusNode? node) =>
    node == null ? null : _dsKeyLayerLabels[node];

/// 分区边界回调：返回 true = 已接管（焦点已交相邻分区）；false = 不接管，
/// 继续向外层 scope 的边界回调冒泡（如搜索键盘子域只接右、不接左，
/// 左边再冒泡到壳内容区 → 回 Rail）
typedef DsFocusBoundaryHandler = bool Function(TraversalDirection direction);

/// 分区边界注册表（2026-12-29 跨栏修复）：方向移动后焦点未变 = 已在
/// 域边界，通知最近的外层分区接管。
///
/// 为什么不用 Actions 层：焦点项 DsFocusable 自带 DirectionalFocusIntent
/// 的 Actions（最近者胜），scope 级 Actions 永远收不到边界事件——旧
/// onBoundary 因此是死代码，真机表现为「内容区到不了左导航、设置右列
/// 进不去」。改为 _DirectionalAction 移焦失败后主动查本表。
abstract final class DsFocusBoundary {
  static final _handlers = <FocusScopeNode, DsFocusBoundaryHandler>{};

  static void register(FocusScopeNode node, DsFocusBoundaryHandler handler) {
    _handlers[node] = handler;
  }

  static void unregister(FocusScopeNode node, DsFocusBoundaryHandler handler) {
    if (identical(_handlers[node], handler)) _handlers.remove(node);
  }

  /// [before] 是移焦前的焦点节点。焦点已变（域内移动成功）直接返回
  /// false；未变则沿祖先链找分区边界回调，逐层询问直到有人接管
  static bool notifyIfAtBoundary(
    FocusNode? before,
    TraversalDirection direction,
  ) {
    if (before == null) return false;
    if (!identical(before, FocusManager.instance.primaryFocus)) return false;
    for (final ancestor in before.ancestors) {
      if (ancestor is FocusScopeNode) {
        final handler = _handlers[ancestor];
        if (handler != null && handler(direction)) return true;
      }
    }
    return false;
  }
}

/// 分区焦点域（docs/ui/TV-FOCUS-NAV-DESIGN.md §五）：壳左栏/内容区/
/// 弹层各包一域，方向键默认只在域内移动（配合各自 FocusTraversalGroup）。
///
/// - [autofocus]：域挂载时把初始焦点交给域内首个 autofocus 控件
///   （「进入任何 tab 后焦点落在第一个可交互项」的落位机制）。
/// - [onBoundary]：焦点已在域边界、该方向域内无可聚焦项时回调方向，
///   供上层把焦点交给相邻分区（内容区最左再按左 → 左导航；
///   设置右列最左再按左 → 左菜单）。返回 false 向外层冒泡。
///
/// 无视觉、不接管触摸；触摸设备挂载同样无害（无方向键事件源）。
class DsFocusScope extends StatefulWidget {
  const DsFocusScope({
    super.key,
    required this.child,
    this.node,
    this.autofocus = false,
    this.onBoundary,
  });

  final Widget child;

  /// 外部持有的 scope 节点（壳页左栏/内容区需要程序化 requestFocus 时传入；
  /// 传 node 时生命周期归调用方 dispose）。null = 内部自建
  final FocusScopeNode? node;
  final bool autofocus;

  /// 焦点移出域边界时回调（方向 = 尝试离开的方向）
  final DsFocusBoundaryHandler? onBoundary;

  @override
  State<DsFocusScope> createState() => _DsFocusScopeState();
}

class _DsFocusScopeState extends State<DsFocusScope> {
  FocusScopeNode? _ownNode;

  FocusScopeNode get _node => widget.node ?? (_ownNode ??= FocusScopeNode());

  @override
  void initState() {
    super.initState();
    _register();
  }

  @override
  void didUpdateWidget(DsFocusScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.node != widget.node ||
        oldWidget.onBoundary != widget.onBoundary) {
      _unregister(oldWidget);
      _register();
    }
  }

  @override
  void dispose() {
    _unregister(widget);
    _ownNode?.dispose();
    super.dispose();
  }

  void _register() {
    final handler = widget.onBoundary;
    if (handler != null) DsFocusBoundary.register(_node, handler);
  }

  void _unregister(DsFocusScope w) {
    final handler = w.onBoundary;
    if (handler != null) {
      DsFocusBoundary.unregister(w.node ?? _node, handler);
    }
  }

  @override
  Widget build(BuildContext context) {
    Widget scope = FocusScope(
      node: _node,
      autofocus: widget.autofocus,
      child: widget.child,
    );
    final onBoundary = widget.onBoundary;
    if (onBoundary != null) {
      // 非 DsFocusable 焦点项（原生按钮等）走 WidgetsApp 默认
      // DirectionalFocusAction：scope 级 Actions 是最近者，在此兜底
      // 边界通知；DsFocusable 路径走 DsFocusBoundary 注册表，不双发
      scope = Actions(
        actions: <Type, Action<Intent>>{
          DirectionalFocusIntent: _BoundaryDirectionalAction(onBoundary),
        },
        child: scope,
      );
    }
    return scope;
  }
}

/// 方向移动后焦点未变 = 已在域边界（SDK 几何查找失败），交上层分区接管
class _BoundaryDirectionalAction extends DirectionalFocusAction {
  _BoundaryDirectionalAction(this.onBoundary);

  final DsFocusBoundaryHandler onBoundary;

  @override
  void invoke(DirectionalFocusIntent intent) {
    final before = FocusManager.instance.primaryFocus;
    // 原生焦点项同样走对称最近邻（2026-12-29 #13 回归治理）：SDK
    // 几何遍历候选含保活页重叠节点，右移一步落到看不见节点后
    // 全键看似卡死；dsDirectionalMove 内含边界通知，不双发
    if (before != null && dsDirectionalMove(before, intent.direction)) {
      return;
    }
    if (identical(before, FocusManager.instance.primaryFocus)) {
      onBoundary(intent.direction);
    }
  }
}


/// 焦点节点全局 rect（无渲染对象/未布局返回 null）
Rect? dsFocusRectOf(FocusNode? node) {
  final ro = node?.context?.findRenderObject();
  if (ro is! RenderBox || !ro.hasSize || !ro.attached) return null;
  return ro.localToGlobal(Offset.zero) & ro.size;
}

/// 节点是否真可见：Offstage/Visibility 隐藏、ExcludeFocus、以及
/// IndexedStack 非激活页（壳 LazyIndexedStack 保活各 tab，非激活页
/// 节点 rect 与激活页重叠且 canRequestFocus 仍为 true——SDK 几何
/// 遍历会把焦点送到看不见的保活页节点，表象「左移不动/光标消失」，
/// 2026-12-29 点播 chips 真机实锤）一律排除
bool dsFocusNodeVisible(FocusNode node) =>
    dsFocusNodeInvisibleReason(node) == null;

/// 不可见原因（null = 真可见）：落焦候选逐环节计数日志用——
/// v1.3.44 真机 candidates=0 时旧日志无法区分是 IndexedStack
/// 误判、Visibility/ExcludeFocus 祖先还是域 rect 中心判定滤光，
/// 逐轮猜测打补丁的根源。原因分类与判定口径同源一处。
String? dsFocusNodeInvisibleReason(FocusNode node) {
  final ctx = node.context;
  if (ctx == null) return 'noContext';
  Element? child = ctx as Element;
  String? reason;
  ctx.visitAncestorElements((e) {
    final w = e.widget;
    if (w is Offstage && w.offstage) reason = 'offstage';
    if (w is Visibility && !w.visible) reason = 'visibility';
    if (w is ExcludeFocus && w.excluding) reason = 'excludeFocus';
    if (w is IndexedStack && w.index != null && child != null) {
      var idx = -1;
      var i = 0;
      e.visitChildElements((c) {
        if (identical(c, child)) idx = i;
        i++;
      });
      if (idx >= 0 && idx != w.index) reason = 'indexedStack';
    }
    child = e;
    return reason == null;
  });
  return reason;
}

/// 对称最近邻方向移焦（2026-12-29 全局左移失效治理）：左右只在
/// 同行（纵向重叠或中心距 ≤24）内取横向最近者，上下取相邻行
/// 横向最对位者。替代 SDK DirectionalFocus 几何遍历——其候选含
/// 保活页/相邻页重叠节点且方向不对称（右移正常、左移落到看不见
/// 的重叠节点或无落点触发边界误跳），chips/插件卡按钮行/模块卡
/// 按钮行三处真机同病。行边/首末行无候选返回 null，由调用方走
/// 边界通知（跨栏）或停住。
abstract final class DsDirectionalGeometry {
  static FocusNode? nearest(
    FocusNode cur,
    TraversalDirection dir,
    Iterable<FocusNode> candidates, {
    Size viewport = Size.zero,
  }) {
    final curRect = dsFocusRectOf(cur);
    if (curRect == null) return null;
    FocusNode? best;
    var bestScore = double.infinity;
    for (final n in candidates) {
      if (identical(n, cur) || !n.canRequestFocus || n.skipTraversal) {
        continue;
      }
      if (!dsFocusNodeVisible(n)) continue;
      final r = dsFocusRectOf(n);
      if (r == null || r.isEmpty) continue;
      if (viewport != Size.zero &&
          (r.right <= 0 ||
              r.bottom <= 0 ||
              r.left >= viewport.width ||
              r.top >= viewport.height)) {
        continue;
      }
      final dx = r.center.dx - curRect.center.dx;
      final dy = r.center.dy - curRect.center.dy;
      final overlapY =
          (curRect.bottom < r.bottom ? curRect.bottom : r.bottom) -
          (curRect.top > r.top ? curRect.top : r.top);
      double? score;
      switch (dir) {
        case TraversalDirection.left:
        case TraversalDirection.right:
          // 同行逐格：须整项在该侧（防重叠大项截胡）且纵向重叠
          final aside = dir == TraversalDirection.left
              ? r.right <= curRect.left + 4
              : r.left >= curRect.right - 4;
          if (!aside) break;
          if (overlapY <= 0 && dy.abs() > 24) break;
          final gap = dir == TraversalDirection.left
              ? curRect.left - r.right
              : r.left - curRect.right;
          score =
              (gap > 0 ? gap : 0) + dy.abs() * 2 + (overlapY <= 0 ? 1000 : 0);
        case TraversalDirection.up:
        case TraversalDirection.down:
          // 相邻行对位：须整项在上/下方，行距优先（最近一行先胜，
          // 行内再取横向最对位；dx 再大也落该行，如开关行单项）
          final aside = dir == TraversalDirection.up
              ? r.bottom <= curRect.top + 4
              : r.top >= curRect.bottom - 4;
          if (!aside) break;
          final gap = dir == TraversalDirection.up
              ? curRect.top - r.bottom
              : r.top - curRect.bottom;
          score = (gap > 0 ? gap : 0) * 10 + dx.abs() * 0.5;
      }
      if (score != null && score < bestScore) {
        bestScore = score;
        best = n;
      }
    }
    return best;
  }
}

/// 统一方向移焦：最近 scope 内最近邻 → 边界通知（跨栏接管）→
/// 全树视口内最近邻（Rail/设置侧栏按右进内容区等跨 scope 场景，
/// 限同路由+视口内防相邻页/下层路由截胡）。返回是否已移焦/接管；
/// false = 行边/首末行停住（调用方 handled 不放行 SDK 几何乱跳）
/// 方向键诊断日志（2026-12-29 主人要求：按键此前无日志可导出）：
/// [dirKey] 方向 当前节点标识/rect → 落点标识/rect 或无落点
/// 原因。只记节点 debugLabel/控件类型与几何，不含用户内容；
/// 同键 800ms 内节流防长按刷屏
/// 节点标识（键层标记/类型@rect，release 有效；debugLabel 在
/// release 恒 null，日志勿再直接打印它——v1.3.43 真机日志
/// `entered=true focus=null` 即此误报，焦点其实已落顶栏图标）
String dsFocusNodeId(FocusNode? n) {
  if (n == null) return 'null';
  final label = dsKeyLayerLabelOf(n) ?? n.debugLabel;
  final type = n.context?.widget.runtimeType;
  final r = dsFocusRectOf(n);
  final rect = r == null
      ? '?'
      : '${r.left.round()},${r.top.round()} ${r.width.round()}x${r.height.round()}';
  return '${label ?? type}@$rect';
}

DateTime? _dsDirLogAt;
String? _dsDirLogLast;

void dsDirKeyLog(String msg) {
  final now = DateTime.now();
  if (msg == _dsDirLogLast &&
      _dsDirLogAt != null &&
      now.difference(_dsDirLogAt!) < const Duration(milliseconds: 800)) {
    return;
  }
  _dsDirLogLast = msg;
  _dsDirLogAt = now;
  debugPrint('[dirKey] $msg');
}

bool dsDirectionalMove(
  FocusNode cur,
  TraversalDirection dir, {
  Size viewport = Size.zero,
}) {
  FocusScopeNode? scope;
  for (final a in cur.ancestors) {
    if (a is FocusScopeNode) {
      scope = a;
      break;
    }
  }
  final inScope = scope == null
      ? null
      : DsDirectionalGeometry.nearest(cur, dir, scope.traversalDescendants);
  if (inScope != null) {
    dsDirKeyLog('$dir ${dsFocusNodeId(cur)} -> ${dsFocusNodeId(inScope)}');
    inScope.requestFocus();
    return true;
  }
  if (DsFocusBoundary.notifyIfAtBoundary(cur, dir)) {
    dsDirKeyLog(
        '$dir ${dsFocusNodeId(cur)} -> boundary ${dsFocusNodeId(FocusManager.instance.primaryFocus)}');
    return true;
  }
  final route = cur.context == null ? null : ModalRoute.of(cur.context!);
  var rootTotal = 0, routeFiltered = 0, invisible = 0;
  final rootCandidates = <FocusNode>[];
  for (final n in FocusManager.instance.rootScope.traversalDescendants) {
    rootTotal++;
    if (route != null &&
        n.context != null &&
        !identical(ModalRoute.of(n.context!), route)) {
      routeFiltered++;
      continue;
    }
    if (!dsFocusNodeVisible(n)) invisible++;
    rootCandidates.add(n);
  }
  final root = DsDirectionalGeometry.nearest(
    cur,
    dir,
    rootCandidates,
    viewport: viewport,
  );
  if (root != null) {
    dsDirKeyLog('$dir ${dsFocusNodeId(cur)} -> root ${dsFocusNodeId(root)}');
    root.requestFocus();
    return true;
  }
  dsDirKeyLog('$dir ${dsFocusNodeId(cur)} -> none '
      '(scope=${scope?.debugLabel} curVisible=${dsFocusNodeVisible(cur)} '
      'rootTotal=$rootTotal routeFiltered=$routeFiltered '
      'invisible=$invisible)');
  return false;
}
