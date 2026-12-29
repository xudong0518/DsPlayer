// 播放链路「内置网盘优先、未登录回退源配置中心」契约（2026-12-27 用户需求）。
//
// 图一：内置网盘管理 17 家 + 接管开关（夸克已登录且开启）；
// 图二：源详情点集走源配置中心网盘解析，提示「请到配置中心登录夸夸云盘」+
// 「推送源未返回播放地址」。本契约锁定：源给的地址优先问内置网盘，
// 未登录/开关关闭/识别不到/解析失败一律原样交回源链路。
import 'dart:convert' show base64, jsonEncode, utf8;
import 'dart:io' show ContentType, File, HttpServer;

import 'package:ds_player/models/t4/t4.dart';
import 'package:ds_player/services/pan/pan_play_first.dart';
import 'package:ds_player/services/pan/pan_resolver.dart';
import 'package:ds_player/services/pan/pan_share.dart';
import 'package:ds_player/services/pan/pan_store.dart';
import 'package:ds_player/services/t4/play_resolver.dart';
import 'package:ds_player/services/t4/t4_client.dart';
import 'package:ds_player/utils/json_utils.dart';
import 'package:ds_player/utils/text_sanitize.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/test_env.dart';

String _src(String path) => File(path).readAsStringSync();

const _panFirst = 'lib/services/pan/pan_play_first.dart';
const _resolver = 'lib/services/t4/play_resolver.dart';
const _controller = 'lib/pages/detail/detail_controller.dart';

/// 只在本机内存里造目录/直链，不发网络、不碰 pan-driver 服务。
class _FakeAdapter implements PanAdapter {
  _FakeAdapter(this.providerKey, this.files, {this.fail = false});

  @override
  final String providerKey;
  final List<PanFile> files;
  final bool fail;
  int listCalls = 0;
  final List<String> directNames = [];

  @override
  Future<bool> verify(PanAccount account) async => true;

  @override
  Future<List<PanFile>> list(PanShareLink link) async {
    listCalls++;
    if (fail) throw StateError('模拟 pan-driver 故障');
    return files;
  }

  @override
  Future<PanResolvedVideo?> direct(PanShareLink link, PanFile file) async {
    directNames.add(file.name);
    return PanResolvedVideo(
      name: file.name,
      url: 'https://cdn.example/${file.name}.mp4',
      headers: const {'Referer': 'https://pan.quark.cn/'},
    );
  }
}

/// 集成用：可注入到 PlayResolver 的假「内置网盘优先」层。
class _FakePanFirst extends PanPlayFirst {
  _FakePanFirst() : super(resolver: PanResolver.instance);

  PanPlayHit? hit;
  int calls = 0;

  @override
  Future<PanPlayHit?> resolve(
    String playUrl, {
    int episodeIndex = 0,
    String episodeName = '',
  }) async {
    calls++;
    return hit;
  }
}

class _PlayServer {
  late final HttpServer server;
  late final String base;
  int playCalls = 0;

  Future<void> start() async {
    server = await HttpServer.bind('127.0.0.1', 0);
    base = 'http://127.0.0.1:${server.port}';
    server.listen((req) async {
      if ((req.uri.queryParameters['play'] ?? '').isNotEmpty) playCalls++;
      req.response.headers.contentType =
          ContentType('application', 'json', charset: 'utf-8');
      req.response.write(jsonEncode({
        'parse': 0,
        'url': 'http://source.example/from_source.m3u8',
      }));
      await req.response.close();
    });
  }

  Future<void> stop() => server.close(force: true);
}

