// 网盘媒体库 MVP（2027-01-01 主人拍板缩略图方案）。
import 'dart:io' show File;

import 'package:ds_player/services/pan/media_library.dart';
import 'package:flutter_test/flutter_test.dart';

String src(String path) => File(path).readAsStringSync();

void main() {
  test('文件名解析：季集/冒号/尾巴清洗', () {
    final a = parseMediaName('宝贝赳赳 第三季 第12集 AC-Xunlei.mp4');
    expect(a.title, '宝贝赳赳');
    expect(a.season, 3);
    expect(a.episode, 12);
    final b = parseMediaName('宝宝巴士儿歌：第1话 拔萝卜.mp4');
    expect(b.title, '宝宝巴士儿歌');
    expect(b.episode, 1);
    final c = parseMediaName('Show.Name.S02E05.1080p.WEB-DL.x264.mkv');
    expect(c.season, 2);
    expect(c.episode, 5);
    expect(cnNum('二十九'), 29);
  });

  test('聚合：同剧多季合并+缩略图海报', () {
    final items = aggregateLibrary('acc1', [
      (path: '/影视/宝贝赳赳 第三季/宝贝赳赳 第三季 第2集.mp4', name: '宝贝赳赳 第三季 第2集.mp4', thumb: 'http://x/t.jpg'),
      (path: '/影视/宝贝赳赳 第三季/宝贝赳赳 第三季 第1集.mp4', name: '宝贝赳赳 第三季 第1集.mp4', thumb: ''),
      (path: '/影视/宝贝赳赳 第二季/宝贝赳赳 第二季 第1集.mp4', name: '宝贝赳赳 第二季 第1集.mp4', thumb: ''),
      (path: '/影视/某电影 (2023).mp4', name: '某电影 (2023).mp4', thumb: ''),
    ]);
    expect(items.length, 2);
    final show = items.firstWhere((i) => i.title == '宝贝赳赳');
    expect(show.seasons.length, 2);
    expect(show.episodeCount, 3);
    expect(show.poster, 'http://x/t.jpg');
    expect(show.seasons.last.episodes.first.epNo, 1);
  });

  test('源码契约：双视图+thumb+lib令牌+版本 1.3.64', () {
    expect(src('lib/pages/shell/scoped_vod_page.dart'), contains('媒体库'));
    expect(src('lib/pages/shell/scoped_vod_page.dart'), contains('资源库'));
    expect(src('lib/services/pan/pan_drive_client.dart'), contains("item['thumb']"));
    expect(src('lib/services/pan/pan_site_client.dart'), contains("startsWith('lib:')"));
    expect(src('lib/services/pan/pan_drive.dart'), contains('mediaRoot'));
    final pubspec = src('pubspec.yaml');
    expect(pubspec, contains('version: 1.3.64+192'));
    expect(pubspec, contains('- path: docs/changelog/v1.3.64.md'));
    expect(src('docs/changelog/v1.3.64.md'), contains('v1.3.64'));
  });
}
