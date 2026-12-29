// 源管理设置页分组顺序（2026-12-30 主人截图需求）：
// 「电视源」组移到「首页源」组上面，其余顺序不变。
import 'dart:io' show File;

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('分组顺序：接口配置 → 电视源 → 首页源 → 浏览器 → 手动源 → 接口源', () {
    final src =
        File('lib/pages/settings/tabs/site_manage_tab.dart').readAsStringSync();
    int at(String title) => src.indexOf("_groupTitle(context, '$title')");
    // 授权门未授权分支的「浏览器」在文件前部，取授权后主列表的
    // 浏览器组（首页源之后第一次出现）。
    final home = at('首页源');
    final browser = src.indexOf("_groupTitle(context, '浏览器')", home);
    expect(at('接口配置'), greaterThanOrEqualTo(0));
    expect(at('接口配置'), lessThan(at('电视源')));
    expect(at('电视源'), lessThan(home));
    expect(home, lessThan(browser));
    expect(browser, lessThan(at('手动源')));
    expect(at('手动源'), lessThan(at('接口源')));
    // 电视源组完整上移：添加电视地址在电视源组内、首页源之前
    expect(src.indexOf('添加电视地址'), lessThan(home));
    expect(src.indexOf('添加电视地址'), greaterThan(at('电视源')));
  });
}
