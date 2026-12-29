import 'package:flutter/widgets.dart'
    show
        Actions,
        Action,
        BuildContext,
        DirectionalFocusAction,
        DirectionalFocusIntent,
        FocusManager,
        FocusNode,
        FocusScope,
        FocusScopeNode,
        Intent,
        State,
        StatefulWidget,
        TraversalDirection,
        Widget;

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
    super.invoke(intent);
    if (identical(before, FocusManager.instance.primaryFocus)) {
      onBoundary(intent.direction);
    }
  }
}
