// 媒体库最近观看海报网格+搜索（2027-01-01 主人要求）。
import 'dart:io' show File;

import 'package:flutter_test/flutter_test.dart';

String src(String path) => File(path).readAsStringSync();

void main() {
  test('源码契约：查看全部海报网格+搜索过滤+版本 1.3.69', () {
    final page = src('lib/pages/pan_library/media_library_page.dart');
    // 查看全部同分类展开海报网格，单条删/清除保留
    expect(page, contains('_recentPosterCard'));
    expect(page, contains('GridView.builder'));
    expect(page, contains('_confirmClearRecent'));
    expect(page, contains('HistoryService.to.remove(e.key)'));
    // 搜索：输入框实时过滤影视名，结果网格，空态
    expect(page, contains('搜索媒体库影视名'));
    expect(page, contains('_searchResults'));
    expect(page, contains('i.title.toLowerCase().contains(q)'));
    expect(page, contains('没有找到'));
    final pubspec = src('pubspec.yaml');
    expect(pubspec, contains('version: 1.3.69+197'));
    expect(pubspec, contains('- path: docs/changelog/v1.3.69.md'));
    expect(src('docs/changelog/v1.3.69.md'), contains('v1.3.69'));
  });
}
