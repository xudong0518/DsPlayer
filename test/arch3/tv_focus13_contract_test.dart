// 焦点可见判定误杀（2026-12-30 真机 v1.3.45 日志）：
// enter scope failed total=403 notFocusable=372
// invisible={indexedStack: 31} levels=0/0/0/21/10，含屏幕上
// 可见的记忆卡片 655,87。根因两条：
// 1. dsFocusNodeInvisibleReason 按 IndexedStack.index 与子元素
//    序号比对，但 IndexedStack.build 返回 _RawIndexedStack 单
//    子元素，序号恒 0，index≠0 时激活页全误判。改认 SDK 包裹
//    的 ExcludeFocus/Visibility 真实状态。
// 2. focusScopeMemoryOrFirst requestFocus 后同步校验
//    primaryFocus 恒失败（微任务才生效），循环请求全部候选、
//    末位胜出。改单请求+微任务校验、失败顺位。
// UTF-16 残留：SourceIcon name[0] 切开 emoji 代理对。
import 'dart:io' show File;

import 'package:ds_player/common/widgets/lazy_indexed_stack.dart';
import 'package:ds_player/common/widgets/source_icon.dart';
import 'package:ds_player/models/t4/t4.dart';
import 'package:ds_player/pages/common/focus/ds_focus_box.dart';
import 'package:ds_player/pages/common/focus/ds_focus_scope.dart';
import 'package:ds_player/pages/common/focus/focus_wrap.dart';
import 'package:ds_player/utils/text_sanitize.dart'
    show hasLoneSurrogate, safeFirstChar;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show KeyEventResult;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/test_env.dart';

String src(String path) => File(path).readAsStringSync();

void main() {
  setUpAll(initTestEnv);
  setUp(() => resetBoxes(const ['setting']));

  Widget box(FocusNode node, String label) => DsFocusBox(
        focusNode: node,
        onActivate: () {},
        child: SizedBox(width: 137, height: 60, child: Text(label)),
      );

  // 壳结构复刻：Rail scope + 内容 scope(LazyIndexedStack index=1
  // 非零激活页 + 保活页)，与真机点播 tab 同构
  Future<({FocusNode rail, FocusNode kept, FocusNode first, FocusNode last})>
      pumpShell(WidgetTester t) async {
    final railScope = FocusScopeNode();
    final contentScope = FocusScopeNode();
    final railKey = dsKeyLayerNode('dsRailKey', canRequestFocus: false);
    final rail = FocusNode(debugLabel: 'rail');
    final kept = FocusNode(debugLabel: 'kept');
    final first = FocusNode(debugLabel: 'first');
    final last = FocusNode(debugLabel: 'last');
    addTearDown(() {
      railScope.dispose();
      contentScope.dispose();
      railKey.dispose();
      rail.dispose();
      kept.dispose();
      first.dispose();
      last.dispose();
    });
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Row(
            children: [
              Focus(
                focusNode: railKey,
                onKeyEvent: (node, event) {
                  if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
                    focusScopeMemoryOrFirst(contentScope);
                    return KeyEventResult.handled;
                  }
                  return KeyEventResult.ignored;
                },
                child: DsFocusScope(
                  node: railScope,
                  child: box(rail, '点播'),
                ),
              ),
              Expanded(
                child: DsFocusScope(
                  node: contentScope,
                  child: LazyIndexedStack(
                    index: 1,
                    children: [
                      Align(
                        alignment: Alignment.topLeft,
                        child: box(kept, '保活页'),
                      ),
                      Align(
                        alignment: Alignment.topLeft,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [box(first, '首卡'), box(last, '末卡')],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await t.pump();
    rail.requestFocus();
    await t.pump();
    return (rail: rail, kept: kept, first: first, last: last);
  }

  testWidgets('LazyIndexedStack index≠0：激活页判可见、保活页判不可见',
      (t) async {
    final n = await pumpShell(t);
    expect(dsFocusNodeInvisibleReason(n.first), isNull,
        reason: '激活页节点必须真可见（旧序号比对恒误判 indexedStack）');
    expect(dsFocusNodeVisible(n.last), isTrue);
    expect(dsFocusNodeInvisibleReason(n.kept), isNotNull,
        reason: '保活页仍过滤（ExcludeFocus/Visibility 真实状态）');
    expect(n.kept.canRequestFocus, isFalse);
  });

  testWidgets('Rail 右进落首项而非末位（单请求+微任务校验）', (t) async {
    final n = await pumpShell(t);
    expect(n.rail.hasFocus, isTrue);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pump();
    expect(n.first.hasFocus, isTrue, reason: '右进落阅读序首项');
    expect(n.last.hasFocus, isFalse,
        reason: '旧同步校验循环请求全部候选、末位胜出，不得回归');
  });

  testWidgets('Rail 右进回记忆项', (t) async {
    final n = await pumpShell(t);
    n.last.requestFocus();
    await t.pump();
    expect(n.last.hasFocus, isTrue);
    n.rail.requestFocus();
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pump();
    expect(n.last.hasFocus, isTrue, reason: '记忆项优先于首项');
  });

  testWidgets('SourceIcon emoji 源名首字不切代理对（UTF-16）', (t) async {
    final site = T4Site(key: 'k', name: '🔥┃短剧┃推荐', api: 'csp_X');
    await t.pumpWidget(
      MaterialApp(home: Scaffold(body: SourceIcon(site))),
    );
    await t.pump();
    expect(find.text('🔥'), findsOneWidget);
    expect(hasLoneSurrogate(safeFirstChar(site.name)), isFalse);
    expect(t.takeException(), isNull);
  });

  test('模型构造消毒：分类/筛选/集/线路直构造孤立代理', () {
    expect(hasLoneSurrogate(T4Category(typeId: '1\ud83d', name: '🔥\udc00').name),
        isFalse);
    expect(
        hasLoneSurrogate(
            T4FilterOption(value: 'v\ud83d', label: 'l').value),
        isFalse);
    expect(
        hasLoneSurrogate(
            T4FilterGroup(key: 'k', name: 'n\ud83d', options: []).name),
        isFalse);
    expect(hasLoneSurrogate(T4Episode(name: '第1集\ud83d', url: 'u').name),
        isFalse);
    expect(
        hasLoneSurrogate(T4PlayLine(name: '线路\udc00', episodes: []).name),
        isFalse);
  });

  test('源码契约：可见判定认真实状态+单请求校验+版本 1.3.62', () {
    final scope = src('lib/pages/common/focus/ds_focus_scope.dart');
    expect(scope, isNot(contains("'indexedStack'")));
    expect(scope, contains('ExcludeFocus'));
    final wrap = src('lib/pages/common/focus/focus_wrap.dart');
    expect(wrap, contains('scheduleMicrotask'));
    expect(wrap, contains('enter scope candidate failed'));
    expect(wrap, contains('scopeRect=\$rectText'));
    final icon = src('lib/common/widgets/source_icon.dart');
    expect(icon, contains('safeFirstChar(site.name)'));
    final pubspec = src('pubspec.yaml');
    expect(pubspec, contains('version: 1.3.71+199'));
    expect(pubspec, contains('- path: docs/changelog/v1.3.62.md'));
    expect(src('docs/changelog/v1.3.62.md'), contains('v1.3.62'));
    expect(src('docs/changelog/README.md'), contains('[v1.3.62]'));
    expect(src('docs/README.md'), contains('v1.3.62.md'));
  });
}
