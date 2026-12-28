// action 普通字符串响应分类契约（2026-12-26 jar 配置中心排查）。
//
// 实锤：jar 的 action("bili") 返回纯字符串 "bili"，宿主旧实现用
// JsonUtils.parse 解不出 JSON 时返回 null 并直接 `return parsed`，把字符串
// 静默吞成 Null。本测试锁定「非空字符串永远不被判空/吞成 Null」与各形态分类。
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:ds_player/services/t4/action_result.dart';

void main() {
  group('非空字符串不得被判定为空 / 吞成 Null', () {
    test('普通字符串不是空响应，分发后是 ToastResult 而非 CloseResult', () {
      expect(isEmptyActionResponse('bili'), isFalse);
      final r = dispatchActionResult('bili');
      expect(r, isA<ToastResult>());
      expect((r as ToastResult).text, 'bili');
    });

    test('真正的空值才判空', () {
      for (final v in [null, '', '  ', 'null', 'undefined', '{}', '[]']) {
        expect(isEmptyActionResponse(v), isTrue, reason: '$v 应判空');
      }
    });
  });

  group('字符串形态分类（不硬编码动作名）', () {
    test('动作回显：文本 == 请求 action 名', () {
      final s = classifyActionText('bili', action: 'bili');
      expect(s.kind, ActionTextKind.actionEcho);
      expect(s.isEcho, isTrue);
      expect(s.isOpenableUrl, isFalse);
      expect(isActionEcho('bili', 'bili'), isTrue);
      expect(isActionEcho('other', 'bili'), isFalse);
    });

    test('页面 ID：纯标识符且不等于 action 名', () {
      expect(classifyActionText('biliPage', action: 'bili').kind,
          ActionTextKind.pageId);
    });

    test('路由路径：以 / 开头或短路径片段', () {
      expect(classifyActionText('/config/bili').kind, ActionTextKind.route);
      expect(classifyActionText('pages/login').kind, ActionTextKind.route);
    });

    test('URL：带 scheme', () {
      expect(classifyActionText('https://example.com/config.html').kind,
          ActionTextKind.url);
    });

    test('本地服务路径：127.0.0.1 / localhost 优先于 URL', () {
      final s = classifyActionText('http://127.0.0.1:2525/bili');
      expect(s.kind, ActionTextKind.localServicePath);
      expect(s.isOpenableUrl, isTrue);
      expect(classifyActionText('localhost:2525/index').kind,
          ActionTextKind.localServicePath);
    });

    test('后续接口名：查询参数 / 接口后缀', () {
      expect(classifyActionText('ac=action&action=bili').kind,
          ActionTextKind.apiName);
      expect(classifyActionText('/api/config.json').kind,
          ActionTextKind.apiName);
    });

    test('错误信息：命中通用错误词', () {
      expect(classifyActionText('配置初始化失败').kind, ActionTextKind.error);
      expect(classifyActionText('请先打开主界面').kind, ActionTextKind.error);
      expect(classifyActionText('Error: timeout').kind, ActionTextKind.error);
    });

    test('普通 toast 文案兜底', () {
      expect(classifyActionText('设置成功，请重启应用').kind,
          ActionTextKind.toast);
    });
  });
}
