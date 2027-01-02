/// 播放详细参数（1.4.5 对齐项 2）：三档模式 + 五组字段快照。
///
/// 纯数据层：字段取不到一律 null → 展示 '-'，绝不编数；快照不含源地址
/// 字段，复制纯文本天然不泄源。快照由内核现取现组（不缓存跨源值），
/// 换源/预载不串台靠「每次 build 现取 + vcEpoch 变化重建」保证。
enum PlayStatsMode {
  off('关'),
  simple('简版'),
  detail('详细版');

  const PlayStatsMode(this.label);
  final String label;

  PlayStatsMode get next =>
      PlayStatsMode.values[(index + 1) % PlayStatsMode.values.length];

  static PlayStatsMode fromIndex(int? i) =>
      PlayStatsMode.values.elementAtOrNull(i ?? 1) ?? PlayStatsMode.simple;
}

/// 一次现取的参数快照。extra 为内核专属字段（MPV 属性等），键为中文名。
class PlayStatsSnapshot {
  const PlayStatsSnapshot({
    this.kernelLabel,
    this.resolution,
    this.positionMs,
    this.durationMs,
    this.bufferedMs,
    this.isBuffering,
    this.playbackSpeed,
    this.netSpeed,
    this.volumePercent,
    this.extra = const {},
  });

  final String? kernelLabel;
  final String? resolution;
  final int? positionMs;
  final int? durationMs;
  final int? bufferedMs;
  final bool? isBuffering;
  final double? playbackSpeed;
  final String? netSpeed;
  final int? volumePercent;
  final Map<String, String?> extra;

  static String _v(Object? v) {
    final s = v?.toString().trim() ?? '';
    return s.isEmpty ? '-' : s;
  }

  static String _dur(int? ms) {
    if (ms == null || ms <= 0) return '-';
    final s = ms ~/ 1000;
    final h = s ~/ 3600;
    final m = (s % 3600) ~/ 60;
    final sec = s % 60;
    String two(int n) => n.toString().padLeft(2, '0');
    return h > 0 ? '$h:${two(m)}:${two(sec)}' : '${two(m)}:${two(sec)}';
  }

  /// 五组字段：文件 / 显示 / 视频 / 性能 / 音频。
  /// 视频/音频组优先取 extra（内核桥实测值），缺失显示 '-'。
  Map<String, List<(String, String)>> get groups => {
        '文件': [
          ('内核', _v(kernelLabel)),
          ('时长', _dur(durationMs)),
          ('位置', _dur(positionMs)),
          ('已缓冲', _dur(bufferedMs)),
        ],
        '显示': [
          ('分辨率', _v(resolution)),
          ('HDR', _v(extra['HDR'])),
          ('渲染', _v(extra['渲染'])),
        ],
        '视频': [
          ('编码', _v(extra['视频编码'])),
          ('帧率', _v(extra['帧率'])),
          ('码率', _v(extra['视频码率'])),
          ('解码', _v(extra['解码'])),
        ],
        '性能': [
          ('网速', _v(netSpeed)),
          ('缓冲中', isBuffering == null ? '-' : (isBuffering! ? '是' : '否')),
          (
            '倍速',
            playbackSpeed == null
                ? '-'
                : '${playbackSpeed!.toStringAsFixed(2)}x'
          ),
        ],
        '音频': [
          ('编码', _v(extra['音频编码'])),
          ('声道', _v(extra['声道'])),
          ('采样率', _v(extra['采样率'])),
          ('音量', volumePercent == null ? '-' : '$volumePercent%'),
        ],
      };

  /// 复制用纯文本（不含源地址：快照本身无此字段）。
  String get plainText {
    final b = StringBuffer('DsPlayer 播放参数');
    for (final e in groups.entries) {
      b
        ..writeln()
        ..writeln('[${e.key}]');
      for (final (k, v) in e.value) {
        b.writeln('$k: $v');
      }
    }
    return b.toString().trimRight();
  }
}
