// 媒体库点击修复（2027-01-01 主人真机：最近观看点不了/条目不展开）。
import 'dart:io' show File;

import 'package:flutter_test/flutter_test.dart';

String src(String path) => File(path).readAsStringSync();

void main() {
  test('源码契约：最近观看续播+预置选集+分类展开+版本 1.3.71', () {
    final page = src('lib/pages/pan_library/media_library_page.dart');
    expect(page, contains('_openRecent'));
    expect(page, contains('presetEpisodes: true'));
    expect(page, contains('_openCategory'));
    expect(page, contains('preventDuplicates: false'));
    final pubspec = src('pubspec.yaml');
    expect(pubspec, contains('version: 1.3.71+199'));
    expect(pubspec, contains('- path: docs/changelog/v1.3.71.md'));
    expect(src('docs/changelog/v1.3.71.md'), contains('v1.3.71'));
  });
}
