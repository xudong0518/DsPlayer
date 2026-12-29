/// Action 入口判别与专项动作执行（docs/t4/ACTION-DESIGN.md §四/§2.5）。
library;


import 'package:ds_player/models/t4/action_config.dart';
import 'package:ds_player/models/t4/t4.dart';
import 'package:ds_player/pages/detail/detail_controller.dart' show DetailArgs;
import 'package:ds_player/pages/shell/shell_page.dart' show ShellController;
import 'package:ds_player/pages/web/webview_page.dart' show WebviewPageArgs;
import 'package:ds_player/router/app_pages.dart';
import 'package:ds_player/services/log/log_bus.dart';
import 'package:ds_player/services/log/log_level.dart';
import 'package:ds_player/services/site/site_service.dart';
import 'package:ds_player/services/t4/action_result.dart';
import 'package:ds_player/services/t4/t4_client.dart';
import 'package:ds_player/utils/json_utils.dart';
import 'package:ds_player/utils/text_sanitize.dart';
import 'package:hive_ce/hive.dart' show Hive;
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter/material.dart' show BuildContext;
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart';

/// action 流程结束信号：refresh = 来源列表刷新；selfSearch = 源内搜索态
class ActionExitSignal {
  final bool refresh;
  final SelfSearchRequest? selfSearch;
  const ActionExitSignal({this.refresh = false, this.selfSearch});
}

class SelfSearchRequest {
  final String keyword;

  /// 分类 id（源端 tid 字段）：有值时结果走 ac=list&t=`<tid>`（分类导航），
  /// 无值才走 ac=wd 关键词搜索
  final String? tid;
  final String? siteKey;
  const SelfSearchRequest({required this.keyword, this.tid, this.siteKey});
}

/// 单引号 JSON 容错解码（含 action 声明解析）收敛在 ActionConfig 层：
/// 解析统一走 [JsonUtils.parseMap]；内联声明判定用 [ActionConfig.tryParse]。

/// 动作语义分类（按卡片元数据 / action 元数据 / 调用上下文判定，
/// **禁止按 action 名字白名单**；后续新增配置卡片无需改判定表）。
enum ActionKind {
  /// 配置页 / 登录页 / 开关：只负责唤起 UI，源端返回空属正常结果
  configUi,

  /// 播放解析：需要播放器或详情上下文，空响应保留原有校验
  playbackResolve,

  /// 普通数据查询：保持原有响应语义
  dataQuery,

  /// 壳子内置专项动作（__xxx__）
  special,
}

/// 配置/登录/开关类功能卡名称特征（点击层与动作层共用一份口径，避免双源）。
const configCardKeywords = <String>[
  '配置', '登录', '设置', 'cookie', '管理', '重置', '社区',
  '账号', '扫码', '推送', '代理', '订阅', '开关', '弹幕', '网盘',
];

/// 媒体 id 常见形态（纯数字 / URL / 播放串）→ 播放解析类，不参与配置判定。
bool _looksLikeMediaId(String id) {
  if (id.contains('http') || id.contains('/') || id.contains(r'$')) return true;
  return int.tryParse(id) != null;
}

/// 按卡片类型 / action 元数据 / 内联配置判定动作语义，不看具体 action 名。
ActionKind classifyActionKind(
  T4Vod vod, {
  ActionConfig? inlineConfig,
  ActionOrigin origin = ActionOrigin.other,
}) {
  final id = vod.vodId.trim();
  if (id.startsWith('__') && id.endsWith('__')) return ActionKind.special;
  final cfg = inlineConfig ??
      (id.startsWith('{') ? ActionConfig.tryParse(id) : null);
  if (cfg?.isSpecial ?? false) return ActionKind.special;
  // action 标记 / 内联 action 配置 = 源内动作条目，语义上只负责唤起 UI
  if (vod.isAction || cfg != null) return ActionKind.configUi;
  if (vod.msearchKeyword != null) return ActionKind.dataQuery;
  if (vod.playFrom.isNotEmpty ||
      vod.playUrl.isNotEmpty ||
      _looksLikeMediaId(id)) {
    return ActionKind.playbackResolve;
  }
  if (vod.vodTag.trim().isEmpty && id.isNotEmpty) {
    final name = vod.vodName.toLowerCase();
    if (configCardKeywords.any(name.contains)) return ActionKind.configUi;
  }
  return ActionKind.dataQuery;
}

