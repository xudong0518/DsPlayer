// 网盘第三轮契约（2026-12-29 17:04 真机：引导已生效、壳子夸克已登录
// 接管 17/17，卡分享拿不到；日志 80 条多为 UTF-16 堆栈、play 形态行
// 不可见）。锁定：①同类 error 去重/节流 + 堆栈行数截断 + error
// 单独限额 + play 行保底采集；②UTF-16 存量/桥/UI 截断残留收口；
// ③push 多形态 ids 尝试（任一返回分享走内置网盘，全失败才引导）。
import 'dart:convert' show base64, jsonEncode, utf8;
import 'dart:io' show ContentType, File, HttpServer;

import 'package:ds_player/models/t4/t4.dart';
import 'package:ds_player/services/log/log_bus.dart';
import 'package:ds_player/services/log/log_level.dart';
import 'package:ds_player/services/log/log_settings.dart';
import 'package:ds_player/services/pan/pan_play_first.dart';
import 'package:ds_player/services/pan/pan_resolver.dart';
import 'package:ds_player/services/site/site_service.dart'
    show SourceProfile;
import 'package:ds_player/services/t4/play_resolver.dart';
import 'package:ds_player/services/t4/t4_client.dart';
import 'package:ds_player/utils/text_sanitize.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/test_env.dart';

String _src(String path) => File(path).readAsStringSync();

/// 只对分享链接形态命中（模拟内置夸克已登录接管）。
class _ShareOnlyPanFirst extends PanPlayFirst {
  _ShareOnlyPanFirst() : super(resolver: PanResolver.instance);

  @override
  Future<PanPlayHit?> resolve(
    String playUrl, {
    int episodeIndex = 0,
    String episodeName = '',
  }) async {
    if (!playUrl.contains('pan.quark.cn')) return null;
    return const PanPlayHit(
      url: 'https://cdn.example/pan.mp4',
      headers: {'Referer': 'https://pan.quark.cn/'},
      providerName: '夸克网盘',
      episodeCount: 1,
    );
  }
}

