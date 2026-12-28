import 'dart:convert' show base64Encode, utf8;
import 'dart:io';

import 'package:ds_player/services/proxy/source_proxy.dart';
import 'package:ds_player/utils/json_utils.dart';
import 'package:ds_player/utils/storage.dart';
import 'package:ds_player/utils/storage_key.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/test_env.dart';

Matcher _proxyError(String messagePart) => throwsA(
      predicate<Object>(
        (e) => e is SourceProxyException && e.message.contains(messagePart),
      ),
    );

void main() {
  setUpAll(initTestEnv);
  setUp(() async {
    await resetAllBoxes();
    SourceProxyStore.instance
      ..ensureLoaded()
      ..subscriptions.clear()
      ..activeId.value = ''
      ..routeEnabled.value = false
      ..localProxy.value = ''
      ..whitelist.clear();
  });

  group('parseClashProxyNames', () {
    const yaml = '''
mixed-port: 7890
proxies:
  - name: "香港 01"
    type: ss
    server: hk.example.com
    port: 443
  - {name: "SG, 02", type: trojan, server: sg.example.com, port: 443}
  - name: 'US 03' # comment
    type: vmess
  - name: SG-05 # inline comment
    type: ss
  - {name: JP-04, type: ss}
  - {name: JP-04, type: ss}
proxy-groups:
  - name: PROXY
    type: select
    proxies:
      - 香港 01
''';

    test('Clash YAML：块式/行内/引号与注释/去重/止于下一顶层键', () {
      expect(
        parseClashProxyNames(yaml),
        ['香港 01', 'SG, 02', 'US 03', 'SG-05', 'JP-04'],
      );
    });

    test('整包 base64 订阅自动解开再解析', () {
      final wrapped = base64Encode(utf8.encode(yaml));
      expect(
        parseClashProxyNames(wrapped),
        ['香港 01', 'SG, 02', 'US 03', 'SG-05', 'JP-04'],
      );
    });

    test('节点 URI 列表（base64 包裹与明文）：#备注解码 + 去重', () {
      const list = 'ss://YWVzLTI1Ni1nY206cGFzcw@1.2.3.4:443#%E9%A6%99%E6%B8%AF01\n'
          'trojan://pwd@host.example.com:443#US%2002\n'
          'ss://abc@1.2.3.4:443#%E9%A6%99%E6%B8%AF01\n';
      expect(parseClashProxyNames(list), ['香港01', 'US 02']);
      expect(
        parseClashProxyNames(base64Encode(utf8.encode(list))),
        ['香港01', 'US 02'],
      );
    });

    test('vmess 节点取 JSON 的 ps', () {
      final body = base64Encode(
        utf8.encode('{"v":"2","ps":"日本 03","add":"x.example.com"}'),
      );
      expect(parseClashProxyNames('vmess://$body'), ['日本 03']);
    });

    test('无节点内容返回空表', () {
      expect(parseClashProxyNames(''), isEmpty);
      expect(parseClashProxyNames('hello world'), isEmpty);
    });
  });

  group('normalizeProxyAddress', () {
    test('归一化 host:port', () {
      expect(normalizeProxyAddress('127.0.0.1:7890'), '127.0.0.1:7890');
      expect(normalizeProxyAddress(' http://127.0.0.1:7890/ '), '127.0.0.1:7890');
      expect(
        normalizeProxyAddress('https://user:pass@localhost:8080/path'),
        'localhost:8080',
      );
      expect(normalizeProxyAddress('localhost:8080'), 'localhost:8080');
      expect(normalizeProxyAddress('192.168.1.2:1080'), '192.168.1.2:1080');
    });

    test('不合法地址返回空串', () {
      expect(normalizeProxyAddress(''), '');
      expect(normalizeProxyAddress('   '), '');
      expect(normalizeProxyAddress('127.0.0.1'), '');
      expect(normalizeProxyAddress('127.0.0.1:0'), '');
      expect(normalizeProxyAddress('127.0.0.1:65536'), '');
      expect(normalizeProxyAddress('http://:7890'), '');
      expect(normalizeProxyAddress('abc:def'), '');
    });
  });

  group('ProxySubscription JSON', () {
    test('往返保留字段', () {
      const sub = ProxySubscription(
        id: 's1',
        name: '机场',
        url: 'http://x/sub',
        proxyNames: ['A', 'B'],
        updatedAt: 99,
      );
      final back = ProxySubscription.fromJson(sub.toJson())!;
      expect(back.id, 's1');
      expect(back.name, '机场');
      expect(back.url, 'http://x/sub');
      expect(back.proxyNames, ['A', 'B']);
      expect(back.updatedAt, 99);
    });

    test('缺名取 host、节点名去空去重、必填缺失返回 null', () {
      final d = ProxySubscription.fromJson({
        'id': 's2',
        'url': 'http://host.example.com/sub',
        'proxyNames': [' A ', '', 'A', 'B'],
      })!;
      expect(d.name, 'host.example.com');
      expect(d.proxyNames, ['A', 'B']);
      expect(d.updatedAt, 0);
      expect(ProxySubscription.fromJson({'id': '', 'url': 'http://x'}), isNull);
      expect(ProxySubscription.fromJson({'id': 's3'}), isNull);
    });
  });

  group('SourceProxyStore 路由闸门与持久化', () {
    test('开关 + 代理地址 + 白名单三项齐备才命中', () {
      final s = SourceProxyStore.instance;
      expect(s.proxyForSite('k1'), isNull);

      expect(s.setLocalProxy('http://127.0.0.1:7890/'), isTrue);
      expect(s.localProxy.value, '127.0.0.1:7890');
      expect(s.setLocalProxy('bad'), isFalse);
      expect(s.localProxy.value, '127.0.0.1:7890');

      expect(s.proxyForSite('k1'), isNull); // 路由关
      s.setRouteEnabled(true);
      expect(s.proxyForSite('k1'), isNull); // 未进白名单

      s
        ..setWhitelisted('k1', true)
        ..setWhitelisted('k1', true) // 幂等
        ..setWhitelisted('   ', true); // 空 key 忽略
      expect(s.isWhitelisted('k1'), isTrue);
      expect(s.proxyForSite('k1'), '127.0.0.1:7890');
      expect(s.proxyForSite('k2'), isNull);

      final raw = GStorage.setting.get(SettingBoxKey.sourceProxyConfig) as String;
      final map = JsonUtils.parseMap(raw)!;
      expect(map['routeEnabled'], isTrue);
      expect(map['localProxy'], '127.0.0.1:7890');
      expect(map['whitelist'], ['k1']);
      expect(map['subscriptions'], isEmpty);

      s.setWhitelisted('k1', false);
      expect(s.proxyForSite('k1'), isNull);
      expect(s.setLocalProxy(''), isTrue);
      expect(s.localProxy.value, '');
    });
  });

  group('订阅拉取/刷新/切换/删除', () {
    test('全链路与失败分支', () async {
      var body =
          'proxies:\n  - name: "香港 01"\n  - {name: 日本 02, type: ss}\n';
      final server = await HttpServer.bind('127.0.0.1', 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        await req.drain<void>();
        if (req.uri.path == '/missing') {
          req.response.statusCode = 404;
        } else {
          req.response.headers.contentType = ContentType.text;
          req.response.write(body);
        }
        await req.response.close();
      });
      final base = 'http://127.0.0.1:${server.port}';
      final store = SourceProxyStore.instance;

      // 入参校验（不发请求）
      await expectLater(
        store.addSubscription(url: '   '),
        _proxyError('请填写订阅地址'),
      );
      await expectLater(
        store.addSubscription(url: 'ftp://x/sub'),
        _proxyError('http/https'),
      );

      final s1 = await store.addSubscription(
        url: '$base/sub.yaml',
        name: '我的订阅',
      );
      expect(s1.name, '我的订阅');
      expect(s1.proxyNames, ['香港 01', '日本 02']);
      expect(store.activeId.value, s1.id);
      expect(store.subscriptions.length, 1);

      // 第二条默认名取 host；当前订阅仍为首条
      final s2 = await store.addSubscription(url: '$base/sub2.yaml');
      expect(s2.name, '127.0.0.1');
      expect(store.activeId.value, s1.id);

      store.setActive(s2.id);
      expect(store.activeId.value, s2.id);
      store.setActive('not-exist');
      expect(store.activeId.value, s2.id);

      // 刷新更新节点表
      body = 'proxies:\n  - name: 刷新节点\n';
      final refreshed = await store.refreshSubscription(s1.id);
      expect(refreshed.proxyNames, ['刷新节点']);
      expect(store.byId(s1.id)!.proxyNames, ['刷新节点']);
      await expectLater(
        store.refreshSubscription('nope'),
        _proxyError('订阅不存在'),
      );

      final map = JsonUtils.parseMap(
        GStorage.setting.get(SettingBoxKey.sourceProxyConfig) as String,
      )!;
      expect((map['subscriptions'] as List).length, 2);
      expect(map['activeId'], s2.id);

      // 删除当前 → 回退剩余首条；删光 → 空串
      store.removeSubscription(s2.id);
      expect(store.activeId.value, s1.id);
      store.removeSubscription(s1.id);
      expect(store.activeId.value, '');
      expect(store.subscriptions, isEmpty);

      // 拉取失败 / 无节点内容
      await expectLater(
        store.addSubscription(url: '$base/missing'),
        _proxyError('订阅拉取失败（检查地址与网络）'),
      );
      body = 'hello world';
      await expectLater(
        store.addSubscription(url: '$base/plain.txt'),
        _proxyError('未解析到节点'),
      );
    });
  });
}