void main() {
  setUpAll(() async {
    await initTestEnv();
  });

  group('源码契约：内置网盘优先层的语义边界', () {
    test('接管判据复用 PanResolver.shouldTakeover，未登录恒回退', () {
      final s = _src(_panFirst);
      expect(s, contains('if (!_resolver.shouldTakeover(link)) {'));
      expect(s, contains('内置网盘未接管'));
      // 真机日志可判定「网盘没生效」是没识别到还是没登录
      expect(s, contains('内置网盘跳过 · 未识别为网盘分享'));
      expect(s, contains('未登录 / 接管开关关闭 / 适配未接入'));
      // 只读层：不写凭据、不删改文件、不动 push_agent
      expect(s, isNot(contains('saveLogin')));
      expect(s, isNot(contains('setTakeover')));
      expect(s, isNot(contains('renameSync')));
      expect(s, isNot(contains('deleteSync')));
    });

    test('push:// 剥壳识别 + 目录缓存 + 按集号选集', () {
      final s = _src(_panFirst);
      expect(s, contains("playUrl.startsWith('push://')"));
      expect(s, contains('capEpisodes(pickEpisodeFiles('));
      expect(s, contains('panEpisodeNo(episodeName)'));
      expect(s, contains('episodeIndex.clamp(0, files.length - 1)'));
      expect(s, contains('_dirs[key]'));
    });

    test('PlayResolver 在入口与 playRaw 返回 url 后各拦一层', () {
      final s = _src(_resolver);
      expect('final panHit = await _resolvePanFirst('.allMatches(s).length, 1);
      expect('final panFromPlay = await _resolvePanFirst('.allMatches(s).length, 1);
      expect('final pan = await _resolvePanFirst('.allMatches(s).length, 1);
      expect(s, contains('final PanPlayFirst panPlayFirst;'));
      expect(s, contains('panPlayFirst = panPlayFirst ?? PanPlayFirst.instance'));
      // 命中时以 direct 返回并保留防盗链头
      expect('url: panHit.url'.allMatches(s).length, 1);
      expect('headers: panHit.headers'.allMatches(s).length, 1);
      expect('url: panFromPlay.url'.allMatches(s).length, 1);
    });

    test('四处处解析调用点透传集号/集名', () {
      final s = _src(_controller);
      expect('panEpisodeIndex:'.allMatches(s).length, 4);
      expect('panEpisodeName:'.allMatches(s).length, 4);
      expect(s, contains('panEpisodeIndex: episode,'));
      expect(s, contains('panEpisodeIndex: next,'));
      expect(s, contains('panEpisodeIndex: i,'));
    });
  });

  group('行为：PanPlayFirst 命中与回退', () {
    late _FakeAdapter adapter;

    setUp(() {
      PanStore.instance.accounts.clear();
      PanStore.instance.takeover.clear();
      adapter = _FakeAdapter('quark', [
        const PanFile(name: '第1集.mp4', path: 'f1'),
        const PanFile(name: '第2集.mp4', path: 'f2'),
        const PanFile(name: '第3集.mkv', path: 'f3'),
      ]);
      PanResolver.instance.register(adapter);
    });

    PanPlayFirst fresh() => PanPlayFirst(resolver: PanResolver.instance);

    test('未登录：返回 null 且不触碰 pan-driver（原样交给源配置中心）', () async {
      final hit = await fresh().resolve('https://pan.quark.cn/s/abc123');
      expect(hit, isNull);
      expect(adapter.listCalls, 0);
      expect(adapter.directNames, isEmpty);
    });

    test('已登录 + 接管开启：出直链、带防盗链头、只取当前集', () async {
      PanStore.instance.saveLogin('quark', credentials: {'cookie': 'c'});
      PanStore.instance.setTakeover('quark', true);
      final hit = await fresh().resolve(
        'https://pan.quark.cn/s/abc123 提取码: abcd',
        episodeIndex: 1,
        episodeName: '第2集',
      );
      expect(hit, isNotNull);
      expect(hit!.providerName, '夸克网盘');
      expect(hit.episodeCount, 3);
      expect(hit.url, 'https://cdn.example/第2集.mp4.mp4');
      expect(hit.headers['Referer'], 'https://pan.quark.cn/');
      expect(adapter.listCalls, 1);
      expect(adapter.directNames, ['第2集.mp4']);
    });

    test('已登录但接管开关关闭：回退源配置中心', () async {
      PanStore.instance.saveLogin('quark', credentials: {'cookie': 'c'});
      PanStore.instance.setTakeover('quark', false);
      expect(await fresh().resolve('https://pan.quark.cn/s/abc123'), isNull);
      expect(adapter.listCalls, 0);
    });

    test('登录已失效：回退源配置中心', () async {
      PanStore.instance.saveLogin('quark', credentials: {'cookie': 'c'});
      PanStore.instance.setInvalid('quark', true);
      expect(await fresh().resolve('https://pan.quark.cn/s/abc123'), isNull);
    });

    test('push:// 包裹的分享链接剥壳识别', () async {
      PanStore.instance.saveLogin('quark', credentials: {'cookie': 'c'});
      final hit = await fresh().resolve(
        'push://https://pan.quark.cn/s/abc123',
        episodeName: '第3集',
      );
      expect(hit, isNotNull);
      expect(adapter.directNames, ['第3集.mkv']);
    });

    test('普通直链/未知域名不接管', () async {
      PanStore.instance.saveLogin('quark', credentials: {'cookie': 'c'});
      expect(await fresh().resolve('http://cdn.example/a.m3u8'), isNull);
      expect(await fresh().resolve('https://unknown.example/s/abc'), isNull);
      expect(adapter.listCalls, 0);
    });

    test('目录缓存：连点两集只 list 一次，逐集各取一次直链', () async {
      PanStore.instance.saveLogin('quark', credentials: {'cookie': 'c'});
      final first = fresh();
      expect(first.detect('https://pan.quark.cn/s/abc123'), isNotNull);
      await first.resolve('https://pan.quark.cn/s/abc123',
          episodeName: '第1集');
      await first.resolve('https://pan.quark.cn/s/abc123',
          episodeName: '第3集');
      expect(adapter.listCalls, 1);
      expect(adapter.directNames, ['第1集.mp4', '第3集.mkv']);
    });

    test('取流异常：回退源链路且清掉缓存（下次重新 list）', () async {
      PanStore.instance.saveLogin('quark', credentials: {'cookie': 'c'});
      final broken = _FakeAdapter('quark', [], fail: true);
      PanResolver.instance.register(broken);
      final first = fresh();
      expect(await first.resolve('https://pan.quark.cn/s/abc123'), isNull);
      expect(await first.resolve('https://pan.quark.cn/s/abc123'), isNull);
      expect(broken.listCalls, 2);
    });

    test('单文件分享：集下标越界也不崩', () async {
      PanStore.instance.saveLogin('quark', credentials: {'cookie': 'c'});
      PanResolver.instance.register(_FakeAdapter('quark', [
        const PanFile(name: '正片.mp4', path: 'only'),
      ]));
      final hit = await fresh().resolve(
        'https://pan.quark.cn/s/abc123',
        episodeIndex: 99,
        episodeName: '第99集',
      );
      expect(hit, isNotNull);
      expect(hit!.url, 'https://cdn.example/正片.mp4.mp4');
    });
  });

  group('集成：PlayResolver 优先内置网盘，未命中走源', () {
    late _PlayServer mock;
    late _FakePanFirst fake;
    late PlayResolver resolver;

    setUpAll(() async {
      mock = _PlayServer();
      await mock.start();
    });
    tearDownAll(() => mock.stop());

    setUp(() {
      fake = _FakePanFirst();
      resolver = PlayResolver(
        T4Client(T4Site(key: 'src', name: 'src', api: '${mock.base}/plain')),
        panPlayFirst: fake,
      );
      mock.playCalls = 0;
    });

    test('命中：直接出内置网盘直链，不发 ac=play 给源', () async {
      fake.hit = const PanPlayHit(
        url: 'https://cdn.example/pan.mp4',
        headers: {'Referer': 'https://pan.quark.cn/'},
        providerName: '夸克网盘',
        episodeCount: 3,
      );
      final result = await resolver.resolve(
        playUrl: 'push://https://pan.quark.cn/s/abc123',
        panEpisodeIndex: 2,
        panEpisodeName: '第3集',
      );
      expect(result.type, PlayType.direct);
      expect(result.url, 'https://cdn.example/pan.mp4');
      expect(result.headers['Referer'], 'https://pan.quark.cn/');
      expect(fake.calls, 1);
      expect(mock.playCalls, 0);
    });

    test('未命中（未登录/开关关）：原样走源配置中心解析', () async {
      final result = await resolver.resolve(playUrl: 'ep_001');
      expect(result.type, PlayType.direct);
      expect(result.url, 'http://source.example/from_source.m3u8');
      expect(fake.calls, greaterThanOrEqualTo(1));
      expect(mock.playCalls, 1);
    });
  });

  group('识别扩围（2026-12-29 真机未识别修复）', () {
    test('URL 编码与双重编码的分享链接', () {
      final once = Uri.encodeComponent('https://pan.quark.cn/s/abc123?pwd=xy12');
      final hit = parsePanShare('push://$once'.substring(7));
      expect(hit?.provider.key, 'quark');
      expect(hit?.pwd, 'xy12');
      final twice = Uri.encodeComponent(once);
      expect(parsePanShare(twice)?.provider.key, 'quark');
    });

    test('无 scheme 裸域名 + 文本提取码', () {
      final hit = parsePanShare('pan.quark.cn/s/abc123 提取码: ab12');
      expect(hit?.provider.key, 'quark');
      expect(hit?.url, 'https://pan.quark.cn/s/abc123');
      expect(hit?.pwd, 'ab12');
    });

    test('文本多链接逐个试，分享不在第一个', () {
      final hit = parsePanShare(
          '说明 https://example.com/help 分享 https://drive.uc.cn/s/xyz789');
      expect(hit?.provider.key, 'uc');
    });

    test('base64 编码的整条链接', () {
      final encoded =
          base64.encode(utf8.encode('https://pan.quark.cn/s/abc123'));
      expect(parsePanShare(encoded)?.provider.key, 'quark');
    });

    test('夸克备用域名 drive.quark.cn', () {
      expect(parsePanShare('https://drive.quark.cn/s/abc123')?.provider.key,
          'quark');
    });

    test('裸 id / 普通直链仍不误识别', () {
      expect(parsePanShare('ep_001'), isNull);
      expect(parsePanShare('co_abc123'), isNull);
      expect(parsePanShare('http://cdn.example/a.m3u8'), isNull);
      expect(parsePanShare(''), isNull);
    });

    test('脱敏形态描述不含内容本身', () {
      final shape = PanPlayFirst.describeShape('a' * 40);
      expect(shape, contains('长40'));
      expect(shape, isNot(contains('aaaaaaaa')));
      expect(PanPlayFirst.describeShape(''), '空内容');
      expect(PanPlayFirst.describeShape('ep_001'), contains('裸id样'));
    });

    test('未登录识别到分享时留引导，取走即清', () async {
      PanStore.instance.accounts.clear();
      PanStore.instance.takeover.clear();
      final first = PanPlayFirst(resolver: PanResolver.instance);
      expect(await first.resolve('pan.quark.cn/s/abc123'), isNull);
      final g = first.takeGuidance();
      expect(g?.providerName, '夸克网盘');
      expect(g?.message, contains('未登录'));
      expect(first.takeGuidance(), isNull);
    });
  });

  group('UTF-16 孤立代理消毒（2026-12-29 真机报错）', () {
    test('sanitize 换孤立代理、保留正常 emoji', () {
      expect(sanitizeLoneSurrogates('a\uD83Db'), 'a\uFFFDb');
      expect(sanitizeLoneSurrogates('🔥短剧'), '🔥短剧');
      expect(hasLoneSurrogate('🔥'), isFalse);
    });

    test('JsonUtils.parse 消毒不成对转义，utf8.encode 不再抛', () {
      final v = JsonUtils.parse(r'{"name":"短剧\ud83d┃推荐"}') as Map;
      expect(v['name'], '短剧\uFFFD┃推荐');
      expect(() => utf8.encode(v['name'] as String), returnsNormally);
    });

    test('safeTruncate 不切开代理对', () {
      expect(safeTruncate('ab🔥cd', 3), 'ab');
      expect(safeTruncate('ab🔥cd', 4), 'ab🔥');
      expect(safeTruncate('abc', 10), 'abc');
    });

    test('模型层消毒旁路数据（dio Map/桥/存量读回）', () {
      final vod = T4Vod.fromJson({
        'vod_id': 'id\uD83D',
        'vod_name': '短剧\uD83D┃推荐',
        'vod_play_from': '主线\uD83D',
        'vod_play_url': '第1集\uD83D\$ep_001',
      });
      expect(vod.vodName, '短剧\uFFFD┃推荐');
      expect(vod.lines.single.name, '主线\uFFFD');
      expect(vod.lines.single.episodes.single.url, 'ep_001');
      expect(() => utf8.encode(vod.vodName), returnsNormally);
      final site = T4Site.fromJson({'key': 'Hgdh', 'name': '🔥\uD83D短剧'});
      expect(site.name, '🔥\uFFFD短剧');
    });

    test('JsonUtils encode/parseStrict 消毒', () {
      expect(JsonUtils.encode({'name': 'a\uD83Db'}), contains('a\uFFFDb'));
      final v = JsonUtils.parseStrict(r'{"name":"a\ud83db"}') as Map;
      expect(v['name'], 'a\uFFFDb');
    });

    test('空地址结果不可用判定（push 兜底触发口径）', () {
      expect(
          PlayResolver.isUsableResult(
              const T4PlayResult(type: PlayType.direct)),
          isFalse);
      expect(
          PlayResolver.isUsableResult(const T4PlayResult(
              type: PlayType.parse, parseUrl: '')),
          isFalse);
      expect(
          PlayResolver.isUsableResult(const T4PlayResult(
              type: PlayType.direct, url: 'https://cdn.example/a.m3u8')),
          isTrue);
    });

    test('分享未到壳子时留引导（未登录口径）', () {
      PanStore.instance.accounts.clear();
      PanStore.instance.takeover.clear();
      final first = PanPlayFirst(resolver: PanResolver.instance);
      first.noteShareUnresolved();
      final g = first.takeGuidance();
      expect(g?.message, contains('未返回网盘分享链接'));
      expect(g?.message, contains('未登录'));
    });

    test('源码契约：空地址 push 兜底与诊断日志收口 resolver', () {
      final r = _src(_resolver);
      expect(r, contains('playerContent 空地址，集地址走 push_agent 兜底'));
      expect(r, contains('pushFallbackDone: true'));
      expect(r, contains('解析入口 flag='));
      expect(r, contains('push detail 返回'));
      final c = _src(_controller);
      expect(c, contains('播放链最终失败'));
      expect(c, contains('点集 line='));
    });
  });

  group('接管关引导静默（2026-12-29 主人：关时别弹别跳）', () {
    setUp(() {
      PanStore.instance.accounts.clear();
      PanStore.instance.takeover.clear();
    });

    PanPlayFirst fresh() => PanPlayFirst(resolver: PanResolver.instance);

    test('已登录 + 接管关：分享未到壳子不留引导（只剩 jar 提示）', () {
      PanStore.instance.saveLogin('quark', credentials: {'cookie': 'c'});
      PanStore.instance.setTakeover('quark', false);
      final first = fresh();
      first.noteShareUnresolved();
      expect(first.takeGuidance(), isNull);
    });

    test('已登录 + 接管开：分享未到壳子引导照旧', () {
      PanStore.instance.saveLogin('quark', credentials: {'cookie': 'c'});
      PanStore.instance.setTakeover('quark', true);
      final first = fresh();
      first.noteShareUnresolved();
      expect(first.takeGuidance()?.message, contains('无从接管'));
    });

    test('未登录：接管开引导照旧，接管关静默', () {
      final on = fresh();
      on.noteShareUnresolved();
      expect(on.takeGuidance()?.message, contains('未登录'));
      PanStore.instance.setTakeover('quark', false);
      final off = fresh();
      off.noteShareUnresolved();
      expect(off.takeGuidance(), isNull);
    });

    test('登录失效：接管开引导照旧，接管关静默', () {
      PanStore.instance.saveLogin('quark', credentials: {'cookie': 'c'});
      PanStore.instance.setInvalid('quark', true);
      PanStore.instance.setTakeover('quark', true);
      final on = fresh();
      on.noteShareUnresolved();
      expect(on.takeGuidance()?.message, contains('已失效'));
      PanStore.instance.setTakeover('quark', false);
      final off = fresh();
      off.noteShareUnresolved();
      expect(off.takeGuidance(), isNull);
    });

    test('识别到分享 + 已登录 + 接管关：回退源且不留引导', () async {
      PanStore.instance.saveLogin('quark', credentials: {'cookie': 'c'});
      PanStore.instance.setTakeover('quark', false);
      final first = fresh();
      expect(await first.resolve('https://pan.quark.cn/s/abc123'), isNull);
      expect(first.takeGuidance(), isNull);
    });

    test('接管关清掉先前残留引导，防过期误跳', () {
      final first = fresh();
      first.noteShareUnresolved();
      PanStore.instance.setTakeover('quark', false);
      first.noteShareUnresolved();
      expect(first.takeGuidance(), isNull);
    });

    test('源码契约：引导唯一出口按 rawTakeover 门控', () {
      final s = _src(_panFirst);
      expect(s, contains('if (!PanStore.instance.rawTakeover(providerKey)) {'));
      expect(s, contains('内置网盘引导跳过'));
      expect(s, contains('壳子不弹引导不跳网盘管理'));
      // 三处引导出口都带 providerKey 进同一门控
      expect("_setGuidance('quark', '夸克网盘',".allMatches(s).length, 3);
      expect('_setGuidance(link.provider.key,'.allMatches(s).length, 1);
      expect('_setGuidance(\n          link.provider.key,'.allMatches(s).length, 1);
    });
  });
}
