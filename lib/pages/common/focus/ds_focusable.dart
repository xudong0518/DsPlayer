import 'dart:async' show unawaited;


import 'package:ds_player/pages/common/focus/ds_focus_scope.dart';
import 'package:ds_player/utils/app_colors.dart';
import 'package:ds_player/utils/motion.dart';
import 'package:ds_player/utils/platform_utils.dart';
import 'package:ds_player/utils/tv_keys.dart';
import 'package:flutter/services.dart'
    show KeyDownEvent, KeyEvent, KeyRepeatEvent, KeyUpEvent, LogicalKeyboardKey;
import 'package:flutter/widgets.dart'
    show KeyEventResult;
import 'package:flutter/widgets.dart'
    show
        Action,
        WidgetsBinding,
        Actions,
        ActivateIntent,
        AnimatedContainer,
        AnimatedScale,
        AxisDirection,
        Border,
        BorderRadius,
        BoxShadow,
        BoxDecoration,
        BuildContext,
        CallbackAction,
        Clip,
        Color,
        Container,
        Curves,
        DirectionalFocusIntent,
        EdgeInsets,
        Focus,
        FocusManager,
        FocusNode,
        FontWeight,
        Intent,
        MediaQuery,
        Offset,
        Positioned,
        RenderBox,
        Scrollable,
        ScrollableState,
        Shortcuts,
        SingleActivator,
        Size,
        Stack,
        StackFit,
        State,
        StatefulWidget,
        StatelessWidget,
        Text,
        TextStyle,
        TraversalDirection,
        ValueChanged,
        VoidCallback,
        Widget;

/// TV 焦点态包装（docs/ui/TV-FOCUS-NAV-DESIGN.md §五 + 原型 19 焦点规格）。
///
/// TV 形态（isTv）焦点三重表达：scale 1.06 + 2px 主色描边 + 5px 主色光晕
/// 环 + 左上角「焦点」徽章——只用 transform 与绘制层（描边画在
/// foregroundDecoration 不占布局、BoxShadow 绘制溢出），不改布局尺寸，
/// 焦点移动不触发 relayout（跟手是 TV 体验命门，设计稿 §十一.1）。
/// OK 键（select/enter/gameButtonA 三键同义，TvKeys）触发 [onActivate]。
///
/// [onDirection]：方向键拦截（TV only）。返回 true = 已消费（如轮播 ←→
/// 翻页），不再移动焦点；false/null = 走 SDK 默认几何焦点移动。
///
/// 非 TV（触摸设备，含手机横屏调试）：直接透传 child——焦点框可有但不
/// 抢触摸（红线 8），保证手机竖屏模式行为与现状零差异。
class DsFocusable extends StatefulWidget {
  const DsFocusable({
    super.key,
    required this.child,
    this.onActivate,
    this.onDirection,
    this.onMenu,
    this.onLongPressActivate,
    this.onFocusChange,
    this.autofocus = false,
    this.borderRadius = 8,
    this.showBadge = true,
    this.focusNode,
    this.focusFill = false,
    this.focusScale = 1.06,
    this.descendantsFocusable = false,
  });

  final Widget child;

  /// OK 键激活回调；null 时 OK 无动作（纯视觉焦点容器，如轮播区）
  final VoidCallback? onActivate;

  /// 方向键拦截回调（TV only）：返回 true 表示该方向已消费、不移动焦点
  final bool? Function(TraversalDirection direction)? onDirection;

  /// 遥控菜单键（KEYCODE_MENU → contextMenu/F10，见 TvKeys.menu）回调：
  /// 打开条目的三点菜单（源管理列表等收纳型条目，2026-09-27 源管理改造）
  final VoidCallback? onMenu;

  /// OK **长按**（按下 400ms 未松开，TvLongPressStepper 自计时，兼容
  /// KeyRepeat 不发的 ROM）回调。非空时该节点 OK 键时序改为：KeyDown 吞
  /// 掉（阻止立即激活）→ 超时触发本回调（仅一次）→ KeyUp 结束；短按
  /// （400ms 内松开）仍走 [onActivate]。典型场景：长按展开下拉列表
  final VoidCallback? onLongPressActivate;

