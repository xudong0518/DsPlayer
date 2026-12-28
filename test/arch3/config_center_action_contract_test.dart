// 源配置中心动作条目识别契约（2026-12-25 用户需求）：
// 图1「配置中心」列表卡（哔哩配置等）点开应弹图3 的「哔哩登录」菜单，
// 而不是图2「获取详情失败」。根因：部分配置中心源不下发 vod_tag=action，
// 而把 action 配置直接内联进 vod_id；旧判定只认全等 'action'，于是
// 整串 JSON 被当影片 id 发 ac=detail → 源返回空 → 详情页错误态。
import 'dart:convert' show jsonEncode;
import 'dart:io' show File;

import 'package:ds_player/models/t4/action_config.dart';
import 'package:ds_player/models/t4/t4.dart';
import 'package:ds_player/pages/action/action_entry.dart'
    show
        ActionCallSource,
        ActionCardContext,
        ActionKind,
        ActionOrigin,
        ActionRuntimeException,
        cardContextOf,
        classifyActionKind,
        fetchActionConfig,
        isMainUiHint,
        looksLikeActionConfigResponse,
        normalizeActionResponseForOrigin;
import 'package:ds_player/pages/shared/vod_entry.dart' show looksLikeConfigAction;
import 'package:ds_player/services/t4/action_result.dart';
import 'package:ds_player/services/t4/t4_client.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/test_env.dart';

/// 图3 形态：menu 型动作配置（哔哩登录 / 四种方式 / 关闭）
const _biliMenu = <String, dynamic>{
  'actionId': 'bili_login',
  'type': 'menu',
  'title': '哔哩登录',
  'msg': '请选择登录方式',
  'option': [
    {'name': '扫码登录'},
    {'name': '手动输入 Cookie'},
    {'name': '复制 Cookie'},
    {'name': '清除 Cookie'},
  ],
};

/// 离线假 T4Client：只覆写 action/home，记录调用序列（不发起网络/引擎请求）
class _FakeActionClient extends T4Client {
  _FakeActionClient(this.handler)
      : super(T4Site(key: 'test', name: 'test', api: 'http://127.0.0.1:1'));

  final Future<dynamic> Function(String action, bool emptyValue) handler;
  final List<String> calls = [];
  int homeCalls = 0;
  bool failHome = false;

  @override
  Future<dynamic> action({
    required String action,
    String value = '',
    bool includeEmptyValue = false,
  }) {
    calls.add('$action|empty=$includeEmptyValue');
    return handler(action, includeEmptyValue);
  }

  @override
  Future<({List<T4Category> classes, Map<String, List<T4FilterGroup>> filters,
      List<T4Vod> list})?> home() async {
    homeCalls++;
    if (failHome) throw StateError('源端运行时未就绪');
    return null;
  }
}

