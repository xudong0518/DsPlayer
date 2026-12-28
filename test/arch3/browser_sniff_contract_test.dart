import 'package:ds_player/services/browser/browser_sniff.dart';
import 'package:ds_player/services/browser_prefs.dart';
import 'package:ds_player/utils/storage.dart';
import 'package:ds_player/utils/storage_key.dart';
import 'package:ds_player/utils/storage_pref.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/test_env.dart';

void main() {
  setUpAll(initTestEnv);
  setUp(resetAllBoxes);

  group('browserSniffUrlFromConsole', () {
    test('DSSNIFFER 上报取 URL；空串忽略', () {
      expect(
        browserSniffUrlFromConsole('DSSNIFFER https://a.com/x.m3u8'),
        'https://a.com/x.m3u8',
      );
      expect(
        browserSniffUrlFromConsole('  DSSNIFFER   https://a.com/v.mp4  '),
        'https://a.com/v.mp4',
      );
      expect(browserSniffUrlFromConsole('DSSNIFFER '), isNull);
    });

    test('DSFRAME 仅接受 http/https', () {
      expect(
        browserSniffUrlFromConsole('DSFRAME https://a.com/page'),
        'https://a.com/page',
      );
      expect(
        browserSniffUrlFromConsole('DSFRAME http://a.com/page'),
        'http://a.com/page',
      );
      expect(
        browserSniffUrlFromConsole('DSFRAME javascript:alert(1)'),
        isNull,
      );
      expect(browserSniffUrlFromConsole('DSFRAME '), isNull);
    });

    test('普通日志 / 其他前缀返回 null', () {
      expect(browserSniffUrlFromConsole('DSINFO {"a":1}'), isNull);
      expect(browserSniffUrlFromConsole('random log'), isNull);
      expect(browserSniffUrlFromConsole(''), isNull);
    });
  });

  group('嗅探候选入表', () {
    test('去重、忽略空串', () {
      final hits = <String>[];
      addBrowserSniffHit(hits, 'a');
      addBrowserSniffHit(hits, ' a ');
      addBrowserSniffHit(hits, '');
      addBrowserSniffHit(hits, 'b');
      expect(hits, ['a', 'b']);
    });

    test('超上限淘汰最旧', () {
      final hits = <String>[];
      for (var i = 0; i < 5; i++) {
        addBrowserSniffHit(hits, 'u$i', cap: 3);
      }
      expect(hits, ['u2', 'u3', 'u4']);
      // 默认上限 30
      final many = <String>[];
      for (var i = 0; i <= browserSniffHitCap; i++) {
        addBrowserSniffHit(many, 'x$i');
      }
      expect(many.length, browserSniffHitCap);
      expect(many.first, 'x1');
    });

    test('syncBrowserSniffHits 按序合并去重', () {
      final hits = <String>['a'];
      syncBrowserSniffHits(hits, ['b', 'a', 'c'], cap: 3);
      expect(hits, ['a', 'b', 'c']);
    });
  });

  group('自动嗅探偏好', () {
    test('默认关闭，开启后持久化到 setting box', () async {
      expect(Pref.browserAutoSniff, isFalse);
      expect(BrowserPrefs.autoSniff, isFalse);

      await Pref.setBrowserAutoSniff(true);
      expect(GStorage.setting.get(SettingBoxKey.browserAutoSniff), isTrue);
      expect(Pref.browserAutoSniff, isTrue);
      expect(BrowserPrefs.autoSniff, isTrue);

      await BrowserPrefs.setAutoSniff(false);
      expect(GStorage.setting.get(SettingBoxKey.browserAutoSniff), isFalse);
      expect(Pref.browserAutoSniff, isFalse);
    });
  });
}
