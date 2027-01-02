// 网盘开关诊断（2027-01-01 主人 v1.3.62 反馈开关仍无反应）。
import 'dart:io' show File;

import 'package:flutter_test/flutter_test.dart';

String src(String path) => File(path).readAsStringSync();

void main() {
  test('源码契约：诊断日志+清推荐缓存+版本 1.3.71', () {
    expect(src('lib/pages/settings/pan_manage_page.dart'),
        contains('showAll=\${account.showAll}'));
    final client = src('lib/services/pan/pan_site_client.dart');
    expect(client, contains('过滤前='));
    expect(client, contains('过滤后='));
    expect(src('lib/pages/vod/vod_controller.dart'),
        contains('_homeList.clear();\n        reload();'));
    final pubspec = src('pubspec.yaml');
    expect(pubspec, contains('version: 1.3.71+199'));
    expect(pubspec, contains('- path: docs/changelog/v1.3.71.md'));
    expect(src('docs/changelog/v1.3.71.md'), contains('v1.3.71'));
    expect(src('docs/changelog/README.md'), contains('[v1.3.71]'));
    expect(src('docs/README.md'), contains('v1.3.71.md'));
  });
}