/// 卡片动作上下文：日志、分类、空响应放行判定统一载体。
class ActionCardContext {
  final String cardId;
  final String title;
  final String action;
  final ActionKind kind;
  final ActionOrigin origin;

  const ActionCardContext({
    required this.cardId,
    required this.title,
    required this.action,
    required this.kind,
    required this.origin,
  });

  bool get isConfigUi => kind == ActionKind.configUi;

  /// 空响应可放行（不判失败、不弹主界面提示）的唯一口径：
  /// 配置类动作 + 配置中心卡片来源。播放解析 / 数据查询 / 其他来源不放行。
  bool get relaxedEmpty =>
      isConfigUi && origin == ActionOrigin.configCenterCard;

  @override
  String toString() =>
      'id=$cardId title=$title action=$action '
      'kind=${kind.name} origin=${origin.name}';
}

/// 从卡片元数据构造上下文（标题只用于展示与日志，不再当动作名回源）。
ActionCardContext cardContextOf(
  T4Vod vod, {
  String? action,
  ActionOrigin origin = ActionOrigin.other,
}) {
  final id = vod.vodId.trim();
  return ActionCardContext(
    cardId: id,
    title: vod.vodName,
    action: action ?? id,
    kind: classifyActionKind(vod, origin: origin),
    origin: origin,
  );
}

/// 每次 action 请求的来源：重复调用必须有明确用途，不靠名字猜。
enum ActionCallSource {
  primary, // 卡片主 action（vod_id）
  altName, // 显式声明的备选动作名
  runtimeRetry, // 运行时初始化完成后的重试
  emptyValueProbe, // value= 键存在形态探测
  mainInterfaceHeal, // 非卡片来源的主界面自愈
  submit, // ActionPage 内的提交动作
}

/// 动作发起来源：用于区分「配置中心卡片」与「其他入口（全局动作面板等）」。
/// 按入口来源判定，**禁止按 action 名字白名单**（后续会新增其他配置卡片）。
enum ActionOrigin {
  /// 配置中心列表卡片（含无标记功能卡、详情误入的 action 卡片）发起；
  /// 动作正常执行后返回空属正常结果，不弹「请先打开主界面」类提示。
  configCenterCard,

  /// 其他来源（全局动作面板等）。
  other,
}

/// 动作链路统一事件日志（卡片 id / 标题 / action / 动作类型 / 阶段结果）。
/// T4 日志页可导出，便于按调用来源定位重复请求与初始化等待。
void logActionEvent(String phase, String message, {String? detail}) {
  LogBus.instance.log(
      LogLevel.info, 'action', '$phase · $message', detail: detail);
}

/// 原始返回值、返回类型、是否为空、调用来源一次留全。
void logActionResponse(
  String name,
  dynamic response, {
  ActionCallSource source = ActionCallSource.primary,
  ActionCardContext? ctx,
  Object? error,
}) {
  final body = response?.toString() ?? '';
  final shape = body.isEmpty ? '为空' : '${body.length}字符';
  LogBus.instance.log(
    error == null ? LogLevel.info : LogLevel.warn,
    't4',
    'action:$name · 响应$shape · 类型=${response.runtimeType} · '
        '是否为空=${isEmptyActionResponse(response)} · 来源=${source.name}'
        '${ctx == null ? '' : ' · $ctx'}'
        '${error == null ? '' : ' · 异常=$error'}',
    detail: body.isEmpty
        ? null
        : '原始返回值：${safeEllipsis(body, 800)}',
  );
}

/// 运行时初始化结果：能等待就等待，失败给明确原因（不再是一句
/// 「请先打开主界面」）。
class ActionRuntimeResult {
  const ActionRuntimeResult(this.ok, this.reason, this.waited);

  final bool ok;
  final String reason;
  final List<String> waited;
}

class ActionRuntimeException implements Exception {
  const ActionRuntimeException(this.reason);
  final String reason;

  @override
  String toString() => reason;
}

const Duration _runtimeWaitTimeout = Duration(milliseconds: 1200);
const Duration _runtimePollInterval = Duration(milliseconds: 60);

