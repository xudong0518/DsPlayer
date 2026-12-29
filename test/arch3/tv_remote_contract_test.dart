import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String _read(String path) => File(path).readAsStringSync();

/// 电视遥控基建契约（子任务 A）：强制 TV 模式汇口、实验室开关、
/// 焦点记忆工具、裸控件守卫在位。改文案/改汇口写法须同步本文件。
void main() {
  group('强制 TV 模式汇口', () {
    test('持久化键与 Pref 双写镜像在位', () {
      final key = _read('lib/utils/storage_key.dart');
      expect(key, contains("static const String forceTvMode = 'forceTvMode';"));
      final pref = _read('lib/utils/storage_pref.dart');
      expect(pref, contains('static bool get forceTvMode'));
      expect(pref, contains('SettingBoxKey.forceTvMode'));
      // setter 双写 PlatformUtils 镜像 = 运行中切换即时生效的命门
      expect(pref, contains('PlatformUtils.applyForceTvMode(v);'));
    });

    test('isTv 汇口 = 原生判定 || 强制（桌面排除），勿散落调用点', () {
      final platform = _read('lib/utils/platform_utils.dart');
      expect(
        platform,
        contains(
            'static bool get isTv => _isTv || (_forceTvMode && !isDesktop);'),
      );
      expect(platform, contains('static bool get isNativeTv => _isTv;'));
      expect(platform, contains('static void applyForceTvMode(bool v)'));
      // 高亮策略随汇口：TV/桌面 alwaysTraditional，关强制非真 TV 恢复
      // automatic（两分支都在同一落点，防只开不关）
      expect(platform, contains('FocusHighlightStrategy.alwaysTraditional'));
      expect(platform, contains('FocusHighlightStrategy.automatic'));
      expect(platform, contains('_applyHighlightStrategy();'));
    });

    test('main 启动回填时序：GStorage.init 后、initFormFactor/runApp 前', () {
      final main = _read('lib/main.dart');
      final storageAt = main.indexOf('await GStorage.init();');
      final applyAt =
          main.indexOf('PlatformUtils.applyForceTvMode(Pref.forceTvMode);');
      final formFactorAt = main.indexOf('PlatformUtils.initFormFactor()');
      final runAppAt = main.indexOf('runApp(const MyApp());');
      expect(storageAt, greaterThanOrEqualTo(0));
      expect(applyAt, greaterThan(storageAt),
          reason: 'Pref 须在 Hive box 打开后读，提前读 late box 会炸');
      expect(applyAt, lessThan(formFactorAt),
          reason: '镜像须在形态判定/方向锁前回填，重启才首帧生效');
      expect(applyAt, lessThan(runAppAt));
    });

    test('TV 键盘语义仍走汇口（强制 TV 自动含自绘键盘接管）', () {
      final wide = _read('lib/utils/wide_layout.dart');
      expect(
        wide,
        contains(
            'bool get isTvKeyboardSemantics => '
            'PlatformUtils.isTv || Pref.debugTvKb;'),
      );
    });
  });

  group('实验室强制 TV 开关', () {
    test('开关行文案与桌面隐藏、即时生效三件套在位', () {
      final lab = _read('lib/pages/lab/lab_page.dart');
      expect(lab, contains("'强制 TV 模式'"));
      expect(lab, contains('手机上按电视遥控口径走焦点，配蓝牙键盘方向键/回车/Esc 测试'));
      expect(lab, contains('关闭恢复自动判定'));
      expect(lab, contains('真电视上开关无副作用'));
      // 桌面不显示（桌面 tvLike 对齐 TV，汇口亦排除强制）
      expect(lab, contains('if (!PlatformUtils.isDesktop)'));
      expect(lab, contains('_forceTvCard(cs)'));
      // 即时生效：落盘双写 + 方向锁重算 + 全树重建
      expect(lab, contains('Pref.forceTvMode = v;'));
      expect(lab, contains('applyUiFormOrientation();'));
      expect(lab, contains('ThemeUtils.bumpRevision();'));
      // 整行可被遥控聚焦切换（开启后还能关掉）
      expect(lab, contains('onActivate: () => _setForceTv(!_forceTv)'));
      expect(lab, contains("'lab.forcetv.toggle'"));
    });
  });

  group('焦点记忆工具与裸控件守卫', () {
    test('FocusMemory API 在位（索引/节点/当前焦点/恢复/清除）', () {
      final memory = _read('lib/pages/common/focus/focus_memory.dart');
      expect(memory, contains('abstract final class FocusMemory'));
      expect(memory,
          contains('static void rememberIndex(String key, int index)'));
      expect(memory,
          contains('static void rememberNode(String key, FocusNode node)'));
      expect(memory, contains('static void rememberCurrent(String key)'));
      expect(memory, contains('static int? indexOf(String key)'));
      expect(memory, contains('static bool restore('));
      expect(memory, contains('static void forget(String key)'));
      // 节点弱引用：页面 dispose 后不把焦点送到已销毁节点
      expect(memory, contains('WeakReference<FocusNode>'));
    });

    test('裸控件守卫测试在位且白名单棘轮登记存量', () {
      final guard = _read('test/tv_focus_guard_test.dart');
      expect(guard, contains('_allowlist'));
      expect(guard, contains('_exemptFiles'));
      expect(guard,
          contains("'lib/common/widgets/clearable_text_field.dart'"));
      expect(guard, contains("'lib/pages/common/focus/tv_slider.dart'"));
      expect(guard, contains('TextFormField|TextField|Slider'));
    });

    test('文档不再虚标 TvArrowEscape，守卫句与真实机制一致', () {
      for (final doc in <String>['AGENTS.md', 'CLAUDE.md']) {
        final text = _read(doc);
        expect(text, isNot(contains('TvArrowEscape')),
            reason: '$doc 不得再称有全局 TvArrowEscape 层（无此符号）');
        expect(text, contains('test/tv_focus_guard_test.dart'));
        expect(text, contains('isTvKeyboardSemantics'));
      }
      // 双文件逐字一致（改一处必须同步另一处）
      expect(_read('AGENTS.md'), _read('CLAUDE.md'));
    });
  });
}
