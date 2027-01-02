// 媒体库最近观看查看全部+清除（2027-01-01 主人新增）。
import 'dart:io' show File;

import 'package:flutter_test/flutter_test.dart';

String src(String path) => File(path).readAsStringSync();

void main() {
  test('源码契约：最近观看查看全部+清除只清pan+版本 1.3.71', () {
    final page = src('lib/pages/pan_library/media_library_page.dart');
    expect(page, contains('_openRecentAll'));
    expect(page, contains("'最近观看 \${all.length} ›'"));
    expect(page, isNot(contains("Text('查看全部")));
    expect(page, contains('_confirmClearRecent'));
    expect(page, contains('清除最近观看'));
    // 只清 pan 源条目：过滤 pan_ 前缀后逐条 remove，不全量 clear
    expect(page, contains("key.startsWith('pan_')"));
    expect(page, contains('HistoryService.to.remove(e.key)'));
    expect(page, isNot(contains('HistoryService.to.clear')));
    final pubspec = src('pubspec.yaml');
    expect(pubspec, contains('version: 1.3.71+199'));
    expect(pubspec, contains('- path: docs/changelog/v1.3.71.md'));
    expect(src('docs/changelog/v1.3.71.md'), contains('v1.3.71'));
  });
}
