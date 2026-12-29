import 'package:ds_player/pages/common/focus/ds_focus_scope.dart'
    show dsDirKeyLog, dsFocusNodeId, dsFocusNodeVisible;
import 'package:flutter/widgets.dart'
    show
        FocusManager,
        FocusNode,
        FocusScopeNode,
        Offset,
        Rect,
        RenderBox,
        TraversalDirection,
        WidgetsBinding;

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

/// 跨栏进入相邻分区时的落焦（v1.3.43 真机日志治理）：
/// 旧实现只按「矩形与域相交」过滤候选——LazyIndexedStack 保活页
/// 节点 rect 与激活页重叠、同样相交，遍历序首项/记忆项可能是保活
/// 页节点或顶栏图标（日志 entered=true 后焦点落顶栏 664,4，按下
/// 又回 Rail，内容区逐格进不去；focus=null 只是 debugLabel 在
/// release 恒 null 的误报）。新口径：
/// 1. 候选必须真可见（dsFocusNodeVisible：IndexedStack 激活页/
///    Offstage/Visibility/ExcludeFocus 全过滤）且中心在域内；
/// 2. 记忆项（focusedChild，含嵌套 scope 递归解析）真可见才用；
/// 3. 无记忆时按阅读序（行 top 分桶 → left）取首项——站源名/
///    分类首 chip/首卡，而非遍历序的顶栏图标；
/// 4. requestFocus 后校验 primaryFocus 真落上，失败顺位试下一
///    候选；全失败/无候选（加载骨架期）postFrame 重试至多 20 帧，
///    焦点已进域则停。日志记落焦目标标识+rect。
bool focusScopeMemoryOrFirst(FocusScopeNode scope) {
  if (_tryEnterScope(scope)) return true;
  _retryEnterScope(scope, 20);
  return false;
}

bool _tryEnterScope(FocusScopeNode scope) {
  final scopeRect = focusNodeRect(scope);
  bool usable(FocusNode n) {
    if (!n.canRequestFocus || n.skipTraversal || n.context == null) {
      return false;
    }
    if (!dsFocusNodeVisible(n)) return false;
    final r = focusNodeRect(n);
    if (r == null || r.isEmpty) return false;
    // 中心须在域内：半露的横滑 chip/滚出视口的卡不算落点
    if (scopeRect != null && !scopeRect.contains(r.center)) return false;
    return true;
  }

  final candidates =
      scope.traversalDescendants.where(usable).toList(growable: false);
  // 记忆项：focusedChild 可能是嵌套 scope，递归解析到叶子节点
  FocusNode? memory = scope.focusedChild;
  while (memory is FocusScopeNode) {
    memory = memory.focusedChild;
  }
  final ordered = <FocusNode>[
    if (memory != null && candidates.contains(memory)) memory,
    ...candidates.where((n) => !identical(n, memory)).toList()
      ..sort((a, b) {
        final ra = focusNodeRect(a)!;
        final rb = focusNodeRect(b)!;
        // 行分桶（8dp 容差）：同行取最左，异行取最上
        final rowA = (ra.top / 8).floor();
        final rowB = (rb.top / 8).floor();
        if (rowA != rowB) return rowA.compareTo(rowB);
        return ra.left.compareTo(rb.left);
      }),
  ];
  for (final node in ordered) {
    node.requestFocus();
    if (identical(FocusManager.instance.primaryFocus, node)) {
      dsDirKeyLog('enter scope target=${dsFocusNodeId(node)} '
          'memory=${identical(node, memory)} '
          'candidates=${candidates.length}');
      return true;
    }
  }
  dsDirKeyLog('enter scope failed candidates=${candidates.length} '
      'memory=${dsFocusNodeId(memory)}');
  return false;
}

void _retryEnterScope(FocusScopeNode scope, int framesLeft) {
  if (framesLeft <= 0) return;
  WidgetsBinding.instance.addPostFrameCallback((_) {
    if (scope.context == null) return;
    // 焦点已进域（用户已自行移入/数据到达后其它落焦生效）不抢
    if (isFocusWithinScope(scope)) return;
    if (_tryEnterScope(scope)) return;
    _retryEnterScope(scope, framesLeft - 1);
  });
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
