// FS 长按倍速（2026-12-31 主人真机纠正：倍速 2.0 可以、3.0 不行，
// FS 桥 setSpeed 上限 2x；>2 锚点校准步进补足，v1.3.58 直 seek 全量期望）。
import 'dart:io' show File;

import 'package:ds_player/plugin/player_kernel/ijk_kernel.dart'
    show bridgeFsStepIntervalMs, bridgeLongPressStepMs;
import 'package:flutter_test/flutter_test.dart';

String src(String path) => File(path).readAsStringSync();

void main() {
  test('步长纯函数：等效倍速额外跳距钳制', () {
    // 全量步长：3x 每500ms 期望 +1500ms（差值步长真机无效速）
    expect(bridgeLongPressStepMs(3.0, 500), 1500);
    expect(bridgeLongPressStepMs(3.0, bridgeFsStepIntervalMs), 600);
    expect(bridgeLongPressStepMs(2.0, 500), 0); // <=2 直下发不步进
    expect(bridgeLongPressStepMs(1.0, 500), 0);
    expect(bridgeLongPressStepMs(6.0, 500), 3000); // 自动双倍 3->6 全量
    expect(bridgeLongPressStepMs(10.0, 500), 4000); // 上限防一跳过头
  });

  test('源码契约：FS长按override+setSpeed留痕+版本 1.3.62', () {
    final ijk = src('lib/plugin/player_kernel/ijk_kernel.dart');
    expect(ijk, contains('Future<void> setLongPressStatus(bool val)'));
    expect(ijk, contains('bool get _isFs => pluginKernelId == KernelId.fsplayer;'));
    expect(ijk, contains('const int bridgeFsStepIntervalMs = 200;'));
    expect(ijk, contains('Timer.periodic('));
    expect(ijk, contains('长按快进开始 base='));
    expect(ijk, contains('_endFsLongPress'));
    expect(ijk, contains('_armFsSpeedTimer'));
    expect(ijk, contains('bridgeFsAppliedSpeed'));
    expect(ijk, contains('倍速步进开始'));
    expect(ijk, contains('倍速步进汇总'));
    expect(ijk, contains('长按中菜单变速'));
    expect(ijk, contains('double get basePlaybackSpeed'));
    final bridge = src('lib/services/player/kernel_bridge.dart');
    expect(bridge, contains('static Future<bool> setSpeed(double speed)'));
    expect(bridge, contains('setSpeed(\$speed) 下发失败'));
    final host = src(
        'android/app/src/main/kotlin/com/dsplayer/ds_player/kernel_bridge/KernelBridgeHost.kt');
    expect(host, contains('桥未驻留，setSpeed 未下发'));
    final pubspec = src('pubspec.yaml');
    expect(pubspec, contains('version: 1.3.66+194'));
    expect(pubspec, contains('- path: docs/changelog/v1.3.62.md'));
    expect(src('docs/changelog/v1.3.62.md'), contains('v1.3.62'));
    expect(src('docs/changelog/README.md'), contains('[v1.3.62]'));
    expect(src('docs/README.md'), contains('v1.3.62.md'));
  });
}
