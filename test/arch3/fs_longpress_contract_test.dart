// FS 长按快进步进 seek 绕倍速（2026-12-31 主人真机 v1.3.55：
// 底栏快进钮可以、按住不松手快进不行；FS 桥 setSpeed 疑似空实现）。
import 'dart:io' show File;

import 'package:ds_player/plugin/player_kernel/ijk_kernel.dart'
    show bridgeLongPressStepMs;
import 'package:flutter_test/flutter_test.dart';

String src(String path) => File(path).readAsStringSync();

void main() {
  test('步长纯函数：等效倍速额外跳距钳制', () {
    expect(bridgeLongPressStepMs(3.0, 500), 1000); // 3x：每500ms额外1s
    expect(bridgeLongPressStepMs(2.0, 500), 500);
    expect(bridgeLongPressStepMs(1.0, 500), 500); // 下限保底有感
    expect(bridgeLongPressStepMs(10.0, 500), 4000); // 上限防一跳过头
  });

  test('源码契约：FS长按override+setSpeed留痕+版本 1.3.56', () {
    final ijk = src('lib/plugin/player_kernel/ijk_kernel.dart');
    expect(ijk, contains('Future<void> setLongPressStatus(bool val)'));
    expect(ijk, contains('pluginKernelId != KernelId.fsplayer'));
    expect(ijk, contains('Timer.periodic(const Duration(milliseconds: 500)'));
    expect(ijk, contains('长按快进开始（步进seek绕倍速）'));
    expect(ijk, contains('_stopFsLongPress'));
    final bridge = src('lib/services/player/kernel_bridge.dart');
    expect(bridge, contains('static Future<bool> setSpeed(double speed)'));
    expect(bridge, contains('setSpeed(\$speed) 下发失败'));
    final host = src(
        'android/app/src/main/kotlin/com/dsplayer/ds_player/kernel_bridge/KernelBridgeHost.kt');
    expect(host, contains('桥未驻留，setSpeed 未下发'));
    final pubspec = src('pubspec.yaml');
    expect(pubspec, contains('version: 1.3.56+184'));
    expect(pubspec, contains('- path: docs/changelog/v1.3.56.md'));
    expect(src('docs/changelog/v1.3.56.md'), contains('v1.3.56'));
    expect(src('docs/changelog/README.md'), contains('[v1.3.56]'));
    expect(src('docs/README.md'), contains('v1.3.56.md'));
  });
}