/// 一次性轮询三项运行时依赖；已就绪零开销，探测异常（如 Hive 未 init）
/// 立即记为不可用不空等，未全就绪时最多等 [_runtimeWaitTimeout]。
Future<Map<String, bool>> _probeRuntime() async {
  final probes = <String, bool Function()>{
    '页面栈': () => Get.key.currentState != null,
    '源管理器': () => Get.isRegistered<SiteController>(),
    'Cookie存储': () => Hive.isBoxOpen('setting'),
  };
  final status = <String, bool>{for (final k in probes.keys) k: false};
  final unavailable = <String>{};
  final sw = Stopwatch()..start();
  while (true) {
    for (final k in probes.keys) {
      if (status[k] == true || unavailable.contains(k)) continue;
      try {
        if (probes[k]!()) status[k] = true;
      } catch (_) {
        unavailable.add(k);
      }
    }
    if (status.values.every((v) => v) ||
        unavailable.length == probes.length ||
        sw.elapsed >= _runtimeWaitTimeout) {
      break;
    }
    await Future<void>.delayed(_runtimePollInterval);
  }
  return status;
}

/// 配置弹窗运行时依赖：页面栈 / 源管理器 / Cookie 存储 / 源端动作状态。
/// 能等待就等待（已就绪零开销），只有源端初始化真正失败才判失败。
/// 不抢切首页 tab——不打开主界面也要能从配置中心唤起配置入口。
/// 页面栈/源管理器/Cookie 存储属壳子自身状态，App 内点击时必然已就绪，
/// 无 UI 环境（单测/后台）只记录不阻塞，避免误判为初始化失败。
Future<ActionRuntimeResult> ensureActionRuntime(
  T4Client client, {
  required ActionCardContext ctx,
}) async {
  final waited = <String>[];
  final failures = <String>[];
  final ready = await _probeRuntime();
  for (final e in ready.entries) {
    waited.add(e.value ? '${e.key}就绪' : '${e.key}未就绪（不阻塞）');
  }

  // 源端动作状态：home() 预热，部分引擎源在 home 钩子初始化 action
  // 状态（未初始化时源端拒下发配置并弹「请先打开主界面」）。
  try {
    await client.home().timeout(const Duration(seconds: 6));
    waited.add('源端主接口预热完成');
  } catch (e) {
    failures.add('源端初始化失败（$e）');
  }

  final ok = failures.isEmpty;
  final reason = ok
      ? waited.join(' / ')
      : '${failures.join(' / ')} · 已等待${_runtimeWaitTimeout.inMilliseconds}ms';
  logActionEvent('初始化等待', '${ok ? '就绪' : '失败'} · $reason · $ctx');
  return ActionRuntimeResult(ok, reason, waited);
}

/// 配置中心卡片来源的统一响应归一：
/// - 空响应 → null（分发器走 CloseResult 静默收口，不视为异常）；
/// - 「请先打开主界面」类源端提示 → null（不透传 toast/错误）；
/// - 其余响应原样返回（可渲染配置照常进弹窗、真实错误照常提示）。
///
/// 配置类卡片来源在 [fetchActionConfig] 里已先做运行时初始化等待并重试，
/// 初始化失败抛 [ActionRuntimeException] 给明确错误；此处只负责不把
/// 「空响应 / 主界面提示」透传为失败，真实 toast/错误照常展示。
/// 壳子不伪造保存成功，真实结果以 T4 日志 `action:<名>` 响应体与源端日志为准。
dynamic normalizeActionResponseForOrigin(
  dynamic response, {
  required ActionOrigin origin,
}) {
  if (origin != ActionOrigin.configCenterCard) return response;
  if (isEmptyActionResponse(response)) return null;
  // 配置型响应优先保留（即使伴随文案命中提示词，也不能丢掉弹窗配置）
  if (looksLikeActionConfigResponse(response)) return response;
  if (isMainUiHint(response)) return null;
  return response;
}

/// 按来源展示 action toast：配置中心卡片来源抑制「请先打开主界面」类提示
///（含配置响应/专项动作附带的此类 toast），其他文案与来源照常弹出。
void showActionToastForOrigin(
  String? text, {
  required ActionOrigin origin,
}) {
  if (text == null || text.isEmpty) return;
  if (origin == ActionOrigin.configCenterCard && isMainUiHint(text)) return;
  SmartDialog.showToast(text);
}

/// ActionPage 路由参数
class ActionPageArgs {
  final T4Site site;
  final ActionConfig config;

  /// vod 条目名（config.title 为空时的标题回退）
  final String? fallbackName;

