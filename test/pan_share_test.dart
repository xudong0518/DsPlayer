import 'package:ds_player/services/pan/pan_provider.dart';
import 'package:ds_player/services/pan/pan_share.dart';
import 'package:flutter_test/flutter_test.dart';

/// 内置网盘骨架（对照版 v1.3.10）的纯逻辑契约：分享链接识别（含提取码）与
/// 「整部选集」挑选（只要视频、按集号排序、字幕图片不进选集）
void main() {
  group('分享链接识别', () {
    test('纯链接：识别网盘 + 无提取码', () {
      final s = parsePanShare('https://pan.quark.cn/s/abc123');
      expect(s, isNotNull);
      expect(s!.provider.key, 'quark');
      expect(s.url, 'https://pan.quark.cn/s/abc123');
      expect(s.pwd, isEmpty);
    });

    test('带说明与提取码的粘贴块：抠出链接与 4 位码', () {
      final s = parsePanShare('看这个 链接：https://pan.baidu.com/s/1AbCdEf 提取码: x9k2 速存');
      expect(s, isNotNull);
      expect(s!.provider.key, 'baidu');
      expect(s.url, 'https://pan.baidu.com/s/1AbCdEf');
      expect(s.pwd, 'x9k2');
    });

    test('链接内嵌 pwd 参数优先于正文提取码', () {
      final s = parsePanShare(
          'https://pan.baidu.com/s/1AbCdEf?pwd=aa11 提取码: bb22');
      expect(s!.pwd, 'aa11');
    });

    test('句末中文标点不粘进链接', () {
      final s = parsePanShare('https://cloud.189.cn/t/abcdef，失效不补');
      expect(s!.url, 'https://cloud.189.cn/t/abcdef');
    });

    test('非网盘链接返回 null（原链路交给接口）', () {
      expect(parsePanShare('https://example.com/vod/123'), isNull);
      expect(parsePanShare('不是链接'), isNull);
      expect(parsePanShare('   '), isNull);
    });

    test('子域名后缀匹配（www./带端口不影响）', () {
      expect(panProviderOfUrl('https://www.aliyundrive.com/s/x')?.key, 'aliyun');
      expect(panProviderOfUrl('http://lanzoux.com/iabc')?.key, 'lanzou');
      expect(panProviderOfUrl('https://foo.example.com/s/x'), isNull);
    });
  });

  group('整部选集挑选', () {
    PanFile f(String name, {bool dir = false}) =>
        PanFile(name: name, path: '/p/$name', isDir: dir);

    test('只要视频：字幕/图片/nfo/目录全部剔除', () {
      final picked = pickEpisodeFiles([
        f('第1集.mp4'),
        f('第1集.srt'),
        f('cover.jpg'),
        f('info.nfo'),
        f('S01E02.mkv'),
        f('子目录', dir: true),
      ]);
      expect(picked.map((e) => e.name), ['第1集.mp4', 'S01E02.mkv']);
    });

    test('按集号排序：第9集排在第10集之前（自然序而非字典序）', () {
      final picked = pickEpisodeFiles([
        f('剧名 第10集.mp4'),
        f('剧名 第2集.mp4'),
        f('剧名 第9集.mp4'),
      ]);
      expect(picked.map((e) => e.name), [
        '剧名 第2集.mp4',
        '剧名 第9集.mp4',
        '剧名 第10集.mp4',
      ]);
    });

    test('混合命名（第N集 / EP N / 尾部数字）统一按集号排', () {
      final picked = pickEpisodeFiles([
        f('EP03.mp4'),
        f('第1集.mp4'),
        f('第2话.mkv'),
      ]);
      expect(picked.map((e) => e.name), ['第1集.mp4', '第2话.mkv', 'EP03.mp4']);
    });

    test('无集号文件排在带集号之后，且互不丢失', () {
      final picked = pickEpisodeFiles([
        f('花絮.mp4'),
        f('第1集.mp4'),
        f('预告.mp4'),
      ]);
      expect(picked.first.name, '第1集.mp4');
      expect(picked.length, 3);
    });

    test('根目录只有唯一文件夹 → 需要下钻', () {
      expect(
        singleRootFolder([f('全集', dir: true)])?.name,
        '全集',
      );
      // 根目录已有视频 / 多个文件夹 → 不下钻（交给用户点选）
      expect(singleRootFolder([f('全集', dir: true), f('a.mp4')]), isNull);
      expect(
        singleRootFolder([f('A', dir: true), f('B', dir: true)]),
        isNull,
      );
    });

    test('选集上限保护：超限截断并标记', () {
      final files = [for (var i = 1; i <= 12; i++) f('第$i集.mp4')];
      final capped = capEpisodes(files, limit: 10);
      expect(capped.files.length, 10);
      expect(capped.truncated, isTrue);
      // 未超限不截断
      final ok = capEpisodes(files, limit: 20);
      expect(ok.files.length, 12);
      expect(ok.truncated, isFalse);
    });

    test('集号抽取：三种显式写法 + 尾部数字兜底', () {
      expect(panEpisodeNo('剧名 第12集.mp4'), 12);
      expect(panEpisodeNo('Show.S02E07.mkv'), 7);
      expect(panEpisodeNo('EP08.mp4'), 8);
      expect(panEpisodeNo('movie 2019 1080p.mkv'), 1080);
      expect(panEpisodeNo('花絮.mp4'), isNull);
    });
  });

  group('网盘登记表', () {
    test('17 家且 key 唯一', () {
      expect(panProviders.length, 17);
      final keys = panProviders.map((p) => p.key).toSet();
      expect(keys.length, panProviders.length);
    });

    test('取流适配接入 15 家；腾讯微云 / 蓝奏云优享版仍标注未接入', () {
      expect(panProviders.where((p) => p.adapterReady).length, 15);
      final pending = panProviders
          .where((p) => !p.adapterReady)
          .map((p) => p.key)
          .toSet();
      expect(pending, {'ilanzou', 'weiyun'});
    });

    test('每家至少一种登录方式', () {
      expect(panProviders.every((p) => p.logins.isNotEmpty), isTrue);
    });
  });
}