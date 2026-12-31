// FS 长按倍速（2026-12-31 主人真机纠正：倍速 2.0 可以、3.0 不行，
// FS 桥 setSpeed 上限 2x；>2 桥下发 2x + 步进补差值）。
import 'dart:io' show File;

import 'package:ds_player/plugin/player_kernel/ijk_kernel.dart'
    show bridgeLongPressStepMs;
import 'package:flutter_test/flutter_test.dart';

String src(String path) => File(path).readAsStringSync();

void main() {
  test('步长纯函数：等效倍速额外跳距钳制', () {
    // FS 桥上限 2x：3x 桥下发 2x + 每500ms步进500ms 等效 3x
    expect(bridgeLongPressStepMs(3.0, 500), 500);
    expect(bridgeLongPressStepMs(2.0, 500), 0); // <=2 直下发不步进
    expect(bridgeLongPressStepMs(1.0, 500), 0);
    expect(bridgeLongPressStepMs(6.0, 500), 2000); // 自动双倍 3->6
    expect(bridgeLongPressStepMs(10.0, 500), 4000); // 上限防一跳过头
  });

  test('源码契约：FS长按override+setSpeed留痕+版本 1.3.57', () {
    final ijk = src('lib/plugin/player_kernel/ijk_kernel.dart');
    expect(ijk, contains('Future<void> setLongPressStatus(bool val)'));
    expect(ijk, contains('pluginKernelId != KernelId.fsplayer'));
    expect(ijk, contains('Timer.periodic(const Duration(milliseconds: 500)'));
    expect(ijk, contains('长按快进开始 base='));
    expect(ijk, contains('_endFsLongPress'));
    expect(ijk, contains('_armFsSpeedTimer'));
    expect(ijk, contains('bridgeFsAppliedSpeed'));
    expect(ijk, contains('倍速补足步进'));
    expect(ijk, contains('长按中菜单变速'));
    expect(ijk, contains('double get basePlaybackSpeed'));
    final bridge = src('lib/services/player/kernel_bridge.dart');
    expect(bridge, contains('static Future<bool> setSpeed(double speed)'));
    expect(bridge, contains('setSpeed(\$speed) 下发失败'));
    final host = src(
        'android/app/src/main/kotlin/com/dsplayer/ds_player/kernel_bridge/KernelBridgeHost.kt');
    expect(host, contains('桥未驻留，setSpeed 未下发'));
    final pubspec = src('pubspec.yaml');
    expect(pubspec, contains('version: 1.3.57+185'));
    expect(pubspec, contains('- path: docs/changelog/v1.3.57.md'));
    expect(src('docs/changelog/v1.3.57.md'), contains('v1.3.57'));
    expect(src('docs/changelog/README.md'), contains('[v1.3.57]'));
    expect(src('docs/README.md'), contains('v1.3.57.md'));
  });
}
