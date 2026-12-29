import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// TV 焦点纪律静态守卫（AGENTS.md「UI / 焦点」节）：输入框一律
/// ClearableTextField、滑块一律 TvSlider——裸 TextField/TextFormField
/// 在 TV 键盘语义下会弹系统 IME/焊死焦点，裸 Slider 四方向键全被调值
/// 消费（焦点困死）。本守卫静态扫描 lib/**/*.dart，新增裸控件当场拦红。
///
/// 存量违规登记在 [_allowlist]（文件|控件 → 计数）棘轮管理：
/// - 实际 > 登记：新增了裸控件，红——改用 ClearableTextField/TvSlider，
///   不要往白名单加数；
/// - 实际 < 登记：存量已修掉一部分，红——请同步下调/删除对应白名单
///   条目锁死成果，防日后悄悄加回来；
/// - 新文件出现裸控件（无登记）直接红。
///
/// 豁免：ClearableTextField/TvSlider 自身实现文件（它们内部必然要包
/// 裸控件做接管层）。

/// 控件接管层自身实现，整文件豁免
const Set<String> _exemptFiles = <String>{
  'lib/common/widgets/clearable_text_field.dart',
  'lib/pages/common/focus/tv_slider.dart',
};

/// 存量白名单（2026-12-29 登记，基线 master@18bcbfb 叠加版实测）：
/// TextField 9 处 / TextFormField 4 处 / Slider 4 处，共 17 处、
/// 13 个文件（插件中心 15 处已于 2026-12-29 遥控 P0 换 ClearableTextField）。只许减不许增——修掉一处就下调一处。
const Map<String, int> _allowlist = <String, int>{
  // TextField 存量
  'lib/pages/browser/browser_page_actions.dart|TextField': 1,
  'lib/pages/browser/widgets/bookmarks_history_page.dart|TextField': 1,
  'lib/pages/browser/widgets/browser_start_page.dart|TextField': 1,
  'lib/pages/browser/widgets/engine_picker_sheet.dart|TextField': 1,
  'lib/pages/live/widgets/live_settings_sheet.dart|TextField': 1,
  'lib/pages/source_check/risk_check_body.dart|TextField': 1,
  'lib/pages/source_check/source_check_page.dart|TextField': 1,
  'lib/pages/workspace/widgets/console_panel.dart|TextField': 1,
  'lib/pages/workspace/widgets/file_tree.dart|TextField': 1,
  // TextFormField 存量
  'lib/pages/lab/sandbox_page.dart|TextFormField': 4,
  // Slider 存量
  'lib/pages/detail/widgets/cast_sheet.dart|Slider': 1,
  'lib/pages/plugins/plugins_page.dart|Slider': 1,
  'lib/pages/source_check/source_check_page.dart|Slider': 1,
  'lib/pages/workspace/workspace_page.dart|Slider': 1,
};

final RegExp _bareWidgetPattern = RegExp(
  r'(TextFormField|TextField|Slider)(?:\.[A-Za-z_][A-Za-z0-9_]*)?\s*\(',
);

bool _isIdentChar(String ch) =>
    RegExp(r'[A-Za-z0-9_$]').hasMatch(ch);

