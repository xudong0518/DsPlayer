import 'dart:io';

import 'package:ds_player/pages/live/widgets/live_digit_tune.dart';
import 'package:ds_player/utils/tv_keys.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';

String _read(String path) => File(path).readAsStringSync();

void main() {
  group('直播数字选台（P2）', () {
    test('序号口径=全表 1-based（与频道行首显示数字一致）', () {
      expect(liveDigitTuneIndex('1', 100), 0);
      expect(liveDigitTuneIndex('12', 100), 11);
      expect(liveDigitTuneIndex('100', 100), 99);
    });

    test('越界/空/非数字不跳（null 走提示）', () {
      expect(liveDigitTuneIndex('0', 100), isNull);
      expect(liveDigitTuneIndex('101', 100), isNull);
      expect(liveDigitTuneIndex('', 100), isNull);
      expect(liveDigitTuneIndex('1', 0), isNull);
    });

    test('OSD 文案带输入中下划线', () {
      expect(liveDigitOsdText('12'), '频道 12_');
      expect(liveDigitTuneTimeout.inMilliseconds, inInclusiveRange(1500, 2000));
    });

    test('数字键映射主键盘+小键盘，非数字键 null', () {
      expect(TvKeys.digitOf(LogicalKeyboardKey.digit0), 0);
      expect(TvKeys.digitOf(LogicalKeyboardKey.digit9), 9);
      expect(TvKeys.digitOf(LogicalKeyboardKey.numpad5), 5);
      expect(TvKeys.digitOf(LogicalKeyboardKey.arrowUp), isNull);
      expect(TvKeys.isChannelUp(LogicalKeyboardKey.channelUp), isTrue);
      expect(TvKeys.isChannelDown(LogicalKeyboardKey.channelDown), isTrue);
    });

    test('宿主 gate 与确认/取消语义在位', () {
      final tune = _read('lib/pages/live/widgets/live_digit_tune.dart');
      expect(tune, contains('HardwareKeyboard.instance.addHandler'));
      expect(tune, contains('rootOverlay: true'));
      expect(tune, contains('is EditableText'));
      final page = _read('lib/pages/live/live_page.dart');
      expect(page, contains('LiveDigitTuneHost('));
      expect(page, contains('PlatformUtils.tvLike && c.player != null'));
      expect(page, contains('onTune: c.tuneToFlatIndex'));
      expect(page, contains("SmartDialog.showToast('频道 \$n 不存在')"));
      expect(page, contains('void tuneToFlatIndex(int index)'));
    });
  });

  group('直播频道定位（P1）', () {
    test('定位器滚动+epoch autofocus 一次性武装', () {
      final tune = _read('lib/pages/live/widgets/live_digit_tune.dart');
      expect(tune, contains('class LiveChannelLocator'));
      expect(tune, contains('bool get focusArmed'));
      expect(tune, contains('scroll.jumpTo(offset)'));
      final page = _read('lib/pages/live/live_page.dart');
      expect(page, contains('controller: _locator.scroll'));
      expect(page, contains("ValueKey('liveLocate-\${_locator.epoch}')"));
      expect(page, contains('_locator.focusArmed'));
      expect(page, contains('requestFocusOnNextLocate'));
      // 分组/频道两列仍走 DsFocusable 几何遍历 + OK 激活（左右切列/上下切项）
      expect(page, contains('onActivate: () => c.switchChannel(ch)'));
    });
  });

  group('播放中上下换台（P2）', () {
    test('直播沉浸态上下换台，点播显隐口径不变', () {
      final layer =
          _read('lib/plugin/player_kernel/widgets/kernel_control_layer.dart');
      expect(layer, contains('widget.scene == PlayerScene.live'));
      expect(layer, contains('TvKeys.isChannelUp(key)'));
      expect(layer, contains('TvKeys.isMediaNext(key)'));
      // 既有语义未动：菜单键设置面板、左右长按 seek、OK 长按倍速
      expect(layer, contains('widget.sheets?.showSettings.call()'));
      expect(layer, contains('setLongPressStatus(true)'));
    });
  });
}
