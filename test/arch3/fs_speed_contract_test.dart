// FS 倍速上限 2x 补足（2026-12-31 主人真机纠正：底栏倍速 2.0
// 可以、3.0 不行，长按 3.0 同理——FS 桥 setSpeed 上限 2x）。
import 'dart:io' show File;

import 'package:ds_player/plugin/player_kernel/ijk_kernel.dart'
    show
        bridgeFsAppliedSpeed,
        bridgeFsMaxSpeed,
        bridgeFsStepIntervalMs,
        bridgeSpeedDesiredMs,
        bridgeSpeedStepMs,
        bridgeSpeedStepTargetMs;
import 'package:flutter_test/flutter_test.dart';

String src(String path) => File(path).readAsStringSync();

void main() {
  test('纯函数：桥下发钳 2x + 全量步长 + 锚点校准', () {
    expect(bridgeFsMaxSpeed, 2.0);
    expect(bridgeFsAppliedSpeed(0.5), 0.5);
    expect(bridgeFsAppliedSpeed(2.0), 2.0);
    expect(bridgeFsAppliedSpeed(3.0), 2.0);
    // 3x 全量步长：每 500ms 期望 +1500ms（v1.3.57 差值 500ms
    // 真机实锤无效速：seek 间 position 冻结，实际只 ≈1x）
    expect(
        bridgeSpeedStepMs(targetSpeed: 3.0, appliedSpeed: 2.0, intervalMs: 500),
        1500);
    // v1.3.59 加密间隔：3x 每 200ms 单跳约 600ms
    expect(
        bridgeSpeedStepMs(
            targetSpeed: 3.0,
            appliedSpeed: 2.0,
            intervalMs: bridgeFsStepIntervalMs),
        600);
    // <=2 直下发不步进
    expect(
        bridgeSpeedStepMs(targetSpeed: 2.0, appliedSpeed: 2.0, intervalMs: 500),
        0);
    expect(
        bridgeSpeedStepMs(
            targetSpeed: 1.25, appliedSpeed: 1.25, intervalMs: 500),
        0);
    // 菜单 3x 长按自动双倍 6x：全量步长 6*500=3000
    expect(
        bridgeSpeedStepMs(targetSpeed: 6.0, appliedSpeed: 2.0, intervalMs: 500),
        3000);
    // 极端倍速步长钳 4000（等效上限 8x）
    expect(
        bridgeSpeedStepMs(
            targetSpeed: 20.0, appliedSpeed: 2.0, intervalMs: 500),
        4000);
    // 锚点期望：锚点 13s、流逝 4.75s、目标 3x → 期望 27.25s
    //（v1.3.57 真机长按同窗实际只到 18s≈1x，新口径 seek 补到期望）
    expect(
        bridgeSpeedDesiredMs(
            anchorPosMs: 13000,
            anchorAtMs: 0,
            nowMs: 4750,
            targetSpeed: 3.0),
        27250);
    // 实际冻结在上次目标 → seek 到期望（步进独力贡献全量）
    expect(bridgeSpeedStepTargetMs(desiredMs: 14500, actualMs: 13000),
        14500);
    // 实际已 2x 前进到期望附近 → 不跳（防叠加过速）
    expect(bridgeSpeedStepTargetMs(desiredMs: 14500, actualMs: 14400),
        isNull);
    expect(bridgeSpeedStepTargetMs(desiredMs: 14500, actualMs: 15000),
        isNull);
    // seek 持续失败期望跑远：单跳钳实际+4000
    expect(bridgeSpeedStepTargetMs(desiredMs: 60000, actualMs: 13000),
        17000);
  });

  test('源码契约：统一倍速状态机+叠加互斥+停表+版本 1.3.62', () {
    final ijk = src('lib/plugin/player_kernel/ijk_kernel.dart');
    // 菜单/长按共用下发收口，显示目标倍速
    expect(ijk, contains('Future<void> _applyFsTargetSpeed(double target)'));
    expect(ijk, contains('_playbackSpeed.value = target'));
    expect(ijk, contains('KernelBridgeManager.setSpeed(applied)'));
    expect(ijk, contains('倍速 target='));
    expect(ijk, contains('倍速步进开始'));
    expect(ijk, contains('倍速步进汇总'));
    expect(ijk, contains('void _stepSeek(int targetMs)'));
    expect(ijk, contains('bridgeSpeedDesiredMs'));
    expect(ijk, contains('_fsStepSeekPending'));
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
    expect(ijk, contains('_armFsSpeedTimer(); // 菜单 >2x 暂停恢复后锚点校准步进续上'));
    // 直播不步进、缓冲不跳、手动 seek 清步进目标
    expect(ijk, contains('if (!_isFs || isLive) return;'));
    expect(ijk, contains('const int bridgeFsStepIntervalMs = 200;'));
    expect(ijk, contains('_fsSpeedAnchorAtMs += bridgeFsStepIntervalMs;'));
    expect(ijk, contains('_fsStepSeekInFlight'));
    expect(ijk, contains('fails=\$_fsStepSeekFails'));
    expect(ijk, contains('skips=\$_fsStepSkips'));
    expect(ijk, contains('_fsSpeedAnchorPosMs = position.inMilliseconds;'));
    final pubspec = src('pubspec.yaml');
    expect(pubspec, contains('version: 1.3.71+199'));
    expect(pubspec, contains('- path: docs/changelog/v1.3.71.md'));
    expect(src('docs/changelog/v1.3.62.md'), contains('v1.3.62'));
    expect(src('docs/changelog/README.md'), contains('[v1.3.62]'));
    expect(src('docs/README.md'), contains('v1.3.62.md'));
  });
}
