import 'dart:async' show scheduleMicrotask;

import 'package:ds_player/pages/common/focus/ds_focus_scope.dart'
    show dsDirKeyLog, dsFocusNodeId, dsFocusNodeInvisibleReason;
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
  // descendants 而非 traversalDescendants：后者只递归 scope 子树，
  // 普通 Focus 容器下的项会漏（落焦审计同病，见 focusScopeMemoryOrFirst）
  final nodes = scope.descendants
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

/// 跨栏进入相邻分区时的落焦（全面审计定稿，2026-12-30 v1.3.44
/// 真机日志 `enter scope failed candidates=0` 后 Rail 右进恒
/// entered=false 卡死）：
/// 审计结论（焦点链全貌）：
/// 1. 候选源用 traversalDescendants 是盲区：它只递归 FocusScopeNode
///    子树，普通 Focus 容器（滚动区 dsScrollKey 键层 canRequestFocus
///    =false、播放器/阅读器键层）之下的节点全不在候选——网格卡片
///    类节点天然缺席。改 scope.descendants（焦点树全后代）。
/// 2. 过滤是单级全有全无：真可见+中心在域内任一误判（保活页
///    IndexedStack 索引、Visibility/ExcludeFocus 祖先、域 rect、
///    滚动区屏外中心）即候选归零、entered=false 无兜底，用户
///    反复右键无效。改分级放宽，任一级有候选即落焦：
///    L0 真可见+中心在域内（正常口径，防保活页/顶栏截胡）
///    L1 真可见+矩形与域相交（半露 chip/大卡中心出域）
///    L2 真可见+有 rect（滚动屏外项，获焦滚入视野）
///    L3 可聚焦+中心在域内（可见判定误杀激活页时兜底）
///    L4 可聚焦+有 rect（最后兜底：只要域内有可聚焦节点，
///       绝不 entered=false 卡死）
/// 3. 每级内记忆项优先（嵌套 scope 递归解析），余按阅读序
///    （行 top 分桶 → left）；只请求一个候选、微任务后校验
///    primaryFocus，失败才顺位下一候选（requestFocus 微任务
///    生效，同步校验恒失败——v1.3.45 日志实锤，见
///    _requestEnterCandidate）。
/// 4. 日志逐环节计数（total/不可聚焦/不可见分因/无 rect/中心
///    出域/相交外 + 命中 level），下轮真机日志可直接定位滤光
///    环节，不再猜。
bool focusScopeMemoryOrFirst(FocusScopeNode scope) {
  if (_tryEnterScope(scope)) return true;
  _retryEnterScope(scope, 20);
  return false;
}

