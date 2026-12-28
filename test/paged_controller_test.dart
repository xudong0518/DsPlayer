// ignore_for_file: cascade_invocations
import 'dart:async';

import 'package:ds_player/common/widgets/paged.dart';
import 'package:flutter_test/flutter_test.dart';

class _Item {
  final int id;
  _Item(this.id);
}

/// 可脚本化的测试控制器：预置每页内容与失败注入
class _TestController extends PagedController<_Item> {
  _TestController(this.pages, {this.failOn, this.autoFill = false});

  /// pages[n] = 第 n+1 页的条目 id 列表（空列表 = 源侧空页哨兵）
  final List<List<int>> pages;
  final int? failOn; // 第几次 fetchPage 抛异常（-1 = 仅 loadMore 失败）

  /// 首屏补齐开关（默认关：旧用例只验证基础分页语义）
  final bool autoFill;

  int _calls = 0;

  @override
  bool get autoFillOnFirstScreen => autoFill;

  @override
  Future<PagedResult<_Item>> fetchPage(int page) async {
    _calls++;
    if (failOn != null && _calls == failOn) {
      throw Exception('boom');
    }
    final items =
        pages.take(page).last.map(_Item.new).toList();
    return PagedResult(items, hasNext: page < pages.length);
  }

  @override
  Object keyOf(_Item item) => item.id;
}

