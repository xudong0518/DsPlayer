import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:ds_player/pages/common/focus/ds_focusable.dart';
import 'package:ds_player/services/gateway/push_router.dart';
import 'package:ds_player/services/gateway/qr_setting_session.dart';
import 'package:ds_player/services/qjs_plugin/qjs_plugin_manager.dart'
    show LocalGatewayPort;
import 'package:ds_player/utils/app_background.dart';
import 'package:ds_player/utils/app_colors.dart';
import 'package:flutter/services.dart' show SystemUiOverlayStyle;
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';

/// 扫码添加接口页（设置→接口配置→扫码添加接口）：
/// 电视出二维码，手机扫码直达设定表单填接口地址，提交后电视弹
/// 预填确认表单（人工确认才落盘）。二维码带一次性 token
/// （5 分钟过期、消费/离页失效），倒计时到期可刷新。
/// 遥控全可达：进页首焦「关闭」，刷新二维码方向可达。
class QrSettingPage extends StatefulWidget {
  const QrSettingPage({super.key});

  @override
  State<QrSettingPage> createState() => _QrSettingPageState();
}

class _QrSettingPageState extends State<QrSettingPage> {
  final _session = QrSettingSession.instance;
  final _noFocus = FocusNode(canRequestFocus: false, skipTraversal: true);

  QrNetState _net = QrNetState.gatewayDown;
  String? _url;
  int _left = 0;
  Timer? _ticker;
  bool _closing = false;

  @override
  void initState() {
    super.initState();
    _session.revision.addListener(_onSessionChanged);
    _start();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      final left = _session.remainingSeconds();
      if (left != _left) setState(() => _left = left);
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _session.revision.removeListener(_onSessionChanged);
    // 离页即失效：二维码被截图转发也提交不了
    if (!_closing) _session.invalidate();
    _noFocus.dispose();
    super.dispose();
  }

  /// 手机提交成功（token 已消费）：自动关页，露出设置页的预填
  /// 确认表单（PendingSitePreset 事件驱动弹出）。
  void _onSessionChanged() {
    if (!mounted || _closing) return;
    if (_session.lastConsumed && !_session.isActive) {
      _closing = true;
      SmartDialog.showToast('已收到接口，请确认添加');
      Get.back<void>();
    }
  }

  Future<void> _start() async {
    final port = LocalGatewayPort.value;
    var onLan = false;
    try {
      final c = await Connectivity().checkConnectivity();
      onLan = c.contains(ConnectivityResult.wifi) ||
          c.contains(ConnectivityResult.ethernet);
    } catch (_) {
      // 连通性探测失败按无局域网处理，下方三态文案兜底不静默
    }
    final ip = await PushRouter.lanAddress();
    if (!mounted) return;
    final net = qrNetStateOf(port: port, onLan: onLan, ip: ip);
    setState(() {
      _net = net;
      if (net == QrNetState.ready) {
        final tok = _session.begin();
        _url = QrSettingSession.qrUrl(ip!, port!, tok);
        _left = _session.remainingSeconds();
      } else {
        _url = null;
        _left = 0;
      }
    });
  }

  String get _netHint => switch (_net) {
        QrNetState.ready => '手机与电视须连接同一 WiFi，扫码后填写接口地址提交，'
            '电视上确认后添加。',
        QrNetState.gatewayDown => '本地网关未就绪，请稍后点「刷新」重试；'
            '仍不行请重启应用。',
        QrNetState.noWifi => '电视未连接 WiFi/有线网络，手机扫码也连不上。'
            '请先把电视连上与手机相同的 WiFi，再点「刷新」。',
        QrNetState.noLanIp => '已连网但未取到局域网地址，请检查网络后点「刷新」。',
      };

  String get _countdown {
    if (_net != QrNetState.ready) return '';
    if (_left <= 0) return '二维码已过期，点「刷新二维码」重新生成';
    final m = _left ~/ 60;
    final s = (_left % 60).toString().padLeft(2, '0');
    return '二维码 $m:$s 后过期 · 一次性使用';
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final expired = _net == QrNetState.ready && _left <= 0;
    return Scaffold(
      backgroundColor: AppBackground.scaffoldColor,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        systemOverlayStyle: cs.brightness == Brightness.dark
            ? SystemUiOverlayStyle.light
            : SystemUiOverlayStyle.dark,
        title: const Text('扫码添加接口',
            style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
        centerTitle: true,
      ),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 16),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Container(
                  width: 240,
                  height: 240,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFFFFFF),
                    borderRadius: BorderRadius.circular(18),
                    boxShadow: AppColors.cardShadow,
                  ),
                  child: _url == null || expired
                      ? Center(
                          child: Text(
                            expired ? '二维码已过期' : '暂不可扫码',
                            style: const TextStyle(
                                fontSize: 15, color: Color(0xFF6B6860)),
                          ),
                        )
                      : QrImageView(
                          data: _url!,
                          version: QrVersions.auto,
                          backgroundColor: const Color(0xFFFFFFFF),
                        ),
                ),
                const SizedBox(height: 16),
                if (_url != null && !expired)
                  SelectableText(
                    _url!,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: AppColors.text1),
                  ),
                const SizedBox(height: 8),
                Text(
                  _netHint,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      fontSize: 12.5, height: 1.7, color: AppColors.text2),
                ),
                if (_countdown.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    _countdown,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                        fontSize: 12,
                        color: expired ? cs.error : AppColors.text3),
                  ),
                ],
                const SizedBox(height: 22),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    DsFocusable(
                      borderRadius: 999,
                      autofocus: true,
                      onActivate: () => Get.back<void>(),
                      child: FilledButton.icon(
                        focusNode: _noFocus,
                        onPressed: () => Get.back<void>(),
                        icon: const Icon(Icons.close_rounded, size: 18),
                        label: const Text('关闭'),
                      ),
                    ),
                    const SizedBox(width: 12),
                    DsFocusable(
                      borderRadius: 999,
                      showBadge: false,
                      onActivate: _start,
                      child: OutlinedButton.icon(
                        focusNode: _noFocus,
                        onPressed: _start,
                        icon: const Icon(Icons.refresh_rounded, size: 18),
                        label: const Text('刷新二维码'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
