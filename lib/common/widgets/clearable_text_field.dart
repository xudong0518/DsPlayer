import 'package:ds_player/pages/common/focus/tv_keyboard_sheet.dart';
import 'package:ds_player/utils/tv_keys.dart';
import 'package:ds_player/utils/wide_layout.dart';
import 'package:flutter/services.dart'
    show KeyDownEvent, KeyEvent, KeyRepeatEvent, LogicalKeyboardKey, SystemChannels;
import 'package:material_ui/material_ui.dart';

/// 统一清除按钮输入框（docs/ui/INPUT-CLEARABLE-DESIGN.md）：有值即显示
/// `Icons.cancel_rounded` 清除按钮，点击 `controller.clear()` 并统一走
/// `onChanged('')`（无 controller 的状态变量字段「列表复位」自动复现，
/// 与手输删空路径一致），再回调 [onClear]（额外副作用，如清错误态）。
///
/// 两种用法（§3.3）：
/// - 用法一：传 [controller]（B 类表单 / 已有 controller 的 A 类）；
/// - 用法二：无 controller 的状态变量字段传 [initialValue]，组件内部
///   自持 controller 并负责 dispose（initialValue 仅首次生效）。
///
/// [clearable] 为 false 时完全退化为普通 TextField（不占 suffix 槽位）；
/// obscureText / multiline 全量覆盖（2026-09-10 用户拍板），无需特判。
class ClearableTextField extends StatefulWidget {
  const ClearableTextField({
    super.key,
    this.controller,
    this.initialValue,
    this.onChanged,
    this.onClear,
    this.onSubmitted,
    this.clearable = true,
    this.decoration,
    this.obscureText = false,
    this.maxLines = 1,
    this.minLines,
    this.keyboardType,
    this.textInputAction,
    this.autofocus = false,
    this.style,
    this.enabled = true,
    this.readOnly = false,
    this.focusNode,
    this.textAlign = TextAlign.start,
    this.enableInteractiveSelection,
    this.contextMenuBuilder,
    this.clearTooltip = '清除',
    this.clearIconColor,
    this.clearIconSize,
    this.tvKeyboard,
  });

  final TextEditingController? controller;
  final String? initialValue;
  final ValueChanged<String>? onChanged;

  /// 清除按钮点击的额外副作用（清错误态/重置结果区等）；onChanged('')
  /// 已自动触发，无需在此重复
  final VoidCallback? onClear;
  final ValueChanged<String>? onSubmitted;
  final bool clearable;
  final InputDecoration? decoration;
  final bool obscureText;
  final int? maxLines;
  final int? minLines;
  final TextInputType? keyboardType;
  final TextInputAction? textInputAction;
  final bool autofocus;
  final TextStyle? style;
  final bool enabled;

  /// TV 键盘语义下搜索输入行用：只读抑制系统 IME（requestKeyboard no-op），
  /// IME 回退通道由调用方临时解锁
  final bool readOnly;
  final FocusNode? focusNode;
  final TextAlign textAlign;

  /// 悬浮日志窗等「无 root Overlay 祖先」宿主内使用时禁掉长按选择
  /// （选择工具栏/放大镜走 root Overlay，宿主外无 root 会炸）
  final bool? enableInteractiveSelection;

  /// null = 使用标准默认菜单（系统菜单/自适应工具栏，同 fork TextField 默认）。
  /// 注意不可用「传 null」表达禁用——禁用长按选择走 [enableInteractiveSelection]:
  /// false（菜单根本不触发）；此前的 null 透传曾致全 App 输入框无粘贴菜单
  /// （EditableText 语义 null=不建菜单，2026-09-19 修复）。
  final EditableTextContextMenuBuilder? contextMenuBuilder;

  /// 与 fork TextField._defaultContextMenuBuilder 同款语义
  static Widget _defaultContextMenu(
    BuildContext context,
    EditableTextState editableTextState,
  ) {
    if (SystemContextMenu.isSupportedByField(editableTextState)) {
      return SystemContextMenu.editableText(editableTextState: editableTextState);
    }
    return AdaptiveTextSelectionToolbar.editableText(editableTextState: editableTextState);
  }

