import 'package:flutter/widgets.dart'
    show FocusManager, FocusNode, FocusScopeNode;

/// 焦点记忆（遥控 P1 基建）：按页面 key 保存/恢复焦点位置，供「列表 →
/// 详情 → 返回列表恢复原焦点」类场景接入。纯内存、不落盘（进程重启
/// 焦点记忆无意义），不改 DsFocusable 既有行为。
///
/// 用法（索引式，适合网格/列表——节点随 item 重建，记索引最稳）：
/// ```dart
/// // 焦点变化时记录（DsFocusable.onFocusChange 或列表选中回调里）
/// FocusMemory.rememberIndex('vod.grid', index);
/// // 返回列表页、首帧后恢复（nodes 为当前列表项的 FocusNode 表，
/// // 与 DsFocusable.focusNode 注入的同一批节点）
/// WidgetsBinding.instance.addPostFrameCallback((_) {
///   FocusMemory.restore('vod.grid', nodes: _itemNodes, fallback: _firstNode);
/// });
/// ```
///
/// 用法（节点式，适合节点长-lived 的工具行/侧栏）：
/// ```dart
/// FocusMemory.rememberCurrent('detail.tools'); // 离开前记当前焦点
/// FocusMemory.restore('detail.tools');          // 回来时恢复
/// ```
///
/// key 命名建议 `<页面>.<区域>`（同 UiActions id 风格），各页自管，
/// 页面彻底销毁且不再回来时可 [forget]，不调也只是占一条小记录。
abstract final class FocusMemory {
  static final Map<String, _FocusMemoryEntry> _entries =
      <String, _FocusMemoryEntry>{};

  /// 记录 [key] 区域的焦点索引（列表/网格第几项）。
  static void rememberIndex(String key, int index) {
    (_entries[key] ??= _FocusMemoryEntry()).index = index;
  }

  /// 记录 [key] 区域的焦点节点。弱引用持有：节点被页面 dispose 后
  /// 自动失效，[restore] 不会把焦点送到已销毁节点上。
  static void rememberNode(String key, FocusNode node) {
    (_entries[key] ??= _FocusMemoryEntry()).node = WeakReference(node);
  }

  /// 记录当前主焦点节点到 [key]（离开页面/打开弹层前调用）。
  /// 当前无焦点或焦点在 FocusScope 本身上时不记录（scope 不是可恢复
  /// 的落点，恢复它等于没恢复）。
  static void rememberCurrent(String key) {
    final current = FocusManager.instance.primaryFocus;
    if (current == null || current is FocusScopeNode) return;
    rememberNode(key, current);
  }

  /// [key] 记住的索引；未记过返回 null。
  static int? indexOf(String key) => _entries[key]?.index;

  /// 恢复 [key] 记住的焦点，成功送达返回 true。优先级：
  /// 1. 记住的节点（仍挂载且可聚焦时）；
  /// 2. [nodes] 中记住索引处（越界钳制到末项；该项不可聚焦时向后、
  ///    再向前找最近可聚焦项——列表数据变少/项被禁用时不丢焦点）；
  /// 3. [fallback]（页面首个可聚焦项等兜底落点）。
  /// 三者皆不可用返回 false，调用方自行决定（如走壳子 Rail 回焦）。
  static bool restore(
    String key, {
    List<FocusNode>? nodes,
    FocusNode? fallback,
  }) {
    final entry = _entries[key];
    final remembered = entry?.node?.target;
    if (_tryFocus(remembered)) return true;
    final index = entry?.index;
    if (nodes != null && nodes.isNotEmpty && index != null) {
      final start = index.clamp(0, nodes.length - 1);
      for (var i = start; i < nodes.length; i++) {
        if (_tryFocus(nodes[i])) return true;
      }
      for (var i = start - 1; i >= 0; i--) {
        if (_tryFocus(nodes[i])) return true;
      }
    }
    return _tryFocus(fallback);
  }

  /// 清除 [key] 的记忆（页面语义重置、换分类回首项等）。
  static void forget(String key) => _entries.remove(key);

  /// 清除全部记忆（单测隔离用；业务代码勿调，会抹掉其它页的落点）。
  static void clear() => _entries.clear();

  /// 节点仍挂载（context 非空）且可请求焦点才送焦；已 dispose 的
  /// 节点 context 为 null，直接跳过不抛错。
  static bool _tryFocus(FocusNode? node) {
    if (node == null || node.context == null || !node.canRequestFocus) {
      return false;
    }
    node.requestFocus();
    return true;
  }
}

class _FocusMemoryEntry {
  int? index;
  WeakReference<FocusNode>? node;
}
