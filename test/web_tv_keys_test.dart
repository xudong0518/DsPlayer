// WebView 电视遥控键转发契约（lib/pages/web/web_tv_keys.dart 纯函数）：
// ① 遥控键 → 页面 key 名映射：OK 三键同义（select/enter/gameButtonA）、
//    方向四键直传、**BACK/Escape 不外发**（必须交回宿主路由分层）；
// ② 键名 → Flutter 遍历方向（页面未消费方向键时靠它把焦点移出 WebView）；
// ③ 合成脚本只带键名派发；回执以「DOM 焦点是否真的动了」为准，
//    左右键焦点未动时壳子空间兜底移焦，无候选回 0 交跨栏。
import 'package:ds_player/pages/web/web_tv_keys.dart';
import 'package:flutter/services.dart'
    show
        KeyDownEvent,
        KeyUpEvent,
        LogicalKeyboardKey,
        PhysicalKeyboardKey;
import 'package:flutter/widgets.dart' show TraversalDirection;
import 'package:flutter_test/flutter_test.dart';

KeyDownEvent down(LogicalKeyboardKey key, PhysicalKeyboardKey physical) =>
    KeyDownEvent(
      timeStamp: Duration.zero,
      physicalKey: physical,
      logicalKey: key,
    );

void main() {
  group('webTvKeyName 遥控键 → 页面 key 名', () {
    test('OK 三键同义（遥控 ROM 差异）→ Enter', () {
      for (final k in <(LogicalKeyboardKey, PhysicalKeyboardKey)>[
        (LogicalKeyboardKey.select, PhysicalKeyboardKey.enter),
        (LogicalKeyboardKey.enter, PhysicalKeyboardKey.enter),
        (LogicalKeyboardKey.gameButtonA, PhysicalKeyboardKey.enter),
      ]) {
        expect(webTvKeyName(down(k.$1, k.$2)), 'Enter',
            reason: 'OK 键必须收敛为 Enter（${k.$1.keyLabel}）');
      }
    });

    test('方向四键 → ArrowUp/Down/Left/Right', () {
      expect(webTvKeyName(down(LogicalKeyboardKey.arrowUp, PhysicalKeyboardKey.arrowUp)),
          'ArrowUp');
      expect(
          webTvKeyName(
              down(LogicalKeyboardKey.arrowDown, PhysicalKeyboardKey.arrowDown)),
          'ArrowDown');
      expect(
          webTvKeyName(
              down(LogicalKeyboardKey.arrowLeft, PhysicalKeyboardKey.arrowLeft)),
          'ArrowLeft');
      expect(
          webTvKeyName(
              down(LogicalKeyboardKey.arrowRight, PhysicalKeyboardKey.arrowRight)),
          'ArrowRight');
    });

    test('BACK/Escape 与其它键不外发（交回宿主既有语义）', () {
      expect(webTvKeyName(down(LogicalKeyboardKey.escape, PhysicalKeyboardKey.escape)),
          isNull);
      expect(webTvKeyName(down(LogicalKeyboardKey.goBack, PhysicalKeyboardKey.escape)),
          isNull);
      expect(
          webTvKeyName(
              down(LogicalKeyboardKey.mediaPlayPause, PhysicalKeyboardKey.enter)),
          isNull);
    });

    test('KeyUp 不派发（页面只认 keydown）', () {
      const up = KeyUpEvent(
        timeStamp: Duration.zero,
        physicalKey: PhysicalKeyboardKey.arrowDown,
        logicalKey: LogicalKeyboardKey.arrowDown,
      );
      expect(webTvKeyName(up), isNull);
    });
  });

  group('webTvTraversalOf 键名 → 遍历方向', () {
    test('方向键一一对应，OK 无方向（不移焦）', () {
      expect(webTvTraversalOf('ArrowUp'), TraversalDirection.up);
      expect(webTvTraversalOf('ArrowDown'), TraversalDirection.down);
      expect(webTvTraversalOf('ArrowLeft'), TraversalDirection.left);
      expect(webTvTraversalOf('ArrowRight'), TraversalDirection.right);
      expect(webTvTraversalOf('Enter'), isNull);
    });
  });

  group('webTvDispatchJs 合成脚本', () {
    test('只带键名派发 keydown，preventDefault 记为 prevented', () {
      final js = webTvDispatchJs('ArrowDown');
      expect(js, contains("key = 'ArrowDown'"));
      expect(js, contains('KeyboardEvent'));
      expect(js, contains('dispatchEvent'));
      expect(js, contains('var prevented = !t.dispatchEvent(ev)'));
      // 不往页面塞任何全局变量（调试/宿主约定都走派发回执）
      expect(js, isNot(contains('window.__dsTv')));
    });

    test('键名直接内插，不含引号转义残留', () {
      expect(webTvDispatchJs('Enter'), contains("key = 'Enter'"));
      expect(webTvDispatchJs('Enter'), contains('{key:key,code:key'));
    });

    test('左右键空间兜底：焦点未动找同行可点元素，无候选回 0 跨栏', () {
      final js = webTvDispatchJs('ArrowRight');
      // 页面已移焦 → 回执 1 不兜底；上下键不兜底（滚动语义优先）
      expect(js, contains('document.activeElement !== t'));
      expect(js, contains("key !== 'ArrowLeft' && key !== 'ArrowRight'"));
      // 语义控件 + cursor:pointer 小按钮（暂停/关闭常是 div+监听），
      // 大块封面/横幅不算候选（左移不被封面截胡、直达跨栏）
      expect(js, contains('[role="button"]'));
      expect(js, contains("cursor === 'pointer'"));
      expect(js, contains('b.width > 96'));
      // 无候选回 0：Flutter 遍历无路 → DsFocusBoundary 跨左导航
      expect(js, contains('if(!best) return 0'));
      // 兜底落焦打标记，Enter 页面未消费时补 click
      expect(js, contains('data-ds-tv-fallback'));
      expect(js, contains('t.click()'));
    });

    test('输入框光标未到边缘不兜底，到边缘才移焦', () {
      final js = webTvDispatchJs('ArrowLeft');
      expect(js, contains('selectionStart'));
      expect(js, contains('selectionEnd'));
      expect(js, contains("tag === 'select'"));
    });
  });
}