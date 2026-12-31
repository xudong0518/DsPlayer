// FS 内核快进修复（2026-12-31 主人真机 v1.3.53：自动下一集已好、
// 快进仍不行）：FS pause→seek→play 时序、落点验证重试、日志留痕、
// 宿主桥未驻留不再假成功。
import 'dart:io' show File;

import 'package:ds_player/plugin/player_kernel/ijk_kernel.dart';
import 'package:flutter_test/flutter_test.dart';

String src(String path) => File(path).readAsStringSync();

void main() {
  test('seek 落点判定：±2s 容差内确认，容差外未落点', () {
    expect(bridgeSeekVerified(60000, 60000), isTrue);
    expect(bridgeSeekVerified(58500, 60000), isTrue);
    expect(bridgeSeekVerified(62000, 60000), isTrue);
    // 快进 10s 后 tick 仍在原位（FS 真机症状）→ 未落点走重试
    expect(bridgeSeekVerified(50000, 60000), isFalse);
    expect(bridgeSeekVerified(0, 60000), isFalse);
    expect(bridgeSeekVerified(63000, 60000), isFalse);
  });

  test('seek 重试上限 2 次，耗尽不再重试', () {
    expect(bridgeSeekRetryDue(0), isTrue);
    expect(bridgeSeekRetryDue(1), isTrue);
    expect(bridgeSeekRetryDue(2), isFalse);
    expect(bridgeSeekRetryDue(3), isFalse);
  });

  test('普通快进不被 seek 到尾收口误伤（v1.3.53 判定回归）', () {
    // 步进快进 10s：目标 60s < duration 137s → 真 seek 不收口
    expect(
      bridgeSeekToEnd(targetMs: 60000, durationMs: 137000, isLive: false),
      isFalse,
    );
    expect(
      bridgeSeekToEnd(targetMs: 137000, durationMs: 137000, isLive: false),
      isTrue,
    );
  });

  test('源码契约：FS pause 时序+验证重试+日志+NO_BRIDGE+版本 1.3.56', () {
    final ijk = src('lib/plugin/player_kernel/ijk_kernel.dart');
    // FS 首 seek pause 时序、重试轮统一 pause 时序、直播排除
    expect(ijk, contains('pluginKernelId == KernelId.fsplayer'));
    expect(ijk, contains('_bridgeSeek(targetMs, first: true)'));
    expect(ijk, contains('_bridgeSeek(targetMs, first: false)'));
    // 2.5s 落点验证 + 第二次重试重绑 Surface
    expect(ijk, contains('Timer(const Duration(milliseconds: 2500)'));
    expect(ijk, contains('attachSurface()'));
    // seek 全程落日志（下发/确认/耗尽），不再静默
    expect(ijk, contains('seek 落点确认'));
    expect(ijk, contains('seek 未落点'));
    // 人为暂停作废验证，防重试补 play
    expect(ijk, contains('_clearSeekVerify()'));
    final bridge = src('lib/services/player/kernel_bridge.dart');
    expect(bridge, contains('Future<bool> seekTo(int ms)'));
    expect(bridge, contains('下发失败'));
    final host = src(
      'android/app/src/main/kotlin/com/dsplayer/ds_player/'
      'kernel_bridge/KernelBridgeHost.kt',
    );
    expect(host, contains('NO_BRIDGE'));
    final pubspec = src('pubspec.yaml');
    expect(pubspec, contains('version: 1.3.56+184'));
    expect(pubspec, contains('- path: docs/changelog/v1.3.56.md'));
    expect(src('docs/changelog/v1.3.56.md'), contains('v1.3.56'));
    expect(src('docs/changelog/README.md'), contains('[v1.3.56]'));
    expect(src('docs/README.md'), contains('v1.3.56.md'));
  });
}
