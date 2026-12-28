import 'dart:convert' show base64Encode, utf8;
import 'dart:io';

import 'package:ds_player/services/pan/pan_drive.dart';
import 'package:ds_player/services/pan/pan_drive_client.dart';
import 'package:ds_player/services/pan/pan_site_client.dart';
import 'package:ds_player/services/t4/t4_client.dart';
import 'package:ds_player/utils/json_utils.dart';
import 'package:ds_player/utils/storage.dart';
import 'package:ds_player/utils/storage_key.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/test_env.dart';

void main() {
  setUpAll(initTestEnv);

  setUp(() async {
    await resetAllBoxes();
    PanDriveStore.instance.drives.clear();
  });

  group('网盘纯逻辑', () {
    test('媒体后缀与显示过滤', () {
      expect(panExtOf('demo.MP4'), 'mp4');
      expect(panExtOf('noext'), '');
      expect(panExtOf('.hidden'), '');
      expect(panIsMediaName('电影.mkv'), isTrue);
      expect(panIsMediaName('readme.txt'), isFalse);
      expect(panShowEntry(name: 'a.txt', isDir: false, showAll: false), isFalse);
      expect(panShowEntry(name: 'a.txt', isDir: false, showAll: true), isTrue);
      expect(panShowEntry(name: 'dir', isDir: true, showAll: false), isTrue);
    });

    test('路径拼接/末段/归一化', () {
      expect(panJoinPath('', 'a.mp4'), '/a.mp4');
      expect(panJoinPath('/', 'a.mp4'), '/a.mp4');
      expect(panJoinPath('/movies/', 'a.mp4'), '/movies/a.mp4');
      expect(panJoinPath('/movies', 'a.mp4'), '/movies/a.mp4');
      expect(panBaseName('/movies/demo.mp4'), 'demo.mp4');
      expect(panBaseName('/movies/'), 'movies');
      expect(panBaseName('/'), '');
      expect(panNormalizeDir(''), '/');
      expect(panNormalizeDir('media/'), '/media');
      expect(panNormalizeDir('/media///'), '/media');
      expect(panNormalizeDir('', fallback: '/root'), '/root');
    });

    test('人读体积', () {
      expect(panHumanSize(0), '');
      expect(panHumanSize(-1), '');
      expect(panHumanSize(512), '512 B');
      expect(panHumanSize(1536), '1.5 KB');
      expect(panHumanSize(2048), '2.0 KB');
      expect(panHumanSize(1048576), '1.0 MB');
      expect(panHumanSize(1073741824), '1.0 GB');
    });

    test('自定义请求头解析', () {
      final h = panParseHeaders(
        'User-Agent: DsPlayer\n'
        '\n'
        'bad-line\n'
        'X-Token:  abc def \n',
      );
      expect(h, {'User-Agent': 'DsPlayer', 'X-Token': 'abc def'});
    });

    test('播放令牌往返：含中文 / \$ / # / 空格', () {
      const path = '/电影/第 1 集\$试看#1.mp4';
      final token = panPlayToken('1001', path);
      expect(token, startsWith('pan://1001/'));
      expect(token.contains('\$'), isFalse);
      expect(token.contains('#'), isFalse);
      expect(panParsePlayToken(token), path);
      expect(panParsePlayToken('http://x/a.mp4'), isNull);
      expect(panParsePlayToken('pan://1001/'), isNull);
      expect(panParsePlayToken('pan://1001/@@@'), isNull);
    });

    test('账号 JSON 往返与缺省值', () {
      const acc = PanDriveAccount(
        id: 'a1',
        protocol: PanDriveProtocol.alist,
        name: '家用 NAS',
        url: 'http://nas.local:5244',
        user: 'u',
        pass: 'p',
        token: 't',
        root: '/media',
        showAll: true,
        allowSelfSigned: false,
        dirPassword: 'dp',
        headers: 'X-A: 1',
        checkedAt: 123,
        ok: true,
      );
      final back = PanDriveAccount.fromJson(acc.toJson())!;
      expect(back.id, 'a1');
      expect(back.protocol, PanDriveProtocol.alist);
      expect(back.name, '家用 NAS');
      expect(back.url, 'http://nas.local:5244');
      expect(back.user, 'u');
      expect(back.pass, 'p');
      expect(back.token, 't');
      expect(back.root, '/media');
      expect(back.showAll, isTrue);
      expect(back.allowSelfSigned, isFalse);
      expect(back.dirPassword, 'dp');
      expect(back.headers, 'X-A: 1');
      expect(back.checkedAt, 123);
      expect(back.ok, isTrue);
      expect(back.statusLabel, '连接正常');

      final min = PanDriveAccount.fromJson({
        'id': 'a2',
        'url': 'http://x',
      })!;
      expect(min.protocol, PanDriveProtocol.webdav);
      expect(min.root, '/');
      expect(min.showAll, isFalse);
      expect(min.allowSelfSigned, isTrue);
      expect(min.statusLabel, '未测试');
      expect(acc.copyWith(name: '改名', ok: false).statusLabel, '连接失败');

      expect(PanDriveAccount.fromJson({'id': '', 'url': 'http://x'}), isNull);
      expect(PanDriveAccount.fromJson({'id': 'a3'}), isNull);
    });

    test('虚拟点播源字段契约', () {
      const acc = PanDriveAccount(
        id: 'd9',
        protocol: PanDriveProtocol.webdav,
        name: 'NAS',
        url: 'http://nas.local/dav',
      );
      final site = panSiteOf(acc);
      expect(site.key, 'pan_d9');
      expect(panSiteKeyOf('d9'), 'pan_d9');
      expect(site.api, 'pan://d9');
      expect(site.sourceType, 'pan');
      expect(site.isPan, isTrue);
      expect(site.searchable, 0);
      expect(site.quickSearch, 0);
      expect(site.filterable, 0);
    });
  });

  group('WebDAV 207 解析', () {
    test('剔除自身、解码中文、识别目录与体积', () {
      const xml = r'''<?xml version="1.0" encoding="utf-8"?>
<d:multistatus xmlns:d="DAV:">
  <d:response>
    <d:href>/dav/movies/</d:href>
    <d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop></d:propstat>
  </d:response>
  <d:response>
    <d:href>/dav/movies/demo.mp4</d:href>
    <d:propstat><d:prop><d:resourcetype/><d:getcontentlength>2048</d:getcontentlength></d:prop></d:propstat>
  </d:response>
  <d:response>
    <d:href>/dav/movies/%E4%B8%AD%E6%96%87%20%E7%89%87.mkv</d:href>
    <d:propstat><d:prop><d:getcontentlength>1024</d:getcontentlength></d:prop></d:propstat>
  </d:response>
  <d:response>
    <d:href>http://nas.local:8080/dav/movies/sub/</d:href>
    <d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop></d:propstat>
  </d:response>
</d:multistatus>''';
      final entries = parseWebDavMultiStatus(xml, selfPath: '/dav/movies/');
      expect(entries.length, 3);
      expect(entries[0].name, 'demo.mp4');
      expect(entries[0].path, '/dav/movies/demo.mp4');
      expect(entries[0].isDir, isFalse);
      expect(entries[0].size, 2048);
      expect(entries[1].name, '中文 片.mkv');
      expect(entries[1].path, '/dav/movies/中文 片.mkv');
      expect(entries[1].size, 1024);
      expect(entries[2].name, 'sub');
      expect(entries[2].path, '/dav/movies/sub');
      expect(entries[2].isDir, isTrue);
    });

    test('空响应与非法 XML', () {
      expect(parseWebDavMultiStatus('', selfPath: '/'), isEmpty);
      expect(
        () => parseWebDavMultiStatus('<not-xml', selfPath: '/'),
        throwsA(isA<PanDriveException>()),
      );
    });

    test('WebDav rootPath 拼接地址路径与起始目录', () {
      final a = WebDavPanClient(const PanDriveAccount(
        id: 'w1',
        protocol: PanDriveProtocol.webdav,
        name: 'W',
        url: 'http://nas.local:8080/dav/',
        root: '/movies',
      ));
      expect(a.rootPath, '/dav/movies');
      final b = WebDavPanClient(const PanDriveAccount(
        id: 'w2',
        protocol: PanDriveProtocol.webdav,
        name: 'W',
        url: 'http://nas.local:8080/',
        root: '/',
      ));
      expect(b.rootPath, '/');
    });
  });

  group('网盘源 → 点播协议桥', () {
    test('detail → playRaw 直出直链与 authorization 头（无网络）', () async {
      const acc = PanDriveAccount(
        id: 'p1',
        protocol: PanDriveProtocol.webdav,
        name: 'NAS 网盘',
        url: 'http://nas.local:8080/dav',
        user: 'alice',
        pass: 'secret',
      );
      PanDriveStore.instance.save(acc);
      final site = panSiteOf(acc);
      final client = T4Client(site);

      final detail = await client.detail('/movies/demo.mp4');
      expect(detail, isNotNull);
      expect(detail!.vodId, '/movies/demo.mp4');
      expect(detail.vodName, 'demo.mp4');
      expect(detail.playUrl, contains('pan://p1/'));
      final token = detail.playUrl.split(r'$').last;
      expect(panParsePlayToken(token), '/movies/demo.mp4');

      final raw = await client.playRaw(playUrl: token);
      expect(raw, isNotNull);
      expect(raw!['parse'], 0);
      expect(raw['url'], 'http://nas.local:8080/movies/demo.mp4');
      final headers = raw['headers'] as Map;
      expect(
        headers['authorization'],
        'Basic ${base64Encode(utf8.encode('alice:secret'))}',
      );
    });

    test('空 vodId 返回 null；账号已删抛可读 StateError', () async {
      const acc = PanDriveAccount(
        id: 'p2',
        protocol: PanDriveProtocol.alist,
        name: 'AL',
        url: 'http://127.0.0.1:1',
      );
      PanDriveStore.instance.save(acc);
      expect(await PanSiteClient(panSiteOf(acc)).detail('   '), isNull);

      final ghost = panSiteOf(const PanDriveAccount(
        id: 'ghost',
        protocol: PanDriveProtocol.alist,
        name: '已删账号',
        url: 'http://127.0.0.1:1',
      ));
      await expectLater(
        PanSiteClient(ghost).detail('x'),
        throwsA(isA<StateError>()),
      );
    });

    test('Alist 协议：列表 → 源分类过滤/排序/翻页短路', () async {
      final server = await HttpServer.bind('127.0.0.1', 0);
      addTearDown(() => server.close(force: true));
      var seenAuth = '';
      const body = '{"code":200,"data":{"content":['
          '{"name":"a.mp4","is_dir":false,"size":2048},'
          '{"name":"films","is_dir":true,"size":0},'
          '{"name":"readme.txt","is_dir":false,"size":10},'
          '{"name":"b.MKV","is_dir":false,"size":1048576}'
          ']}}';
      server.listen((req) async {
        await req.drain<void>();
        seenAuth = req.headers.value('authorization') ?? '';
        req.response.headers.contentType = ContentType.json;
        req.response.write(body);
        await req.response.close();
      });

      final acc = PanDriveAccount(
        id: 'al1',
        protocol: PanDriveProtocol.alist,
        name: 'AList',
        url: 'http://127.0.0.1:${server.port}',
        token: 'tok-1',
      );
      PanDriveStore.instance.save(acc);
      final site = panSiteOf(acc);
      final client = T4Client(site);

      final page = await client.category(tid: '', pg: 1);
      expect(seenAuth, 'tok-1');
      expect(page.hasNext, isFalse);
      expect(
        page.list.map((v) => v.vodName).toList(),
        ['films', 'a.mp4', 'b.MKV'],
      );
      expect(page.list[0].vodTag, 'folder');
      expect(page.list[0].vodRemarks, '目录');
      expect(page.list[1].vodTag, 'file');
      expect(page.list[1].vodRemarks, '2.0 KB');
      expect(page.list[2].vodRemarks, '1.0 MB');

      // 开启「显示全部文件」后非媒体文件也展示
      PanDriveStore.instance.save(acc.copyWith(showAll: true));
      final all = await client.category(tid: '', pg: 1);
      expect(
        all.list.map((v) => v.vodName).toList(),
        ['films', 'a.mp4', 'b.MKV', 'readme.txt'],
      );

      // 网盘无分页：pg > 1 直接空页
      final p2 = await client.category(tid: '', pg: 2);
      expect(p2.list, isEmpty);
      expect(p2.hasNext, isFalse);
    });
  });

  group('PanDriveStore 持久化', () {
    test('保存/同 id 更新/删除并落 setting box', () {
      final store = PanDriveStore.instance;
      const acc = PanDriveAccount(
        id: 'd1',
        protocol: PanDriveProtocol.webdav,
        name: 'NAS',
        url: 'http://nas.local/dav',
      );
      store.save(acc);
      expect(store.byId('d1')?.name, 'NAS');
      final raw = GStorage.setting.get(SettingBoxKey.panDrives);
      expect(raw, isA<String>());
      final list = JsonUtils.parse(raw as String) as List;
      expect(list.length, 1);
      expect((list.first as Map)['protocol'], 'webdav');

      store.save(acc.copyWith(name: '改名'));
      expect(store.drives.length, 1);
      expect(store.byId('d1')?.name, '改名');

      store.remove('d1');
      expect(store.byId('d1'), isNull);
      expect(JsonUtils.parse(GStorage.setting.get(SettingBoxKey.panDrives) as String), isEmpty);
    });
  });
}
