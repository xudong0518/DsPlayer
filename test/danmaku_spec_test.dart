import 'package:ds_player/services/t4/danmaku_live_service.dart';
import 'package:ds_player/services/t4/danmaku_spec.dart';
import 'package:flutter_test/flutter_test.dart';

/// 弹幕描述符与实时弹幕帧解析契约（2026-12）：
/// 壳子侧自定接口形态（整部/线路/单集三粒度展开成同一 `danmaku` 字段），
/// QJS/Web 源侧后续按此同步。
void main() {
  group('DanmakuSpec.parse（源侧 danmaku 字段归一）', () {
    test('未提供 → null（回落按片名自动匹配）', () {
      expect(DanmakuSpec.parse(null), isNull);
      expect(DanmakuSpec.parse(''), isNull);
      expect(DanmakuSpec.parse('   '), isNull);
    });

    test('显式声明本集无弹幕（none/no/-/false）', () {
      for (final raw in <dynamic>['none', 'NO', '-', false]) {
        final spec = DanmakuSpec.parse(raw);
        expect(spec, isNotNull, reason: '$raw 应识别为显式无弹幕');
        expect(spec!.kind, DanmakuSpecKind.none);
        expect(spec.isEmpty, isTrue);
      }
    });

    test('字符串普通地址 → url；danmakuUrl 口径保留 plainUrl', () {
      final spec = DanmakuSpec.parse('https://a.com/1.xml')!;
      expect(spec.kind, DanmakuSpecKind.url);
      expect(spec.plainUrl, 'https://a.com/1.xml');
    });

    test('ws/wss 与 web:// 直播弹幕页 → live（web:// 剥前缀）', () {
      expect(DanmakuSpec.parse('wss://a.com/dm')!.kind, DanmakuSpecKind.live);
      final web = DanmakuSpec.parse('web://live.example.com/dm?a=1')!;
      expect(web.kind, DanmakuSpecKind.live);
      expect(web.url, 'live.example.com/dm?a=1');
      // 未知 scheme 不猜（保持自动匹配）
      expect(DanmakuSpec.parse('magnet://x'), isNull);
    });

    test('数组 → 内联条目（字符串/对象混合，ms 时间归一为秒）', () {
      final spec = DanmakuSpec.parse([
        '你好',
        {'text': '前排', 'time': 15000, 'color': '#FF0000', 'mode': 5},
        {'content': '', 'time': 2},
      ])!;
      expect(spec.kind, DanmakuSpecKind.inline);
      expect(spec.inline, hasLength(2));
      expect(spec.inline[0].text, '你好');
      expect(spec.inline[1].text, '前排');
      expect(spec.inline[1].time, 15.0);
      expect(spec.inline[1].color, 0xFF0000);
      expect(spec.inline[1].mode, 5);
    });

    test('对象：live 键优先、headers/name 透传、url+items 并存', () {
      final live = DanmakuSpec.parse({
        'live': 'wss://dm.example.com/sub',
        'headers': {'Referer': 'https://live.example.com'},
        'name': '直播间弹幕',
      })!;
      expect(live.kind, DanmakuSpecKind.live);
      expect(live.headers['Referer'], 'https://live.example.com');
      expect(live.label, '直播间弹幕');

      // protocol 显式 ws：http 地址按订阅处理
      final proto = DanmakuSpec.parse({
        'url': 'https://dm.example.com/sub',
        'protocol': 'ws',
      })!;
      expect(proto.kind, DanmakuSpecKind.live);

      // url + items 并存：内联先注入，地址仍可下载
      final both = DanmakuSpec.parse({
        'url': 'https://a.com/1.xml',
        'items': [
          {'text': '内联', 'time': 3}
        ],
      })!;
      expect(both.kind, DanmakuSpecKind.url);
      expect(both.inline, hasLength(1));
      expect(both.plainUrl, '', reason: '带内联时不走 danmakuUrl 单字段口径');

      // none:true 最高优先（即使同时给了 url）
      expect(DanmakuSpec.parse({'none': true, 'url': 'https://a'})!.kind,
          DanmakuSpecKind.none);
    });
  });

  group('DanmakuLiveService（订阅地址与帧解析）', () {
    test('normalizeWsUrl：ws/wss 原样，http(s) 换 scheme，web:// 剥前缀', () {
      expect(DanmakuLiveService.normalizeWsUrl('ws://a/b'), 'ws://a/b');
      expect(DanmakuLiveService.normalizeWsUrl('wss://a/b'), 'wss://a/b');
      expect(DanmakuLiveService.normalizeWsUrl('http://a/b'), 'ws://a/b');
      expect(DanmakuLiveService.normalizeWsUrl('https://a/b'), 'wss://a/b');
      expect(DanmakuLiveService.normalizeWsUrl('web://wss://a/b'), 'wss://a/b');
      expect(DanmakuLiveService.normalizeWsUrl('ftp://a/b'), isNull);
      expect(DanmakuLiveService.normalizeWsUrl(''), isNull);
    });

    test('parseFrames：单条/数组/包裹键 → 条目；控制帧与坏帧不刷屏', () {
      final single = DanmakuLiveService.parseFrames(
          '{"text":"来了","color":"#00FF00","mode":1}');
      expect(single.single.text, '来了');
      expect(single.single.color, 0x00FF00);

      final wrapped = DanmakuLiveService.parseFrames(
          '{"type":"danmaku","data":{"text":"包裹"}}');
      expect(wrapped.single.text, '包裹');

      final many = DanmakuLiveService.parseFrames(
          '[{"text":"A"},{"content":"B"}]');
      expect(many.map((e) => e.text), ['A', 'B']);

      // 心跳/订阅回执（无文本条目）= 控制帧
      expect(DanmakuLiveService.parseFrames('{"type":"heartbeat"}'), isEmpty);
      // 坏 JSON 不把原文当弹幕
      expect(DanmakuLiveService.parseFrames('{bad json'), isEmpty);
      // 纯文本按一条弹幕上屏
      expect(DanmakuLiveService.parseFrames('纯文本弹幕').single.text, '纯文本弹幕');
      expect(DanmakuLiveService.parseFrames('  '), isEmpty);
    });
  });
}