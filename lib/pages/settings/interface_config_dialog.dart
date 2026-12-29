import 'dart:async';
import 'dart:io' show Platform;

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:ds_player/common/widgets/clearable_text_field.dart';
import 'package:ds_player/pages/common/focus/ds_focusable.dart';
import 'package:ds_player/services/gateway/push_inbox.dart'
    show PendingSitePreset;
import 'package:ds_player/services/gateway/push_router.dart';
import 'package:ds_player/services/gateway/qr_setting_session.dart';
import 'package:ds_player/services/infra/storage_permission.dart';
import 'package:ds_player/services/qjs_plugin/qjs_plugin_manager.dart'
    show LocalGatewayPort;
import 'package:ds_player/utils/app_colors.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';

/// 接口配置合并弹窗（2026-12-30 主人需求，仿 FongMi 配置页）：
/// 点播接口与电视源合并到同一「添加接口」弹窗——左二维码，
/// 右说明+浏览器地址、「历史直播」「存储权限」按钮，点播/直播
/// 两行地址输入各自「确定」落盘。扫码复用既有一次性 token 会话
/// 与手机面板（/push?tab=2），手机填点播/直播回传后预填本弹窗，
/// 电视人工点「确定」才落盘。遥控：首焦「历史直播」，方向逐格，
/// 返回键关闭（Dialog 默认）；触摸同等可用。
class InterfaceConfigDialog extends StatefulWidget {
  const InterfaceConfigDialog({
    super.key,
    required this.initialVod,
    required this.initialLive,
    required this.historyLive,
    required this.onConfirmVod,
    required this.onConfirmLive,
  });

  /// 点播接口预填（当前启用接口或手机推送值）
  final String initialVod;

  /// 直播接口预填（当前启用电视地址或手机推送值）
  final String initialLive;

  /// 历史直播候选（已保存电视地址 + 接口 lives），点选填入直播行
  final List<({String name, String url})> historyLive;

  /// 点播确定：返回 null=成功，否则错误文案
  final Future<String?> Function(String url) onConfirmVod;

  /// 直播确定：返回 null=成功，否则错误文案
  final Future<String?> Function(String url) onConfirmLive;

  /// 弹窗是否打开：源管理 tab 的预填监听据此让行，
  /// 手机回传由本弹窗自己消费填入，不再叠弹第二个表单
  static bool isOpen = false;

  @override
  State<InterfaceConfigDialog> createState() => _InterfaceConfigDialogState();
}

class _InterfaceConfigDialogState extends State<InterfaceConfigDialog> {
  final _session = QrSettingSession.instance;
  final _noFocus = FocusNode(canRequestFocus: false, skipTraversal: true);
  late final TextEditingController _vodCtrl;
  late final TextEditingController _liveCtrl;

  QrNetState _net = QrNetState.gatewayDown;
  String? _qrUrl;
  String? _browserUrl;
  int _left = 0;
  Timer? _ticker;
  bool _busyVod = false;
  bool _busyLive = false;

