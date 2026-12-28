/// T4 action 响应分发状态机（docs/t4/ACTION-DESIGN.md §2.4）。
/// 纯函数、可单测；UI 层按子类型执行（toast/链式/keep/专项/关闭）。
library;

import 'package:ds_player/utils/json_utils.dart';

import 'package:ds_player/models/t4/action_config.dart';

sealed class ActionResult {
  const ActionResult();
}

/// 纯文本（或 message/msg）→ toast 成功并关闭
class ToastResult extends ActionResult {
  final String text;
  const ToastResult(this.text);
}

/// 响应携带新 action 配置 → 渲染下一个 action 页（链式）
class NextActionResult extends ActionResult {
  final ActionConfig config;

  /// 伴随的 toast（可空）
  final String? toast;
  const NextActionResult(this.config, {this.toast});
}

/// `__keep__`：弹窗不关，可更新 msg / reset 清输入
class KeepResult extends ActionResult {
  final String? msg;
  final bool reset;
  final String? toast;
  const KeepResult({this.msg, this.reset = false, this.toast});
}

/// 其他 `__xxx__` 专项动作（__copy__/__detail__/__self_search__/__refresh_list__/…）
class SpecialResult extends ActionResult {
  final String actionId;
  final Map<String, dynamic> data;
  final String? toast;
  const SpecialResult(this.actionId, this.data, {this.toast});
}

/// 无有效内容 → 静默关闭
class CloseResult extends ActionResult {
  const CloseResult();
}

/// 源侧报错（.error 或 code 非 0/200）→ 错误提示，不关闭
class ErrorResult extends ActionResult {
  final String text;
  const ErrorResult(this.text);
}

dynamic _parseMaybeJson(dynamic v) {
  if (v is String) {
    // 解不出 JSON（toast 文案等纯文本）原样返回，不得吞成 null
    final parsed = JsonUtils.parse(v);
    return parsed ?? v;
  }
  return v;
}

/// 响应是否为「空」（动作执行成功但源端无返回）。
///
/// 注意与 [_parseMaybeJson] 的区别：普通纯文本（toast/提示/错误）解析 JSON
/// 失败不能被当作空响应，只有真正的空值、空白串、`null`/`undefined`、
/// JSON 空容器（`{}`/`[]`/`""`）及空 Map/Iterable 才算空。
bool isEmptyActionResponse(dynamic response) {
  if (response == null) return true;
  if (response is String) {
    final t = response.trim();
    if (t.isEmpty || t == 'null' || t == 'undefined') return true;
    final parsed = JsonUtils.parse(t);
    if (parsed == null) return false;
    return isEmptyActionResponse(parsed);
  }
  if (response is Map) return response.isEmpty;
  if (response is Iterable) return response.isEmpty;
  return false;
}

/// action 响应分发（响应可能为 null/字符串/Map，字段值可能为 JSON 串）。
/// 全分支容错：任何未知形态回落 CloseResult（与 DrPlayer object-success 一致）。
ActionResult dispatchActionResult(dynamic response) {
  final resolved = _parseMaybeJson(response);

  // 1. 空 → 静默关闭
  if (resolved == null) return const CloseResult();

  // 2. 纯字符串 → toast + 关闭
  if (resolved is String) {
    return resolved.isEmpty
        ? const CloseResult()
        : ToastResult(resolved);
  }
  if (resolved is! Map) return const CloseResult();
  final map = Map<String, dynamic>.from(resolved);

  // 3. .error → 错误（不关闭）
  final error = map['error']?.toString();
  if (error != null && error.isNotEmpty) return ErrorResult(error);

  final toast = map['toast']?.toString() ??
      (map['message']?.toString().isNotEmpty == true
          ? map['message'].toString()
          : map['msg']?.toString());

  // 3.5 源直接回 action 配置对象（无 .action 包装，可能带 toast/actionId）：
  //     原第 10 步「其他对象 → 成功关闭」会静默吞掉配置，配置中心源的菜单
  //     因此点了没反应（2026-12-25）。带 toast 也优先渲染配置。
  if (map['action'] == null) {
    final cfg = ActionConfig.fromJson(map);
    if (!cfg.isSpecial &&
        (cfg.type.isNotEmpty ||
            cfg.option.isNotEmpty ||
            cfg.input.isNotEmpty)) {
      return NextActionResult(cfg,
          toast: (toast?.isEmpty ?? true) ? null : toast);
    }
  }

  // 4. .action（对象或 JSON 串）→ 链式新 action；但 __ 包裹的专项动作
  //    （如 __self_search__/__refresh_list__）转专项分发（源内搜索实锤：
  //    {action:{actionId:'__self_search__',...}} 曾被误渲染成 raw JSON 页）
  if (map['action'] != null) {
    final cfg = ActionConfig.fromJson(_parseMaybeJson(map['action']));
    if (cfg.isSpecial) {
      final inner = _parseMaybeJson(map['action']) as Map;
      return SpecialResult(
        cfg.actionId,
        Map<String, dynamic>.from(inner),
        toast: (toast?.isEmpty ?? true) ? null : toast,
      );
    }
    if (cfg.actionId.isNotEmpty || cfg.type.isNotEmpty) {
      return NextActionResult(cfg, toast: (toast?.isEmpty ?? true) ? null : toast);
    }
  }

  // 5. .actionId → keep / 专项
  final actionId = map['actionId']?.toString();
  if (actionId != null && actionId.isNotEmpty) {
    if (actionId == '__keep__') {
      return KeepResult(
        msg: map['msg']?.toString(),
        reset: map['reset'] == true || map['reset'] == 1,
        toast: (toast?.isEmpty ?? true) ? null : toast,
      );
    }
    return SpecialResult(
      actionId,
      Map<String, dynamic>.from(map),
      toast: (toast?.isEmpty ?? true) ? null : toast,
    );
  }

  // 6. code 语义
  if (map['code'] != null) {
    final code = map['code'] is int
        ? map['code'] as int
        : int.tryParse(map['code'].toString()) ?? -1;
    if (code == 0 || code == 200) {
      final data = _parseMaybeJson(map['data']);
      if (data is Map) {
        final dm = Map<String, dynamic>.from(data);
        if (dm['action'] != null) {
          final cfg = ActionConfig.fromJson(_parseMaybeJson(dm['action']));
          if (cfg.actionId.isNotEmpty || cfg.type.isNotEmpty) {
            return NextActionResult(cfg,
                toast: (toast?.isEmpty ?? true) ? null : toast);
          }
        }
        if (dm['actionId'] != null) {
          return dispatchActionResult(dm);
        }
      }
      return ToastResult(toast ?? '操作成功');
    }
    return ErrorResult(
        toast ?? '操作失败，错误码: $code');
  }

  // 7. 仅 toast 的对象 → toast + 关闭
  if (toast != null && toast.isNotEmpty) return ToastResult(toast);

  // 8. 其他对象 → 成功关闭
  return const CloseResult();
}

