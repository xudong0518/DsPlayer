// 网盘开关即时生效 + 目录选集（2027-01-01 主人 v1.3.61 截图：
// 显示全部文件开关未生效、播放只有一集需目录选集）。
import 'dart:io' show File;

import 'package:ds_player/services/pan/pan_drive.dart'
    show
        panEpisodeCap,
        panEpisodeName,
        panIsMediaName,
        panNaturalCompare,
        panParentDir,
        panShowEntry;
import 'package:flutter_test/flutter_test.dart';

String src(String path) => File(path).readAsStringSync();

void main() {
  test('纯函数：集名去后缀+消毒分隔符', () {
    expect(panEpisodeName('E01交通工具.mp4'), 'E01交通工具');
    expect(panEpisodeName('a\$b#c.mkv'), 'a b c');
    expect(panEpisodeName('.mp4'), '视频');
    expect(panEpisodeName('无后缀'), '无后缀');
  });

  test('纯函数：父目录与自然序', () {
    expect(panParentDir('/天翼云盘/影视/a.mp4'), '/天翼云盘/影视');
    expect(panParentDir('/a.mp4'), '/');
    expect(panParentDir('a.mp4'), '');
    final names = ['第10集.mp4', '第2集.mp4', '第1集.mp4']
      ..sort(panNaturalCompare);
    expect(names, ['第1集.mp4', '第2集.mp4', '第10集.mp4']);
  });

  test('纯函数：strm 进白名单、目录恒显', () {
    expect(panIsMediaName('x.strm'), isTrue);
    expect(panShowEntry(name: '我的图片', isDir: true, showAll: false),
        isTrue);
    expect(panShowEntry(name: 'a.txt', isDir: false, showAll: false),
        isFalse);
    expect(panEpisodeCap, 500);
  });

  test('源码契约：广播重拉+双线路选集+版本 1.3.62', () {
    expect(src('lib/services/pan/pan_drive.dart'),
        contains('final revision = 0.obs'));
    expect(src('lib/pages/folder/folder_controller.dart'),
        contains('PanDriveStore.instance.revision'));
    expect(src('lib/pages/vod/vod_controller.dart'),
        contains('PanDriveStore.instance.revision'));
    final detail = src('lib/services/pan/pan_site_client.dart');
    expect(detail, contains('本目录'));
    expect(detail, contains('仅此文件'));
    expect(detail, contains('panEpisodeCap'));
    expect(src('lib/pages/shared/vod_entry.dart'),
        contains('initialEpisode: site.isPan'));
    expect(src('lib/pages/settings/pan_manage_page.dart'),
        contains('文件夹始终显示'));
    final pubspec = src('pubspec.yaml');
    expect(pubspec, contains('version: 1.3.64+192'));
    expect(pubspec, contains('- path: docs/changelog/v1.3.62.md'));
    expect(src('docs/changelog/v1.3.62.md'), contains('v1.3.62'));
    expect(src('docs/changelog/README.md'), contains('[v1.3.62]'));
    expect(src('docs/README.md'), contains('v1.3.62.md'));
  });
}
