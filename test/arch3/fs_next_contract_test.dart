// FS 内核连播修复（2026-12-31 主人真机 v1.3.52 实锤拍板）：
// 桥接内核（IJK/FS）播完兜底——position 到点 1s 确认窗、片尾停住
// 2.5s 复查、state stopped/completed、seek 到尾收口、防重复切集。
import 'dart:io' show File;

import 'package:ds_player/plugin/player_kernel/ijk_kernel.dart';
import 'package:flutter_test/flutter_test.dart';

String src(String path) => File(path).readAsStringSync();

void main() {
  test('position 越界触发播完判定，直播/短时长假值不触发', () {
    // 真机样本：position 151s > duration 137s
    expect(
      bridgeEndReached(positionMs: 151000, durationMs: 137000, isLive: false),
      isTrue,
    );
    expect(
      bridgeEndReached(positionMs: 137000, durationMs: 137000, isLive: false),
      isTrue,
    );
    expect(
      bridgeEndReached(positionMs: 136999, durationMs: 137000, isLive: false),
      isFalse,
    );
    // 直播无播完语义；亚秒假 duration（实时流 metadata）不秒杀
    expect(
      bridgeEndReached(positionMs: 151000, durationMs: 137000, isLive: true),
      isFalse,
    );
    expect(
      bridgeEndReached(positionMs: 5000, durationMs: 800, isLive: false),
      isFalse,
    );
  });

  test('片尾停住窗口：最后 2s 内触发，人为暂停/缓冲/直播排除', () {
    expect(
      bridgeEndStalled(
        positionMs: 136000,
        durationMs: 137000,
        isLive: false,
        heldByPause: false,
        isBuffering: false,
      ),
      isTrue,
    );
    // 人为暂停在片尾不切集；缓冲中不判；窗口外不判；已到点走精确段
    expect(
      bridgeEndStalled(
        positionMs: 136000,
        durationMs: 137000,
        isLive: false,
        heldByPause: true,
        isBuffering: false,
      ),
      isFalse,
    );
    expect(
      bridgeEndStalled(
        positionMs: 136000,
        durationMs: 137000,
        isLive: false,
        heldByPause: false,
        isBuffering: true,
      ),
      isFalse,
    );
    expect(
      bridgeEndStalled(
        positionMs: 130000,
        durationMs: 137000,
        isLive: false,
        heldByPause: false,
        isBuffering: false,
      ),
      isFalse,
    );
    expect(
      bridgeEndStalled(
        positionMs: 137000,
        durationMs: 137000,
        isLive: false,
        heldByPause: false,
        isBuffering: false,
      ),
      isFalse,
    );
    expect(
      bridgeEndStalled(
        positionMs: 136000,
        durationMs: 137000,
        isLive: true,
        heldByPause: false,
        isBuffering: false,
      ),
      isFalse,
    );
  });

  test('seek 到尾触发收口判定，直播/时长未知不触发', () {
    expect(
      bridgeSeekToEnd(targetMs: 137000, durationMs: 137000, isLive: false),
      isTrue,
    );
    expect(
      bridgeSeekToEnd(targetMs: 136000, durationMs: 137000, isLive: false),
      isFalse,
    );
    expect(
      bridgeSeekToEnd(targetMs: 137000, durationMs: 137000, isLive: true),
      isFalse,
    );
    expect(
      bridgeSeekToEnd(targetMs: 137000, durationMs: 0, isLive: false),
      isFalse,
    );
  });

  test('state 播完形态：completed 直认，stopped 只认片尾附近', () {
    expect(
      bridgeStateIsCompleted(
        'completed',
        positionMs: 0,
        durationMs: 137000,
        isLive: false,
      ),
      isTrue,
    );
    expect(
      bridgeStateIsCompleted(
        'stopped',
        positionMs: 136000,
        durationMs: 137000,
        isLive: false,
      ),
      isTrue,
    );
    // 中途 stopped 是停播/切源，不误跳下一集；直播不认
    expect(
      bridgeStateIsCompleted(
        'stopped',
        positionMs: 60000,
        durationMs: 137000,
        isLive: false,
      ),
      isFalse,
    );
    expect(
      bridgeStateIsCompleted(
        'completed',
        positionMs: 136000,
        durationMs: 137000,
        isLive: true,
      ),
      isFalse,
    );
    expect(
      bridgeStateIsCompleted(
        'paused',
        positionMs: 136000,
        durationMs: 137000,
        isLive: false,
      ),
      isFalse,
    );
  });

  test('源码契约：确认窗+复查+seek 收口+未知事件日志+版本 1.3.62', () {
    final ijk = src('lib/plugin/player_kernel/ijk_kernel.dart');
    // position 分支驱动兜底、1s 确认窗、2.5s 复查
    expect(ijk, contains('_checkBridgeEnd(e.positionMs)'));
    expect(ijk, contains('Timer(const Duration(seconds: 1)'));
    expect(ijk, contains('Timer(const Duration(milliseconds: 2500)'));
    // seek 到尾收口 + whenComplete(play) 防二次收口守卫
    expect(ijk, contains('bridgeSeekToEnd('));
    expect(ijk, contains('_seekEndCompleted'));
    // state 补齐 + 未知事件日志去重
    expect(ijk, contains('bridgeStateIsCompleted(e.state'));
    expect(ijk, contains('_logUnknownEvent'));
    // 幂等收口仍在
    expect(ijk, contains('_completedNotified'));
    final pubspec = src('pubspec.yaml');
    expect(pubspec, contains('version: 1.3.64+192'));
    expect(pubspec, contains('- path: docs/changelog/v1.3.62.md'));
    expect(src('docs/changelog/v1.3.62.md'), contains('v1.3.62'));
    expect(src('docs/changelog/README.md'), contains('[v1.3.62]'));
    expect(src('docs/README.md'), contains('v1.3.62.md'));
  });
}
