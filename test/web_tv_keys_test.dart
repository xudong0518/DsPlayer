// WebView 电视遥控键转发契约（lib/pages/web/web_tv_keys.dart 纯函数）：
// ① 遥控键 → 页面 key 名映射：OK 三键同义（select/enter/gameButtonA）、
//    方向四键直传、**BACK/Escape 不外发**（必须交回宿主路由分层）；
// ② 键名 → Flutter 遍历方向（页面未消费方向键时靠它把焦点移出 WebView）；
// ③ 合成脚本只带键名、以 preventDefault 作为「页面已消费」回执。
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
    test('只带键名派发 keydown，preventDefault 即回执已消费', () {
      final js = webTvDispatchJs('ArrowDown');
      expect(js, contains("key:'ArrowDown'"));
      expect(js, contains('KeyboardEvent'));
      expect(js, contains('dispatchEvent'));
      // dispatchEvent 返回 false = 页面 preventDefault（已消费）→ 回执 1
      expect(js, contains('? 0 : 1'));
      // 不往页面塞任何全局变量（调试/宿主约定都走派发回执）
      expect(js, isNot(contains('window.__dsTv')));
    });

    test('键名直接内插，不含引号转义残留', () {
      expect(webTvDispatchJs('Enter'), contains("key:'Enter',code:'Enter'"));
    });
  });
}