/// 把注释与字符串字面量涂成空格（保留换行与总长，行号不漂移），
/// 防注释/文案里提到 `TextField(` 误报。字符串插值内部一并涂掉
/// （插值里写裸控件构造的写法不存在，接受此盲区）。
String _stripCommentsAndStrings(String src) {
  final out = StringBuffer();
  var i = 0;
  void blank(String ch) => out.write(ch == '\n' ? '\n' : ' ');
  while (i < src.length) {
    final ch = src[i];
    final next = i + 1 < src.length ? src[i + 1] : '';
    // 行注释
    if (ch == '/' && next == '/') {
      while (i < src.length && src[i] != '\n') {
        blank(src[i]);
        i++;
      }
      continue;
    }
    // 块注释（Dart 可嵌套）
    if (ch == '/' && next == '*') {
      var depth = 0;
      while (i < src.length) {
        if (src[i] == '/' && i + 1 < src.length && src[i + 1] == '*') {
          depth++;
          blank(src[i]);
          blank(src[i + 1]);
          i += 2;
        } else if (src[i] == '*' &&
            i + 1 < src.length &&
            src[i + 1] == '/') {
          depth--;
          blank(src[i]);
          blank(src[i + 1]);
          i += 2;
          if (depth == 0) break;
        } else {
          blank(src[i]);
          i++;
        }
      }
      continue;
    }
    // 字符串（raw 前缀 r'...' / 普通 '...' "..."，含三引号）
    final isRawPrefix = ch == 'r' &&
        (next == "'" || next == '"') &&
        (i == 0 || !_isIdentChar(src[i - 1]));
    if (isRawPrefix || ch == "'" || ch == '"') {
      final quoteAt = isRawPrefix ? i + 1 : i;
      final quote = src[quoteAt];
      final triple = quoteAt + 2 < src.length &&
          src[quoteAt + 1] == quote &&
          src[quoteAt + 2] == quote;
      if (isRawPrefix) {
        blank(ch);
        i++;
      }
      final quoteLen = triple ? 3 : 1;
      for (var k = 0; k < quoteLen && i < src.length; k++) {
        blank(src[i]);
        i++;
      }
      while (i < src.length) {
        if (!isRawPrefix && src[i] == r'\') {
          blank(src[i]);
          if (i + 1 < src.length) blank(src[i + 1]);
          i += 2;
          continue;
        }
        if (triple) {
          if (src[i] == quote &&
              i + 2 < src.length &&
              src[i + 1] == quote &&
              src[i + 2] == quote) {
            blank(src[i]);
            blank(src[i + 1]);
            blank(src[i + 2]);
            i += 3;
            break;
          }
        } else {
          if (src[i] == quote) {
            blank(src[i]);
            i++;
            break;
          }
          // 单行字符串未闭合（不应发生）：到行尾止损，防吞掉后续代码
          if (src[i] == '\n') break;
        }
        blank(src[i]);
        i++;
      }
      continue;
    }
    out.write(ch);
    i++;
  }
  return out.toString();
}

/// 扫描 lib 下全部 Dart 文件，返回 '相对路径|控件' → 命中行号列表
Map<String, List<int>> _scanBareWidgets() {
  final hits = <String, List<int>>{};
  final files = Directory('lib')
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) => f.path.endsWith('.dart'))
      .toList()
    ..sort((a, b) => a.path.compareTo(b.path));
  // 守卫不得空转：扫不到文件说明工作目录不对，直接红而非假绿
  expect(files.length, greaterThan(100),
      reason: 'lib 下 Dart 文件数异常（${files.length}），守卫扫描失效');
  for (final file in files) {
    final rel = file.path.replaceAll(r'\', '/');
    if (_exemptFiles.contains(rel)) continue;
    final stripped = _stripCommentsAndStrings(file.readAsStringSync());
    for (final match in _bareWidgetPattern.allMatches(stripped)) {
      // 前一字符是标识符字符 = 更长名字的一部分（TvSlider、
      // ClearableTextField 等接管层），不是裸控件
      if (match.start > 0 && _isIdentChar(stripped[match.start - 1])) {
        continue;
      }
      final widget = match.group(1)!;
      final line =
          '\n'.allMatches(stripped.substring(0, match.start)).length + 1;
      (hits['$rel|$widget'] ??= <int>[]).add(line);
    }
  }
  return hits;
}

void main() {
  group('TV 焦点纪律守卫（裸 TextField/TextFormField/Slider）', () {
    test('白名单登记本身合法（豁免文件不在册、计数为正）', () {
      for (final entry in _allowlist.entries) {
        expect(entry.value, greaterThan(0), reason: '${entry.key} 计数须为正');
        final path = entry.key.split('|').first;
        expect(_exemptFiles.contains(path), isFalse,
            reason: '$path 已整文件豁免，不应再登记白名单');
        expect(File(path).existsSync(), isTrue,
            reason: '白名单文件 $path 不存在，请清理登记');
      }
    });

    test('裸控件计数与白名单棘轮一致（只许减、减了要下调登记）', () {
      final hits = _scanBareWidgets();
      final problems = <String>[];
      final keys = <String>{...hits.keys, ..._allowlist.keys}.toList()
        ..sort();
      for (final key in keys) {
        final actual = hits[key]?.length ?? 0;
        final allowed = _allowlist[key] ?? 0;
        if (actual > allowed) {
          problems.add(
            '$key：实际 $actual 处 > 登记 $allowed 处'
            '（行 ${hits[key]!.join(', ')}）——新增裸控件，'
            '改用 ClearableTextField/TvSlider，勿往白名单加数',
          );
        } else if (actual < allowed) {
          problems.add(
            '$key：实际 $actual 处 < 登记 $allowed 处'
            '——存量已减少，请同步下调/删除白名单条目锁死成果',
          );
        }
      }
      expect(problems, isEmpty, reason: problems.join('\n'));
    });
  });
}