  /// 清除按钮的长按提示；null = 不包 Tooltip（悬浮日志窗宿主内 Tooltip
  /// 的 ticker/Overlay 链不稳，真机实锤，传 null 规避）
  final String? clearTooltip;

  /// 清除按钮着色/尺寸（null = 主题 onSurfaceVariant / 16）
  final Color? clearIconColor;
  final double? clearIconSize;

  /// TV 自绘键盘接管（docs/ui/TV-FOCUS-FIX-DESIGN.md §三.2b，TV 六问题
  /// #3 根修）：null = 自动——`isTvKeyboardSemantics` 时组件内部 readOnly
  /// + OK 三键弹 [showTvKeyboardSheet]，方向键永远可离开输入框（普通焦点
  /// 项）、OK 才进入输入。外部已自管键盘态的（search_page 传 false 避让，
  /// 勿双接管）；false = 完全现状（触摸/桌面零差异）
  final bool? tvKeyboard;

  @override
  State<ClearableTextField> createState() => _ClearableTextFieldState();
}

class _ClearableTextFieldState extends State<ClearableTextField> {
  TextEditingController? _own;

  /// 自持焦点节点（外部未传时）：早期方向键处理器靠它判定
  /// 「焦点在本框」；外部传 node 时用外部的
  final FocusNode _ownFocusNode = FocusNode(debugLabel: 'clearableField');
  FocusNode get _focusNode => widget.focusNode ?? _ownFocusNode;

  /// IME 解锁标志：用户在键盘 sheet 显式选系统输入法后解锁（readOnly
  /// 解除、正常 IME 输入），保持到组件销毁。TV 盒子多数无可用 IME，此
  /// 通道是兜底；解锁后方向键交回光标移动（系统语义），BACK 收 IME 逃离
  bool _imeUnlocked = false;

  /// TV 键盘接管生效（gate 在 isTvKeyboardSemantics，红线 3）。
  ///
  /// Pref 读取带兜底 catch：VM 单测不初始化 Hive（GStorage.setting 是
  /// late，未赋值即读=LateError，clearable_text_field_test 实锤），此
  /// 环境语义即「非 TV」返回 false；运行期 Hive 已在 main() 开box，不进
  /// 此分支。
  bool get _tvTakeover {
    if (widget.tvKeyboard == false) return false;
    try {
      return isTvKeyboardSemantics && !_imeUnlocked;
    } catch (_) {
      return false;
    }
  }

  TextEditingController get _ctrl {
    if (widget.controller != null) return widget.controller!;
    return _own ??= TextEditingController(text: widget.initialValue);
  }

  bool _hasText = false;

  /// TV 接管态方向键早期拦截（2026-12-29 真机复测证伪上一轮：
  /// 选择片源弹层搜索框按右仍到不了刷新/网格钮）。上一轮只挂
  /// 祖先 Focus.onKeyEvent + Actions.invoke(DirectionalFocusIntent)，
  /// 键事件途中可被更近的文本编辑绑定先消费、或 intent 的
  /// ignoreTextFields 语义在文本框内被吞，祖先层根本收不到。
  /// 改 FocusManager 早期处理器：接管态且焦点在本框时方向键
  /// 第一时间移焦；SDK 几何移动无落点时同行/同列几何兜底
  /// （刷新/网格钮与搜索框同行，中心距最近者胜）。
  KeyEventResult _earlyArrowKey(KeyEvent event) {
    if (!_tvTakeover || !_focusNode.hasPrimaryFocus) {
      return KeyEventResult.ignored;
    }
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final dir = switch (event.logicalKey) {
      _ when TvKeys.isUp(event.logicalKey) => TraversalDirection.up,
      _ when TvKeys.isDown(event.logicalKey) => TraversalDirection.down,
      _ when TvKeys.isLeft(event.logicalKey) => TraversalDirection.left,
      _ when TvKeys.isRight(event.logicalKey) => TraversalDirection.right,
      _ => null,
    };
    if (dir == null) return KeyEventResult.ignored;
    final before = FocusManager.instance.primaryFocus;
    before?.focusInDirection(dir);
    var moved = !identical(before, FocusManager.instance.primaryFocus);
    if (!moved) moved = _geometricFallback(dir);
    debugPrint('[DSDEBUG] ctf arrow dir=$dir takeover=$_tvTakeover '
        'moved=$moved to=${FocusManager.instance.primaryFocus?.debugLabel}');
    return KeyEventResult.handled;
  }