void main() {
  test('loadFirst 载入第一页并保留 hasNext', () async {
    final c = _TestController([
      [1, 2],
      [3, 4],
      [5],
    ]);
    c.onInit();
    await Future<void>.delayed(Duration.zero);
    expect(c.list.map((e) => e.id), [1, 2]);
    expect(c.hasNext, isTrue);
    expect(c.error.value, isEmpty);
  });

  test('loadMore 追加去重并翻页，末页后终止', () async {
    final c = _TestController([
      [1, 2],
      [2, 3],
      [4],
      [],
    ]);
    c.onInit();
    await Future<void>.delayed(Duration.zero);
    await c.loadMore();
    expect(c.list.map((e) => e.id), [1, 2, 3]);
    expect(c.hasNext, isTrue);
    await c.loadMore();
    expect(c.list.map((e) => e.id), [1, 2, 3, 4]);
    // 空页 → 终止分页
    await c.loadMore();
    expect(c.hasNext, isFalse);
  });

  test('loadMore 失败不判死分页；失败态拦自动触发，仅 retryLoadMore 恢复', () async {
    final c = _TestController([
      [1],
      [2],
    ], failOn: 2);
    c.onInit();
    await Future<void>.delayed(Duration.zero);
    expect(c.list.map((e) => e.id), [1]);
    await c.loadMore();
    expect(c.list.map((e) => e.id), [1]);
    expect(c.loadMoreState.value, 2); // 失败态（footer 显示重试）
    expect(c.hasNext, isTrue); // 不再静默判死
    expect(c.error.value, isEmpty);
    // 失败态拦自动触发（LoadMoreGate 短列表恒触底的重放路径）：no-op 不发请求
    await c.loadMore();
    expect(c.list.map((e) => e.id), [1]);
    expect(c.loadMoreState.value, 2);
    // footer 重试入口（显式复位）成功续页
    await c.retryLoadMore();
    expect(c.list.map((e) => e.id), [1, 2]);
    expect(c.loadMoreState.value, 0);
  });

  test('重复页（新页零新增）判定翻页到底', () async {
    final c = _TestController([
      [1, 2],
      [1, 2], // 脏源恒回第一页
      [3],
    ]);
    c.onInit();
    await Future<void>.delayed(Duration.zero);
    await c.loadMore();
    expect(c.list.map((e) => e.id), [1, 2]);
    expect(c.hasNext, isFalse); // 一次零新增即终止，不再反复请求
    expect(c.loadMoreState.value, 0);
  });

  test('reload 失败置 error，precheck 提示优先且不请求', () async {
    final c = _TestController([
      [1],
    ], failOn: 1);
    c.onInit();
    await Future<void>.delayed(Duration.zero);
    expect(c.error.value, contains('boom'));
    expect(c.loading.value, isFalse);

    final blocked = _BlockedController();
    blocked.onInit();
    await Future<void>.delayed(Duration.zero);
    expect(blocked.error.value, '未就绪');
    expect(blocked.requested, isFalse);
  });

  // ===== 首屏补齐（不足一屏自动翻页）=====

  test('首屏不足一屏自动补齐翻页至满屏', () async {
    final c = _TestController([
      [1, 2, 3, 4, 5],
      [6, 7, 8],
      [9, 10],
    ], autoFill: true);
    c.onInit();
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    // 5 < 9 → 自动翻 1 页到 8 仍不足 → 再翻 1 页到 10 ≥ 9 停
    expect(c.list.map((e) => e.id), [1, 2, 3, 4, 5, 6, 7, 8, 9, 10]);
    expect(c.loadMoreState.value, 0);
  });

  test('首屏不足且后续 no_data：自然停在最后几条', () async {
    final c = _TestController([
      [1, 2, 3, 4, 5],
      [], // 源侧空页哨兵
    ], autoFill: true);
    c.onInit();
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    expect(c.list.map((e) => e.id), [1, 2, 3, 4, 5]);
    expect(c.hasNext, isFalse);
    expect(c.loadMoreState.value, 0);
  });

  test('补齐途中翻页失败：停止补齐，footer 可重试', () async {
    final c = _TestController([
      [1, 2, 3, 4, 5],
      [6, 7, 8],
      [9, 10],
    ], autoFill: true, failOn: 2);
    c.onInit();
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    expect(c.list.map((e) => e.id), [1, 2, 3, 4, 5]);
    expect(c.loadMoreState.value, 2);
    expect(c._calls, 2); // 不再继续请求第 3 页
    // 手动重试恢复（单次翻页到第 3 页；不重新触发补齐循环）
    await c.retryLoadMore();
    expect(c.list.map((e) => e.id), [1, 2, 3, 4, 5, 6, 7, 8]);
    expect(c.loadMoreState.value, 0);
  });

  test('补齐受单次 6 页上限保护（脏源慢速放血）', () async {
    final c = _TestController([
      [1],
      [2],
      [3],
      [4],
      [5],
      [6],
      [7],
      [8], // 8 页，每页 1 条
    ], autoFill: true);
    c.onInit();
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    // 每页 1 条永远凑不满 9：最多自动翻 6 页（1+6=7 页共 7 条）即停
    expect(c.list.length, 7);
    expect(c._calls, 7);
  });

  // ===== 请求代数守卫（快速连点分类，旧响应不得覆盖新列表）=====

  test('reload await 期间再触发：慢的旧响应被丢弃', () async {
    final gate = <int, Completer<void>>{};
    final c = _SeqController(gate);
    final first = c.reload();
    await Future<void>.delayed(Duration.zero);
    final second = c.reload();
    await Future<void>.delayed(Duration.zero);
    gate[1]!.complete(); // 第二发（新语境）先完成
    await second;
    expect(c.list.map((e) => e.id), [2]);
    gate[0]!.complete(); // 第一发（旧代数）后完成
    await first;
    expect(c.list.map((e) => e.id), [2], reason: '旧响应被代数守卫丢弃');
    expect(c.loading.value, isFalse);
  });

  test('切分类后旧分类在飞的翻页结果被丢弃，不混入新列表', () async {
    final gate = <int, Completer<void>>{};
    final c = _LoadMoreRaceController(gate);
    // 初始第一页（旧分类）
    final first = c.reload();
    await Future<void>.delayed(Duration.zero);
    gate[0]!.complete();
    await first;
    expect(c.list.map((e) => e.id), [1, 2]);
    expect(c.hasNext, isTrue);

    // 发起旧分类翻页（挂起），随后切到新分类
    final oldMore = c.loadMore();
    await Future<void>.delayed(Duration.zero);
    expect(c.loadMoreState.value, 1);

    final reload = c.reload();
    await Future<void>.delayed(Duration.zero);
    gate[1]!.complete(); // 旧分类翻页后完成（应丢弃）
    await oldMore;
    expect(c.list.map((e) => e.id), [1, 2],
        reason: '旧分类翻页不得混入当前列表');
    expect(c.loadMoreState.value, 0,
        reason: '旧响应不得改写新 reload 已复位的触底态');

    gate[2]!.complete(); // 新分类 reload 完成
    await reload;
    expect(c.list.map((e) => e.id), [10, 11]);
    expect(c.hasNext, isTrue);

    // 新分类翻页正常推进（旧请求已结束不得占着 _loadingMoreSeq）
    final newMore = c.loadMore();
    await Future<void>.delayed(Duration.zero);
    gate[3]!.complete();
    await newMore;
    expect(c.list.map((e) => e.id), [10, 11, 12]);
    expect(c.loadMoreState.value, 0);
  });

  test('旧分类 reload 后旧翻页失败也不污染新语境', () async {
    final gate = <int, Completer<void>>{};
    final c = _LoadMoreRaceController(gate, failCall: 1);
    final first = c.reload();
    await Future<void>.delayed(Duration.zero);
    gate[0]!.complete();
    await first;
    final oldMore = c.loadMore();
    await Future<void>.delayed(Duration.zero);
    final reload = c.reload();
    await Future<void>.delayed(Duration.zero);
    gate[1]!.completeError(StateError('old boom'));
    await oldMore;
    expect(c.loadMoreState.value, 0,
        reason: '旧翻页失败不得把新 reload 语境置成失败态');
    gate[2]!.complete();
    await reload;
    expect(c.list.map((e) => e.id), [10, 11]);
    expect(c.loadMoreState.value, 0);
  });
}