  /// 动作发起来源（链式下一页继承；默认非配置卡片）
  final ActionOrigin origin;

  const ActionPageArgs({
    required this.site,
    required this.config,
    this.fallbackName,
    this.origin = ActionOrigin.other,
  });
}

/// 网格点击统一收口：action 条目 → 渲染/执行；普通条目返回 null 走原逻辑。
/// 返回值：action 流程结束信号（刷新来源列表 / 源内搜索态）
Future<ActionExitSignal> handleVodTap(
  BuildContext context,
  T4Site site,
  T4Vod vod, {
  ActionOrigin origin = ActionOrigin.configCenterCard,
}) async {
  if (!vod.isAction) return const ActionExitSignal();
  return openActionEntry(context, site, vod, origin: origin);
}

/// 源要求「先打开主界面」类提示（2026-12-25 配置中心源实锤）：该文案不在
/// 壳子里，是 `ac=action` 的响应文本/toast。源端（常见于 drpyS 设置中心类
/// 源）在动作状态未初始化时拒绝下发配置，只回这一句纯文本。
bool isMainUiHint(dynamic response) {
  String text;
  if (response is String) {
    text = response;
  } else if (response is Map) {
    text = [
      response['toast'],
      response['message'],
      response['msg'],
      response['error'],
    ].map((e) => e?.toString() ?? '').join(' ');
  } else {
    return false;
  }
  return text.contains('打开主界面') ||
      (text.contains('主界面') && (text.contains('先') || text.contains('请')));
}

bool _hasConfigField(Map<String, dynamic> map) {
  const keys = ['type', 'option', 'input', 'action', 'actionId', 'htmlMsg'];
  return keys.any((k) => map[k] != null && map[k].toString().isNotEmpty);
}

/// 响应是否是可渲染/可分发的动作配置（而非纯 toast/错误/空）。
/// 纯字符串也可能是源 stringify 后的配置对象，需尝试解一层 JSON。
bool looksLikeActionConfigResponse(dynamic response) {
  final r = dispatchActionResult(response);
  if (r is NextActionResult || r is KeepResult || r is SpecialResult) return true;
  if (response is String) {
    final map = JsonUtils.parseMap(response);
    return map != null && _hasConfigField(map);
  }
  if (response is Map) return _hasConfigField(Map<String, dynamic>.from(response));
  return false;
}

/// 主界面自愈轮的响应留档（统一走 [logActionResponse]，来源标清楚）。
void _logActionResponse(
  String name,
  dynamic response, {
  ActionCallSource source = ActionCallSource.mainInterfaceHeal,
}) =>
    logActionResponse(name, response, source: source);

/// 「打开主界面」自愈：源端要求先建立主界面状态才肯下发动作配置。
/// 三路同时覆盖（互不冲突，全在异常路径，正常源零额外请求）：
/// 1. 源主接口 `home()`：部分引擎源在 home 钩子初始化 action 状态；
/// 2. 壳子首页 tab：drpyS 推送/配置类源常以「主界面在前台」为前置；
/// 3. 源端主界面动作（`主界面`/`home`）：配置中心源用它注册后续动作名。
/// 返回主界面动作顺带给到的配置型响应（重试仍失败时的兜底渲染）。
/// [switchTab] = false 时不抢切壳子首页 tab（配置中心卡片来源静默自愈用）。
Future<dynamic> _openMainInterface(
  T4Client client, {
  bool switchTab = true,
}) async {
  try {
    await client.home();
  } catch (_) {}
  if (switchTab) {
    try {
      if (Get.isRegistered<ShellController>()) {
        ShellController.to.switchToId('nav.home');
      }
    } catch (_) {}
  }
  for (final name in const ['主界面', 'home']) {
    try {
      final r = await client.action(action: name);
      _logActionResponse(name, r);
      if (looksLikeActionConfigResponse(r)) return r;
    } catch (_) {}
  }
  return null;
}

/// 提交链路复用的自愈入口（ActionPage 提交动作时也可能被源要求打开主界面）
Future<dynamic> healMainInterface(
  T4Client client, {
  bool switchTab = true,
}) =>
    _openMainInterface(client, switchTab: switchTab);

