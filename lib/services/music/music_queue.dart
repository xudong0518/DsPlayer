import 'dart:math' show Random;

import 'package:ds_player/models/common/play_repeat_mode.dart';

import 'package:ds_player/services/music/music_track.dart';

/// 循环模式一键切换的纯状态机（五态环：列表循环→单曲循环→顺序→播完停止
/// →随机→列表循环）。随机退出**必须重置回 listLoop 起环**——随机是从 stop
/// 切进去的，mode 仍停留在 stop，不重置则 stop↔随机 卡死两态（真机实测实锤）
({PlayRepeatMode mode, bool shuffle}) musicCycleMode(
    PlayRepeatMode mode, bool shuffle) {
  if (shuffle) {
    return (mode: PlayRepeatMode.listLoop, shuffle: false);
  }
  switch (mode) {
    case PlayRepeatMode.listLoop:
      return (mode: PlayRepeatMode.oneLoop, shuffle: false);
    case PlayRepeatMode.oneLoop:
      return (mode: PlayRepeatMode.sequence, shuffle: false);
    case PlayRepeatMode.sequence:
      return (mode: PlayRepeatMode.stop, shuffle: false);
    case PlayRepeatMode.stop:
      return (mode: PlayRepeatMode.stop, shuffle: true);
  }
}

/// 队列推进状态机（纯逻辑，离线可测）：四档循环（复用 PlayRepeatMode 语义）
/// + 随机。随机实现为「洗牌序列」——保持当前位置重排后续顺序，prev 退回
/// 刚才那首，与主流音乐 App 手感一致。
class MusicQueue {
  final List<MusicTrack> tracks;
  int index;
  PlayRepeatMode mode;
  bool shuffle;

  /// 随机序（shuffle=true 时的播放顺序，元素为 tracks 下标，恒含当前 index）
  List<int> _order = const [];
  Random random;

  MusicQueue({
    List<MusicTrack>? tracks,
    this.index = 0,
    this.mode = PlayRepeatMode.listLoop,
    this.shuffle = false,
    Random? random,
  })  : tracks = tracks ?? [],
        random = random ?? Random() {
    if (shuffle) _reshuffle();
  }

  MusicTrack? get current =>
      tracks.isEmpty ? null : tracks[index.clamp(0, tracks.length - 1)];

  /// 活跃轨道（非置灰、非占位失败）下标列表
  List<int> aliveIndices() => [
        for (var i = 0; i < tracks.length; i++)
          if (!tracks[i].dead) i,
      ];

  /// 当前播放位置在活跃序列中的序号（播放列表「12/36」显示用）
  int get positionAmongAlive {
    final alive = aliveIndices();
    final pos = alive.indexOf(index);
    return pos < 0 ? 0 : pos;
  }

  void _reshuffle() {
    final order = List<int>.generate(tracks.length, (i) => i)..shuffle(random);
    // 当前曲目提到随机序首位：随机后不跳走，从当前继续
    if (tracks.isNotEmpty) {
      order
        ..remove(index)
        ..insert(0, index);
    }
    _order = order;
  }

  /// 随机序中的下一个下标（到尾回绕）；无活跃轨道返回 null
  int? _shuffleNext() {
    if (tracks.isEmpty) return null;
    final pos = _order.indexOf(index);
    if (pos < 0) {
      _reshuffle();
      return _order.isNotEmpty ? _order[0] : null;
    }
    return _order[(pos + 1) % _order.length];
  }

  /// 随机序中的上一个下标
  int? _shufflePrev() {
    if (tracks.isEmpty) return null;
    final pos = _order.indexOf(index);
    if (pos < 0) {
      _reshuffle();
      return _order.isNotEmpty ? _order.last : null;
    }
    return _order[(pos - 1 + _order.length) % _order.length];
  }

  /// 单曲播完事件后的下一首下标（null=按模式停止）。
  /// - stop：停；sequence：顺序到队尾停；listLoop：回绕；oneLoop：当前曲；
  /// - shuffle：随机序回绕（dead 轨跳过由调用方循环消费）
  int? nextAfterComplete() {
    if (tracks.isEmpty) return null;
    if (shuffle) return _shuffleNext();
    switch (mode) {
      case PlayRepeatMode.stop:
        return null;
      case PlayRepeatMode.oneLoop:
        return index;
      case PlayRepeatMode.sequence:
        return index + 1 < tracks.length ? index + 1 : null;
      case PlayRepeatMode.listLoop:
        return (index + 1) % tracks.length;
    }
  }

