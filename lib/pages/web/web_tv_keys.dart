import 'dart:async' show unawaited;

import 'package:ds_player/pages/common/focus/ds_focus_scope.dart';
import 'package:ds_player/utils/platform_utils.dart';
import 'package:ds_player/utils/tv_keys.dart';
import 'package:flutter/services.dart' show KeyDownEvent, KeyEvent;
import 'package:flutter/widgets.dart'
    show
        BuildContext,
        Focus,
        FocusNode,
        KeyEventResult,
        StatelessWidget,
        TraversalDirection,
        Widget;
import 'package:flutter_inappwebview/flutter_inappwebview.dart' as iaw;

/// 遥控键 → 页面 KeyboardEvent 的 key 名（纯函数，`test/web_tv_keys_test.dart`
/// 直调）。返回 null = 不转发：**BACK/菜单等键一律交回宿主**原有语义
/// （路由 pop / 壳子分层），WebView 页不抢。
String? webTvKeyName(KeyEvent event) {
  // KeyRepeatEvent 是 KeyDownEvent 子类 → 长按连发天然走同一路径
  if (event is! KeyDownEvent) return null;
  final k = event.logicalKey;
  if (TvKeys.isOk(k)) return 'Enter'; // select/enter/gameButtonA 三键同义
  if (TvKeys.isUp(k)) return 'ArrowUp';
  if (TvKeys.isDown(k)) return 'ArrowDown';
  if (TvKeys.isLeft(k)) return 'ArrowLeft';
  if (TvKeys.isRight(k)) return 'ArrowRight';
  return null;
}

/// 键名 → Flutter 遍历方向（非方向键 = null）：页面未消费该方向时据此把
/// 焦点移出 WebView，防「焦点被困死在 WebView 里」
TraversalDirection? webTvTraversalOf(String key) => switch (key) {
      'ArrowUp' => TraversalDirection.up,
      'ArrowDown' => TraversalDirection.down,
      'ArrowLeft' => TraversalDirection.left,
      'ArrowRight' => TraversalDirection.right,
      _ => null,
    };

/// 合成 keydown 派发脚本（纯函数，契约测试直调断言）。
///
/// 派发目标 = `document.activeElement`（页面内已用 `tabindex` + focus()
/// 落过焦点时就是该元素；搜索框等原生控件的既有 keydown 逻辑照常触发）。
/// 回执：1 = 已处理（页面 preventDefault 且焦点已动 / 壳子空间兜底
/// 已移焦 / 兜底元素 Enter 已 click）；0 = 未消费（交回 Flutter 遍历
/// 与跨栏边界）；-1 = 异常。
///
/// 空间兜底（2026-12-29 真机实锤）：部分 Web 源页方向键 handler 无条件
/// preventDefault 却移不动焦点（酷我音乐底部播放条：标题区按右到不了
/// 暂停/关闭、按左回不了左导航）——旧口径「preventDefault=已消费」
/// 让壳子误判、焦点焊死。新口径左右键派发后核 activeElement 是否
/// 真的变了：没变且当前有真实 DOM 焦点时，壳子按几何找同行最近的
/// 可点元素移焦（语义控件优先，cursor:pointer 小按钮次之，封面/
/// 横幅等大块不算）；找不到回 0，Flutter 遍历无候选即触发跨栏
/// （左 → 壳左导航）。输入框光标未到边缘时不兜底（左右移光标语义
/// 保留），到边缘才移焦。上下键不兜底（页面滚动语义优先）。
/// 兜底落焦元素打 data-ds-tv-fallback 标记：Enter 时页面未消费则
/// 壳子补 click（合成 keydown 不产生原生 click，页面导航脚本不认
/// 兜底焦点的 Enter 时暂停/关闭按不动）。
String webTvDispatchJs(String key) => '''
(function(){
  try{
    var key = '$key';
    var t = document.activeElement || document.body || document.documentElement;
    var ev = new KeyboardEvent('keydown',
      {key:key,code:key,bubbles:true,cancelable:true});
    var prevented = !t.dispatchEvent(ev);
    if(key === 'Enter'){
      if(!prevented && t.getAttribute &&
          t.getAttribute('data-ds-tv-fallback') === '1'){
        t.click();
        return 1;
      }
      return prevented ? 1 : 0;
    }
    if(key !== 'ArrowLeft' && key !== 'ArrowRight'){
      return prevented ? 1 : 0;
    }
    if(document.activeElement !== t) return 1;
    if(!t || t === document.body || t === document.documentElement){
      return prevented ? 1 : 0;
    }
    var tag = (t.tagName || '').toLowerCase();
    if(tag === 'select') return prevented ? 1 : 0;
    if(tag === 'input' || tag === 'textarea' || t.isContentEditable){
      var s = t.selectionStart, e = t.selectionEnd;
      var len = (t.value || '').length;
      if(key === 'ArrowLeft' && s != null && s > 0) return 1;
      if(key === 'ArrowRight' && e != null && e < len) return 1;
    }
    var r = t.getBoundingClientRect();
    if(!r.width || !r.height) return prevented ? 1 : 0;
    var right = key === 'ArrowRight';
    var seen = new Set();
    var best = null, bestScore = 1e18;
    function consider(el, semantic){
      if(!el || el === t || seen.has(el)) return;
      seen.add(el);
      if(t.contains(el) || el.contains(t)) return;
      if(el.disabled) return;
      var cs = getComputedStyle(el);
      if(cs.display === 'none' || cs.visibility === 'hidden') return;
      var b = el.getBoundingClientRect();
      if(b.width < 8 || b.height < 8) return;
      if(!semantic && (b.width > 96 || b.height > 96)) return;
      var gap = right ? b.left - r.right : r.left - b.right;
      if(gap < -4) return;
      var overlap = Math.min(r.bottom, b.bottom) - Math.max(r.top, b.top);
      var cy = Math.abs((r.top + r.bottom) / 2 - (b.top + b.bottom) / 2);
      if(overlap <= 0 && cy > Math.max(r.height, b.height)) return;
      var score = Math.max(gap, 0) + cy * 2 + (semantic ? 0 : 40);
      if(score < bestScore){ bestScore = score; best = el; }
    }
    document.querySelectorAll(
      'button,a[href],input,select,textarea,[tabindex],[role="button"],[onclick]'
    ).forEach(function(el){ consider(el, true); });
    var all = document.querySelectorAll('div,span,i');
    if(all.length <= 3000){
      for(var i = 0; i < all.length; i++){
        if(getComputedStyle(all[i]).cursor === 'pointer'){
          consider(all[i], false);
        }
      }
    }
    if(!best) return 0;
    var btag = (best.tagName || '').toLowerCase();
    if(!best.hasAttribute('tabindex') &&
        ['button','a','input','select','textarea'].indexOf(btag) < 0){
      best.setAttribute('tabindex', '-1');
    }
    best.setAttribute('data-ds-tv-fallback', '1');
    best.focus();
    return document.activeElement === best ? 1 : 0;
  }catch(e){ return -1; }
})()
''';