/// 拉取动作配置：主 action → （配置类动作）运行时初始化等待 → 重试/
/// 空 value 形态探测；非配置类动作保留「打开主界面」自愈原语义。
///
/// - [altNames] 只接受**显式声明**的备选动作名，卡片标题不再自动作为
///   第二个 action 回源（消除「英文动作名 + 中文功能卡名」这类重复调用）；
/// - 每次请求带 [ActionCallSource] 来源并按「动作名 + value 形态」去重，
///   去重的调用单独留日志，避免重复弹窗、重复登录、状态被覆盖；
/// - [context.relaxedEmpty] = 配置页/登录页/开关类卡片来源：空响应与
///   主界面提示都**不判失败**，且不弹「请先打开主界面」；先等运行时
///   初始化，失败则抛 [ActionRuntimeException] 给明确错误；
/// - 播放解析 / 数据查询 / 其他来源的空响应仍按原语义校验，不无条件放行。
Future<dynamic> fetchActionConfig(
  T4Client client,
  String actionName, {
  Iterable<String> altNames = const [],
  ActionOrigin origin = ActionOrigin.other,
  ActionCardContext? context,
}) async {
  final fromCard = origin == ActionOrigin.configCenterCard;
  final ctx = context ??
      ActionCardContext(
        cardId: actionName,
        title: '',
        action: actionName,
        kind: ActionKind.configUi,
        origin: origin,
      );
  final relaxed = ctx.relaxedEmpty;

  final names = <String>[actionName];
  for (final n in altNames) {
    final t = n.trim();
    if (t.isNotEmpty && t != actionName && !names.contains(t)) names.add(t);
  }
  // 去重表：同一动作名 + 同一 value 形态在一次拉取内只请求一次。
  final attempted = <String>{};
  dynamic last;
  var sawEmpty = false;
  var sawMainUiHint = false;

  logActionEvent('卡片', '$ctx · 候选动作=${names.join(',')}');

  Future<dynamic> call(
    String name,
    bool emptyValue,
    ActionCallSource source, {
    String? dedupeKey,
  }) async {
    final key = dedupeKey ?? '$name|empty=$emptyValue';
    if (!attempted.add(key)) {
      logActionEvent('去重',
          '跳过重复调用 · action=$name · 来源=${source.name} · 已有=$key · $ctx');
      return last;
    }
    try {
      last = await client.action(
        action: name,
        includeEmptyValue: emptyValue,
      );
    } catch (e) {
      logActionResponse(name, null, source: source, ctx: ctx, error: e);
      return null;
    }
    logActionResponse(name, last, source: source, ctx: ctx);
    if (looksLikeActionConfigResponse(last)) {
      logActionEvent('弹窗',
          '进入配置弹窗逻辑 · action=$name · 来源=${source.name} · $ctx');
    }
    return last;
  }

  // 第一轮：主 action + 显式备选动作名（标题不当动作名回源）
  for (final name in names) {
    final source = name == actionName
        ? ActionCallSource.primary
        : ActionCallSource.altName;
    final r = await call(name, false, source);
    if (looksLikeActionConfigResponse(r)) return r;
    if (r is String && r.trim().isNotEmpty) {
      // 非空普通字符串：分类留痕并明确「不做无意义重试」——既不是空响应
      // 也不是主界面提示，runtimeRetry / emptyValueProbe 对同一 action
      // 重复请求没有用途（2026-12-26 jar 回显实锤）。
      final shape = classifyActionText(r, action: name);
      logActionEvent('字符串响应',
          '分类=${shape.kind.name} · 判据=${shape.reason} · action=$name · '
              '文本=${safeEllipsis(r, 200)} · '
              '跳过 runtimeRetry/emptyValueProbe · $ctx');
    }
    if (isEmptyActionResponse(r)) {
      sawEmpty = true;
      continue;
    }
    if (isMainUiHint(r)) {
      sawMainUiHint = true;
      continue;
    }
  }

  if (relaxed) {
    // 空响应 = 动作已执行 / UI 由源端唤起，不是失败。但源端动作状态可能
    // 尚未初始化（此时源会弹「请先打开主界面」并拒下发配置），所以先等
    // 初始化，再重试一次；仍为空则静默收口，绝不把该提示判成失败。
    if (sawEmpty || sawMainUiHint) {
      final runtime = await ensureActionRuntime(client, ctx: ctx);
      if (!runtime.ok) throw ActionRuntimeException(runtime.reason);
      // 只重试主 action（备选名第一轮已试过），来源明确 = 初始化后重试，
      // 与首轮同形态但用途不同，不算重复调用
      final retry = await call(actionName, false, ActionCallSource.runtimeRetry,
          dedupeKey: '$actionName|afterInit');
      if (looksLikeActionConfigResponse(retry)) return retry;
      if (isEmptyActionResponse(retry)) sawEmpty = true;
      if (isMainUiHint(retry)) sawMainUiHint = true;
      last = retry;
      // 多形态兜底：少数源靠「value 键存在」区分拉配置与执行动作
      final probe = await call(actionName, true, ActionCallSource.emptyValueProbe);
      if (looksLikeActionConfigResponse(probe)) return probe;
      if (isEmptyActionResponse(probe)) sawEmpty = true;
      if (isMainUiHint(probe)) sawMainUiHint = true;
      last = probe;
    }
    logActionEvent('弹窗', '未进入配置弹窗逻辑（动作已执行，源端无响应） · $ctx');
    // 空响应 / 主界面提示都不透传；真实 toast / 错误照常返回
    if (isEmptyActionResponse(last) || isMainUiHint(last)) return null;
    return last;
  }

  // 非配置类动作 / 其他入口：保留主界面自愈与原有校验语义
  if (sawMainUiHint) {
    final healConfig = await _openMainInterface(client, switchTab: !fromCard);
    if (looksLikeActionConfigResponse(healConfig)) return healConfig;
    for (final name in names) {
      for (final emptyValue in const [false, true]) {
        final r = await call(
          name,
          emptyValue,
          emptyValue
              ? ActionCallSource.emptyValueProbe
              : ActionCallSource.mainInterfaceHeal,
          dedupeKey: '$name|empty=$emptyValue|heal',
        );
        if (looksLikeActionConfigResponse(r)) return r;
        if (isEmptyActionResponse(r)) sawEmpty = true;
        last = r;
      }
    }
  }
  // 只有配置类卡片来源抑制该提示；播放解析 / 数据查询 / 其他来源保留
  // 主界面与播放器上下文校验（不把所有空响应无条件放行）
  if (ctx.relaxedEmpty && isMainUiHint(last)) return null;
  return last;
}

