// 底栏步进快退/快进钮（2026-12-31 主人真机 v1.3.54 日志：无 fs seek
// 下发行，seek 未被调用；底栏无步进钮）。
import 'dart:io' show File;

import 'package:flutter_test/flutter_test.dart';

String src(String path) => File(path).readAsStringSync();

void main() {
  test('源码契约：底栏步进钮+seek 被拒日志+版本 1.3.58', () {
    final bar = src('lib/plugin/player_kernel/widgets/kernel_bottom_bar.dart');
    expect(bar, contains('Icons.fast_rewind'));
    expect(bar, contains('Icons.fast_forward'));
    expect(bar, contains('kernel.onBackward(kernel.fastForBackwardDuration)'));
    expect(bar, contains('kernel.onForward(kernel.fastForBackwardDuration)'));
    expect(bar, contains('scene == PlayerScene.vod && !kernel.isLive'));
    final ijk = src('lib/plugin/player_kernel/ijk_kernel.dart');
    expect(ijk, contains('seek 被拒：playerCount=0'));
    final pubspec = src('pubspec.yaml');
    expect(pubspec, contains('version: 1.3.58+186'));
    expect(pubspec, contains('- path: docs/changelog/v1.3.58.md'));
    expect(src('docs/changelog/v1.3.58.md'), contains('v1.3.58'));
    expect(src('docs/changelog/README.md'), contains('[v1.3.58]'));
    expect(src('docs/README.md'), contains('v1.3.58.md'));
  });
}
