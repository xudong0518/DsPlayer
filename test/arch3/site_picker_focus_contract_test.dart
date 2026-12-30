// 片源弹层遥控相邻移动（2026-12-30 主人真机 v1.3.49：当前使用项
// 按一下下跳远处）。显式节点链目标计算 + 源码契约。
import 'dart:io' show File;

import 'package:ds_player/pages/shared/site_picker_sheet.dart'
    show sitePickerFocusTarget, sitePickerPerRowOf;
import 'package:flutter/widgets.dart' show TraversalDirection;
import 'package:flutter_test/flutter_test.dart';

String src(String path) => File(path).readAsStringSync();

void main() {
  group('sitePickerFocusTarget 列表（perRow=1）', () {
    int? t(int i, TraversalDirection d, {int count = 91}) =>
        sitePickerFocusTarget(i, d, perRow: 1, count: count);
    test('上下相邻项', () {
      expect(t(40, TraversalDirection.down), 41);
      expect(t(40, TraversalDirection.up), 39);
    });
    test('首项按上回 chips、末项按下停住', () {
      expect(t(0, TraversalDirection.up), -1);
      expect(t(90, TraversalDirection.down), -2);
    });
    test('主人真机序：师兄(第9)下到浮舟、上到梦栖，不跳短剧(第2)', () {
      // 资源中心→短剧→经典→下饭→玩偶→木偶→橘汁→梦栖→师兄(当前)→浮舟
      expect(t(8, TraversalDirection.down, count: 91), 9);
      expect(t(8, TraversalDirection.up, count: 91), 7);
    });
    test('列表左右不接管走几何', () {
      expect(t(40, TraversalDirection.left), isNull);
      expect(t(40, TraversalDirection.right), isNull);
    });
  });

  group('sitePickerFocusTarget 网格（perRow=3）', () {
    int? t(int i, TraversalDirection d, {int count = 91}) =>
        sitePickerFocusTarget(i, d, perRow: 3, count: count);
    test('上下相邻行同列、左右逐格', () {
      expect(t(40, TraversalDirection.down), 43);
      expect(t(40, TraversalDirection.up), 37);
      expect(t(40, TraversalDirection.right), 41);
      expect(t(40, TraversalDirection.left), 39);
    });
    test('首行按上回 chips、行首左/行尾右不接管', () {
      expect(t(1, TraversalDirection.up), -1);
      expect(t(39, TraversalDirection.left), isNull);
      expect(t(41, TraversalDirection.right), isNull);
    });
    test('末行不齐：按下落末项，再按停住', () {
      // count=91，末行序号 90 单项；88 按下目标行无同列项落 90
      expect(t(88, TraversalDirection.down), 90);
      expect(t(90, TraversalDirection.down), -2);
    });
    test('perRow 与布局对账', () {
      expect(sitePickerPerRowOf('list'), 1);
      expect(sitePickerPerRowOf('grid'), 3);
      expect(sitePickerPerRowOf('compact'), 4);
      expect(sitePickerPerRowOf('icons'), 5);
    });
  });

  test('源码契约：节点链+首焦当前项+顶部进出+版本 1.3.50', () {
    final sheet = src('lib/pages/shared/site_picker_sheet.dart');
    expect(sheet, contains('sitePickerFocusTarget'));
    expect(sheet, contains('_itemNodeOf(i)'));
    expect(sheet, contains('_onItemDirection(i, sites.length, dir)'));
    expect(sheet, contains('_focusCurrentInitially'));
    expect(sheet, contains('_focusListFromTop'));
    expect(sheet, contains('PlatformUtils.tvLike'));
    final pill = src('lib/common/widgets/pill_button.dart');
    expect(pill, contains('this.focusNode'));
    expect(pill, contains('onDirection: onDirection'));
    final pubspec = src('pubspec.yaml');
    expect(pubspec, contains('version: 1.3.50+178'));
    expect(pubspec, contains('- path: docs/changelog/v1.3.50.md'));
    expect(src('docs/changelog/v1.3.50.md'), contains('v1.3.50'));
    expect(src('docs/changelog/README.md'), contains('[v1.3.50]'));
    expect(src('docs/README.md'), contains('v1.3.50.md'));
  });
}
