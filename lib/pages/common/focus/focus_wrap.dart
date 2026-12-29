import 'package:flutter/widgets.dart'
    show
        FocusManager,
        FocusNode,
        FocusScopeNode,
        Offset,
        Rect,
        RenderBox,
        TraversalDirection;

/// 判断当前主焦点是否位于 [scope] 域内（沿祖先链查）。
/// 返回键分层（内容区→回侧栏 / 侧栏→退出）与域键拦截共用
bool isFocusWithinScope(FocusScopeNode scope) {
  final focus = FocusManager.instance.primaryFocus;
  return focus != null && focus.ancestors.contains(scope);
}

/// 域内线性焦点前进/后退，端点回绕（Rail 上下循环、播放器控制栏左右
/// 循环共用语义）。线性序 = [scope] 的 traversalDescendants（树序 = 视觉
/// 读序）；当前焦点不在域内时兜底落到首/末项。
void moveFocusWrapInScope(FocusScopeNode scope, {required bool forward}) {
  final current = FocusManager.instance.primaryFocus;
  final nodes = scope.traversalDescendants
      .where((n) => n.canRequestFocus && !n.skipTraversal)
      .toList();
  if (nodes.isEmpty) return;
  final i = current == null ? -1 : nodes.indexOf(current);
  if (i < 0) {
    (forward ? nodes.first : nodes.last).requestFocus();
    return;
  }
  // Dart % 恒非负：首项再上 = 末项，末项再下 = 首项
  nodes[(i + (forward ? 1 : -1)) % nodes.length].requestFocus();
}

/// 节点在屏幕上的矩形（未挂载/未布局返回 null）
Rect? focusNodeRect(FocusNode node) {
  final context = node.context;
  if (context == null) return null;
  final render = context.findRenderObject();
  if (render is! RenderBox || !render.hasSize) return null;
  return render.localToGlobal(Offset.zero) & render.size;
}

/// 跨栏进入相邻分区时的落焦：优先该域上次焦点（focusedChild 记忆，
/// 且矩形与域矩形相交才算当前页可见项——防 LazyIndexedStack/TabBarView
/// 里其它页的旧节点冒充），否则遍历序首项。成功返回 true
bool focusScopeMemoryOrFirst(FocusScopeNode scope) {
  final memory = scope.focusedChild;
  if (memory != null &&
      memory.canRequestFocus &&
      !memory.skipTraversal &&
      memory.context != null) {
    final scopeRect = focusNodeRect(scope);
    final memoryRect = focusNodeRect(memory);
    if (scopeRect == null ||
        (memoryRect != null && memoryRect.overlaps(scopeRect))) {
      memory.requestFocus();
      return true;
    }
  }
  final nodes = scope.traversalDescendants
      .where((n) => n.canRequestFocus && !n.skipTraversal && n.context != null)
      .toList();
  // 首项同样要可见：多页同挂时遍历序首项可能是隐藏页的节点，
  // 按矩形与域相交过滤后取第一个；全过滤掉则退回遍历序首项
  final scopeRect = focusNodeRect(scope);
  if (scopeRect != null) {
    for (final node in nodes) {
      final rect = focusNodeRect(node);
      if (rect != null && rect.overlaps(scopeRect)) {
        node.requestFocus();
        return true;
      }
    }
  }
  if (nodes.isEmpty) return false;
  nodes.first.requestFocus();
  return true;
}

/// 子域几何逃逸：焦点困在子 scope（如搜索页自绘键盘）内、该方向域内
/// 无候选时，在根域里按几何找该方向最近的可聚焦节点（排除子域内节点）。
/// 找到并聚焦返回 true。评分：主轴距离 + 副轴偏移×2（对齐优先）
bool focusGeometricEscape(FocusScopeNode fromScope, TraversalDirection dir) {
  final current = FocusManager.instance.primaryFocus;
  if (current == null) return false;
  final from = focusNodeRect(current);
  if (from == null) return false;
  final root = FocusManager.instance.rootScope;
  FocusNode? best;
  var bestScore = double.infinity;
  for (final node in root.traversalDescendants) {
    if (!node.canRequestFocus || node.skipTraversal) continue;
    if (node.ancestors.contains(fromScope)) continue;
    final rect = focusNodeRect(node);
    if (rect == null || rect.isEmpty) continue;
    final dx = rect.center.dx - from.center.dx;
    final dy = rect.center.dy - from.center.dy;
    final (main, cross) = switch (dir) {
      TraversalDirection.left => (-dx, dy.abs()),
      TraversalDirection.right => (dx, dy.abs()),
      TraversalDirection.up => (-dy, dx.abs()),
      TraversalDirection.down => (dy, dx.abs()),
    };
    if (main <= 0) continue;
    final score = main + cross * 2;
    if (score < bestScore) {
      bestScore = score;
      best = node;
    }
  }
  if (best == null) return false;
  best.requestFocus();
  return true;
}
