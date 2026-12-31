// FS 倍速上限 2x 补足（2026-12-31 主人真机纠正：底栏倍速 2.0
// 可以、3.0 不行，长按 3.0 同理——FS 桥 setSpeed 上限 2x）。
import 'dart:io' show File;

import 'package:ds_player/plugin/player_kernel/ijk_kernel.dart'
    show bridgeFsAppliedSpeed, bridgeFsMaxSpeed, bridgeSpeedStepMs;
import 'package:flutter_test/flutter_test.dart';

String src(String path) => File(path).readAsStringSync();

void main() {
  test('纯函数：桥下发钳 2x + 差值步进', () {
    expect(bridgeFsMaxSpeed, 2.0);
    expect(bridgeFsAppliedSpeed(0.5), 0.5);
    expect(bridgeFsAppliedSpeed(2.0), 2.0);
    expect(bridgeFsAppliedSpeed(3.0), 2.0);
    // 3x：桥 2x 同期前进 1000ms + 步进 500ms = 等效 3x
    expect(
        bridgeSpeedStepMs(targetSpeed: 3.0, appliedSpeed: 2.0, intervalMs: 500),
        500);
    // <=2 直下发不步进
    expect(
        bridgeSpeedStepMs(targetSpeed: 2.0, appliedSpeed: 2.0, intervalMs: 500),
        0);
    expect(
        bridgeSpeedStepMs(
            targetSpeed: 1.25, appliedSpeed: 1.25, intervalMs: 500),
        0);
    // 菜单 3x 长按自动双倍 6x：步进 (6-2)*500=2000
    expect(
        bridgeSpeedStepMs(targetSpeed: 6.0, appliedSpeed: 2.0, intervalMs: 500),
        2000);
    // 极端倍速步进钳 4000（等效上限 10x）
    expect(
        bridgeSpeedStepMs(
            targetSpeed: 20.0, appliedSpeed: 2.0, intervalMs: 500),
        4000);
  });

  test('源码契约：统一倍速状态机+叠加互斥+停表+版本 1.3.57', () {
    final ijk = src('lib/plugin/player_kernel/ijk_kernel.dart');
    // 菜单/长按共用下发收口，显示目标倍速
    expect(ijk, contains('Future<void> _applyFsTargetSpeed(double target)'));
    expect(ijk, contains('_playbackSpeed.value = target'));
    expect(ijk, contains('KernelBridgeManager.setSpeed(applied)'));
    expect(ijk, contains('倍速 target='));
    expect(ijk, contains('倍速补足步进'));
    // 长按按菜单基准叠加、松手恢复、基准快照防带入下一集
    expect(ijk, contains('_fsLongPressBaseSpeed'));
    expect(ijk, contains('enableAutoLongPressSpeed ? base * 2 : longPressSpeed'));
    expect(ijk, contains('double get basePlaybackSpeed'));
    expect(ijk, contains('长按快进开始 base='));
    expect(ijk, contains('长按快进结束 restore='));
    // 长按中菜单变速互斥
    expect(ijk, contains('长按中菜单变速，长按结束'));
    // 暂停/换集/dispose/播完停表，play 续步进
    expect(ijk, contains('_stopFsSpeedTimer()'));
    expect(ijk, contains('_armFsSpeedTimer(); // 菜单 >2x 暂停恢复后差值步进续上'));
    // 直播不步进、缓冲不跳、手动 seek 清步进目标
    expect(ijk, contains('if (!_isFs || isLive) return;'));
    expect(ijk, contains('if (isBuffering.value) return;'));
    expect(ijk, contains('if (!_fsSpeedStepping) _fsSpeedTargetMs = 0;'));
    final pubspec = src('pubspec.yaml');
    expect(pubspec, contains('version: 1.3.57+185'));
    expect(pubspec, contains('- path: docs/changelog/v1.3.57.md'));
    expect(src('docs/changelog/v1.3.57.md'), contains('v1.3.57'));
    expect(src('docs/changelog/README.md'), contains('[v1.3.57]'));
    expect(src('docs/README.md'), contains('v1.3.57.md'));
  });
}