/// 打开 action 流程：vod_id 内联 JSON（含单引号 JS 字面量容错）直接渲染；
/// 纯动作名先拉配置。[origin] 默认其他来源，配置中心卡片入口显式传入。
Future<ActionExitSignal> openActionEntry(
  BuildContext context,
  T4Site site,
  T4Vod vod, {
  ActionOrigin origin = ActionOrigin.other,
}) async {
  final rawId = vod.vodId;
  final ctx = cardContextOf(vod, origin: origin);
  logActionEvent('卡片点击', ctx.toString());
  // 内联 JSON：直接解析渲染。单引号 JS 字面量（源声明 more.actions 的
  // action 常见形态）由 tryParse 容错——解析失败才落回纯动作名回源，
  // 绝不能把整串 JSON 当动作名发给源（源不识别，返回体被当 config
  // 渲染成原始 JSON 文本页）
  if (rawId.trimLeft().startsWith('{')) {
    final config = ActionConfig.tryParse(rawId);
    if (config == null || config.raw.isEmpty) {
      SmartDialog.showToast('动作配置解析失败');
      return const ActionExitSignal();
    }
    // 即使 actionId/type 为空也渲染：ActionPage 对未知 type 有 raw
    // 容错页，配置中心源常只给 option/title 等字段（2026-12-25 实锤）
    // 透传内层 __refresh_list__ / __self_search__ 信号
    logActionEvent('弹窗', '进入配置弹窗逻辑（内联配置） · $ctx');
    return await _pushActionPage(site, config,
        fallbackName: vod.vodName, origin: origin);
  }
  // 纯动作名：请求配置（含运行时初始化等待与空 value 形态探测）
  try {
    final raw = await fetchActionConfig(
      T4Client(site),
      rawId,
      // 卡片标题只用于展示/日志，不再当第二个动作名重复回源
      origin: origin,
      context: ctx,
    );
    // 只有「配置类动作 + 配置中心卡片来源」放宽空响应；播放解析 /
    // 数据查询 / 其他来源保持原有主界面与播放器上下文校验
    final res = ctx.relaxedEmpty
        ? normalizeActionResponseForOrigin(raw, origin: origin)
        : raw;
    logActionEvent('归一',
        '响应类型=${res.runtimeType} · 是否为空=${isEmptyActionResponse(res)} · $ctx');
    // 普通字符串响应的专门处理（2026-12-26 jar 配置中心实锤）：
    // - 动作回显 / 页面 ID / 路由 / 后续接口名：源端未下发配置，宿主也没有
    //   「字符串 → WebView 路由」映射，静默收口并留痕，不弹无意义 toast、不重试；
    // - URL / 本地服务路径（如 127.0.0.1:2525 配置页）：按返回文本直接打开
    //   WebView，不硬编码 bili/kugou/login/switch 等动作名；
    // - 错误信息 / toast 文案：保留原 dispatchActionResult 语义。
    if (res is String && res.trim().isNotEmpty) {
      final shape = classifyActionText(res, action: rawId);
      switch (shape.kind) {
        case ActionTextKind.actionEcho:
        case ActionTextKind.pageId:
        case ActionTextKind.route:
        case ActionTextKind.apiName:
          logActionEvent('弹窗',
              '未进入配置弹窗逻辑（${shape.kind.name}：源端未下发配置，'
                  '宿主无字符串→路由映射，需 2525 接口探测实证） · '
                  '文本=$res · $ctx');
          return const ActionExitSignal();
        case ActionTextKind.url:
        case ActionTextKind.localServicePath:
          if (origin == ActionOrigin.configCenterCard) {
            final url = _absolutizeLocalUrl(res);
            logActionEvent('弹窗',
                '进入本地 WebView（字符串响应 URL） · url=$url · '
                    '分类=${shape.kind.name} · $ctx');
            await Get.toNamed(Routes.actionWebview,
                arguments: WebviewPageArgs(url: url, title: vod.vodName));
            return const ActionExitSignal();
          }
        default:
          break;
      }
    }
    final result = dispatchActionResult(res);
    switch (result) {
      case NextActionResult(:final config, :final toast):
        showActionToastForOrigin(toast, origin: origin);
        return await _pushActionPage(site, config,
            fallbackName: vod.vodName, origin: origin);
      case ToastResult(:final text):
        if (origin == ActionOrigin.configCenterCard) {
          showActionToastForOrigin(text, origin: origin);
        } else {
          SmartDialog.showToast(_decorateHint(text, rawId));
        }
      case SpecialResult(:final actionId, :final data, :final toast):
        showActionToastForOrigin(toast, origin: origin);
        // 源直接回「action 配置对象」（actionId 非 __ 包裹、带 type/option
        // 等渲染字段）：按链式 action 渲染，不落「未知动作」toast。
        // ACTION-INTEGRATION-GUIDE §2.3 的 SPECIAL 分支只约定 __ 包裹的
        // 系统动作，非系统动作名带配置字段时语义显然是新 UI。
        final cfg = ActionConfig.fromJson(data);
        if (!cfg.isSpecial &&
            (cfg.type.isNotEmpty ||
                cfg.option.isNotEmpty ||
                cfg.input.isNotEmpty ||
                cfg.title.isNotEmpty)) {
          return await _pushActionPage(site, cfg,
              fallbackName: vod.vodName, origin: origin);
        }
        return await executeSpecialAction(site, actionId, data);
      case ErrorResult(:final text):
        if (origin == ActionOrigin.configCenterCard) {
          showActionToastForOrigin(text, origin: origin);
        } else {
          SmartDialog.showToast(_decorateHint(text, rawId));
        }
      case KeepResult(:final toast):
        showActionToastForOrigin(toast, origin: origin);
      case CloseResult():
        break;
    }
  } on ActionRuntimeException catch (e) {
    // 初始化失败给明确错误，绝不只弹一句「请先打开主界面」
    logActionEvent('初始化等待', '失败 · $e · $ctx');
    SmartDialog.showToast('配置初始化失败：$e');
  } catch (e) {
    SmartDialog.showToast('动作执行失败：$e');
  }
  return const ActionExitSignal();
}