/// action 返回**普通字符串**时的语义分类（2026-12-26 jar 配置中心实锤：
/// `action("bili")` 返回 `"bili"`，宿主旧解析把 `JsonUtils.parse` 的 null
/// 当成返回值，字符串被静默吞成 Null）。
///
/// 只按文本形态判定，**不硬编码任何动作名**（bili/kugou/login/switch…），
/// 供 jar 客户端诊断日志与 UI 层收口共用一份口径。
enum ActionTextKind {
  /// 动作回显：文本与请求的 action 名完全相同（源端占位/降级/未下发配置）
  actionEcho,

  /// 页面 ID：纯标识符，可能是本地服务的页面键
  pageId,

  /// 路由路径：以 / 开头或短路径片段
  route,

  /// URL：带 scheme 的网络地址
  url,

  /// 本地服务路径：指向 127.0.0.1 / localhost 的地址或端口路径
  localServicePath,

  /// 后续接口名：带查询参数 / 接口后缀，需要继续请求
  apiName,

  /// 错误信息：失败/异常类文案
  error,

  /// 普通提示文案（toast）
  toast,
}

/// 字符串分类结果＋判据（日志直接打印，便于人工复核）。
class ActionTextShape {
  const ActionTextShape(this.kind, this.reason);

  final ActionTextKind kind;
  final String reason;

  bool get isEcho => kind == ActionTextKind.actionEcho;

  /// 可直接作为 WebView 地址打开的分类
  bool get isOpenableUrl =>
      kind == ActionTextKind.url ||
      kind == ActionTextKind.localServicePath ||
      kind == ActionTextKind.route;
}

/// 分类判据里的通用错误词（不区分大小写，不含任何具体动作名）。
const _errorWords = <String>[
  '失败', '错误', '异常', '请先', '未找到', '不支持', '超时', '无效', '无法',
  'error', 'exception', 'failed', 'failure', 'timeout', 'not found',
];

final _identifierReg = RegExp(r'^[A-Za-z0-9_.-]+$');
final _schemeReg = RegExp(r'^[A-Za-z][A-Za-z0-9+.-]*://');
final _localHostReg = RegExp(r'127\.0\.0\.1|localhost|0\.0\.0\.0', caseSensitive: false);
final _queryReg = RegExp(r'[?&](ac|action|do|api|type|id|page)=', caseSensitive: false);
final _apiSuffixReg = RegExp(r'\.(json|php|js|html|htm|do|action)$', caseSensitive: false);

ActionTextShape classifyActionText(String raw, {String action = ''}) {
  final t = raw.trim();
  if (action.isNotEmpty && t == action.trim()) {
    return const ActionTextShape(
        ActionTextKind.actionEcho, '文本==请求 action 名（源端回显/占位/降级）');
  }
  if (_localHostReg.hasMatch(t)) {
    return const ActionTextShape(
        ActionTextKind.localServicePath, '含本地回环地址/端口（可能是配置中心页面）');
  }
  if (_errorWords.any((w) => t.toLowerCase().contains(w.toLowerCase()))) {
    return const ActionTextShape(ActionTextKind.error, '命中通用错误词');
  }
  if (_schemeReg.hasMatch(t) || t.startsWith('www.')) {
    return const ActionTextShape(ActionTextKind.url, '带 scheme 的 URL');
  }
  if (_queryReg.hasMatch(t) || _apiSuffixReg.hasMatch(t)) {
    return const ActionTextShape(
        ActionTextKind.apiName, '带接口参数/接口后缀（需继续请求）');
  }
  if (t.startsWith('/') ||
      (t.contains('/') && !t.contains(' ') && t.length <= 120)) {
    return const ActionTextShape(ActionTextKind.route, '路径形态（路由/本地服务路径）');
  }
  if (_identifierReg.hasMatch(t) && t.length <= 64) {
    return const ActionTextShape(
        ActionTextKind.pageId, '纯标识符（可能是页面 ID 或后续动作名）');
  }
  return const ActionTextShape(
      ActionTextKind.toast, '自然语言/其它文案（toast 语义）');
}

/// 便捷判定：响应是否为「动作回显」字符串。
bool isActionEcho(dynamic response, String action) =>
    response is String &&
    action.isNotEmpty &&
    classifyActionText(response, action: action).isEcho;