  /// 焦点进出回调（转发内部 Focus）：设置面板 tab 行/段选的「焦点移动
  /// 即切换」radio 语义消费（2026-10-02 阅读器面板）
  final ValueChanged<bool>? onFocusChange;

  /// 域/页面挂载时自动取焦（焦点落位：进入页面落在首个可交互项）
  final bool autofocus;

  /// 焦点描边圆角（与 child 卡片圆角一致才贴合）
  final double borderRadius;

  /// 左上角「焦点」徽章（原型 .fbadge）：大目标项的可见性提示；
  /// Rail 项等密集小控件传 false 避免挤出/叠压
  final bool showBadge;

  /// 外部持有焦点节点（如「网格首卡」供页面切分类后显式抢焦）；null 用
  /// 内部自建节点。外部节点生命周期归调用方，内部不 dispose
  final FocusNode? focusNode;

  /// 焦点底衬（TV 焦点即高亮的第三通道，TV-FOCUS-FIX-DESIGN.md §三.1b）：
  /// true 时焦点态在 child 底下叠主色 12% 填充，给「透明内容」类目标用
  /// （描边围着透明热区在白卡上不可见的实锤场景）。child
  /// 自带实底时会盖住底衬，此类目标别开。
  final bool focusFill;

  /// 焦点缩放系数（默认 1.06）。PlatformView 类 child（播放器小窗）传
  /// 1.0 关掉缩放——transform 会改变 PlatformView 合成路径，焦点视觉
  /// 只留描边 + 光晕，性能敏感区不动 transform。
  final double focusScale;

  /// 后代可聚焦（默认 false = 焦点原子化）。**播放器容器必须传 true**：
  /// 内嵌控制栏按钮是 DsFocusable 体系，容器原子化会把它们全部禁焦
  /// （2026-09-27 电视页播放器焦点改造）
  final bool descendantsFocusable;

  @override
  State<DsFocusable> createState() => _DsFocusableState();
}

class _DsFocusableState extends State<DsFocusable> {
  FocusNode get _node => widget.focusNode ?? _ownNode;
  late final FocusNode _ownNode = FocusNode(
    debugLabel: 'dsFocusable',
    // 焦点原子化：后代一律不可聚焦（[descendantsFocusable] 可放开）。
    // child 里的 InkWell/按钮自带的内层焦点节点与本层节点同 rect 并存于
    // 遍历候选，几何遍历可能命中内层——焦点「在」但本层视觉永不亮
    // （DBBOX5C 用户实测：控制栏按钮往右移焦点就消失）。原子化后唯一
    // 焦点目标 = 本层节点，视觉与键位恒一致
    descendantsAreFocusable: widget.descendantsFocusable,
  );
  bool _focused = false;
  late final _DirectionalAction _directional = _DirectionalAction(_onDirection);

  /// OK 按下时刻（仅 onLongPressActivate 非空时记录；KeyUp 按持续时长
  /// 分流——**构造上互斥**，短按/长按只可能走其一，2026-09-27 真机实锤：
  /// 计时器方案会在长按时先发单击再发长按）
  DateTime? _okDownAt;

