import 'dart:io';

import 'package:ds_player/services/drpy3/drpy3_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('normalizeDrpy3Extend', () {
    test('空形态归 null，源内写死配置保留', () {
      expect(normalizeDrpy3Extend(null), isNull);
      expect(normalizeDrpy3Extend(''), isNull);
      expect(normalizeDrpy3Extend('{}'), isNull);
      expect(normalizeDrpy3Extend(<String, dynamic>{}), isNull);
      expect(normalizeDrpy3Extend('[]'), isNull);
    });
    test('对象含链接字段取字符串', () {
      expect(normalizeDrpy3Extend({'share': 'https://pan.baidu.com/s/x'}),
          'https://pan.baidu.com/s/x');
      expect(normalizeDrpy3Extend('{"url":"https://a.b/c"}'), 'https://a.b/c');
    });
    test('真配置对象与普通字符串原样', () {
      expect(normalizeDrpy3Extend({'token': 't'}), {'token': 't'});
      expect(normalizeDrpy3Extend('https://pan.quark.cn/s/y'),
          'https://pan.quark.cn/s/y');
    });
  });

  test('宿主不再补调 init 空串覆盖 extend', () {
    final src =
        File('lib/services/drpy3/drpy3_spider_client.dart').readAsStringSync();
    expect(src.contains("call(site.key, 'init'"), isFalse);
  });

  test('音乐关键节点落 LogBus 且退后台再 hold', () {
    final c =
        File('lib/services/music/music_controller.dart').readAsStringSync();
    for (final needle in [
      '接管入队',
      '装载:',
      '预解析下一首开始',
      'onAppBackground',
      '退后台(',
    ]) {
      expect(c.contains(needle), isTrue, reason: needle);
    }
    expect(c.contains("debugPrint('[music]"), isFalse);
    final main = File('lib/main.dart').readAsStringSync();
    expect(main.contains('onAppBackground'), isTrue);
    final bg =
        File('lib/services/player/background_play.dart').readAsStringSync();
    expect(bg.contains('后台保活前台服务'), isTrue);
  });
}
