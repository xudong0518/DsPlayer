import 'package:ds_player/utils/storage.dart';
import 'package:ds_player/utils/storage_key.dart';
import 'package:ds_player/utils/storage_pref.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/test_env.dart';

/// 底部导航常驻开关契约（2026-12-17 用户需求：全部常驻 tab 默认开，且已装机
/// 的旧配置一次性全开）：
/// ① 默认值一律 true（新装即为全开）；
/// ② 标记不存在时 migrateNavTabsAllOn 把七个开关显式写 true 并落标记；
/// ③ 标记已存在时迁移 no-op，不覆盖用户后来的手动关闭。
void main() {
  setUpAll(initTestEnv);

  setUp(resetAllBoxes);

  /// 全部常驻开关键（顺序无关，仅用于批量断言）
  const keys = [
    SettingBoxKey.showHomeTab,
    SettingBoxKey.showVodTab,
    SettingBoxKey.showLiveTab,
    SettingBoxKey.showSearchTab,
    SettingBoxKey.showShelfTab,
    SettingBoxKey.showAgentTab,
    SettingBoxKey.showLabTab,
  ];

  test('空箱：七个常驻开关默认全部为 true', () {
    expect(Pref.showHomeTab, isTrue);
    expect(Pref.showVodTab, isTrue);
    expect(Pref.showLiveTab, isTrue);
    expect(Pref.showSearchTab, isTrue);
    expect(Pref.showShelfTab, isTrue);
    expect(Pref.showAgentTab, isTrue);
    expect(Pref.showLabTab, isTrue);
  });

  test('标记为空：迁移把七个开关全部写成 true，并落标记', () async {
    // 模拟旧装机：默认关的年代里这些值被显式落盘为 false
    for (final k in keys) {
      await GStorage.setting.put(k, false);
    }
    expect(GStorage.setting.get(SettingBoxKey.navAllTabsMigrated), isNull);

    await Pref.migrateNavTabsAllOn();

    for (final k in keys) {
      expect(GStorage.setting.get(k), isTrue, reason: '$k 应被迁移写成 true');
    }
    expect(Pref.showHomeTab, isTrue);
    expect(Pref.showVodTab, isTrue);
    expect(Pref.showLiveTab, isTrue);
    expect(Pref.showSearchTab, isTrue);
    expect(Pref.showShelfTab, isTrue);
    expect(Pref.showAgentTab, isTrue);
    expect(Pref.showLabTab, isTrue);
    expect(
      GStorage.setting.get(SettingBoxKey.navAllTabsMigrated),
      isTrue,
      reason: '标记必须落盘，保证只迁移一次',
    );
  });

  test('标记已存在：迁移 no-op，不覆盖用户后来的手动关闭', () async {
    await GStorage.setting.put(SettingBoxKey.navAllTabsMigrated, true);
    // 用户迁移后手动关掉点播/搜索
    await GStorage.setting.put(SettingBoxKey.showVodTab, false);
    await GStorage.setting.put(SettingBoxKey.showSearchTab, false);

    await Pref.migrateNavTabsAllOn();

    expect(Pref.showVodTab, isFalse, reason: '用户手动关闭不得被覆盖');
    expect(Pref.showSearchTab, isFalse, reason: '用户手动关闭不得被覆盖');
    // 未被用户改动的项保持原样（空箱 = 默认 true）
    expect(Pref.showHomeTab, isTrue);
    expect(Pref.showLiveTab, isTrue);
  });

  test('迁移可重入：连跑两次结果不变（幂等）', () async {
    for (final k in keys) {
      await GStorage.setting.put(k, false);
    }
    await Pref.migrateNavTabsAllOn();
    await GStorage.setting.put(SettingBoxKey.showShelfTab, false); // 用户手动关
    await Pref.migrateNavTabsAllOn();
    expect(Pref.showShelfTab, isFalse, reason: '第二次迁移应 no-op');
    expect(Pref.showVodTab, isTrue);
  });
}