  /// 同行/同列几何兜底：最近 scope 内找方向上中心距最近、横轴
  /// 偏移在行高量级内的可聚焦项（防左移误跳到下方 tag/列表行）
  bool _geometricFallback(TraversalDirection dir) {
    final cur = _focusNode;
    final curRect = _rectOf(cur);
    if (curRect == null) return false;
    FocusScopeNode? scope;
    for (final a in cur.ancestors) {
      if (a is FocusScopeNode) {
        scope = a;
        break;
      }
    }
    final candidates =
        scope?.traversalDescendants ??
        FocusManager.instance.rootScope.traversalDescendants;
    FocusNode? best;
    var bestScore = double.infinity;
    for (final n in candidates) {
      if (identical(n, cur) || !n.canRequestFocus || n.skipTraversal) {
        continue;
      }
      final r = _rectOf(n);
      if (r == null || r.isEmpty) continue;
      final dx = r.center.dx - curRect.center.dx;
      final dy = r.center.dy - curRect.center.dy;
      final (main, cross) = switch (dir) {
        TraversalDirection.right => (dx, dy.abs()),
        TraversalDirection.left => (-dx, dy.abs()),
        TraversalDirection.down => (dy, dx.abs()),
        TraversalDirection.up => (-dy, dx.abs()),
      };
      if (main <= 0 || cross > 72) continue;
      final score = main + cross * 2;
      if (score < bestScore) {
        bestScore = score;
        best = n;
      }
    }
    if (best == null) return false;
    best.requestFocus();
    return true;
  }