/// 候选有序表（L0→L4、级内记忆优先+阅读序）与逐环节计数；
/// 无候选返回空表（数据未到，调用方 postFrame 重试）
({List<({FocusNode node, int level})> ordered, String stats, FocusNode? memory})
    _enterCandidates(FocusScopeNode scope) {
  final scopeRect = focusNodeRect(scope);
  FocusNode? memory = scope.focusedChild;
  while (memory is FocusScopeNode) {
    memory = memory.focusedChild;
  }
  var total = 0, notFocusable = 0, noRect = 0;
  var centerOut = 0, intersectOut = 0;
  final invisible = <String, int>{};
  final levels = List.generate(5, (_) => <FocusNode>[]);
  for (final n in scope.descendants) {
    total++;
    if (!n.canRequestFocus || n.skipTraversal || n.context == null) {
      notFocusable++;
      continue;
    }
    final r = focusNodeRect(n);
    if (r == null || r.isEmpty) {
      noRect++;
      continue;
    }
    final reason = dsFocusNodeInvisibleReason(n);
    if (reason != null) invisible[reason] = (invisible[reason] ?? 0) + 1;
    final centerIn = scopeRect == null || scopeRect.contains(r.center);
    final intersects = scopeRect == null || scopeRect.overlaps(r);
    if (!centerIn) centerOut++;
    if (!intersects) intersectOut++;
    final level = switch ((reason == null, centerIn, intersects)) {
      (true, true, _) => 0,
      (true, false, true) => 1,
      (true, false, false) => 2,
      (false, true, _) => 3,
      (false, false, _) => 4,
    };
    levels[level].add(n);
  }
  final rectText = scopeRect == null
      ? 'null'
      : '${scopeRect.left.round()},${scopeRect.top.round()} '
          '${scopeRect.width.round()}x${scopeRect.height.round()}';
  final stats = 'total=$total notFocusable=$notFocusable '
      'invisible=$invisible noRect=$noRect centerOut=$centerOut '
      'intersectOut=$intersectOut scopeRect=$rectText '
      'levels=${levels.map((l) => l.length).join('/')}';
  final ordered = <({FocusNode node, int level})>[];
  for (var level = 0; level < levels.length; level++) {
    final bucket = levels[level];
    if (bucket.isEmpty) continue;
    final sorted = <FocusNode>[
      if (memory != null && bucket.contains(memory)) memory,
      ...bucket.where((n) => !identical(n, memory)).toList()
        ..sort((a, b) {
          final ra = focusNodeRect(a)!;
          final rb = focusNodeRect(b)!;
          final rowA = (ra.top / 8).floor();
          final rowB = (rb.top / 8).floor();
          if (rowA != rowB) return rowA.compareTo(rowB);
          return ra.left.compareTo(rb.left);
        }),
    ];
    ordered.addAll(sorted.map((n) => (node: n, level: level)));
  }
  return (ordered: ordered, stats: stats, memory: memory);
}

bool _tryEnterScope(FocusScopeNode scope) {
  final (:ordered, :stats, :memory) = _enterCandidates(scope);
  if (ordered.isEmpty) {
    dsDirKeyLog('enter scope failed memory=${dsFocusNodeId(memory)} $stats');
    return false;
  }
  _requestEnterCandidate(scope, ordered, 0, stats, memory);
  return true;
}

/// 只请求一个候选，微任务后校验落点，失败才顺位下一个。
///
/// ⚠️ requestFocus 不立等生效：FocusManager 只把节点记为
/// _markedForFocus，scheduleMicrotask 后 _applyFocusChange 才
/// 更新 primaryFocus（SDK focus_manager.dart 实证）。旧写法
/// requestFocus 后同步 identical(primaryFocus, node) 校验恒
/// 失败，循环把全部候选逐个请求一遍——最后请求的候选在
/// 微任务里胜出，焦点落到阅读序末位卡片（v1.3.45 日志：
/// entered=false 后焦点出现在最右卡 655,87），且 entered
/// 误报 false。校验必须异步，请求必须单发。
void _requestEnterCandidate(
  FocusScopeNode scope,
  List<({FocusNode node, int level})> ordered,
  int index,
  String stats,
  FocusNode? memory,
) {
  if (index >= ordered.length) {
    dsDirKeyLog('enter scope failed allCandidates '
        'memory=${dsFocusNodeId(memory)} $stats');
    return;
  }
  final (:node, :level) = ordered[index];
  node.requestFocus();
  scheduleMicrotask(() {
    if (identical(FocusManager.instance.primaryFocus, node)) {
      dsDirKeyLog('enter scope target=${dsFocusNodeId(node)} '
          'level=$level memory=${identical(node, memory)} $stats');
      return;
    }
    // 焦点已进域（用户自行移入/其它落焦生效）不抢、不顺位
    if (isFocusWithinScope(scope)) return;
    dsDirKeyLog('enter scope candidate failed '
        'target=${dsFocusNodeId(node)} level=$level '
        'canRequestFocus=${node.canRequestFocus} '
        'hasContext=${node.context != null} '
        'primary=${dsFocusNodeId(FocusManager.instance.primaryFocus)}');
    _requestEnterCandidate(scope, ordered, index + 1, stats, memory);
  });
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