void main() {
  setUpAll(() async {
    await initTestEnv();
  });

  group('日志：去重/限额/play 保底', () {
    setUp(() {
      LogSettings.setEnabled(true);
      LogBus.instance
        ..collectPaused = false
        ..setCapacity(3000)
        ..clear();
    });
    tearDown(() {
      LogBus.instance
        ..setCapacity(3000)
        ..clear();
      LogSettings.setEnabled(false);
    });

    test('同类 error 窗口内只记首条 + 计数，不同 error 不误压', () {
      for (var i = 0; i < 5; i++) {
        LogBus.instance.log(LogLevel.error, 'flutter',
            'Invalid argument(s): string is not well-formed UTF-16',
            detail: '#0 frame$i');
      }
      LogBus.instance.log(LogLevel.error, 'flutter', '另一类错误');
      final snap = LogBus.instance.snapshot();
      expect(
          snap.where((r) => r.message.contains('UTF-16')).length, 1);
      expect(snap.where((r) => r.message == '另一类错误').length, 1);
      expect(LogBus.instance.suppressedErrors, 4);
    });

    test('error 单独限额：刷 300 条 error 不挤掉 play 形态行', () {
      LogBus.instance.setCapacity(500);
      LogBus.instance.log(LogLevel.info, 'play', '解析入口 flag=主线');
      for (var i = 0; i < 300; i++) {
        LogBus.instance.log(LogLevel.error, 'flutter', '错误$i');
      }
      final snap = LogBus.instance.snapshot();
      expect(snap.where((r) => r.level == LogLevel.error).length,
          lessThanOrEqualTo(250));
      expect(snap.any((r) => r.tag == 'play'), isTrue);
    });

    test('play 行保底采集：日志开关关闭也入缓冲（导出必有）', () {
      LogSettings.setEnabled(false);
      LogBus.instance.log(LogLevel.info, 'play', 'push detail 返回 · 线路0');
      LogBus.instance.log(LogLevel.info, 't4', '普通行应被开关挡掉');
      final snap = LogBus.instance.snapshot();
      expect(snap.any((r) => r.tag == 'play'), isTrue);
      expect(snap.any((r) => r.tag == 't4'), isFalse);
    });

    test('堆栈行数截断：头尾保留 + 折叠计数，非堆栈不动', () {
      final stack = [for (var i = 0; i < 100; i++) '#$i frame$i'].join('\n');
      final out = LogBus.truncateStack(stack);
      expect(out.split('\n').length, LogBus.stackMaxLines + 1);
      expect(out, contains('堆栈折叠 60 行'));
      expect(out, contains('#0 frame0'));
      expect(out, contains('#99 frame99'));
      const body = '{"list":[]}\n第二行';
      expect(LogBus.truncateStack(body), body);
    });

    test('源码契约：节流窗口/汇总/play 保底在 LogBus 收口', () {
      final s = _src('lib/services/log/log_bus.dart');
      expect(s, contains('errorDedupWindow'));
      expect(s, contains('同类错误'));
      expect(s, contains("final isPlay = tag == 'play' || tag == 'dirkey';"));
      expect(s, contains('_evictOldestError'));
    });
  });

  group('UTF-16 残留收口', () {
    test('safeEllipsis/safeFirstChar 不切代理对、消毒存量', () {
      final cut = safeEllipsis('🔥' * 30, 41);
      expect(hasLoneSurrogate(cut), isFalse);
      expect(() => utf8.encode(cut), returnsNormally);
      expect(safeEllipsis('短剧\uD83D┃推荐推荐', 4), '短剧\uFFFD┃…');
      expect(safeFirstChar('🔥短剧'), '🔥');
      expect(safeFirstChar('\uD83D短剧'), '\uFFFD');
    });

    test('Hive profile 存量读回消毒', () {
      final p = SourceProfile.fromMap(
          {'id': 'a\uD83D', 'name': '🔥\uD83D短剧', 'url': 'https://x'});
      expect(p.name, '🔥\uFFFD短剧');
      expect(() => utf8.encode(p.id), returnsNormally);
    });

    test('源码契约：jar 桥/Hive/搜索记录/图片 key 无旁路', () {
      final jar = _src('lib/services/jar_plugin/jar_spider_client.dart');
      expect(jar, isNot(contains('jsonDecode(')));
      expect(jar, contains('sanitizeDecoded(resp)'));
      expect(jar, contains('sanitizeLoneSurrogates(a)'));
      final hist = _src('lib/services/history_service.dart');
      expect(hist, contains('sanitizeDecoded(GStorage.favorite.toMap())'));
      expect(hist, contains('sanitizeDecoded(GStorage.history.toMap())'));
      expect(hist, isNot(contains('jsonEncode')));
      final storage = _src('lib/utils/storage.dart');
      expect(storage, contains('sanitizeLoneSurrogates(e)'));
      final t4 = _src('lib/services/t4/t4_client.dart');
      expect(t4, isNot(contains('jsonEncode')));
      expect(t4, contains('JsonUtils.encode(filters)'));
    });
  });

  group('push 多形态尝试', () {
    test('候选形态：原文/vod_id/解码/去前缀/线路名组合，去重保序', () {
      final cands = PlayResolver.pushIdCandidates('co%40abc123',
          vodId: 'vod123', flag: '主线');
      final labels = [for (final c in cands) c.label];
      expect(labels.first, '集地址原文');
      expect(labels, contains('vod_id'));
      expect(labels, contains('集地址URL解码'));
      expect(labels, contains('线路名+集地址'));
      expect(cands.firstWhere((c) => c.label == '集地址URL解码').ids,
          'co@abc123');
      // vod_id 与集地址相同不重复尝试
      final dup = PlayResolver.pushIdCandidates('same', vodId: 'same');
      expect(dup.where((c) => c.ids == 'same').length, 1);
      // base64 整串解码形态
      final encoded =
          base64.encode(utf8.encode('https://pan.quark.cn/s/abc123'));
      final b64 = PlayResolver.pushIdCandidates(encoded);
      expect(
          b64.any((c) =>
              c.label == '集地址base64解码' &&
              c.ids == 'https://pan.quark.cn/s/abc123'),
          isTrue);
    });

    test('集成：原文无分享、vod_id 形态返回分享 → 内置网盘直出', () async {
      final server = await HttpServer.bind('127.0.0.1', 0);
      addTearDown(() => server.close(force: true));
      final seenIds = <String>[];
      server.listen((req) async {
        final ids = req.uri.queryParameters['ids'] ?? '';
        seenIds.add(ids);
        final body = ids == 'vod123'
            ? jsonEncode({
                'list': [
                  {
                    'vod_id': ids,
                    'vod_name': '短剧',
                    'vod_play_from': '夸克',
                    'vod_play_url':
                        '第1集\$https://pan.quark.cn/s/abc123',
                  }
                ],
              })
            : jsonEncode({'list': []});
        req.response.headers.contentType =
            ContentType('application', 'json', charset: 'utf-8');
        req.response.write(body);
        await req.response.close();
      });
      final base = 'http://127.0.0.1:${server.port}';
      final resolver = PlayResolver(
        T4Client(T4Site(key: 'src', name: 'src', api: '$base/plain')),
        pushAgentFinder: () =>
            T4Site(key: 'push_agent', name: 'push_agent', api: '$base/agent'),
        panPlayFirst: _ShareOnlyPanFirst(),
      );
      final result = await resolver.resolvePush(
        'push://ep_opaque',
        vodId: 'vod123',
        flag: '主线',
        multiForm: true,
      );
      expect(result?.type, PlayType.direct);
      expect(result?.url, 'https://cdn.example/pan.mp4');
      expect(seenIds, ['ep_opaque', 'vod123']);
    });

    test('集成：多形态全无分享 → 明确报错（引导口径）', () async {
      final server = await HttpServer.bind('127.0.0.1', 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        req.response.headers.contentType =
            ContentType('application', 'json', charset: 'utf-8');
        req.response.write(jsonEncode({'list': []}));
        await req.response.close();
      });
      final base = 'http://127.0.0.1:${server.port}';
      final resolver = PlayResolver(
        T4Client(T4Site(key: 'src', name: 'src', api: '$base/plain')),
        pushAgentFinder: () =>
            T4Site(key: 'push_agent', name: 'push_agent', api: '$base/agent'),
        panPlayFirst: _ShareOnlyPanFirst(),
      );
      await expectLater(
        resolver.resolvePush('push://ep_opaque',
            vodId: 'vod999', flag: '主线', multiForm: true),
        throwsA(isA<PushAgentMissingException>()),
      );
    });

    test('源码契约：预算/每形态日志/透传点', () {
      final r = _src('lib/services/t4/play_resolver.dart');
      expect(r, contains('pushMultiFormBudget'));
      expect(r, contains('push 多形态尝试'));
      expect(r, contains('分享候选'));
      expect(r, contains('multiForm: vodId.isNotEmpty'));
      final c = _src('lib/pages/detail/detail_controller.dart');
      expect(c, contains('vodId: vod.vodId'));
      expect(c, contains('multiForm: true'));
      // 既有契约：panEpisodeIndex 透传仍为 4 处
      expect('panEpisodeIndex:'.allMatches(c).length, 4);
    });
  });
}
