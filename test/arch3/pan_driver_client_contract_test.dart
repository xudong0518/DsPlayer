// pan-driver 客户端契约测试（本机回环 HTTP，不依赖真实服务）：
// - Authorization: Bearer <token> 鉴权头与 /health 公开探活
// - /drives 元数据解析
// - login/start login/poll：409 NeedWeb 转 web step、done 凭据解析
// - probe / share resolve·list·file_url / cleanup
// - 错误映射：401 login_required、401 unauthorized、HTTP 错误、坏 JSON、缺令牌、连接失败
import 'dart:convert' show utf8;
import 'dart:io';

import 'package:ds_player/services/pan/pan_driver_client.dart';
import 'package:ds_player/utils/json_utils.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late HttpServer server;
  late int port;
  late Future<void> Function(HttpRequest req) handler;
  final seenAuth = <String?>[];
  final seenBodies = <String>[];

  setUp(() async {
    seenAuth.clear();
    seenBodies.clear();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    port = server.port;
    server.listen((req) async {
      seenAuth.add(req.headers.value(HttpHeaders.authorizationHeader));
      if ((req.method == 'POST')) {
        seenBodies.add(await utf8.decoder.bind(req).join());
      }
      try {
        await handler(req);
      } catch (_) {
        // 手用例内已接管响应
      }
    });
  });

  tearDown(() async {
    await server.close(force: true);
  });

  PanDriverClient client({String token = 'test-token'}) => PanDriverClient(
        endpoint: PanDriverEndpoint(
          baseUrl: 'http://127.0.0.1:$port',
          token: token,
          port: port,
        ),
      );

  Future<void> reply(
    HttpRequest req, {
    required int status,
    required Map<String, dynamic> body,
  }) async {
    req.response.statusCode = status;
    req.response.headers.contentType = ContentType.json;
    req.response.write(JsonUtils.encode(body));
    await req.response.close();
  }

  test('health 公开探活 + drives 带 Bearer 令牌并解析元数据', () async {
    handler = (req) async {
      if (req.uri.path == '/health') {
        await reply(req, status: 200, body: {
          'ok': true,
          'data': {
            'name': 'dsplayer-pan-driver',
            'version': '1.0.1',
            'drives': [
              {'id': 'quark', 'version': '1'},
            ],
          },
        });
        return;
      }
      if (req.uri.path == '/drives' && req.method == 'GET') {
        await reply(req, status: 200, body: {
          'ok': true,
          'data': [
            {
              'id': 'quark',
              'label': '夸克网盘',
              'version': '1.2.0',
              'loginModes': ['web', 'qrcode', 'sms', 'cookie'],
              'supportsShare': true,
              'probeable': true,
              'webLogin': {
                'capture': 'cookie',
                'url': 'https://pan.quark.cn/',
              },
            },
            {'id': 'weiyun', 'label': '腾讯微云', 'supportsShare': false},
          ],
        });
        return;
      }
      await reply(req, status: 404, body: {
        'ok': false,
        'error': {'code': 'not_found', 'message': 'not found'},
      });
    };

    final c = client();
    expect(await c.isHealthy(), isTrue);
    final drives = await c.drives();
    expect(drives.length, 2);
    expect(drives[0].id, 'quark');
    expect(drives[0].label, '夸克网盘');
    expect(drives[0].version, '1.2.0');
    expect(drives[0].loginModes, ['web', 'qrcode', 'sms', 'cookie']);
    expect(drives[0].supportsShare, isTrue);
    expect(drives[0].probeable, isTrue);
    expect(drives[0].webLogin?['capture'], 'cookie');
    expect(drives[1].supportsShare, isFalse);
    expect(drives[1].probeable, isFalse);

    // /health 不带鉴权；/drives 必须带 Bearer
    expect(seenAuth[0], isNull);
    expect(seenAuth[1], 'Bearer test-token');
  });

  test('login/start 409 NeedWeb 转 web step；login/poll done 解析凭据与账号名', () async {
    handler = (req) async {
      if (req.uri.path == '/drives/quark/login/start') {
        await reply(req, status: 409, body: {
          'ok': false,
          'error': {
            'code': 'need_web',
            'message': '请完成网页登录',
            'retryable': false,
          },
          'web': {
            'flowId': 'flow-web-1',
            'url': 'https://pan.quark.cn/',
            'capture': 'cookie',
            'cookieDomains': ['https://pan.quark.cn'],
            'readyWhen': {
              'type': 'cookie_has',
              'names': ['__pus', '__puus'],
            },
          },
        });
        return;
      }
      if (req.uri.path == '/drives/quark/login/poll') {
        await reply(req, status: 200, body: {
          'ok': true,
          'data': {
            'kind': 'done',
            'flowId': 'flow-web-1',
            'credentials': {
              'cookies': '__pus=a; __puus=b',
            },
            'account': {'name': '测试账号'},
          },
        });
        return;
      }
      await reply(req, status: 404, body: {
        'ok': false,
        'error': {'code': 'not_found', 'message': 'not found'},
      });
    };

    final c = client();
    final start = await c.loginStart('quark', 'web');
    expect(start.isWeb, isTrue);
    expect(start.kind, 'web');
    expect(start.flowId, 'flow-web-1');
    expect(start.message, '请完成网页登录');
    expect(start.web?['url'], 'https://pan.quark.cn/');
    expect(start.web?['capture'], 'cookie');

    final poll = await c.loginPoll(
      'quark',
      'flow-web-1',
      input: {
        'webResult': {
          'url': 'https://pan.quark.cn/',
          'cookies': '__pus=a; __puus=b',
        },
      },
    );
    expect(poll.isDone, isTrue);
    expect(poll.credentials['cookies'], '__pus=a; __puus=b');
    expect(poll.accountName, '测试账号');

    final startBody = JsonUtils.parseMap(seenBodies[0])!;
    expect(startBody['mode'], 'web');
    expect(startBody['input'], isA<Map>());
    final pollBody = JsonUtils.parseMap(seenBodies[1])!;
    expect(pollBody['flowId'], 'flow-web-1');
    expect((pollBody['input'] as Map)['webResult'], isA<Map>());
  });

  test('probe 成功 / 401 登录失效 / 服务令牌错误', () async {
    handler = (req) async {
      if (req.uri.path == '/drives/baidu/probe') {
        final body = JsonUtils.parseMap(seenBodies.last)!;
        final auth = body['auth'] as Map?;
        if (auth != null && auth['expired'] == true) {
          await reply(req, status: 401, body: {
            'ok': false,
            'error': {
              'code': 'login_required',
              'message': '登录已失效',
              'retryable': false,
            },
          });
          return;
        }
        await reply(req, status: 200, body: {
          'ok': true,
          'data': {
            'ok': true,
            'account': {'name': '百度用户', 'used': 1, 'total': 2},
            'authPatch': {'bduss': 'patched'},
          },
        });
        return;
      }
      await reply(req, status: 401, body: {
        'ok': false,
        'error': {
          'code': 'unauthorized',
          'message': '令牌无效',
          'retryable': false,
        },
      });
    };

    final ok = await client().probe('baidu', {'bduss': 'old'});
    expect(ok.ok, isTrue);
    expect(ok.accountName, '百度用户');
    expect(ok.authPatch['bduss'], 'patched');

    await expectLater(
      client().probe('baidu', {'expired': true}),
      throwsA(
        isA<PanDriverException>()
            .having((e) => e.code, 'code', 'login_required')
            .having((e) => e.statusCode, 'status', 401)
            .having((e) => e.message, 'message', '登录已失效'),
      ),
    );

    await expectLater(
      client().probe('other', const {}),
      throwsA(
        isA<PanDriverException>()
            .having((e) => e.code, 'code', 'unauthorized')
            .having((e) => e.message, 'message', '令牌无效'),
      ),
    );
  });

  test('share resolve / list / file_url / cleanup 契约与请求体', () async {
    handler = (req) async {
      if (req.uri.path == '/pan/share/resolve') {
        await reply(req, status: 200, body: {
          'ok': true,
          'data': {
            'share': {'type': 'quark', 'shareId': 's1'},
            'files': [
              {
                'id': 'f1',
                'name': '剧集.mp4',
                'size': 123,
                'isDirectory': false,
              },
            ],
            'authPatch': {'cookies': 'new'},
          },
        });
        return;
      }
      if (req.uri.path == '/pan/share/list') {
        await reply(req, status: 200, body: {
          'ok': true,
          'data': {
            'files': [
              {'id': 'd1', 'name': '目录', 'isDirectory': true},
            ],
            'authPatch': <String, dynamic>{},
          },
        });
        return;
      }
      if (req.uri.path == '/pan/share/file_url') {
        await reply(req, status: 200, body: {
          'ok': true,
          'data': {
            'url': 'https://cdn.example.com/a.mp4',
            'headers': {'Referer': 'https://pan.quark.cn/'},
            'fileName': '剧集.mp4',
            'expectedSize': 123,
            'cleanupToken': 'clean-1',
          },
        });
        return;
      }
      if (req.uri.path == '/pan/cleanup') {
        await reply(req, status: 200, body: {
          'ok': true,
          'data': {'cleaned': true},
        });
        return;
      }
      await reply(req, status: 404, body: {
        'ok': false,
        'error': {'code': 'not_found', 'message': 'not found'},
      });
    };

    final c = client();
    final resolved = await c.shareResolve(
      'quark',
      'https://pan.quark.cn/s/abc',
      password: '1234',
      auth: {'cookies': 'old'},
    );
    expect(resolved['share'], isA<Map>());
    expect((resolved['files'] as List).first['name'], '剧集.mp4');
    expect(resolved['authPatch'], {'cookies': 'new'});
    final resolveBody = JsonUtils.parseMap(seenBodies[0])!;
    expect(resolveBody['type'], 'quark');
    expect(resolveBody['password'], '1234');
    expect(resolveBody['auth'], {'cookies': 'old'});

    final listed = await c.shareList(
      'quark',
      share: {'type': 'quark', 'shareId': 's1'},
      parent: 'd1',
      auth: {'cookies': 'new'},
    );
    expect((listed['files'] as List).first['isDirectory'], isTrue);
    final listBody = JsonUtils.parseMap(seenBodies[1])!;
    expect(listBody['parent'], 'd1');
    expect(listBody['share'], isA<Map>());

    final fileUrl = await c.shareFileUrl(
      'quark',
      share: {'type': 'quark', 'shareId': 's1'},
      file: {'id': 'f1', 'name': '剧集.mp4'},
      auth: {'cookies': 'new'},
      forPlayback: true,
    );
    expect(fileUrl['url'], 'https://cdn.example.com/a.mp4');
    expect((fileUrl['headers'] as Map)['Referer'], 'https://pan.quark.cn/');
    expect(fileUrl['cleanupToken'], 'clean-1');
    final fileBody = JsonUtils.parseMap(seenBodies[2])!;
    expect(fileBody['forPlayback'], isTrue);
    expect((fileBody['file'] as Map)['id'], 'f1');

    await c.cleanup('clean-1');
    final cleanBody = JsonUtils.parseMap(seenBodies[3])!;
    expect(cleanBody['token'], 'clean-1');
  });

  test('错误映射：坏 JSON、HTTP 500、缺令牌与连接失败', () async {
    handler = (req) async {
      if (req.uri.path.startsWith('/drives/bad')) {
        req.response.statusCode = 200;
        req.response.write('not-json');
        await req.response.close();
        return;
      }
      if (req.uri.path.startsWith('/drives/broken')) {
        await reply(req, status: 500, body: {
          'ok': false,
          'error': {
            'code': 'internal',
            'message': '驱动内部错误',
            'retryable': true,
          },
        });
        return;
      }
      await reply(req, status: 404, body: {
        'ok': false,
        'error': {'code': 'not_found', 'message': 'not found'},
      });
    };

    // bad JSON
    await expectLater(
      client().loginStart('bad', 'web'),
      throwsA(
        isA<PanDriverException>().having(
          (e) => e.message,
          'message',
          contains('无法解析'),
        ),
      ),
    );

    // HTTP 500 错误信息透传
    await expectLater(
      client().loginStart('broken', 'web'),
      throwsA(
        isA<PanDriverException>()
            .having((e) => e.code, 'code', 'internal')
            .having((e) => e.message, 'message', '驱动内部错误'),
      ),
    );

    // 缺令牌：不发起请求直接报错
    await expectLater(
      client(token: '').drives(),
      throwsA(
        isA<PanDriverException>().having((e) => e.code, 'code', 'token_missing'),
      ),
    );

    // 连接失败：先拿到端口再关服务
    final dead = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final deadPort = dead.port;
    await dead.close(force: true);
    final deadClient = PanDriverClient(
      endpoint: PanDriverEndpoint(
        baseUrl: 'http://127.0.0.1:$deadPort',
        token: 't',
        port: deadPort,
      ),
    );
    await expectLater(
      deadClient.drives(),
      throwsA(
        isA<PanDriverException>()
            .having((e) => e.code, 'code', 'connect_failed')
            .having((e) => e.message, 'message', contains('无法连接网盘驱动服务')),
      ),
    );
  });
}