/// 可控每页请求时序：第 1 次 reload=[1,2]（hasNext），第 2 次 reload=[10,11]
/// 且后续翻页追加 [12]；用 gate[n] 手动控制第 n 次请求的完成时机
class _LoadMoreRaceController extends PagedController<_Item> {
  _LoadMoreRaceController(this.gate, {this.failCall});

  final Map<int, Completer<void>> gate;
  final int? failCall;
  int _calls = 0;
  int _gen = 1;

  @override
  bool get autoFillOnFirstScreen => false;

  @override
  Future<PagedResult<_Item>> fetchPage(int page) async {
    final n = _calls++;
    await gate.putIfAbsent(n, Completer<void>.new).future;
    if (failCall == n) throw StateError('boom');
    if (page == 1) {
      _gen++;
      return PagedResult(
        (_gen == 2 ? [1, 2] : [10, 11]).map(_Item.new).toList(),
        hasNext: true,
      );
    }
    return PagedResult([(_gen == 2 ? 3 : 12)].map(_Item.new).toList(),
        hasNext: true);
  }

  @override
  Object keyOf(_Item item) => item.id;
}

/// 可控 fetchPage 时序的测试控制器：每次调用挂到 gate[n]，手动 complete
/// 控制完成顺序（验证代数守卫）；两次结果不同语境（[1] 旧 / [2] 新）
class _SeqController extends PagedController<_Item> {
  _SeqController(this.gate);

  final Map<int, Completer<void>> gate;
  final results = <List<int>>[
    [1],
    [2],
  ];
  int _calls = 0;

  @override
  bool get autoFillOnFirstScreen => false;

  @override
  Future<PagedResult<_Item>> fetchPage(int page) async {
    final n = _calls++;
    await gate.putIfAbsent(n, Completer<void>.new).future;
    return PagedResult(results[n].map(_Item.new).toList());
  }

  @override
  Object keyOf(_Item item) => item.id;
}


class _BlockedController extends PagedController<_Item> {
  bool requested = false;

  @override
  String? precheck() => '未就绪';

  @override
  Future<PagedResult<_Item>> fetchPage(int page) async {
    requested = true;
    return const PagedResult([]);
  }
}