void main() {
  setUpAll(() async {
    await initTestEnv();
  });

  group('T4Vod.isAction —— 配置中心源形态', () {
    test('vod_tag=action 原行为不回归', () {
      expect(T4Vod(vodId: 'x', vodName: 'x', vodTag: 'action').isAction, isTrue);
      expect(T4Vod(vodId: 'x', vodName: 'x', vodTag: '').isAction, isFalse);
    });

    test('vod_tag 容错：大小写/空白/附加词/中文动作', () {
      for (final tag in ['Action', ' action ', 'action,配置', '动作']) {
        expect(T4Vod(vodId: 'x', vodName: 'x', vodTag: tag).isAction, isTrue,
            reason: 'tag=$tag');
      }
    });

    test('folder 语义不被动作判定吃掉', () {
      final v = T4Vod(vodId: 'x', vodName: 'x', vodTag: 'folder');
      expect(v.isAction, isFalse);
      expect(v.isFolder, isTrue);
    });

    test('无 vod_tag + vod_id 内联 menu 配置 → 动作条目（图3 场景）', () {
      final v = T4Vod(vodId: jsonEncode(_biliMenu), vodName: '哔哩配置');
      expect(v.isAction, isTrue);
      expect(v.hasInlineActionConfig, isTrue);
      final cfg = ActionConfig.tryParse(v.vodId);
      expect(cfg, isNotNull);
      expect(cfg!.type, 'menu');
      expect(cfg.title, '哔哩登录');
      expect(cfg.option.length, 4);
    });

    test('单引号 JS 字面量内联配置同样识别', () {
      final v = T4Vod(
        vodId: "{'actionId':'bili_login','type':'menu','title':'哔哩登录'}",
        vodName: '哔哩配置',
      );
      expect(v.isAction, isTrue);
      expect(ActionConfig.tryParse(v.vodId)!.type, 'menu');
    });

    test('普通 JSON/影片 id 不误判为动作', () {
      expect(
        T4Vod(vodId: '{"a":1}', vodName: '普通片').isAction,
        isFalse,
      );
      expect(T4Vod(vodId: '12345', vodName: '普通片').isAction, isFalse);
      expect(
        T4Vod(vodId: 'https://a.com/v/1', vodName: '普通片').isAction,
        isFalse,
      );
    });

    test('内联配置只有 option/title（无 actionId/type）也识别', () {
      final v = T4Vod(
        vodId: "{'title':'哔哩登录','option':[{'name':'扫码登录'}]}",
        vodName: '哔哩配置',
      );
      expect(v.isAction, isTrue);
      expect(v.hasInlineActionConfig, isTrue);
      expect(ActionConfig.tryParse(v.vodId)!.option.length, 1);
    });

    test('fromJson：type_name=action 兜底，且不覆盖已有 vod_tag', () {
      final a = T4Vod.fromJson({
        'vod_id': 'bili_login',
        'vod_name': '哔哩配置',
        'type_name': 'action',
      });
      expect(a.vodTag, 'action');
      expect(a.isAction, isTrue);
      final f = T4Vod.fromJson({
        'vod_id': 'd1',
        'vod_name': '目录',
        'vod_tag': 'folder',
        'type_name': 'action',
      });
      expect(f.vodTag, 'folder');
      expect(f.isAction, isFalse);
    });

    test('fromJson：内联配置 + 空 vod_tag 直接判动作', () {
      final v = T4Vod.fromJson({
        'vod_id': jsonEncode(_biliMenu),
        'vod_name': '哔哩配置',
        'vod_tag': '',
      });
      expect(v.isAction, isTrue);
      expect(v.hasInlineActionConfig, isTrue);
    });
  });

  group('点击层兜底 —— 无标记纯动作名功能卡（图1 六张卡）', () {
    for (final name in [
      '哔哩配置', '酷狗配置', '123社区', '观影配置', '蜗牛配置', '重置瓜子',
    ]) {
      test('$name → looksLikeConfigAction', () {
        final v = T4Vod(vodId: 'bili_login', vodName: name);
        expect(v.isAction, isFalse); // 数据层无标记，靠点击层兜底
        expect(looksLikeConfigAction(v), isTrue);
      });
    }

    test('普通影片/folder/msearch 不受影响', () {
      expect(looksLikeConfigAction(T4Vod(vodId: '123', vodName: '某影片')),
          isFalse);
      expect(
          looksLikeConfigAction(
              T4Vod(vodId: 'https://a.com/1', vodName: '某影片')),
          isFalse);
      expect(
          looksLikeConfigAction(T4Vod(
              vodId: 'd1', vodName: '目录', vodTag: 'folder')),
          isFalse);
      expect(
          looksLikeConfigAction(T4Vod(
              vodId: 'msearch:关键词', vodName: '配置')),
          isFalse);
      expect(
          looksLikeConfigAction(T4Vod(
              vodId: 'x',
              vodName: '配置',
              playFrom: '线路',
              playUrl: '第1集\$http://a')),
          isFalse);
    });

    test('内联 JSON 由数据层收口，点击层不重复判', () {
      final v = T4Vod(vodId: jsonEncode(_biliMenu), vodName: '哔哩配置');
      expect(v.isAction, isTrue);
      expect(looksLikeConfigAction(v), isFalse);
    });
  });

  group('detail 失败兜底 —— 纯动作名形态', () {
    test('ac=action 响应带 .action 配置 → NextActionResult（可接管错误页）', () {
      final r = dispatchActionResult({'action': _biliMenu});
      expect(r, isA<NextActionResult>());
      expect((r as NextActionResult).config.type, 'menu');
    });

    test('纯文本/toast 响应不得接管普通源失败错误', () {
      expect(dispatchActionResult('设置成功'), isA<ToastResult>());
      expect(dispatchActionResult(null), isA<CloseResult>());
    });
  });

  group('「请先打开主界面」自愈（1.3.40+154 实锤形态）', () {
    test('纯文本 / toast 对象提示识别，普通文本不误判', () {
      expect(isMainUiHint('请先打开主界面'), isTrue);
      expect(isMainUiHint({'toast': '请先打开主界面'}), isTrue);
      expect(isMainUiHint({'msg': '请先打开主界面再操作'}), isTrue);
      expect(isMainUiHint('设置成功'), isFalse);
      expect(isMainUiHint('操作失败'), isFalse);
      expect(isMainUiHint(null), isFalse);
      expect(isMainUiHint({'action': _biliMenu}), isFalse);
    });

    test('配置型响应识别：对象 / stringify 串 / .action 包装', () {
      expect(looksLikeActionConfigResponse(_biliMenu), isTrue);
      expect(looksLikeActionConfigResponse(jsonEncode(_biliMenu)), isTrue);
      expect(looksLikeActionConfigResponse({'action': _biliMenu}), isTrue);
      expect(looksLikeActionConfigResponse('请先打开主界面'), isFalse);
      expect(looksLikeActionConfigResponse({'toast': 'ok'}), isFalse);
      expect(looksLikeActionConfigResponse(null), isFalse);
    });

    test('源直接回配置对象（含 toast）不得被静默关闭', () {
      final r = dispatchActionResult({'toast': '已就绪', ..._biliMenu});
      expect(r, isA<NextActionResult>());
      expect((r as NextActionResult).config.title, '哔哩登录');
      expect(r.toast, '已就绪');
    });

    test('源 stringify 返回配置串同样进链式渲染', () {
      final r = dispatchActionResult(jsonEncode(_biliMenu));
      expect(r, isA<NextActionResult>());
      expect((r as NextActionResult).config.option.length, 4);
    });

    test('纯 toast / 错误 / 空响应原语义不回归', () {
      expect(dispatchActionResult({'toast': '请先打开主界面'}),
          isA<ToastResult>());
      expect(dispatchActionResult({'error': '出错了'}), isA<ErrorResult>());
      expect(dispatchActionResult({'code': 200}), isA<ToastResult>());
      expect(dispatchActionResult({}), isA<CloseResult>());
    });
  });

  group('配置中心卡片来源判定（按来源不按 action 白名单）', () {
    test('空响应识别：null/空白/JSON 空容器为空，普通文本不误判', () {
      for (final empty in <dynamic>[
        null,
        '',
        '   ',
        'null',
        'undefined',
        '{}',
        '[]',
        '""',
        <String, dynamic>{},
        <dynamic>[],
      ]) {
        expect(isEmptyActionResponse(empty), isTrue, reason: '应为空：$empty');
      }
      for (final nonEmpty in <dynamic>[
        '设置成功',
        '请先打开主界面',
        {'toast': '已保存'},
        {'code': 0},
        _biliMenu,
      ]) {
        expect(isEmptyActionResponse(nonEmpty), isFalse,
            reason: '不应为空：$nonEmpty');
      }
      // 普通纯文本解析 JSON 失败（JsonUtils.parse 返回 null）不得误判为空
      expect(isEmptyActionResponse('保存失败：未初始化'), isFalse);
    });

    test('配置中心卡片：空响应 / 主界面提示归一为正常静默收口', () {
      final empty = normalizeActionResponseForOrigin(
        null,
        origin: ActionOrigin.configCenterCard,
      );
      expect(empty, isNull);
      expect(dispatchActionResult(empty), isA<CloseResult>());
      for (final res in <dynamic>[
        '',
        '   ',
        '{}',
        '[]',
        'null',
        '请先打开主界面',
        {'toast': '请先打开主界面'},
        {'msg': '请先打开主界面再操作'},
      ]) {
        final n = normalizeActionResponseForOrigin(
          res,
          origin: ActionOrigin.configCenterCard,
        );
        expect(n, isNull, reason: '卡片来源应抑制：$res');
        expect(dispatchActionResult(n), isA<CloseResult>());
      }
    });

    test('配置中心卡片：非空配置照常唤起弹窗，真实 toast/错误保留', () {
      for (final cfg in <dynamic>[
        _biliMenu,
        jsonEncode(_biliMenu),
        {'action': _biliMenu},
      ]) {
        final n = normalizeActionResponseForOrigin(
          cfg,
          origin: ActionOrigin.configCenterCard,
        );
        expect(n, isNotNull);
        final r = dispatchActionResult(n);
        expect(r, isA<NextActionResult>());
        expect((r as NextActionResult).config.type, 'menu');
      }
      // 配置对象即便附带提示 toast 也不能丢配置（toast 展示层再抑制）
      final withHintToast = normalizeActionResponseForOrigin(
        {'toast': '请先打开主界面', ..._biliMenu},
        origin: ActionOrigin.configCenterCard,
      );
      final r = dispatchActionResult(withHintToast);
      expect(r, isA<NextActionResult>());
      expect((r as NextActionResult).config.option.length, 4);
      // 保存成功的普通 toast / 真实错误不被卡片来源吞掉
      final ok = normalizeActionResponseForOrigin(
        {'toast': '保存成功'},
        origin: ActionOrigin.configCenterCard,
      );
      expect(dispatchActionResult(ok), isA<ToastResult>());
      final err = normalizeActionResponseForOrigin(
        {'error': '源返回异常'},
        origin: ActionOrigin.configCenterCard,
      );
      expect(dispatchActionResult(err), isA<ErrorResult>());
    });

    test('非卡片来源保持原语义（主界面自愈提示不回归）', () {
      const origin = ActionOrigin.other;
      expect(
        normalizeActionResponseForOrigin('请先打开主界面', origin: origin),
        '请先打开主界面',
      );
      expect(
        normalizeActionResponseForOrigin(
          {'toast': '请先打开主界面'},
          origin: origin,
        ),
        {'toast': '请先打开主界面'},
      );
      expect(normalizeActionResponseForOrigin('', origin: origin), '');
      expect(
        isMainUiHint(normalizeActionResponseForOrigin(
          '请先打开主界面',
          origin: origin,
        )),
        isTrue,
      );
    });
  });

  group('fetchActionConfig 按来源收口（假客户端离线验证）', () {
    test('卡片来源：空响应不判失败，先等运行时初始化再重试，仍空静默收口',
        () async {
      final c = _FakeActionClient((action, empty) async {
        if (action == 'bili_login') return null;
        return '请先打开主界面';
      });
      final res = await fetchActionConfig(
        c,
        'bili_login',
        altNames: ['哔哩配置'],
        origin: ActionOrigin.configCenterCard,
      );
      expect(c.homeCalls, 1, reason: '空响应要先等源端运行时初始化');
      expect(c.calls, [
        'bili_login|empty=false', // 主 action（primary）
        '哔哩配置|empty=false', // 显式备选动作名（altName）
        'bili_login|empty=false', // 初始化后重试（runtimeRetry）
        'bili_login|empty=true', // value= 形态探测（emptyValueProbe）
      ], reason: '每次额外请求都有明确来源与用途，标题不自动回源');
      expect(isMainUiHint(res), isFalse, reason: '提示不得透传给 UI');
      final normalized = normalizeActionResponseForOrigin(
        res,
        origin: ActionOrigin.configCenterCard,
      );
      expect(normalized, isNull);
      expect(dispatchActionResult(normalized), isA<CloseResult>());
    });

    test('卡片来源：主 action 空响应仍继续找可渲染配置以唤起弹窗', () async {
      final c = _FakeActionClient((action, empty) async {
        if (action == 'bili_login') return '';
        if (action == '哔哩配置') return _biliMenu;
        return null;
      });
      final res = await fetchActionConfig(
        c,
        'bili_login',
        altNames: ['哔哩配置'],
        origin: ActionOrigin.configCenterCard,
      );
      expect(c.homeCalls, 0);
      final normalized = normalizeActionResponseForOrigin(
        res,
        origin: ActionOrigin.configCenterCard,
      );
      final r = dispatchActionResult(normalized);
      expect(r, isA<NextActionResult>());
      expect((r as NextActionResult).config.type, 'menu');
      expect(r.config.option.length, 4);
    });

    test('卡片来源：仅收到主界面提示时静默自愈、不把提示透传给 UI',
        () async {
      final c = _FakeActionClient((action, empty) async {
        if (action == '主界面' || action == 'home') return null;
        return '请先打开主界面';
      });
      final res = await fetchActionConfig(
        c,
        'bili_login',
        origin: ActionOrigin.configCenterCard,
      );
      expect(c.homeCalls, 1);
      expect(c.calls.any((e) => e.endsWith('empty=true')), isTrue);
      expect(isMainUiHint(res), isFalse, reason: '卡片来源不得返回主界面提示');
      final normalized = normalizeActionResponseForOrigin(
        res,
        origin: ActionOrigin.configCenterCard,
      );
      expect(normalized, isNull);
      expect(dispatchActionResult(normalized), isA<CloseResult>());
    });

    test('非卡片来源：主界面提示保留原自愈与提示语义（+154 不回归）',
        () async {
      final c = _FakeActionClient((action, empty) async {
        if (action == '主界面' || action == 'home') return null;
        return '请先打开主界面';
      });
      final res = await fetchActionConfig(
        c,
        'global_home',
        origin: ActionOrigin.other,
      );
      expect(c.homeCalls, 1);
      expect(isMainUiHint(res), isTrue);
      expect(
        normalizeActionResponseForOrigin(res, origin: ActionOrigin.other),
        '请先打开主界面',
      );
    });
  });

  group('动作语义分类 / 去重 / 初始化等待（1.3.40+155）', () {
    test('按卡片类型分类：配置/登录/开关 vs 播放解析 vs 数据查询 vs 专项', () {
      for (final v in [
        T4Vod(vodId: 'bili', vodName: '哔哩配置'),
        T4Vod(vodId: 'kugou', vodName: '酷狗配置'),
        T4Vod(vodId: 'any_x', vodName: '弹幕开关'),
        T4Vod(vodId: 'any_y', vodName: '网盘合集'),
        T4Vod(vodId: 'any_z', vodName: '扫码登录'),
        T4Vod(vodId: 'x', vodName: 'x', vodTag: 'action'),
        T4Vod(vodId: jsonEncode(_biliMenu), vodName: '哔哩配置'),
      ]) {
        expect(classifyActionKind(v), ActionKind.configUi,
            reason: '${v.vodName} 应判配置类');
      }
      for (final v in [
        T4Vod(vodId: '123', vodName: '某影片'),
        T4Vod(vodId: 'https://a.com/1', vodName: '某影片'),
        T4Vod(vodId: 'x', vodName: '某影片', playUrl: '第1集\$http://a'),
      ]) {
        expect(classifyActionKind(v), ActionKind.playbackResolve,
            reason: '${v.vodName} 应保留播放上下文校验');
      }
      expect(classifyActionKind(T4Vod(vodId: 'x', vodName: '普通条目')),
          ActionKind.dataQuery);
      expect(classifyActionKind(T4Vod(vodId: '__copy__', vodName: '复制')),
          ActionKind.special);
      // 不硬编码具体 action 名：同结构任意名字结论一致
      expect(classifyActionKind(T4Vod(vodId: 'zzz_any', vodName: '任意配置')),
          ActionKind.configUi);
      expect(ActionCallSource.primary.name, 'primary');
    });

    test('relaxedEmpty 只对配置类卡片来源放行', () {
      final cfg = cardContextOf(T4Vod(vodId: 'bili', vodName: '哔哩配置'),
          origin: ActionOrigin.configCenterCard);
      expect(cfg.kind, ActionKind.configUi);
      expect(cfg.relaxedEmpty, isTrue);
      // 日志含卡片 id / 标题 / action / 动作类型
      expect(cfg.toString(), contains('id=bili'));
      expect(cfg.toString(), contains('title=哔哩配置'));
      expect(cfg.toString(), contains('action=bili'));
      expect(cfg.toString(), contains('kind=configUi'));
      expect(cardContextOf(T4Vod(vodId: 'bili', vodName: '哔哩配置'))
          .relaxedEmpty, isFalse);
      const other = ActionCardContext(
          cardId: 'p1',
          title: '播放解析',
          action: 'p1',
          kind: ActionKind.playbackResolve,
          origin: ActionOrigin.configCenterCard);
      expect(other.relaxedEmpty, isFalse);
    });

    test('同一动作名 + 同一 value 形态去重，重复调用来源明确', () async {
      final c = _FakeActionClient((action, empty) async {
        if (action == '主界面' || action == 'home') return null;
        return {'toast': '请先打开主界面'};
      });
      final res = await fetchActionConfig(c, 'switch_any',
          origin: ActionOrigin.other);
      final own = c.calls.where((e) => e.startsWith('switch_any')).toList();
      expect(own.toSet().length, lessThanOrEqualTo(3),
          reason: '同形态请求不重复放大');
      expect(isMainUiHint(res), isTrue);
    });

    test('运行时初始化失败抛明确异常，而不是「请先打开主界面」', () async {
      final c = _FakeActionClient((action, empty) async => null)
        ..failHome = true;
      await expectLater(
        fetchActionConfig(c, 'any', origin: ActionOrigin.configCenterCard),
        throwsA(isA<ActionRuntimeException>()),
      );
      expect(c.homeCalls, 1);
    });

    test('非 configUi 动作保留主界面/播放器上下文校验', () async {
      final c = _FakeActionClient((action, empty) async {
        if (action == '主界面' || action == 'home') return null;
        return '请先打开主界面';
      });
      const ctx = ActionCardContext(
          cardId: 'p1',
          title: '播放解析',
          action: 'p1',
          kind: ActionKind.playbackResolve,
          origin: ActionOrigin.configCenterCard);
      final res = await fetchActionConfig(c, 'p1',
          origin: ActionOrigin.configCenterCard, context: ctx);
      expect(isMainUiHint(res), isTrue, reason: '不放行，校验照常生效');
      expect(c.homeCalls, 1);
    });
  });

  group('源码契约', () {
    test('列表点击统一分发仍以 isAction 为第一分支 + 无标记功能卡兜底', () {
      final s = File('lib/pages/shared/vod_entry.dart').readAsStringSync();
      expect(s.indexOf('if (vod.isAction)'),
          lessThan(s.indexOf('if (vod.isFolder)')));
      expect(s, contains('handleVodTap'));
      expect(s, contains('looksLikeConfigAction(vod)'));
      expect(s, contains('openActionEntry('));
      expect(s, contains('origin: ActionOrigin.configCenterCard'));
    });

    test('动作入口：内联空配置仍渲染 + 直接配置对象响应按链式渲染', () {
      final s = File('lib/pages/action/action_entry.dart').readAsStringSync();
      expect(s, contains('config.raw.isEmpty'));
      expect(s, contains('SpecialResult(:final actionId, :final data'));
      expect(s, contains('cfg.option.isNotEmpty'));
      expect(s, contains('_pushActionPage(site, cfg'));
    });

    test('详情页 action 兜底 + 卡片「动作」角标保留', () {
      final d = File('lib/pages/detail/detail_page.dart').readAsStringSync();
      expect(d, contains('if (controller.vod.isAction)'));
      expect(d, contains('openActionEntry('));
      expect(d, contains('origin: ActionOrigin.configCenterCard'));
      final c = File('lib/common/widgets/vod_card.dart').readAsStringSync();
      expect(c, contains('vod.isAction'));
      expect(c, contains("'动作'"));
    });

    test('动作入口：主界面自愈 + 多形态探测', () {
      final s = File('lib/pages/action/action_entry.dart').readAsStringSync();
      expect(s, contains('fetchActionConfig('));
      expect(s, contains('_openMainInterface('));
      expect(s, contains('await client.home()'));
      expect(s, contains("switchToId('nav.home')"));
      expect(s, contains("'主界面'"));
      expect(s, contains('includeEmptyValue: emptyValue'));
      expect(s, contains('isMainUiHint('));
      expect(s, contains('_logActionResponse('));
      expect(s, contains('healMainInterface('));
      final p = File('lib/pages/action/action_page.dart').readAsStringSync();
      expect(p, contains('if (isMainUiHint(res))'));
      expect(p, contains('await healMainInterface(_client)'));
    });

    test('配置中心卡片来源契约：按来源判定 + 空响应正常 + 弹窗/保存链路保留', () {
      final s = File('lib/pages/action/action_entry.dart').readAsStringSync();
      expect(s, contains('enum ActionOrigin'));
      expect(s, contains('configCenterCard'));
      expect(s, contains('normalizeActionResponseForOrigin('));
      expect(s, contains('isEmptyActionResponse('));
      expect(s, contains('showActionToastForOrigin('));
      expect(s, contains('origin: origin'));
      // 不得按固定 action 名字白名单判定来源（后续会新增其他配置卡片）
      expect(s, isNot(contains('bili_login')));
      expect(s, isNot(contains('哔哩配置')));
      expect(s, isNot(contains('酷狗配置')));
      // 卡片来源静默自愈不抢切首页 tab
      expect(s, contains('switchTab: !fromCard'));
      // 动作语义分类 / 初始化等待 / 调用来源 / 去重与日志（1.3.40+155）
      expect(s, contains('enum ActionKind'));
      expect(s, contains('classifyActionKind('));
      expect(s, contains('ensureActionRuntime('));
      expect(s, contains('ActionRuntimeException'));
      expect(s, contains('ActionCallSource'));
      expect(s, contains('logActionResponse('));
      expect(s, contains('logActionEvent('));
      expect(s, contains('context: ctx'));
      expect(s, isNot(contains('altNames: [vod.vodName]')),
          reason: '卡片标题不得再作为第二个动作名重复回源');
      final p = File('lib/pages/action/action_page.dart').readAsStringSync();
      expect(p, contains('normalizeActionResponseForOrigin(res, origin: origin)'));
      expect(p, contains('ensureActionRuntime(_client, ctx: ctx)'));
      expect(p, contains('ActionRuntimeException'));
      expect(p, contains('origin: origin'));
      // 保存提交链路仍回源 ac=action(actionId, value)
      expect(p, contains('action(action: config.actionId, value: encoded)'));
      final v = File('lib/pages/shared/vod_entry.dart').readAsStringSync();
      expect(
        'origin: ActionOrigin.configCenterCard'.allMatches(v).length,
        greaterThanOrEqualTo(2),
        reason: 'isAction 与无标记功能卡两条入口都要标记配置中心卡片来源',
      );
      final dc =
          File('lib/pages/detail/detail_controller.dart').readAsStringSync();
      expect(dc, contains('origin: ActionOrigin.configCenterCard'));
      expect(dc, contains('showActionToastForOrigin('));
      final dp = File('lib/pages/detail/detail_page.dart').readAsStringSync();
      expect(dp, contains('origin: ActionOrigin.configCenterCard'));
    });

    test('detail 落空时补一次 ac=action，多形态接管 + 错误页手动出路', () {
      final s = File('lib/pages/detail/detail_controller.dart').readAsStringSync();
      expect(s, contains('_tryActionOnDetailFailure()'));
      expect(s, contains('_tryActionOnDetailFailure({bool force = false})'));
      expect(s, contains('openConfigAction()'));
      expect(s, contains('fetchActionConfig(client, id'));
      expect(s, contains('case NextActionResult(:final config, :final toast)'));
      expect(s, contains('case SpecialResult(:final actionId, :final data'));
      expect(s, contains('_openActionPage(cfg)'));
      expect(s, contains('Get.offNamed('));
      expect(s, contains('Routes.action'));
      expect(s, contains('ActionPageArgs'));
      expect(s, contains("error.value = '获取详情失败';"));
      final d = File('lib/pages/detail/detail_page.dart').readAsStringSync();
      expect(d, contains("secondaryLabel: '打开配置'"));
      expect(d, contains('c.openConfigAction()'));
    });

    test('拉配置形态不带 value 空串，仅自愈轮可探测 value 键', () {
      final s = File('lib/services/t4/t4_client.dart').readAsStringSync();
      expect(s, contains("{'ac': 'action', 'action': action}"));
      expect(s, contains('bool includeEmptyValue = false'));
      expect(s, contains("if (value.isNotEmpty || includeEmptyValue) params['value'] = value;"));
      final a = File('lib/services/t4/action_result.dart').readAsStringSync();
      expect(a, contains('3.5 源直接回 action 配置对象'));
    });

    test('数据层内联配置判定收敛在 models 层', () {
      final s = File('lib/models/t4/t4.dart').readAsStringSync();
      expect(s, contains('hasInlineActionConfig'));
      expect(s, contains('JsonUtils.parseMap(id)'));
      expect(s, contains('type_name'));
    });
  });
}
