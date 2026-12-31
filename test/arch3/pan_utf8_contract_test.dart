// 自建网盘中文路径 UTF-8 修复（2027-01-01 主人 v1.3.60 日志：
// Alist 中文目录 Invalid argument + home 连接拒绝刷 E）。
import 'dart:convert' show utf8;
import 'dart:io' show File;

import 'package:ds_player/services/pan/pan_drive_client.dart'
    show PanDriveException, panBodyUtf8Bytes, panUnreachableMessage;
import 'package:flutter_test/flutter_test.dart';

String src(String path) => File(path).readAsStringSync();

void main() {
  test('纯函数：中文 JSON 请求体 UTF-8 字节往返', () {
    const body = '{"path":"/天翼云盘","password":"","page":1}';
    expect(utf8.decode(panBodyUtf8Bytes(body)), body);
  });

  test('纯函数：连不上文案分类 + origin 脱敏', () {
    expect(
      panUnreachableMessage(
          'Connection refused', 'http://user:pass@127.0.0.1:5244/dav'),
      contains('服务未启动或地址/端口不对'),
    );
    expect(
      panUnreachableMessage(
          'Connection refused', 'http://user:pass@127.0.0.1:5244/dav'),
      isNot(contains('pass')),
    );
    expect(panUnreachableMessage('Failed host lookup: x', 'http://x:1'),
        contains('域名解析失败'));
    expect(const PanDriveException('x', unreachable: true).unreachable,
        isTrue);
  });

  test('源码契约：UTF-8 下发+降级+版本 1.3.61', () {
    final client = src('lib/services/pan/pan_drive_client.dart');
    expect(client, contains('req.add(bytes)'));
    expect(client, isNot(contains('req.write(body)')));
    expect(client, contains('application/json; charset=utf-8'));
    final t4 = src('lib/services/t4/t4_client.dart');
    expect(t4, contains('e.unreachable'));
    expect(t4, contains('LogLevel.warn'));
    final pubspec = src('pubspec.yaml');
    expect(pubspec, contains('version: 1.3.61+189'));
    expect(pubspec, contains('- path: docs/changelog/v1.3.61.md'));
    expect(src('docs/changelog/v1.3.61.md'), contains('v1.3.61'));
    expect(src('docs/changelog/README.md'), contains('[v1.3.61]'));
    expect(src('docs/README.md'), contains('v1.3.61.md'));
  });
}