/// WebView 遥控按键转发层（WebPane / WebFullscreenPage 两处 WebView 宿主用）。
///
/// 背景（docs/web/WEB-SOURCE-DESIGN.md §九 的补齐）：D-pad 焦点导航由源页面
/// 自实现（tabindex + 焦点样式），前提是 keydown 能进 DOM。Android 混合合成
/// 的平台视图**只有被触摸过**才持有 Android View 焦点；纯遥控打开页面时按键
/// 全落在 FlutterView（Dart 焦点树），页面永远收不到 keydown —— 表现为
/// 「遥控按不动、只有触屏能用」。
///
/// 这里把 Dart 侧收到的遥控键合成页面 keydown：
/// - 页面已处理（preventDefault 且 DOM 焦点已动 / 壳子空间兜底已
///   移焦，见 [webTvDispatchJs]）→ 什么都不做，焦点留在 WebView 层；
/// - 未消费（到边界且无兜底候选 / 页面无导航脚本）→ 按该方向把
///   Flutter 焦点移出 WebView（左边界经跨栏回壳左导航），不困死。
///
/// 作用域：只有本 [focusNode] 持有焦点时才生效——即只影响 WebView 页自身，
/// 其它页面的 TV 键位逻辑（壳子 Rail / 弹层 / 播放器）完全不受影响；
/// 触摸形态（[PlatformUtils.tvLike] 为 false）整层不挂，行为与改动前一致。
class WebTvKeyForwarder extends StatelessWidget {
  const WebTvKeyForwarder({
    super.key,
    required this.focusNode,
    required this.controller,
    required this.child,
  });

  /// WebView 层焦点节点（宿主页持有：可见 tab 时 requestFocus 落位）
  final FocusNode focusNode;

  /// 当前 WebView 控制器（可能晚于首帧就绪，故按需取）
  final iaw.InAppWebViewController? Function() controller;

  final Widget child;

  Future<void> _forward(String key) async {
    final c = controller();
    if (c == null) return;
    var consumed = false;
    try {
      final r = await c.evaluateJavascript(source: webTvDispatchJs(key));
      consumed = r == 1 || r == '1';
    } catch (_) {
      // WebView 销毁/导航中：当未消费处理（下面按方向移出焦点即可）
    }
    final dir = webTvTraversalOf(key);
    if (consumed || dir == null) return;
    if (!focusNode.hasFocus) return;
    focusNode.focusInDirection(dir);
    // 域内无候选（已在内容区最左等边界）：通知分区边界接管跨栏
    // （左 → 壳左导航）。页面已处理/兜底已移焦不走到这里；只有
    // 页面未消费、兜底无候选且壳内也无路时才跨栏
    DsFocusBoundary.notifyIfAtBoundary(focusNode, dir);
  }

  @override
  Widget build(BuildContext context) {
    if (!PlatformUtils.tvLike) return child; // 触摸形态：零影响
    return Focus(
      focusNode: focusNode,
      onKeyEvent: (node, event) {
        final key = webTvKeyName(event);
        if (key == null) return KeyEventResult.ignored;
        if (controller() == null) return KeyEventResult.ignored;
        unawaited(_forward(key));
        return KeyEventResult.handled;
      },
      child: child,
    );
  }
}