  /// 用户手动「下一首」（stop/sequence 到尾也回绕——手动切歌不受模式终止约束，
  /// 与主流音乐 App 一致）；oneLoop 手动也前进
  int? nextManual() {
    if (tracks.isEmpty) return null;
    if (shuffle) return _shuffleNext();
    return (index + 1) % tracks.length;
  }

  /// 用户手动「上一首」
  int? prevManual() {
    if (tracks.isEmpty) return null;
    if (shuffle) return _shufflePrev();
    return (index - 1 + tracks.length) % tracks.length;
  }

  /// 跳到下标（夹取范围）
  void jump(int i) {
    if (tracks.isEmpty) return;
    index = i.clamp(0, tracks.length - 1);
  }

  /// 切随机开/关：开启时重洗（当前曲首位），关闭时回到原顺序
  void setShuffle(bool on) {
    if (shuffle == on) return;
    shuffle = on;
    if (on) {
      _reshuffle();
    }
  }

  /// 整表替换（「我的音乐」播放全部等）：index 定位到 [startIndex]（找不到=-1
  /// 时落 0）
  void replaceAll(List<MusicTrack> newTracks, {int startIndex = 0}) {
    tracks
      ..clear()
      ..addAll(newTracks);
    final hit = newTracks.isEmpty
        ? -1
        : startIndex >= 0 && startIndex < newTracks.length
            ? startIndex
            : 0;
    index = hit < 0 ? 0 : hit;
    if (shuffle) _reshuffle();
  }

  /// 合并播放渐进补页：把新到达的轨道追加到队尾，只把新下标接到随机序
  /// 尾部——不重播当前曲、不改当前 index、不打乱已排好的随机顺序。
  /// 返回新曲起始下标（空输入返回当前长度）。
  int appendTracks(List<MusicTrack> newTracks) {
    if (newTracks.isEmpty) return tracks.length;
    final start = tracks.length;
    tracks.addAll(newTracks);
    if (shuffle) {
      if (_order.isEmpty || start == 0) {
        _reshuffle();
      } else {
        _order.addAll([for (var i = start; i < tracks.length; i++) i]);
      }
    }
    return start;
  }

  /// 入队（[next] = 插到当前曲之后作「下一首」，否则追加队尾）。
  /// 返回插入下标；队列为空返回 -1——调用方改走整表建队，不产生
  /// 「加了但没播」的空壳队列（v1.3.9 队列精修）
  int insertTrack(MusicTrack track, {bool next = false}) {
    if (tracks.isEmpty) return -1;
    final at = next ? index + 1 : tracks.length;
    tracks.insert(at, track);
    // 随机序缓存按下标存：结构变了必须重洗（当前曲恒首位，不打断播放）
    if (shuffle) _reshuffle();
    return at;
  }

  /// 移除队项（删队列项不删文件）。返回被删的是否当前曲，以及移除后
  /// 应继续播放的下标（null = 队列已空，调用方收队）
  ({bool wasCurrent, int? nextIndex}) removeTrackAt(int i) {
    if (i < 0 || i >= tracks.length) {
      return (wasCurrent: false, nextIndex: index);
    }
    final wasCurrent = i == index;
    tracks.removeAt(i);
    if (tracks.isEmpty) return (wasCurrent: wasCurrent, nextIndex: null);
    if (i < index) index--;
    if (index >= tracks.length) index = tracks.length - 1;
    if (shuffle) _reshuffle();
    return (wasCurrent: wasCurrent, nextIndex: index);
  }

  /// 从 [from] 起连续找下一个活跃轨道（含 [from] 自身优先，最多绕一圈）。
  /// 返回下标；全 dead 返回 null。推进消费用：resolved 解析出非音频产物时
  /// 当前轨置灰后调用本方法自动跳过
  int? nextAliveFrom(int from) {
    if (tracks.isEmpty) return null;
    final n = tracks.length;
    for (var k = 0; k < n; k++) {
      final i = (from + k) % n;
      if (!tracks[i].dead) return i;
    }
    return null;
  }

  /// 出错轨归因定位：对象身份优先（起播轮从队列取出的就是该对象），
  /// id 兜底（对象可能已被 resolved/asBroken 副本替换）。找不到返回 -1——
  /// 调用方按「无推进基准」处理，**不得用当前 index 顶替**：起播失败链
  /// 推进很快，index 已指向别的轨，顶替即串轨误杀好轨（2026-10-08）
  int indexOfTrack(MusicTrack track) {
    var i = tracks.indexWhere((t) => identical(t, track));
    if (i < 0) i = tracks.indexWhere((t) => t.id == track.id);
    return i;
  }
}