String _decorateHint(String text, String name) => isMainUiHint(text)
    ? '$text（已自动重试，动作：$name）'
    : text;

/// 本地服务地址补齐 scheme（源端可能只回 `127.0.0.1:2525/xxx`）。
String _absolutizeLocalUrl(String raw) {
  final t = raw.trim();
  if (t.startsWith('http://') || t.startsWith('https://')) return t;
  if (t.startsWith('//')) return 'http:$t';
  return 'http://$t';
}

/// 打开 Action 页；返回页内冒泡的结束信号（刷新/源内搜索）
Future<ActionExitSignal> _pushActionPage(
  T4Site site,
  ActionConfig config, {
  String? fallbackName,
  ActionOrigin origin = ActionOrigin.other,
}) async {
  final r = await Get.toNamed(
    Routes.action,
    arguments: ActionPageArgs(
        site: site,
        config: config,
        fallbackName: fallbackName,
        origin: origin),
    preventDuplicates: false,
  );
  if (r is ActionExitSignal) return r;
  if (r == true) return const ActionExitSignal(refresh: true);
  return const ActionExitSignal();
}

/// 专项动作执行（§2.5）。返回结束信号（刷新来源列表 / 源内搜索态）。
/// [closeHostPage] = 由 ActionPage 调用时置 true：__detail__ 先关 action
/// 页再推详情（防 pop/push 竞争吞详情）；列表卡片直触时无宿主页可关，
/// 保持 false。
Future<ActionExitSignal> executeSpecialAction(
  T4Site site,
  String actionId,
  Map<String, dynamic> data, {
  bool closeHostPage = false,
}) async {
  switch (actionId) {
    case '__copy__':
      final content = data['content']?.toString() ?? '';
      if (content.isEmpty) {
        SmartDialog.showToast('没有可复制的内容');
        return const ActionExitSignal();
      }
      await Clipboard.setData(ClipboardData(text: content));
      SmartDialog.showToast('已复制到剪贴板');
      return const ActionExitSignal();
    case '__detail__':
      final skey = data['skey']?.toString() ?? '';
      final ids = data['ids']?.toString() ?? data['id']?.toString() ?? '';
      if (ids.isEmpty) {
        SmartDialog.showToast('详情跳转参数不完整');
        return const ActionExitSignal();
      }
      // skey 为空 = 当前源
      final target = skey.isEmpty || skey == site.key
          ? site
          : SiteController.to.byKey(skey) ?? site;
      // 先关宿主 action 页再推详情：若先 push 后由调用方 _pop（Get.back），
      // pop 与 push 竞争会把刚压栈的详情吞掉（实锤：推送 toast 后毫无反应）。
      // 列表卡片直触入口无宿主页可关（closeHostPage=false）。
      // 当前已在详情页（推送再推/详情换详情）：必须 offNamed 替换栈顶——
      // 同名 /detail 叠栈会带出双 controller + 旧实例带活跃播放器，实测
      // 主线程卡死 10s+ 才渲染（push 与旧页销毁竞争）。
      if (Get.currentRoute == Routes.detail) {
        Get.offNamed(
          Routes.detail,
          arguments: DetailArgs(
            siteKey: target.key,
            vod: T4Vod(vodId: ids, vodName: data['name']?.toString() ?? ''),
          ),
          preventDuplicates: false,
        );
      } else {
        if (closeHostPage) Get.back<void>();
        Get.toNamed(
          Routes.detail,
          arguments: DetailArgs(
            siteKey: target.key,
            vod: T4Vod(vodId: ids, vodName: data['name']?.toString() ?? ''),
          ),
        );
      }
      return const ActionExitSignal();
    case '__self_search__':
      // 源内搜索：返回信号打开源内搜索结果页（tmp/源内搜索1.jpg）。
      // tid 有值 = 分类导航（ac=list&t=tid，实测 wd=push 0 条而
      // t=push 3 条）；无 tid 才走 wd 关键词搜索
      final kw = (data['tid']?.toString() ?? '').isNotEmpty
          ? data['tid'].toString()
          : (data['name']?.toString() ?? '').replaceFirst('搜索: ', '');
      if (kw.isEmpty) {
        SmartDialog.showToast('搜索关键词为空');
        return const ActionExitSignal();
      }
      return ActionExitSignal(
        selfSearch: SelfSearchRequest(
          keyword: kw,
          tid: (data['tid']?.toString() ?? '').isNotEmpty
              ? data['tid'].toString()
              : null,
          siteKey: site.key,
        ),
      );
    case '__refresh_list__':
      SmartDialog.showToast('已刷新');
      return const ActionExitSignal(refresh: true);
    case '__ktvplayer__':
      SmartDialog.showToast('该动作暂不支持');
      return const ActionExitSignal();
    default:
      SmartDialog.showToast('未知动作：$actionId');
      return const ActionExitSignal();
  }
}
