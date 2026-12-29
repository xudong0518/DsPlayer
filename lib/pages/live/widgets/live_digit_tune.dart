import 'dart:async' show Timer;

import 'package:ds_player/utils/tv_keys.dart';
import 'package:flutter/services.dart'
    show HardwareKeyboard, KeyDownEvent, KeyEvent;
import 'package:material_ui/material_ui.dart';

/// 直播 TV 遥控 P1/P2（2026-12-29）：数字选台 + 频道列表定位。
/// 从 live_page.dart 拆出（该文件已超行数上限，勿再胀）。
///
/// 序号口径：**全表序号**——与频道行首显示的数字一致（live_page
/// `_channelList` 的 `before + i + 1` 跨组连续编号，收藏组行号为组内
/// 序号不参与选台），即 `LiveController.flatChannels` 的 1-based 下标。
/// 按显示数字输入即跳到那一行，不存在「看到 12 输 12 跳别台」的错位。

/// 数字输入超时确认（末次按键后）
const liveDigitTuneTimeout = Duration(milliseconds: 1800);

/// OSD 文案：如「频道 12_」（下划线示意仍可继续输入）
String liveDigitOsdText(String buffer) => '频道 ${buffer}_';

/// 输入缓冲 → 全表 0-based 下标；空/非数字/越界（<1 或 >total）返回 null
int? liveDigitTuneIndex(String buffer, int total) {
  final n = int.tryParse(buffer);
  if (n == null || n < 1 || n > total) return null;
  return n - 1;
}

/// 数字选台宿主：全局键盘监听（HardwareKeyboard）+ 根 Overlay OSD，
/// 内嵌播放与全屏播放同一通道（全屏是独立路由，页面内 Focus 收不到键；
/// OSD 挂 rootOverlay 才能盖在全屏页之上）。
///
/// 生效门由宿主 [enabled] 把关（live_page 传 tvLike && 直播内核存活——
/// 离开电视 tab 内核即销毁，点播/搜索等页面不会误吃数字键）；焦点在
/// 文本输入框时一律放行。触摸体验零影响（无触摸入口）。
///
/// 键位：数字（主键盘+小键盘）累积输入并刷新超时；超时或 OK/回车确认
/// 跳转，越界走 [onInvalid] 提示不跳；Esc/返回取消（注：Android
/// KEYCODE_BACK 多被引擎转路由 pop、不经 KeyEvent，全屏时按返回会先退
/// 全屏而非取消输入——蓝牙键盘 Esc 可取消，真电视待验证）；方向键
/// 取消输入并放行原语义。
class LiveDigitTuneHost extends StatefulWidget {
  const LiveDigitTuneHost({
    super.key,
    required this.child,
    required this.enabled,
    required this.channelCount,
    required this.onTune,
    required this.onInvalid,
  });

  final Widget child;

  /// 是否处于直播播放中（tvLike && 内核存活，宿主判定）
  final bool Function() enabled;

  /// 全表频道总数（越界判定）
  final int Function() channelCount;

  /// 确认跳转：全表 0-based 下标
  final ValueChanged<int> onTune;

  /// 越界确认：用户输入的序号（提示不跳）
  final ValueChanged<int> onInvalid;

  @override
  State<LiveDigitTuneHost> createState() => _LiveDigitTuneHostState();
}

