// ignore_for_file: cascade_invocations
import 'package:ds_player/models/t4/merge_play_list.dart';
import 'package:ds_player/models/t4/t4.dart';
import 'package:flutter_test/flutter_test.dart';

T4Vod vod(String id, {String name = '', String pic = ''}) =>
    T4Vod(vodId: id, vodName: name, vodPic: pic);

void main() {
  group('MergePlayList 基础追加', () {
    test('seed 跳过空 id/重复；名称兜底顺序：条目名 > fallback > 第N集', () {
      final list = MergePlayList();
      expect(list.seed(id: '  ', meta: vod('  ', name: 'x')), isFalse);
      expect(list.seed(id: 'a', meta: vod('a', name: ''), fallbackName: '兜底'),
          isTrue);
      expect(list.seed(id: 'a', meta: vod('a', name: '重复')), isFalse);
      expect(list.seed(id: 'b', meta: vod('b', name: '')), isTrue);
      expect(list.episodes.map((e) => e.url), ['a', 'b']);
      expect(list.episodes.map((e) => e.name), ['兜底', '第2集']);
    });

    test('appendItems 跳过空 id、去重、已有条目刷新元数据/名称并保留 url', () {
      final list = MergePlayList()..seed(id: 'a', meta: vod('a', name: '旧名'));
      final episodesRef = list.episodes;
      final r = list.appendItems([
        vod('', name: '脏'),
        vod('a', name: '新名', pic: 'http://pic/a.jpg'),
        vod('b', name: '', pic: 'http://pic/b.jpg'),
        vod('b', name: '重复同页'),
      ]);
      expect(r.added, 1);
      expect(r.changed, isTrue);
      expect(identical(list.episodes, episodesRef), isTrue,
          reason: '原地修改列表引用（T4PlayLine 共享）');
      expect(list.episodes.map((e) => e.url), ['a', 'b']);
      expect(list.episodes[0].name, '新名');
      expect(list.episodes[0].url, 'a');
      expect(list.episodes[1].name, '重复同页');
      expect(list.displayPicOfId('a'), 'http://pic/a.jpg');
      expect(list.indexOfId('b'), 1);
      expect(list.containsId('b'), isTrue);
    });

    test('达到上限后不再追加；isFull 生效', () {
      final list = MergePlayList(maxEpisodes: 3);
      list.appendItems([vod('1', name: '1'), vod('2', name: '2')]);
      final r = list.appendItems([vod('3', name: '3'), vod('4', name: '4')]);
      expect(r.added, 1);
      expect(list.episodes.length, 3);
      expect(list.isFull, isTrue);
      expect(list.containsId('4'), isFalse);
    });

    test('displayName / displayPic 空值处理与 clear 复位', () {
      final list = MergePlayList()..seed(id: 'a', meta: vod('a', name: '  '));
      expect(list.displayNameOfId('a'), '第1集');
      expect(list.displayPicOfId('a'), '');
      expect(list.displayNameOfId(''), isNull);
      list.clear();
      expect(list.episodes, isEmpty);
      expect(list.containsId('a'), isFalse);
      // clear 后锚点状态一并清空
      list
        ..seed(id: 'a', meta: vod('a', name: 'A'))
        ..markAnchor('a')
        ..clear()
        ..seed(id: 'b', meta: vod('b', name: 'B'))
        ..appendItems([vod('a', name: 'A'), vod('c', name: 'C')]);
      expect(list.episodes.map((e) => e.url), ['b', 'a', 'c']);
    });
  });

  group('MergePlayList 锚点源顺序（先播后补）', () {
    test('点第 2 条：先播 B，首页到达后重排为 A,B,C', () {
      final list = MergePlayList()..seed(id: 'b', meta: vod('b', name: 'B'));
      list.markAnchor('b');
      list.appendItems([
        vod('a', name: 'A'),
        vod('b', name: 'B'),
        vod('c', name: 'C'),
      ]);
      expect(list.episodes.map((e) => e.url), ['a', 'b', 'c']);
      expect(list.indexOfId('b'), 1);
      // 锚点已命中，后续页正常尾追加
      list.appendItems([vod('d', name: 'D')]);
      expect(list.episodes.map((e) => e.url), ['a', 'b', 'c', 'd']);
    });

    test('跨页历史恢复：锚点前页插到前面，命中页后锚点前/后各归其位', () {
      final list = MergePlayList()
        ..seed(id: 'r', meta: vod('r', name: '历史旧名'), fallbackName: '历史旧名');
      list.markAnchor('r');
      final ref = list.episodes;
      list.appendItems([vod('a', name: 'A'), vod('b', name: 'B')]);
      expect(list.episodes.map((e) => e.url), ['a', 'b', 'r']);
      expect(list.indexOfId('r'), 2);
      list.appendItems([
        vod('c', name: 'C'),
        vod('r', name: '恢复真名', pic: 'http://pic/r.jpg'),
        vod('d', name: 'D'),
      ]);
      expect(list.episodes.map((e) => e.url), ['a', 'b', 'c', 'r', 'd']);
      expect(list.indexOfId('r'), 3);
      expect(list.displayNameOfId('r'), '恢复真名');
      expect(list.displayPicOfId('r'), 'http://pic/r.jpg');
      expect(identical(list.episodes, ref), isTrue);
      list.appendItems([vod('e', name: 'E')]);
      expect(list.episodes.map((e) => e.url), ['a', 'b', 'c', 'r', 'd', 'e']);
    });

    test('锚点条目不在任何分类页：其他页仍插在锚点前，锚点保留可播', () {
      final list = MergePlayList()..seed(id: 'gone', meta: vod('gone', name: '旧片'));
      list.markAnchor('gone');
      list.appendItems([vod('a', name: 'A')]);
      list.appendItems([vod('b', name: 'B')]);
      expect(list.episodes.map((e) => e.url), ['a', 'b', 'gone']);
      expect(list.indexOfId('gone'), 2);
    });

    test('空页/全重复页不破坏锚点顺序', () {
      final list = MergePlayList()..seed(id: 'b', meta: vod('b', name: 'B'));
      list.markAnchor('b');
      final empty = list.appendItems([]);
      expect(empty.added, 0);
      expect(empty.changed, isFalse);
      list.appendItems([vod('a', name: 'A')]);
      expect(list.episodes.map((e) => e.url), ['a', 'b']);
    });
  });
}
