import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 真机回归契约（构建#50）：过盾示例裸全局 request 未定义、netdisk
/// 本地模块未注册。宿主必须注入全局 request 且内置模块内容直传 worker。
void main() {
  test('drpy3 宿主注入全局 request/req 委托桥 req', () {
    final host = File('lib/services/drpy3/drpy3_host.dart').readAsStringSync();
    expect(host, contains('g.request ='));
    expect(host, contains("action: 'req'"));
    expect(host, contains('bridge'));
  });

  test('内置本地模块随 load 直传且 loadAsset 优先命中', () {
    final client =
        File('lib/services/drpy3/drpy3_spider_client.dart').readAsStringSync();
    final service =
        File('lib/services/drpy3/drpy3_service.dart').readAsStringSync();
    final worker =
        File('lib/services/drpy3/drpy3_worker.dart').readAsStringSync();
    expect(client, contains('_bundledModuleContents'));
    expect(client, contains('localModules:'));
    expect(service, contains("'localModules': ?localModules"));
    expect(worker, contains('_localModules[key]'));
  });

  test('示例源用 ctx 签名取 request', () {
    final shield =
        File('plugins/demo-sources/spider/dr3/过盾示例d3.js').readAsStringSync();
    final disk =
        File('plugins/demo-sources/spider/dr3/网盘分享示例d3.js')
            .readAsStringSync();
    expect(shield, contains('ctx.request'));
    expect(disk, contains('request: ctx.request'));
    expect(disk, contains('async home(ctx)'));
  });
}