class _LiveDigitTuneHostState extends State<LiveDigitTuneHost> {
  String _buffer = '';
  Timer? _timer;
  OverlayEntry? _osd;

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onKey);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    _timer?.cancel();
    _osd?.remove();
    _osd = null;
    super.dispose();
  }

  bool get _editingText =>
      FocusManager.instance.primaryFocus?.context?.widget is EditableText;

  bool _onKey(KeyEvent event) {
    if (!widget.enabled()) {
      if (_buffer.isNotEmpty) _clear();
      return false;
    }
    final digit = TvKeys.digitOf(event.logicalKey);
    if (digit != null) {
      if (_editingText) return false;
      if (event is KeyDownEvent) _feed(digit);
      return true;
    }
    if (_buffer.isEmpty) return false;
    if (TvKeys.isOk(event.logicalKey)) {
      // 输入中 OK = 立即确认（优先于播放/暂停与焦点激活）
      if (event is KeyDownEvent) _confirm();
      return true;
    }
    if (TvKeys.isBack(event.logicalKey)) {
      if (event is KeyDownEvent) _clear();
      return true;
    }
    if (TvKeys.isUp(event.logicalKey) ||
        TvKeys.isDown(event.logicalKey) ||
        TvKeys.isLeft(event.logicalKey) ||
        TvKeys.isRight(event.logicalKey)) {
      _clear();
      return false;
    }
    return false;
  }

  void _feed(int digit) {
    // 上限 4 位（频道总数四位数内足够）；超限按键只刷新超时
    if (_buffer.length < 4) _buffer = '$_buffer$digit';
    _showOsd();
    _timer?.cancel();
    _timer = Timer(liveDigitTuneTimeout, _confirm);
  }

  void _confirm() {
    final buffer = _buffer;
    _clear();
    if (buffer.isEmpty) return;
    final index = liveDigitTuneIndex(buffer, widget.channelCount());
    if (index != null) {
      widget.onTune(index);
    } else {
      widget.onInvalid(int.parse(buffer));
    }
  }

  void _clear() {
    _buffer = '';
    _timer?.cancel();
    _timer = null;
    _osd?.remove();
    _osd = null;
  }

  void _showOsd() {
    if (_osd != null) {
      _osd!.markNeedsBuild();
      return;
    }
    _osd = OverlayEntry(
      builder: (context) => Positioned(
        top: 48,
        left: 0,
        right: 0,
        child: IgnorePointer(
          child: Center(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
              decoration: BoxDecoration(
                color: Colors.black54,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                liveDigitOsdText(_buffer),
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 28,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    Overlay.of(context, rootOverlay: true).insert(_osd!);
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// 频道列表定位器（P1）：进入直播页/回电视 tab 时滚动+焦点定位到当前
/// 播放频道（当前台不在所选分组或无当前台时落首个）；播放中换台后列表
/// 滚动跟随（不抢焦点——全屏/浏览中抢焦是事故）。
///
/// 焦点落位走 DsFocusable.autofocus（mount 时首帧抢焦）+ epoch key：
/// 回 tab 时 epoch+1 使目标行 remount 重新 autofocus；tab 内换台目标行
/// 只是 keyed 元素移位、autofocus 不重发，不丢用户当前焦点。外部
/// FocusNode 随选中项迁移会把焦点节点从用户正聚焦的行上抽走，故不用。
///
/// 行高口径与 live_page `_channelList` 一致：行 36 + 分隔 6 = 42，
/// 列表上内边距 8。改行高须同步这里。
class LiveChannelLocator {
  final ScrollController scroll = ScrollController();

  String _lastKey = '';
  int _epoch = 0;
  int _lastEpoch = -1;
  int _consumedEpoch = -1;

  /// autofocus 是否武装：每 epoch 只落焦一次——否则目标行滚动销毁后
  /// remount / 切分组时 autofocus 会从用户当前焦点处抢焦
  bool get focusArmed => _epoch != _consumedEpoch;

  /// 目标行 key 的 epoch 段（回 tab 递增触发 remount autofocus）
  int get epoch => _epoch;

  /// 回到电视 tab 时调用：下一次定位同时落焦点
  void requestFocusOnNextLocate() => _epoch++;

  /// [selectedIndex] 当前台在所选分组内的下标，-1 = 不在该组/无当前台
  /// （落首个）。仅滚动定位；焦点由目标行 autofocus 承担（宿主 gate
  /// tvLike/当前 tab/当前路由，防后台 IndexedStack 启动抢焦）
  void maybeLocate({required int selectedIndex, required int itemCount}) {
    if (itemCount <= 0) return;
    final target = selectedIndex >= 0 ? selectedIndex : 0;
    final key = '$target/$itemCount';
    if (key == _lastKey && _epoch == _lastEpoch) return;
    _lastKey = key;
    _lastEpoch = _epoch;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!scroll.hasClients) return;
      final pos = scroll.position;
      final offset = (8 + target * 42 - pos.viewportDimension / 2 + 21)
          .clamp(pos.minScrollExtent, pos.maxScrollExtent);
      scroll.jumpTo(offset);
      // 两帧后解除武装：等 jumpTo 后目标行建出并捕获 autofocus 再解除
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _consumedEpoch = _epoch;
      });
    });
  }

  void dispose() => scroll.dispose();
}