  /// OK/菜单键事件处理（onMenu 或 onLongPressActivate 非空时挂载）：
  /// - 菜单键 down → onMenu；
  /// - OK（带长按语义时）：KeyDown 吞掉记时刻，KeyUp 按持续时长分流
  ///   （≥400ms → onLongPressActivate，否则 → onActivate）
  KeyEventResult _handleOkMenuKey(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;
    if (widget.onMenu != null &&
        TvKeys.isMenu(key) &&
        event is KeyDownEvent) {
      widget.onMenu!();
      return KeyEventResult.handled;
    }
    if (widget.onLongPressActivate != null && TvKeys.isOk(key)) {
      if (event is KeyDownEvent) {
        _okDownAt = DateTime.now();
        return KeyEventResult.handled;
      }
      if (event is KeyUpEvent) {
        // 没在本节点见过 KeyDown 的 KeyUp 不是一次完整短按：典型场景是
        // OK 按下（KeyDown）在页面入口打开弹层，弹层首焦落到本项，
        // 同一次物理按键的松开（KeyUp）派发到本项——旧逻辑把
        // _okDownAt==null 当 held=0 短按激活，弹层刚打开就被当前项
        // 选中关闭（2026-12-30 真机 v1.3.50：点站源名直接 toast
        // 「已切换到当前源」、选择片源弹层打不开）。吞掉不激活。
        final downAt = _okDownAt;
        _okDownAt = null;
        if (downAt == null) return KeyEventResult.handled;
        final held = DateTime.now().difference(downAt);
        if (held >= const Duration(milliseconds: 400)) {
          widget.onLongPressActivate?.call();
        } else {
          widget.onActivate?.call();
        }
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  bool? _onDirection(TraversalDirection dir) => widget.onDirection?.call(dir);

  /// 方向键早期拦截（2026-12-29 两轮真机）：onDirection 此前只挂
  /// Actions 层会被途中绑定先消费（快捷卡左移不动）；无 onDirection
  /// 的普通项（分类 chips/插件卡按钮行/模块卡按钮行）走 SDK 几何
  /// 遍历，候选含保活页重叠节点、方向不对称——右移正常、左移落到
  /// 看不见节点或无落点（#12 三处同病）。统一早期接管：onDirection
  /// 先行消费；否则对称最近邻几何移焦（dsDirectionalMove：同行逐格、
  /// 上下对位、不可见候选过滤、行边边界跨栏）。
  /// 祖先挂 Focus.onKeyEvent 键层（Rail/设置侧栏/播放器控制栏/阅读器
  /// 等自有方向语义）时让行不抢；descendantsFocusable 容器（播放器
  /// 小窗）保持旧行为。Actions 路径保留给自动化派发。
  KeyEventResult _earlyDirectionKey(KeyEvent event) {
    if (!_node.hasPrimaryFocus) return KeyEventResult.ignored;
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
    if (widget.onDirection?.call(dir) == true) {
      return KeyEventResult.handled;
    }
    if (!PlatformUtils.tvLike) return KeyEventResult.ignored;
    // descendantsFocusable 容器（播放器小窗）自身获焦时同样要能
    // 移出（电视页右移一步进播放器后卡死，#13 回归）：后代获焦
    // 时本节点非 primaryFocus、本处理器不触发，控制栏钮各自处理
    if (_hasAncestorKeyLayer(dir)) {
      dsDirKeyLog('$dir yield ancestorKeyLayer node=${dsFocusNodeId(_node)}');
      return KeyEventResult.ignored;
    }
    dsDirectionalMove(
      _node,
      dir,
      viewport: MediaQuery.maybeOf(context)?.size ?? Size.zero,
    );
    return KeyEventResult.handled;
  }

  /// 自有键层白名单（dsKeyLayerNode 注册表标记，release 有效；
  /// debugLabel 在 release 恒 null 不可用，#15 真机实锤）：只有显式标记的键层才让行
  /// （Rail 循环/跨栏、设置侧栏、播放器控制栏、阅读器 chrome）。
  /// 2026-12-29 #14 真机：此前「任意祖先 Focus.onKeyEvent 都让行」，
  /// 壳内五页（点播/电视/搜索/实验室/我的）内容项祖先链上的框架/
  /// 滚动类 Focus 误判为自有键层，右/下键全被让行吞掉、只有 Rail
  /// 上下能动；插件中心走 PageFirstFocus 行序不经本判定故正常。
  /// 改白名单制：未知祖先键层一律不让行，本层最近邻逐格。
  static const _keyLayerLabels = <String>{
    'dsRailKey',
    'dsSettingsTabsKey',
    'tvPlayerKeys',
    'novelReaderKeys',
    'novelChromeTop',
    'novelChromeBottom',
    'comicReaderKeys',
    'comicChromeTop',
    'comicChromeBottom',
  };

  bool _hasAncestorKeyLayer(TraversalDirection dir) {
    var found = false;
    context.visitAncestorElements((e) {
      final w = e.widget;
      if (w is Focus && w.onKeyEvent != null) {
        final label = dsKeyLayerLabelOf(w.focusNode);
        // 滚动区键层（PagedVodScrollView）只管上下翻页/对位，
        // 左右不让行（#13 回归）；上下仍让行保翻页语义
        if (label == 'dsScrollKey') {
          if (dir == TraversalDirection.up ||
              dir == TraversalDirection.down) {
            found = true;
            return false;
          }
          return true;
        }
        if (label != null && _keyLayerLabels.contains(label)) {
          found = true;
          return false;
        }
        // 未知祖先键层不让行（见上 #14 实锤），继续向上找白名单
      }
      return true;
    });
    return found;
  }

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addEarlyKeyEventHandler(_earlyDirectionKey);
    // 外部持有的节点同样原子化（见 _ownNode 注释）
    widget.focusNode?.descendantsAreFocusable = widget.descendantsFocusable;
    // autofocus 用首帧后强制抢焦而非 Focus(autofocus: true)：后者是
    // 「竞争请求」，会输给路由/页面的默认焦点落点（全屏遮挡页/详情选集首格
    // tv34 双实锤）；mount 一次仅触发一次，不干扰后续焦点流转
    if (widget.autofocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _node.canRequestFocus) _node.requestFocus();
      });
    }
  }

  @override
  void didUpdateWidget(covariant DsFocusable oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 长按能力移除后清悬挂时刻
    if (oldWidget.onLongPressActivate != null &&
        widget.onLongPressActivate == null) {
      _okDownAt = null;
    }
  }

  @override
  void dispose() {
    FocusManager.instance.removeEarlyKeyEventHandler(_earlyDirectionKey);
    _okDownAt = null;
    if (identical(_node, _ownNode)) _node.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // 结构对触摸/TV 统一（Focus 参与 D-pad 遍历 + OK 三键激活语义，手机
    // 外接键盘/遥控同样可用——勿按形态拆结构，2026-09-24 评审回归实锤：
    // 拆掉后非 tv 丢 OK 激活）；差异只在视觉层：焦点视觉仅 TV 式形态启用
    //（tvLike=TV/桌面——桌面键盘导航同样需要可见反馈，2026-10-08 形态
    // 统一），触摸形态（含手机横屏调试）无键盘事件源时永不聚焦、无视觉
    // 零影响（红线 8「焦点框可有但不抢触摸」）
    final tv = PlatformUtils.tvLike;
    return Shortcuts(
      shortcuts: const <SingleActivator, Intent>{
        // defaultShortcuts 已含 select/enter/gameButtonA → ActivateIntent，
        // 显式再声明一层保证包装任意内容（含非可交互 widget）时 OK 语义成立
        SingleActivator(LogicalKeyboardKey.select): ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.gameButtonA): ActivateIntent(),
      },
      child: Actions(
        actions: <Type, Action<Intent>>{
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (intent) => widget.onActivate?.call(),
          ),
          // 方向键先过 [onDirection]：消费则拦截（如轮播翻页），否则回落
          // SDK 默认几何移动（super.invoke）
          DirectionalFocusIntent: _directional,
        },
        child: Focus(
          focusNode: _node,
          // 焦点原子化经由 widget 参数声明（Focus widget 会把该属性同步
          // 覆盖到外部传入的 node，initState 手动赋值会被冲掉）
          descendantsAreFocusable: widget.descendantsFocusable,
          autofocus: widget.autofocus,
          // OK 长按/菜单键处理（非空才挂；事件从焦点节点向外冒泡，
          // 此处先于 Shortcuts 触发）
          onKeyEvent: (widget.onMenu != null || widget.onLongPressActivate != null)
              ? _handleOkMenuKey
              : null,
          onFocusChange: tv
              ? (v) {
                  // 焦点移走即作废未完成的 OK 按下记录：防按下后移焦、
                  // 松开又回到本项时误判短按/长按激活
                  if (!v) _okDownAt = null;
                  if (mounted) setState(() => _focused = v);
                  // 获焦即滚入视野：焦点系统移焦不自动滚屏——整页滚动
                  // 的页面（我的页）焦点移到视口外行时视口不动，表象是
                  // 「遥控按不动、上方内容看不见」（2026-10-08 真机实锤）。
                  // 已可见时不滚，不干扰正常浏览
                  if (v && mounted) {
                    _ensureVisibleFocused(context);
                  }                  widget.onFocusChange?.call(v);
                }
              : (v) {
                  if (!v) _okDownAt = null;
                  widget.onFocusChange?.call(v);
                },
          child: tv
              ? AnimatedScale(
                  scale: _focused ? widget.focusScale : 1.0,
                  duration: Motion.fast,
                  curve: Curves.easeOutCubic,
                  child: AnimatedContainer(
                    duration: Motion.fast,
                    decoration: BoxDecoration(
                      borderRadius:
                          BorderRadius.circular(widget.borderRadius),
                      // focusFill：焦点底衬（透明主色参与插值防跳变），
                      // 画在 child 底下、透过透明热区可见。焦点视觉色
                      // 统一走 AppColors.focusRing（外观页可覆盖，默认
                      // 跟随主题色）
                      color: widget.focusFill
                          ? (_focused
                              ? AppColors.focusRing.withValues(alpha: 0.12)
                              : AppColors.focusRing.withValues(alpha: 0.0))
                          : null,
                      boxShadow: _focused
                          ? [
                              // 2px 焦点色描边外的 5px 光晕环（原型 --primary-soft）
                              BoxShadow(
                                color: AppColors.focusRing
                                    .withValues(alpha: 0.22),
                                blurRadius: 0,
                                spreadRadius: 5,
                              ),
                              BoxShadow(
                                color: AppColors.focusRing
                                    .withValues(alpha: 0.35),
                                blurRadius: 14,
                                spreadRadius: 1,
                              ),
                            ]
                          : const [],
                      // 透明描边占位参与插值，避免出现/消失时跳变
                      border: Border.all(color: const Color(0x00000000)),
                    ),
                    foregroundDecoration: BoxDecoration(
                      borderRadius:
                          BorderRadius.circular(widget.borderRadius),
                      border: Border.all(
                        color: _focused
                            ? AppColors.focusRing
                            : const Color(0x00000000),
                        width: _focused ? 2 : 0,
                      ),
                    ),
                    // passthrough：徽章层不能改变 child 的布局约束（原样
                    // 透传），否则 VodCard 等依赖 tight 约束填满的子树会
                    // shrink-wrap 塌陷
                    child: Stack(
                      fit: StackFit.passthrough,
                      clipBehavior: Clip.none,
                      children: [
                        widget.child,
                        // 左上角「焦点」徽章（原型 .fbadge）：焦点态一眼可见
                        // 的第三重表达；负偏移溢出靠 Stack Clip.none 绘制
                        if (_focused && widget.showBadge)
                          const Positioned(
                            left: -5,
                            top: -14,
                            child: _FocusBadge(),
                          ),
                      ],
                    ),
                  ),
                )
              : widget.child,
        ),
      ),
    );
  }

  /// 获焦滚入视野（自算对齐）：SDK Scrollable.ensureVisible 的
  /// showInViewport 在「alignment 对齐」与「最小滚动使目标恰好入视口」
  /// 两个候选间取滚动量小者——列表尾条只滚到「底边恰入视口」贴死视口
  /// 底缘，URL 行被裁半行（2026-10-09 当贝解析管理页实锤），
  /// alignment:0.3 的留余量意图落空。这里自行计算：不可见时滚到
  /// 「条目顶 = 视口 30% 分位」对齐位；已完全可见时不滚（保持 SDK
  /// no-op 语义）。
  void _ensureVisibleFocused(BuildContext context) {
    final scrollable = Scrollable.maybeOf(context);
    if (scrollable == null) return;
    final itemRo = context.findRenderObject();
    final vpRo = scrollable.context.findRenderObject();
    if (itemRo is! RenderBox || !itemRo.hasSize) return;
    if (vpRo is! RenderBox || !vpRo.hasSize) return;
    unawaited(_scrollItemIntoView(scrollable, itemRo, vpRo, retries: 2));
  }

  /// 递归补滚：ListView 懒构建的 maxScrollExtent 是已布局内容的估算值，
  /// 一次 animateTo 的 clamp 可能偏小——滚完复查目标仍未完全可见，则用
  /// 更新后的滚动范围再补（最多 [retries] 轮；快速连按时焦点早已移走，
  /// 复查时目标已可见自然短路）。
  Future<void> _scrollItemIntoView(
    ScrollableState scrollable,
    RenderBox itemRo,
    RenderBox vpRo, {
    required int retries,
  }) async {
    final vertical =
        scrollable.axisDirection == AxisDirection.down ||
        scrollable.axisDirection == AxisDirection.up;
    final lead = itemRo.localToGlobal(Offset.zero, ancestor: vpRo);
    final itemLead = vertical ? lead.dy : lead.dx;
    final itemLen = vertical ? itemRo.size.height : itemRo.size.width;
    final viewportLen = vertical ? vpRo.size.height : vpRo.size.width;
    final itemTrail = itemLead + itemLen;
    if (itemLead >= 0 && itemTrail <= viewportLen) return;
    final pos = scrollable.position;
    var target = pos.pixels + itemLead - viewportLen * 0.3;
    // 超高条目（>70% 视口）0.3 对齐会盖住底部余量，回退顶缘对齐
    if (itemLen > viewportLen * 0.7) target = pos.pixels + itemLead;
    target = target.clamp(pos.minScrollExtent, pos.maxScrollExtent);
    await pos.animateTo(
      target,
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOutCubic,
    );
    if (retries <= 0 || !itemRo.attached || !vpRo.attached) return;
    await _scrollItemIntoView(scrollable, itemRo, vpRo, retries: retries - 1);
  }
}

