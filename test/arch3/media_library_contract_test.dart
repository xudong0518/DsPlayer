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

  test('文件夹优先：1995 海尔兄弟案例+季归并+散文件', () {
    final items = aggregateLibrary('acc1', [
      // 文件名解析会出「1995 2 0」，文件夹名才是剧名
      (path: '/影视/海尔兄弟/1995 2 0 第2集.mp4', name: '1995 2 0 第2集.mp4', thumb: ''),
      (path: '/影视/海尔兄弟/1995 2 0 第1集.mp4', name: '1995 2 0 第1集.mp4', thumb: 'http://x/h.jpg'),
      (path: '/影视/海尔兄弟/1995 2 0 第10集.mp4', name: '1995 2 0 第10集.mp4', thumb: ''),
      // 纯季文件夹归并上级
      (path: '/影视/宝贝赳赳/第二季/02.mp4', name: '02.mp4', thumb: ''),
      (path: '/影视/宝贝赳赳/第一季/01.mp4', name: '01.mp4', thumb: ''),
      // 单文件电影文件夹用文件夹名（去年份）
      (path: '/电影/某电影 (2023) 1080p/whatever.mkv', name: 'whatever.mkv', thumb: ''),
      // 分类容器下散文件用文件名
      (path: '/电影/散片 (2024).mp4', name: '散片 (2024).mp4', thumb: ''),
      // 根目录散文件用文件名
      (path: '/根散片.mp4', name: '根散片.mp4', thumb: ''),
    ], root: '/');
    final haier = items.firstWhere((i) => i.title == '海尔兄弟');
    expect(haier.episodeCount, 3);
    expect(haier.poster, 'http://x/h.jpg');
    // 自然序 1/2/10
    expect(haier.seasons.single.episodes.map((e) => e.epNo).toList(), [1, 2, 10]);
    final jojo = items.firstWhere((i) => i.title == '宝贝赳赳');
    expect(jojo.seasons.map((s) => s.seasonNo).toList(), [1, 2]);
    expect(items.any((i) => i.title == '某电影'), isTrue);
    expect(items.any((i) => i.title == '散片'), isTrue);
    expect(items.any((i) => i.title == '根散片'), isTrue);
    expect(parseFolderTitle('Blue Planet 2').title, 'Blue Planet 2');
    expect(parseFolderTitle('海尔兄弟 1995').title, '海尔兄弟');
    expect(parseFolderTitle('海尔兄弟 1995').year, 1995);
  });

  test('源码契约：双视图+thumb+lib令牌+版本 1.3.71', () {
    expect(src('lib/pages/shell/scoped_vod_page.dart'), contains('媒体库'));
    expect(src('lib/pages/shell/scoped_vod_page.dart'), contains('资源库'));
    expect(src('lib/services/pan/pan_drive_client.dart'), contains("item['thumb']"));
    expect(src('lib/services/pan/pan_site_client.dart'), contains("startsWith('lib:')"));
    expect(src('lib/services/pan/pan_drive.dart'), contains('mediaRoot'));
    final pubspec = src('pubspec.yaml');
    expect(pubspec, contains('version: 1.3.71+199'));
    expect(pubspec, contains('- path: docs/changelog/v1.3.71.md'));
    expect(src('docs/changelog/v1.3.71.md'), contains('v1.3.71'));
  });
}