  Rect? _rectOf(FocusNode node) {
    final ro = node.context?.findRenderObject();
    if (ro is! RenderBox || !ro.hasSize || !ro.attached) return null;
    return ro.localToGlobal(Offset.zero) & ro.size;
  }

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addEarlyKeyEventHandler(_earlyArrowKey);
    _ctrl.addListener(_onTextChanged);
    _hasText = _ctrl.text.isNotEmpty;
  }

  @override
  void dispose() {
    FocusManager.instance.removeEarlyKeyEventHandler(_earlyArrowKey);
    _ownFocusNode.dispose();
    _ctrl.removeListener(_onTextChanged);
    _own?.dispose();
    super.dispose();
  }

  // 值空↔非空翻转才重建，打字过程不整框重排
  void _onTextChanged() {
    final has = _ctrl.text.isNotEmpty;
    if (has != _hasText) setState(() => _hasText = has);
  }

  void _clear() {
    _ctrl.clear();
    widget.onChanged?.call('');
    widget.onClear?.call();
  }

  @override
  Widget build(BuildContext context) {
    final base = widget.decoration;
    InputDecoration? deco = base;
    if (widget.clearable) {
      final existing = base?.suffixIcon;
      Widget suffix;
      if (!_hasText) {
        // 无值：保留调用方自带 suffix（如「选择」按钮），否则 shrink 占位
        // 防显隐跳动（§3.4）
        suffix = existing ?? const SizedBox.shrink();
      } else {
        final clearBtn = IconButton(
          onPressed: _clear,
          icon: Icon(
            Icons.cancel_rounded,
            size: widget.clearIconSize ?? 16,
          ),
          color: widget.clearIconColor ??
              Theme.of(context).colorScheme.onSurfaceVariant,
          tooltip: widget.clearTooltip,
          constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
          padding: EdgeInsets.zero,
        );
        // suffix 槽被占用时组合而非抢占（多字段表单的「选择」按钮，#12）
        suffix = existing == null
            ? clearBtn
            : Row(mainAxisSize: MainAxisSize.min, children: [clearBtn, existing]);
      }
      deco = (base ?? const InputDecoration()).copyWith(suffixIcon: suffix);
    }
    Widget field = TextField(
      controller: _ctrl,
      focusNode: _focusNode,
      decoration: deco,
      obscureText: widget.obscureText,
      maxLines: widget.maxLines,
      minLines: widget.minLines,
      keyboardType: widget.keyboardType,
      textInputAction: widget.textInputAction,
      autofocus: widget.autofocus,
      style: widget.style,
      enabled: widget.enabled,
      // TV 接管态强制只读抑制系统 IME（requestKeyboard no-op），OK 三键
      // 走下方 Shortcuts 弹自绘键盘 sheet
      readOnly: widget.readOnly || _tvTakeover,
      textAlign: widget.textAlign,
      enableInteractiveSelection: widget.enableInteractiveSelection,
      contextMenuBuilder:
          widget.contextMenuBuilder ?? ClearableTextField._defaultContextMenu,
      onChanged: widget.onChanged,
      onSubmitted: widget.onSubmitted,
    );
    if (!_tvTakeover) return field;
    // TV 接管态：**四方向键全部强制转焦点遍历**（源管理添加接口弹窗
    // 实锤上下键光标移动焊死焦点；2026-12-29 选择片源弹层实锤左右键
    // 同理：readOnly 下 EditableText 仍消费左右键移光标，搜索栏按右
    // 到不了同行刷新/布局按钮。TV 接管下编辑走 OK 自绘键盘 sheet，
    // 光标移动无意义，四键一律移焦）。DirectionalFocusAction 从本
    // context 向上解析，走 SDK 几何焦点移动。
    // **包装自身不可焦**（canRequestFocus: false，同网格滚动键节点模式）：
    // 它只是事件拦截层——可焦的话会成为与 EditableText/suffix 图标钮
    // 并列的遍历候选，方向键落点飘移到包装节点上，OK 走不到 Shortcuts
    // 键盘入口、TextField 的聚焦描边也不亮（设置 AI 页输入框「遥控没法
    // 获取焦点」实锤 2026-10-08）
    return Focus(
      canRequestFocus: false,
      onKeyEvent: (node, event) {
        if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
          return KeyEventResult.ignored;
        }
        final dir = switch (event.logicalKey) {
          _ when TvKeys.isUp(event.logicalKey) => TraversalDirection.up,
          _ when TvKeys.isDown(event.logicalKey) => TraversalDirection.down,
          _ when TvKeys.isLeft(event.logicalKey) => TraversalDirection.left,
          _ when TvKeys.isRight(event.logicalKey) => TraversalDirection.right,
          _ => null,
        };
        if (dir == null) return KeyEventResult.ignored;
        Actions.invoke(node.context!, DirectionalFocusIntent(dir));
        return KeyEventResult.handled;
      },
      // OK 三键（select/enter/gameButtonA，盒子差异三键同义）→ 自绘键盘
      // sheet；Shortcuts 在 TextField 外层（同 search_page 已验收范式），
      // readOnly 下 OK 默认无动作，此层即唯一入口
      child: Shortcuts(
        shortcuts: const <SingleActivator, Intent>{
          SingleActivator(LogicalKeyboardKey.select): ActivateIntent(),
          SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
          SingleActivator(LogicalKeyboardKey.gameButtonA): ActivateIntent(),
        },
        child: Actions(
          actions: <Type, Action<Intent>>{
            ActivateIntent: CallbackAction<ActivateIntent>(
              onInvoke: (_) {
                debugPrint(
                  '[DSDEBUG] ctf OK invoke takeover=$_tvTakeover '
                  'imeUnlocked=$_imeUnlocked',
                );
                showTvKeyboardSheet(
                  context,
                  controller: _ctrl,
                  maxChars: 500,
                  onIme: () {
                    if (!mounted) return;
                    setState(() => _imeUnlocked = true);
                    _focusNode.requestFocus();
                    SystemChannels.textInput.invokeMethod('TextInput.show');
                  },
                );
                return null;
              },
            ),
          },
          child: field,
        ),
      ),
    );
  }

}