/// 「焦点」徽章（原型 .fbadge）：焦点色实底胶囊 10px/800 白字
class _FocusBadge extends StatelessWidget {
  const _FocusBadge();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: AppColors.focusRing,
        borderRadius: BorderRadius.circular(999),
      ),
      child: const Text(
        '焦点',
        style: TextStyle(
          fontSize: 10,
          height: 1.2,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.6,
          // widgets.dart 不导出 Colors（painting 非全量 re-export），用字面量
          color: Color(0xFFFFFFFF),
        ),
      ),
    );
  }
}

/// 方向键拦截：onDirection 返回 true 已消费；否则走 SDK 默认几何移动
/// （内部重新构造 DirectionalFocusIntent 保持方向语义）
class _DirectionalAction extends CallbackAction<DirectionalFocusIntent> {
  _DirectionalAction(this._handler) : super(onInvoke: (_) => null);

  final bool? Function(TraversalDirection) _handler;

  @override
  void invoke(DirectionalFocusIntent intent) {
    if (_handler(intent.direction) == true) return;
    final cur = FocusManager.instance.primaryFocus;
    if (cur == null) return;
    // 与早期键处理器同口径最近邻几何（自动化 Actions.invoke 派发）
    final viewport = cur.context == null
        ? Size.zero
        : MediaQuery.maybeOf(cur.context!)?.size ?? Size.zero;
    dsDirectionalMove(cur, intent.direction, viewport: viewport);
  }
}