  @override
  void initState() {
    super.initState();
    InterfaceConfigDialog.isOpen = true;
    _vodCtrl = TextEditingController(text: widget.initialVod);
    _liveCtrl = TextEditingController(text: widget.initialLive);
    PendingSitePreset.revision.addListener(_onPhonePreset);
    _startQr();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      final left = _session.remainingSeconds();
      if (left != _left) setState(() => _left = left);
    });
  }

  @override
  void dispose() {
    InterfaceConfigDialog.isOpen = false;
    _ticker?.cancel();
    PendingSitePreset.revision.removeListener(_onPhonePreset);
    // 关弹窗即失效：二维码截图转发也提交不了
    _session.invalidate();
    _vodCtrl.dispose();
    _liveCtrl.dispose();
    _noFocus.dispose();
    super.dispose();
  }

  /// 手机扫码提交回传：预填两行输入，电视点「确定」才落盘
  void _onPhonePreset() {
    if (!mounted) return;
    final preset = PendingSitePreset.consume();
    if (preset == null) return;
    setState(() {
      if (preset.$2.isNotEmpty) _vodCtrl.text = preset.$2;
      if (preset.$3.isNotEmpty) _liveCtrl.text = preset.$3;
    });
    SmartDialog.showToast('已收到手机填写，请点「确定」添加');
  }

  Future<void> _startQr() async {
    final port = LocalGatewayPort.value;
    var onLan = false;
    try {
      final c = await Connectivity().checkConnectivity();
      onLan = c.contains(ConnectivityResult.wifi) ||
          c.contains(ConnectivityResult.ethernet);
    } catch (_) {
      // 连通性探测失败按无局域网处理，三态文案兜底不静默
    }
    final ip = await PushRouter.lanAddress();
    if (!mounted) return;
    final net = qrNetStateOf(port: port, onLan: onLan, ip: ip);
    setState(() {
      _net = net;
      if (net == QrNetState.ready) {
        final tok = _session.begin();
        _qrUrl = QrSettingSession.qrUrl(ip!, port!, tok);
        _browserUrl = 'http://$ip:$port/';
        _left = _session.remainingSeconds();
      } else {
        _qrUrl = null;
        _browserUrl = null;
        _left = 0;
      }
    });
  }

  String get _netHint => switch (_net) {
        QrNetState.ready => '手机/电脑扫描二维码或者直接浏览器访问地址',
        QrNetState.gatewayDown => '本地网关未就绪，请稍后点「刷新二维码」重试',
        QrNetState.noWifi => '未连接 WiFi/有线网络，请先连上与手机相同的 WiFi 再刷新',
        QrNetState.noLanIp => '已连网但未取到局域网地址，请检查网络后刷新',
      };

  Future<void> _confirmVod() async {
    final url = _vodCtrl.text.trim();
    if (url.isEmpty) {
      SmartDialog.showToast('请填写点播接口地址');
      return;
    }
    setState(() => _busyVod = true);
    final err = await widget.onConfirmVod(url);
    if (!mounted) return;
    setState(() => _busyVod = false);
    SmartDialog.showToast(err ?? '点播接口已添加并启用');
  }

  Future<void> _confirmLive() async {
    final url = _liveCtrl.text.trim();
    if (url.isEmpty) {
      SmartDialog.showToast('请填写直播接口地址');
      return;
    }
    setState(() => _busyLive = true);
    final err = await widget.onConfirmLive(url);
    if (!mounted) return;
    setState(() => _busyLive = false);
    SmartDialog.showToast(err ?? '直播接口已添加并启用，切到电视页生效');
  }

  Future<void> _pickHistoryLive() async {
    if (widget.historyLive.isEmpty) {
      SmartDialog.showToast('暂无历史直播地址');
      return;
    }
    final picked = await showDialog<String>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('历史直播', style: TextStyle(fontSize: 16)),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final (i, h) in widget.historyLive.indexed)
                  DsFocusable(
                    showBadge: false,
                    borderRadius: 12,
                    autofocus: i == 0,
                    onActivate: () => Get.back<String>(result: h.url),
                    child: ListTile(
                      dense: true,
                      title: Text(h.name.isEmpty ? '直播源' : h.name,
                          style: const TextStyle(fontSize: 13)),
                      subtitle: Text(h.url,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 11)),
                      onTap: () => Get.back<String>(result: h.url),
                    ),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Get.back<String>(),
            child: const Text('取消'),
          ),
        ],
      ),
    );
    if (picked != null && picked.isNotEmpty && mounted) {
      setState(() => _liveCtrl.text = picked);
    }
  }

  Future<void> _storagePermission() async {
    if (!Platform.isAndroid) {
      SmartDialog.showToast('桌面端无需存储权限');
      return;
    }
    if (await StoragePermission.has()) {
      SmartDialog.showToast('文件访问权限已授予');
      return;
    }
    final err = await StoragePermission.ensureCompatible();
    SmartDialog.showToast(err ?? '存储访问已就绪');
  }

  Widget _actionButton({
    required String label,
    required VoidCallback onPressed,
    bool autofocus = false,
  }) {
    return DsFocusable(
      showBadge: false,
      borderRadius: 8,
      autofocus: autofocus,
      onActivate: onPressed,
      child: FilledButton.tonal(
        focusNode: _noFocus,
        onPressed: onPressed,
        child: Text(label),
      ),
    );
  }

  Widget _urlRow({
    required String label,
    required TextEditingController controller,
    required String hint,
    required bool busy,
    required VoidCallback onConfirm,
  }) {
    return Row(
      children: [
        SizedBox(
          width: 36,
          child: Text(label,
              style: TextStyle(fontSize: 13, color: AppColors.text2)),
        ),
        Expanded(
          child: ClearableTextField(
            controller: controller,
            maxLines: 1,
            decoration: InputDecoration(
              hintText: hint,
              isDense: true,
            ),
          ),
        ),
        const SizedBox(width: 8),
        DsFocusable(
          showBadge: false,
          borderRadius: 8,
          onActivate: busy ? null : onConfirm,
          child: FilledButton(
            focusNode: _noFocus,
            onPressed: busy ? null : onConfirm,
            child: Text(busy ? '处理中' : '确定'),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final expired = _net == QrNetState.ready && _left <= 0;
    Widget qrBoxOf(double size) => Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: size,
          height: size,
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: const Color(0xFFFFFFFF),
            borderRadius: BorderRadius.circular(12),
            boxShadow: AppColors.cardShadow,
          ),
          child: _qrUrl == null || expired
              ? Center(
                  child: Text(
                    expired ? '二维码已过期' : '暂不可扫码',
                    style: const TextStyle(
                        fontSize: 14, color: Color(0xFF6B6860)),
                  ),
                )
              : QrImageView(
                  data: _qrUrl!,
                  version: QrVersions.auto,
                  backgroundColor: const Color(0xFFFFFFFF),
                ),
        ),
        const SizedBox(height: 6),
        Text(
          _net == QrNetState.ready
              ? (expired
                  ? '二维码已过期'
                  : '二维码 ${_left ~/ 60}:${(_left % 60).toString().padLeft(2, '0')} 后过期')
              : '',
          style: TextStyle(fontSize: 11, color: AppColors.text3),
        ),
        DsFocusable(
          showBadge: false,
          borderRadius: 999,
          onActivate: _startQr,
          child: TextButton.icon(
            focusNode: _noFocus,
            onPressed: _startQr,
            icon: const Icon(Icons.refresh_rounded, size: 16),
            label: const Text('刷新二维码', style: TextStyle(fontSize: 12)),
          ),
        ),
      ],
    );
    final right = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(_netHint,
            style: TextStyle(fontSize: 13, color: AppColors.text1)),
        if (_browserUrl != null) ...[
          const SizedBox(height: 4),
          SelectableText(
            _browserUrl!,
            style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: AppColors.text1),
          ),
        ],
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: _actionButton(
                label: '历史直播',
                autofocus: true,
                onPressed: _pickHistoryLive,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _actionButton(
                label: '存储权限',
                onPressed: _storagePermission,
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        _urlRow(
          label: '点播',
          controller: _vodCtrl,
          hint: '点播接口地址，如 https://…/config.json',
          busy: _busyVod,
          onConfirm: _confirmVod,
        ),
        const SizedBox(height: 10),
        _urlRow(
          label: '直播',
          controller: _liveCtrl,
          hint: '直播接口地址，如 http://…/live.txt',
          busy: _busyLive,
          onConfirm: _confirmLive,
        ),
      ],
    );
    // Dialog+ConstrainedBox 而非 AlertDialog：全局 dialogTheme 定宽
    // 420 会把左码右表单挤成竖排，截图形态需宽弹窗（同 global_action_sheet）
    final screen = MediaQuery.sizeOf(context);
    return Dialog(
      // 小边距：手机横屏逻辑宽有限，默认 inset 40+内边距 24 会把
      // 内容宽压到分栏断点以下，二维码被迫堆叠裁切（真机截图）
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 760,
          maxHeight: screen.height - 32,
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text('添加接口',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
              const SizedBox(height: 14),
              Flexible(
                child: SingleChildScrollView(
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      // 主人口径：手机竖屏如图一上下堆叠（二维码
                      // 居中放大 240），横屏如图二左右分栏（184
                      // 码+16 间距+表单最小约 240，内容宽 >=440）。
                      // 方向优先于宽度：竖屏再宽（平板）也堆叠，
                      // 横屏但内容太窄同样堆叠，整区可滚动不裁切
                      final landscape = screen.width > screen.height;
                      if (!landscape || constraints.maxWidth < 440) {
                        return Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Center(child: qrBoxOf(240)),
                            const SizedBox(height: 12),
                            right,
                          ],
                        );
                      }
                      return Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          qrBoxOf(184),
                          const SizedBox(width: 16),
                          Expanded(child: right),
                        ],
                      );
                    },
                  ),
                ),
              ),
              Align(
                alignment: Alignment.centerRight,
                child: DsFocusable(
                  showBadge: false,
                  borderRadius: 999,
                  onActivate: () => Get.back<void>(),
                  child: TextButton(
                    focusNode: _noFocus,
                    onPressed: () => Get.back<void>(),
                    child: const Text('关闭'),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 打开接口配置合并弹窗（源管理「添加接口」唯一入口）
Future<void> showInterfaceConfigDialog(
  BuildContext context, {
  required String initialVod,
  required String initialLive,
  required List<({String name, String url})> historyLive,
  required Future<String?> Function(String url) onConfirmVod,
  required Future<String?> Function(String url) onConfirmLive,
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => InterfaceConfigDialog(
      initialVod: initialVod,
      initialLive: initialLive,
      historyLive: historyLive,
      onConfirmVod: onConfirmVod,
      onConfirmLive: onConfirmLive,
    ),
  );
}