/// 打开中的 TV 菜单关闭回调注册表：遥控 BACK 的 popRoute 通道不经
/// KeyEvent（页面 PopScope onPopInvoked 才是唯一稳定拦截点），各菜单
/// open 时注册关闭回调、close 时注销；页面返回处理先调 [closeAny]——
/// 有菜单开着就只关菜单不退页（2026-09-27 LocalHistoryEntry 方案在
/// 菜单键关闭后重开场景失效实锤，改此方案）
abstract final class TvMenuRegistry {
  static final List<VoidCallback> _closers = <VoidCallback>[];

  static int get length => _closers.length;

  static void register(VoidCallback closer) => _closers.add(closer);

  static void unregister(VoidCallback closer) => _closers.remove(closer);

  /// 有打开中的菜单则全部关闭并返回 true（页面据此跳过本次返回）
  static bool closeAny() {
    if (_closers.isEmpty) return false;
    for (final closer in List.of(_closers)) {
      closer();
    }
    _lastCloseAt = DateTime.now();
    return true;
  }

  /// 最近一次经本表关闭菜单的时刻：BACK 的 KeyEvent 通道（菜单项
  /// onKeyEvent）先关菜单，popRoute 通道 ~77ms 后才到——页面返回分层
  /// 看到「刚关过菜单」应直接放行本次返回（焦点已由 _restoreFocus 回
  /// 到锚点行），否则分层逻辑会把焦点又送去侧栏（2026-09-27 用户实锤
  /// 「返回到导航」）
  static DateTime? _lastCloseAt;

  static void markClosed() => _lastCloseAt = DateTime.now();

  static bool backConsumedRecently() {
    final t = _lastCloseAt;
    if (t == null) return false;
    final consumed =
        DateTime.now().difference(t) < const Duration(milliseconds: 600);
    if (consumed) _lastCloseAt = null;
    return consumed;
  }
}
