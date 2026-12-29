/// 内置网盘登录弹窗（居中「选择登录方式」对话框，对照 1.4.0 模板）：
/// - 第一屏：标题「<网盘名> · 登录」+ 红色关闭叉 + 「选择登录方式」+
///   该家网盘支持的方式列表（网页登录 / 扫码登录 / 短信验证码 / 直填 Cookie ...，
///   右侧蓝色箭头）；方式优先从 pan-driver `/drives` 的 `loginModes` 动态取，
///   服务未就绪时回落静态登记表；
/// - 第二屏：选中方式后的表单 / 二维码 / 短信 / 验证码步骤，可「切换登录方式」返回；
/// - 已登录：直接展示账号状态与校验 / 重新登录 / 退出登录。
///
/// 登录状态机经 PanDriverClient 调本机 pan-driver 服务，网页步骤交给
/// PanWebLoginPage 采集。凭据只经 PanStore 落本机 setting box，不在 UI 明文展示、不写日志。
library;

import 'dart:async' show Timer, unawaited;

import 'package:ds_player/common/density.dart';
import 'package:ds_player/common/widgets/clearable_text_field.dart';
import 'package:ds_player/common/widgets/dialog_actions.dart';
import 'package:ds_player/pages/settings/pan/pan_login_controls.dart';
import 'package:ds_player/pages/settings/pan/pan_web_login_page.dart';
import 'package:ds_player/services/automation/ui_actions.dart';
import 'package:ds_player/services/log/log_level.dart' show LogLevel;
import 'package:ds_player/services/pan/pan_driver_adapter.dart'
    show isPanAuthError;
import 'package:ds_player/services/pan/pan_driver_bootstrap.dart';
import 'package:ds_player/services/pan/pan_driver_client.dart';
import 'package:ds_player/services/pan/pan_driver_guard.dart';
import 'package:ds_player/services/pan/pan_login_diag.dart';
import 'package:ds_player/services/pan/pan_provider.dart';
import 'package:ds_player/services/pan/pan_store.dart';
import 'package:ds_player/pages/common/focus/page_first_focus.dart';
import 'package:ds_player/utils/app_background.dart';
import 'package:ds_player/utils/app_colors.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';

/// 对照图里的蓝色箭头（与列表卡右侧箭头同色）
const _skyBlueDeep = Color(0xFF3B95EE);

/// 居中登录弹窗（原底部弹层 → 图1 形态）。返回时关闭对话框，
/// 与 Navigator.of(context).pop() 在弹窗内一致。
Future<void> showPanLoginDialog(BuildContext context, PanProvider provider) async {
  final brightness = Theme.of(context).colorScheme.brightness;
  await showDialog<void>(
    context: context,
    barrierColor: Colors.black.withValues(alpha: 0.38),
    builder: (dialogContext) {
      final cs = Theme.of(dialogContext).colorScheme;
      final mq = MediaQuery.of(dialogContext);
      return Dialog(
        backgroundColor:
            AppBackground.sheetColor(brightness) ?? cs.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        insetPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 24),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(Ds.r4),
        ),
        clipBehavior: Clip.antiAlias,
        child: ConstrainedBox(
          // 小屏（含键盘弹起）限高，内部自己滚，避免「弹窗不在屏幕内」
          constraints: BoxConstraints(
            maxHeight: mq.size.height * 0.82,
            minWidth: 0,
          ),
          child: AppBackground.glassDialog(
            dialogContext,
            // 弹层首焦：打开落首个登录方式/输入项（tvLike 门在组件内）
            PageFirstFocus(child: _PanLoginDialog(provider: provider)),
          ),
        ),
      );
    },
  );
}

/// 兼容旧入口名（本仓内已无调用点，保留避免三方扩展断裂）
Future<void> showPanLoginSheet(BuildContext context, PanProvider provider) =>
    showPanLoginDialog(context, provider);

class _PanLoginDialog extends StatefulWidget {
  const _PanLoginDialog({required this.provider});

  final PanProvider provider;

  @override
  State<_PanLoginDialog> createState() => _PanLoginDialogState();
}

class _PanLoginDialogState extends State<_PanLoginDialog> {
  final PanDriverClient _client = PanDriverClient.instance;
  final _mobileCtrl = TextEditingController();
  final _codeCtrl = TextEditingController();
  final _userCtrl = TextEditingController();
  final _passCtrl = TextEditingController();
  final _cookieCtrl = TextEditingController();
  final _tokenCtrl = TextEditingController();
  final _captchaCtrl = TextEditingController();

  late PanLoginKind _method;
  PanLoginStep? _step;
  Timer? _pollTimer;
  bool _showLoginForm = false;
  bool _busy = false;
  bool _obscurePass = true;
  bool _qrExpired = false;
  bool _polling = false;
  String _error = '';

  /// 图1 第一屏：选择登录方式；false = 已进入该方式的表单/步骤
  bool _selectingMethod = true;
  /// 登录方式（服务动态返回优先，失败回落静态登记）
  late List<PanLoginKind> _modes;
  bool _loadingModes = false;
  String _modesHint = '';
  /// 网盘驱动自愈：需要用户确认下载运行时 / 正在修复 / 修复阶段文案
  bool _needRuntime = false;
  bool _bootstrapping = false;
  String _bootstrapStage = '';

  @override
  void initState() {
    super.initState();
    PanStore.instance.ensureLoaded();
    _modes = List<PanLoginKind>.from(widget.provider.logins);
    _method = _modes.isNotEmpty ? _modes.first : PanLoginKind.web;
    _bindActions();
    unawaited(_loadModes());
  }

  /// 对齐 1.4.0 模板 `getSupportedModes`：从 pan-driver `/drives` 读该家
  /// 驱动真实支持的 loginModes；服务未就绪时保留静态登记并给一条轻提示，
  /// 不让弹窗卡在「正在获取登录方式」。
  Future<void> _loadModes() async {
    if (_loadingModes) return;
    setState(() {
      _loadingModes = true;
      _modesHint = '';
    });
    try {
      // 服务缺失是自愈窗口：缺驱动包/运行时则给一键修复（确认后市场安装）。
      // 不做这一步时，/drives 恒抛「未找到网盘驱动服务」，弹窗只能静态登记方式，
      // 点网页/扫码都拿不到服务返回的登录步骤（用户看到的「打不开」）。
      final boot = await PanDriverBootstrap.ensure();
      if (!mounted) return;
      _needRuntime = boot.needRuntime;
      if (!boot.ok) {
        setState(() {
          _loadingModes = false;
          _modesHint = boot.message;
        });
        return;
      }
      final drives = await _client.drives();
      PanDriverDrive? hit;
      for (final d in drives) {
        if (d.id == widget.provider.key) {
          hit = d;
          break;
        }
      }
      if (!mounted) return;
      if (hit == null) {
        setState(() {
          _loadingModes = false;
          _modesHint = '网盘服务未返回该驱动的登录方式，已显示本地登记方式';
        });
        return;
      }
      final modes = <PanLoginKind>[
        for (final m in hit.loginModes)
          if (PanLoginKind.fromMode(m) != null) PanLoginKind.fromMode(m)!,
      ];
      if (modes.isEmpty) {
        setState(() {
          _loadingModes = false;
          _modesHint = '网盘服务未返回该驱动的登录方式，已显示本地登记方式';
        });
        return;
      }
      setState(() {
        _modes = modes;
        _loadingModes = false;
        _modesHint = '';
        _needRuntime = false;
        if (!_modes.contains(_method)) _method = _modes.first;
      });
      _bindActions();
    } on PanDriverException catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingModes = false;
        _modesHint = '获取登录方式失败（网盘服务未就绪），已显示本地登记方式：'
            '${e.message.isNotEmpty ? e.message : '请启动网盘驱动'}';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loadingModes = false;
        _modesHint = '获取登录方式失败（网盘服务未就绪），已显示本地登记方式';
      });
    }
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _mobileCtrl.dispose();
    _codeCtrl.dispose();
    _userCtrl.dispose();
    _passCtrl.dispose();
    _cookieCtrl.dispose();
    _tokenCtrl.dispose();
    _captchaCtrl.dispose();
    UiActions.unbindOwner('pan_login');
    super.dispose();
  }

  void _bindActions() {
    final actions = <String, VoidCallback>{
      'pan.login.close': () => Navigator.of(context).maybePop(),
      'pan.login.primary': _onPrimaryAction,
      'pan.login.submit': _onPrimaryAction,
      'pan.login.verify': _verifyCurrent,
      'pan.login.relogin': _beginRelogin,
      'pan.login.restart': _backToMethods,
      'pan.login.fixdriver': () => unawaited(_fixDriver()),
      'pan.login.logout': () => unawaited(_confirmLogout()),
    };
    for (final m in _modes) {
      actions['pan.login.method.${m.name}'] = () => _selectMethod(m);
      actions['pan.login.mode.${m.name}'] = () => _selectMethod(m);
    }
    UiActions.bindScope('pan_login', actions);
  }

  PanLoginKind? _kindOfStep(String kind) {
    for (final m in PanLoginKind.values) {
      if (m.name == kind) return m;
    }
    return null;
  }

  PanAccount? get _currentAccount =>
      PanStore.instance.accountOf(widget.provider.key);

  void _onPrimaryAction() {
    if (_busy) return;
    final acc = _currentAccount;
    if (acc != null && acc.hasCredential && !_showLoginForm) {
      unawaited(_verifyAccount(acc));
      return;
    }
    final step = _step;
    if (step != null && step.isSms) {
      unawaited(_pollSms());
      return;
    }
    if (step != null && step.isCaptcha) {
      unawaited(_pollCaptcha());
      return;
    }
    unawaited(_start());
  }

  void _verifyCurrent() {
    final acc = _currentAccount;
    if (acc != null && acc.hasCredential && !_showLoginForm) {
      unawaited(_verifyAccount(acc));
    }
  }

  void _beginRelogin() {
    if (!mounted) return;
    setState(() {
      _showLoginForm = true;
      _selectingMethod = true;
      _step = null;
      _error = '';
      _qrExpired = false;
    });
  }

  /// 图1 第一屏点选方式 → **直接执行该方式**（不再落到图2 中转表单）。
  ///
  /// 网页 / 扫码无需输入：立即走 loginStart，web step 直接 push 网页登录页、
  /// qrcode step 直接在弹窗里显示二维码；服务未就绪则停在可见错误卡。
  /// 短信 / 密码 / Cookie / Token 需要输入，才进入该方式专属的输入表单。
  void _selectMethod(PanLoginKind m) {
    if (_busy) return;
    _pollTimer?.cancel();
    _pollTimer = null;
    _codeCtrl.clear();
    _captchaCtrl.clear();
    setState(() {
      _method = m;
      _selectingMethod = false;
      _step = null;
      _error = '';
      _qrExpired = false;
    });
    if (m == PanLoginKind.web || m == PanLoginKind.qrcode) {
      unawaited(_start());
    }
  }

  /// 第二屏「切换登录方式」回到第一屏
  void _backToMethods() {
    if (_busy) return;
    _pollTimer?.cancel();
    _pollTimer = null;
    setState(() {
      _selectingMethod = true;
      _step = null;
      _error = '';
      _qrExpired = false;
    });
  }

  String _modesText() => _modes.map((k) => k.shortLabel).join(' / ');

  /// 只要出现「驱动未就绪」类提示就给可操作出口，不再只留一句文字引导
  bool get _driverActionVisible =>
      _needRuntime ||
      _modesHint.isNotEmpty ||
      _error.contains('网盘驱动') ||
      _error.contains('Node.js');

  /// 用户点「一键安装并启动」：允许下载 nodejs 运行时（约 31MB），
  /// 完成后重新拉驱动元数据，弹窗即时切到真实支持的方式。
  Future<void> _fixDriver() async {
    if (_bootstrapping) return;
    setState(() {
      _bootstrapping = true;
      _bootstrapStage = '正在检查网盘驱动…';
    });
    final r = await PanDriverBootstrap.ensure(
      allowRuntimeDownload: true,
      onProgress: (s) {
        if (mounted) setState(() => _bootstrapStage = s);
      },
    );
    if (!mounted) return;
    setState(() {
      _bootstrapping = false;
      _bootstrapStage = r.message;
      _needRuntime = r.needRuntime;
      if (r.ok) {
        _modesHint = '';
        _error = '';
      } else {
        _modesHint = r.message;
      }
    });
    if (r.ok) await _loadModes();
  }

  /// 登录状态机启动前的前置：服务没就绪就别发起 loginStart，
  /// 否则网页登录会拿到空 descriptor、扫码登录拿不到二维码。
  Future<bool> _ensureDriverForStart() async {
    // 点方式即校验真实就绪：guard 用 /health + token 双检并在不健康时
    // 走完整自愈链；bootstrap 仅在失败后用于给出「缺运行时」等可读原因。
    // 避免假 running 或 token 未落盘时放行，让 loginStart 才抛错。
    final ready = await PanDriverGuard.ensureReady(force: true);
    if (ready) return true;
    final r = await PanDriverBootstrap.ensure();
    if (r.ok) return true;
    if (!mounted) return false;
    setState(() {
      _needRuntime = r.needRuntime;
      _modesHint = r.message;
      _error = r.message;
    });
    return false;
  }

  Widget _buildDriverFix(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 8, bottom: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_bootstrapStage.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(
                _bootstrapStage,
                style: TextStyle(fontSize: 11.5, color: AppColors.text3),
              ),
            ),
          FilledButton.icon(
            key: const ValueKey('pan_login_fix_driver'),
            onPressed: _bootstrapping ? null : () => unawaited(_fixDriver()),
            icon: _bootstrapping
                ? const SizedBox(
                    width: 15,
                    height: 15,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.build_outlined, size: 18),
            label: Text(_needRuntime
                ? '一键安装并启动（需下载约 31MB 运行时）'
                : '一键修复网盘驱动'),
            style: FilledButton.styleFrom(
              backgroundColor: cs.primary,
              shape: const StadiumBorder(),
              textStyle: const TextStyle(fontSize: 13.5),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _start() async {
    if (_busy) return;
    final input = <String, dynamic>{};
    switch (_method) {
      case PanLoginKind.web:
      case PanLoginKind.qrcode:
        break;
      case PanLoginKind.sms:
        final mobile = _mobileCtrl.text.trim();
        if (mobile.isEmpty) {
          SmartDialog.showToast('请输入手机号');
          return;
        }
        input['mobile'] = mobile;
      case PanLoginKind.password:
        final username = _userCtrl.text.trim();
        final password = _passCtrl.text;
        if (username.isEmpty || password.isEmpty) {
          SmartDialog.showToast('请输入账号和密码');
          return;
        }
        input['username'] = username;
        input['password'] = password;
      case PanLoginKind.cookie:
        final raw = _cookieCtrl.text.trim();
        if (raw.isEmpty) {
          SmartDialog.showToast('请粘贴 Cookie');
          return;
        }
        input['raw'] = raw;
      case PanLoginKind.token:
        final raw = _tokenCtrl.text.trim();
        if (raw.isEmpty) {
          SmartDialog.showToast('请粘贴 Token 凭据');
          return;
        }
        input['raw'] = raw;
    }
    _pollTimer?.cancel();
    _pollTimer = null;
    setState(() {
      _busy = true;
      _selectingMethod = false;
      _error = '';
      _step = null;
      _qrExpired = false;
    });
    try {
      // 网页/扫码/Cookie 等所有方式都依赖服务返回的 step；服务未就绪时
      // 先自愈，失败就停在可见错误卡（带一键修复），不再进入空白登录页。
      if (!await _ensureDriverForStart()) return;
      final step = await _client.loginStart(
        widget.provider.key,
        _method.mode,
        input: input,
      );
      if (!mounted) return;
      _handleStep(step);
    } on PanDriverException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message.isNotEmpty ? e.message : '登录失败，请稍后重试';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _error = '登录失败，请稍后重试');
    } finally {
      // 任何异常 / 超时 / 提前 return 都要归还 busy：`_selectMethod`、
      // `_backToMethods`、`_onPrimaryAction` 全被 `if (_busy) return` 挡住，
      // 一旦卡在 true，弹窗里所有按钮都变成「点了没反应」。
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pollFlow(String flowId, Map<String, dynamic> input) async {
    if (_busy || flowId.isEmpty) return;
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      final next = await _client.loginPoll(
        widget.provider.key,
        flowId,
        input: input,
      );
      if (!mounted) return;
      setState(() => _busy = false);
      _handleStep(next);
    } on PanDriverException catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = e.message.isNotEmpty ? e.message : '操作失败，请稍后重试';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = '操作失败，请稍后重试';
      });
    }
  }

  Future<void> _pollSms() async {
    final step = _step;
    if (step == null || !step.isSms || step.flowId.isEmpty) return;
    final code = _codeCtrl.text.trim();
    if (code.isEmpty) {
      SmartDialog.showToast('请输入短信验证码');
      return;
    }
    await _pollFlow(step.flowId, {'code': code});
  }

  Future<void> _pollCaptcha() async {
    final step = _step;
    if (step == null || !step.isCaptcha || step.flowId.isEmpty) return;
    final captcha = _captchaCtrl.text.trim();
    if (captcha.isEmpty) {
      SmartDialog.showToast('请输入验证码');
      return;
    }
    await _pollFlow(step.flowId, {'captcha': captcha});
  }

  Future<void> _resendSms() async {
    final step = _step;
    if (_busy || step == null || !step.isSms) return;
    if (_method == PanLoginKind.sms && _mobileCtrl.text.trim().isNotEmpty) {
      await _start();
      return;
    }
    if (step.flowId.isEmpty) return;
    await _pollFlow(step.flowId, {'resend': true});
  }

  PanLoginStep _mergeStep(PanLoginStep prev, PanLoginStep next) {
    return PanLoginStep(
      kind: next.kind,
      flowId: next.flowId.isNotEmpty ? next.flowId : prev.flowId,
      message: next.message.isNotEmpty ? next.message : prev.message,
      web: next.web ?? prev.web,
      credentials:
          next.credentials.isNotEmpty ? next.credentials : prev.credentials,
      accountName:
          next.accountName.isNotEmpty ? next.accountName : prev.accountName,
      mobile: next.mobile.isNotEmpty ? next.mobile : prev.mobile,
      content: next.content.isNotEmpty ? next.content : prev.content,
      image: next.image.isNotEmpty ? next.image : prev.image,
      expiresAt: next.expiresAt > 0 ? next.expiresAt : prev.expiresAt,
      pollMs: next.pollMs > 0 ? next.pollMs : prev.pollMs,
      pending: next.pending,
      raw: <String, dynamic>{...prev.raw, ...next.raw},
    );
  }

  void _handleStep(PanLoginStep step) {
    _pollTimer?.cancel();
    _pollTimer = null;
    if (!mounted) return;
    if (step.isDone) {
      _finishLogin(step);
      return;
    }
    if (step.isWeb) {
      setState(() {
        _step = null;
        _error = '';
        _qrExpired = false;
      });
      unawaited(_openWeb(step));
      return;
    }
    final kind = _kindOfStep(step.kind);
    if (kind != null && _modes.contains(kind)) {
      _method = kind;
      _selectingMethod = false;
    }
    final prev = _step;
    final next = prev != null && prev.kind == step.kind
        ? _mergeStep(prev, step)
        : step;
    setState(() {
      _step = next;
      _error = '';
      _qrExpired = false;
      _busy = false;
    });
    if (next.isQr) _scheduleQrPoll(next);
  }

  Future<void> _openWeb(PanLoginStep step) async {
    final web = step.web;
    if (web == null) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = '网页登录信息无效';
        });
      }
      return;
    }
    final webFlow = web['flowId'];
    final flowId = step.flowId.isNotEmpty
        ? step.flowId
        : (webFlow is String ? webFlow : '');
    if (!mounted) return;
    setState(() {
      _busy = true;
      _error = '';
    });
    // 打开 WebView 前确保：stdout 端口捕获 + env.PORT / TCP 探活回写 +
    // resolveEndpoint 跟随完成，校验 WebView URL 协议与本地端口一致。
    // 检查失败不跳转（避免把服务未就绪误报成 ERR_CONNECTION_REFUSED）。
    final rawUrl = web['url'] is String ? (web['url'] as String).trim() : '';
    PanLoginWebReport? report;
    try {
      report = await ensurePanWebLoginReady(
        rawUrl: rawUrl,
        client: _client,
        stage: '${widget.provider.name} 登录跳转前',
      );
    } catch (e) {
      panLoginLog('登录跳转前检查异常：$e', level: LogLevel.warn);
    }
    if (!mounted) return;
    if (report == null || !report.ok) {
      setState(() {
        _busy = false;
        _error = report == null
            ? '网盘驱动检查异常，请重试'
            : '网盘驱动尚未就绪：${report.error}';
      });
      return;
    }
    panLoginLog(
      '登录路由正常：drive=${widget.provider.key} '
      'endpoint=${report.state.endpointBaseUrl ?? '-'} '
      'port=${report.state.endpointPort ?? '-'} '
      'healthy=${report.healthy} webValid=${report.url.ok}',
    );
    final result = await Navigator.of(context).push<PanLoginStep>(
      MaterialPageRoute<PanLoginStep>(
        builder: (_) => PanWebLoginPage(
          provider: widget.provider,
          driveId: widget.provider.key,
          flowId: flowId,
          web: web,
          message: step.message,
          client: _client,
        ),
      ),
    );
    if (!mounted) return;
    setState(() => _busy = false);
    if (result == null) {
      setState(() => _error = '已取消网页登录');
      return;
    }
    _handleStep(result);
  }

  void _finishLogin(PanLoginStep step) {
    if (step.credentials.isEmpty) {
      if (mounted) {
        setState(() {
          _busy = false;
          _step = null;
          _error = '登录完成但未返回凭据，请重试';
        });
      }
      return;
    }
    PanStore.instance.saveLogin(
      widget.provider.key,
      credentials: step.credentials,
      displayName: step.accountName,
    );
    if (!mounted) return;
    Navigator.of(context).pop();
    SmartDialog.showToast('${widget.provider.name}登录成功');
  }

  void _scheduleQrPoll(PanLoginStep step) {
    _pollTimer?.cancel();
    _pollTimer = null;
    if (!mounted) return;
    final flowId = step.flowId;
    if (flowId.isEmpty) return;
    var delayMs = step.pollMs.clamp(1000, 10000);
    final exp = step.expiresAt;
    if (exp > 0) {
      final left = exp - DateTime.now().millisecondsSinceEpoch;
      if (left <= 0) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _step?.flowId == flowId && _step?.isQr == true) {
            setState(() {
              _qrExpired = true;
              _error = '二维码已过期，请重新获取';
            });
          }
        });
        return;
      }
      if (left < delayMs) delayMs = left;
    }
    _pollTimer = Timer(Duration(milliseconds: delayMs), () {
      unawaited(_pollQr(flowId));
    });
  }

  Future<void> _pollQr(String flowId) async {
    if (!mounted || _polling) return;
    final step = _step;
    if (step == null || !step.isQr || step.flowId != flowId) return;
    if (step.expiresAt > 0 &&
        DateTime.now().millisecondsSinceEpoch >= step.expiresAt) {
      setState(() {
        _qrExpired = true;
        _error = '二维码已过期，请重新获取';
      });
      return;
    }
    _polling = true;
    try {
      final next = await _client.loginPoll(widget.provider.key, flowId);
      _polling = false;
      if (!mounted) return;
      final cur = _step;
      if (cur == null || !cur.isQr || cur.flowId != flowId) return;
      _handleStep(next);
    } on PanDriverException catch (e) {
      _polling = false;
      if (!mounted) return;
      final cur = _step;
      if (cur == null || !cur.isQr || cur.flowId != flowId) return;
      final expired = e.code == 'flow_expired' ||
          e.code == 'qr_expired' ||
          e.message.contains('过期');
      setState(() {
        _qrExpired = expired || _qrExpired;
        _error = e.message.isNotEmpty ? e.message : '二维码已过期，请重新获取';
      });
      if (!expired && cur.isQr) _scheduleQrPoll(cur);
    } catch (_) {
      _polling = false;
      if (!mounted) return;
      final cur = _step;
      if (cur == null || !cur.isQr || cur.flowId != flowId) return;
      setState(() => _error = '二维码状态查询失败，请点击「刷新二维码」重试');
      if (cur.isQr) _scheduleQrPoll(cur);
    }
  }

  Future<void> _verifyAccount(PanAccount account) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      final res = await _client.probe(widget.provider.key, account.auth);
      if (!mounted) return;
      if (res.ok) {
        PanStore.instance.markChecked(
          widget.provider.key,
          authPatch: res.authPatch.isEmpty ? null : res.authPatch,
          displayName: res.accountName,
        );
        setState(() => _busy = false);
        SmartDialog.showToast('登录状态有效');
      } else {
        PanStore.instance.setInvalid(widget.provider.key, true);
        setState(() {
          _busy = false;
          _error = '登录已失效，请重新登录';
        });
      }
    } on PanDriverException catch (e) {
      if (!mounted) return;
      if (isPanAuthError(e)) {
        PanStore.instance.setInvalid(widget.provider.key, true);
      }
      setState(() {
        _busy = false;
        _error = e.message.isNotEmpty ? e.message : '校验失败，请稍后重试';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = '校验失败，请稍后重试';
      });
    }
  }

  Future<void> _confirmLogout() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('退出登录'),
        content: Text('确定退出「${widget.provider.name}」登录？本机保存的该网盘凭据将被清除。'),
        actions: [
          dialogActionRow([
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('退出'),
            ),
          ]),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    PanStore.instance.removeAccount(widget.provider.key);
    Navigator.of(context).pop();
    SmartDialog.showToast('已退出登录');
  }

  Widget _buildAccountView(BuildContext context, PanAccount account) {
    final cs = Theme.of(context).colorScheme;
    final ok = !account.invalid;
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        16,
        4,
        16,
        20 + MediaQuery.paddingOf(context).bottom,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: cs.surface,
              borderRadius: BorderRadius.circular(12),
              border: AppColors.cardBorder,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      ok ? Icons.verified_user_outlined : Icons.error_outline,
                      size: 18,
                      color: ok ? AppColors.success : AppColors.danger,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        ok ? '账号登录状态正常' : '登录已失效，请重新登录',
                        style: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                panLoginInfoRow(
                  '账号',
                  account.user.isNotEmpty ? account.user : '已登录（未返回账号名）',
                ),
                const SizedBox(height: 6),
                panLoginInfoRow('登录方式', _modesText()),
                if (account.checkedAt > 0) ...[
                  const SizedBox(height: 6),
                  panLoginInfoRow('最近校验', panLoginFormatTime(account.checkedAt)),
                ],
                const SizedBox(height: 8),
                Text(
                  '凭据仅保存在本机，不会上传或展示。',
                  style: TextStyle(fontSize: 11.5, color: AppColors.text3),
                ),
              ],
            ),
          ),
          if (_error.isNotEmpty) ...[
            const SizedBox(height: 12),
            panLoginBanner(
              context,
              Icons.error_outline,
              _error,
              color: AppColors.danger,
            ),
          ],
          const SizedBox(height: 16),
          SizedBox(
            height: 44,
            child: FilledButton.icon(
              onPressed: _busy ? null : () => unawaited(_verifyAccount(account)),
              icon: const Icon(Icons.fact_check_outlined, size: 18),
              label: const Text('重新验证'),
              style: FilledButton.styleFrom(
                shape: const StadiumBorder(),
                textStyle: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: 44,
            child: OutlinedButton.icon(
              onPressed: _busy ? null : _beginRelogin,
              icon: const Icon(Icons.login_outlined, size: 18),
              label: const Text('重新登录 / 更换账号'),
              style: OutlinedButton.styleFrom(
                shape: const StadiumBorder(),
                textStyle: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: 44,
            child: OutlinedButton.icon(
              onPressed: _busy ? null : () => unawaited(_confirmLogout()),
              icon: const Icon(Icons.logout, size: 18),
              label: const Text('退出登录'),
              style: OutlinedButton.styleFrom(
                foregroundColor: AppColors.danger,
                side: BorderSide(
                  color: AppColors.danger.withValues(alpha: 0.5),
                ),
                shape: const StadiumBorder(),
                textStyle: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _buildMethodForm(BuildContext context) {
    final busy = _busy;
    switch (_method) {
      // 网页 / 扫码在图1 点选时已自动 loginStart，这里只留一个轻量加载态；
      // 不再出现图2 那种「说明 + 打开登录页 / 获取二维码」中转按钮。
      case PanLoginKind.web:
      case PanLoginKind.qrcode:
        return [
          if (_error.isEmpty && (_step == null || !_step!.isQr))
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 18),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: 10),
                  Text(
                    _method == PanLoginKind.web
                        ? '正在打开官方登录页…'
                        : '正在获取登录二维码…',
                    style: panLoginHintStyle(),
                  ),
                ],
              ),
            ),
        ];
      case PanLoginKind.sms:
        return [
          Text(
            '输入手机号获取短信验证码，再填写验证码完成登录。',
            style: panLoginHintStyle(),
          ),
          const SizedBox(height: 12),
          panLoginField(
            context: context,
            controller: _mobileCtrl,
            label: '手机号',
            hint: '请输入手机号',
            keyboardType: TextInputType.phone,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => unawaited(_start()),
          ),
          panLoginPrimaryButton(
            label: '获取验证码',
            icon: Icons.sms_outlined,
            onPressed: busy ? null : () => unawaited(_start()),
          ),
        ];
      case PanLoginKind.password:
        return [
          panLoginField(
            context: context,
            controller: _userCtrl,
            label: '账号',
            hint: '手机号 / 账号',
            textInputAction: TextInputAction.next,
          ),
          panLoginField(
            context: context,
            controller: _passCtrl,
            label: '密码',
            hint: '请输入密码',
            obscure: _obscurePass,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => unawaited(_start()),
            suffixIcon: IconButton(
              tooltip: _obscurePass ? '显示密码' : '隐藏密码',
              icon: Icon(
                _obscurePass
                    ? Icons.visibility_outlined
                    : Icons.visibility_off_outlined,
                size: 18,
              ),
              onPressed: () => setState(() => _obscurePass = !_obscurePass),
            ),
          ),
          panLoginPrimaryButton(
            label: '登录',
            icon: Icons.login,
            onPressed: busy ? null : () => unawaited(_start()),
          ),
        ];
      case PanLoginKind.cookie:
        return [
          Text(
            '从已登录的浏览器复制 Cookie 粘贴到下方，仅保存在本机。',
            style: panLoginHintStyle(),
          ),
          const SizedBox(height: 12),
          panLoginField(
            context: context,
            controller: _cookieCtrl,
            label: 'Cookie',
            hint: 'name=value; name2=value2',
            maxLines: 4,
            minLines: 3,
            keyboardType: TextInputType.multiline,
            textInputAction: TextInputAction.newline,
          ),
          panLoginPrimaryButton(
            label: '登录',
            icon: Icons.login,
            onPressed: busy ? null : () => unawaited(_start()),
          ),
        ];
      case PanLoginKind.token:
        return [
          Text(
            '粘贴对应网盘的 Token / 凭据内容，仅保存在本机。',
            style: panLoginHintStyle(),
          ),
          const SizedBox(height: 12),
          panLoginField(
            context: context,
            controller: _tokenCtrl,
            label: 'Token / 凭据',
            hint: panLoginTokenHint(widget.provider.key),
            maxLines: 4,
            minLines: 3,
            keyboardType: TextInputType.multiline,
            textInputAction: TextInputAction.newline,
          ),
          panLoginPrimaryButton(
            label: '登录',
            icon: Icons.login,
            onPressed: busy ? null : () => unawaited(_start()),
          ),
        ];
    }
  }

  Widget _buildLoginForm(BuildContext context, PanAccount? account) {
    final step = _step;
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        16,
        2,
        16,
        20 + MediaQuery.paddingOf(context).bottom,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 第二屏回第一屏（模板「切换登录方式」）
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: _busy ? null : _backToMethods,
              icon: const Icon(Icons.arrow_back_ios_new, size: 14),
              label: const Text('切换登录方式', style: TextStyle(fontSize: 12.5)),
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                padding: const EdgeInsets.symmetric(horizontal: 4),
              ),
            ),
          ),
          const SizedBox(height: 4),
          if (account != null && account.invalid) ...[
            panLoginBanner(
              context,
              Icons.warning_amber_outlined,
              '该账号登录已失效，请重新登录。',
              color: AppColors.warning,
            ),
            const SizedBox(height: 12),
          ],
          // 图2 的 chips 中转已下线：方式只能从图1「选择登录方式」切换，
          // 点图1 某一项直接执行对应登录，不再落到网页方式的表单屏。
          if (_error.isNotEmpty) ...[
            panLoginBanner(
              context,
              Icons.error_outline,
              _error,
              color: AppColors.danger,
            ),
            const SizedBox(height: 12),
          ],
          if (_driverActionVisible) ...[
            _buildDriverFix(context),
            const SizedBox(height: 12),
          ],
          if (step != null && step.isSms)
            _buildSmsStep(context, step)
          else if (step != null && step.isCaptcha)
            _buildCaptchaStep(context, step)
          else ...[
            ..._buildMethodForm(context),
            if (step != null && step.isQr)
              _buildQrCard(context, step)
            else if (step != null &&
                step.isPassword &&
                step.message.isNotEmpty) ...[
              const SizedBox(height: 12),
              panLoginBanner(context, Icons.info_outline, step.message),
            ],
          ],
        ],
      ),
    );
  }

  Widget _buildQrCard(BuildContext context, PanLoginStep step) {
    final expired = _qrExpired ||
        (step.expiresAt > 0 &&
            DateTime.now().millisecondsSinceEpoch >= step.expiresAt);
    final hasData = step.content.isNotEmpty;
    final status = expired
        ? '二维码已过期，请重新获取'
        : (step.message.isNotEmpty
            ? step.message
            : (hasData ? '请使用对应 App 扫码登录' : '正在获取二维码…'));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (hasData)
          Center(
            child: Opacity(
              opacity: expired ? 0.25 : 1,
              child: Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: QrImageView(
                  data: step.content,
                  version: QrVersions.auto,
                  size: 180,
                  backgroundColor: const Color(0xFFFFFFFF),
                ),
              ),
            ),
          ),
        const SizedBox(height: 10),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (!expired) ...[
              const SizedBox(
                width: 13,
                height: 13,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(width: 8),
            ],
            Flexible(
              child: Text(
                status,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13,
                  color: expired ? AppColors.danger : AppColors.text2,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        panLoginPrimaryButton(
          label: expired ? '重新获取二维码' : '刷新二维码',
          icon: Icons.refresh,
          onPressed: _busy ? null : () => unawaited(_start()),
        ),
      ],
    );
  }

  Widget _buildSmsStep(BuildContext context, PanLoginStep step) {
    final cs = Theme.of(context).colorScheme;
    final mobile = step.mobile.isNotEmpty
        ? step.mobile
        : panLoginMaskMobile(_mobileCtrl.text.trim());
    final tip = step.message.isNotEmpty
        ? '验证码已发送至 ${mobile.isEmpty ? '绑定手机号' : mobile} · ${step.message}'
        : '验证码已发送至 ${mobile.isEmpty ? '绑定手机号' : mobile}';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Icon(Icons.sms_outlined, size: 18, color: cs.primary),
            const SizedBox(width: 8),
            const Expanded(
              child: Text(
                '短信验证',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
              ),
            ),
            if (_method == PanLoginKind.sms)
              TextButton(
                onPressed: _busy
                    ? null
                    : () {
                        _codeCtrl.clear();
                        setState(() {
                          _step = null;
                          _error = '';
                        });
                      },
                child: const Text('更换手机号'),
              ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          tip,
          style: TextStyle(
            fontSize: 12.5,
            height: 1.35,
            color: AppColors.text2,
          ),
        ),
        const SizedBox(height: 12),
        ClearableTextField(
          controller: _codeCtrl,
          keyboardType: TextInputType.number,
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => unawaited(_pollSms()),
          clearIconColor: AppColors.danger,
          clearIconSize: 20,
          style: const TextStyle(fontSize: 14),
          decoration: panLoginInputDeco(cs, hint: '请输入短信验证码'),
        ),
        const SizedBox(height: 12),
        panLoginPrimaryButton(
          label: '验证并登录',
          icon: Icons.login,
          onPressed: _busy ? null : () => unawaited(_pollSms()),
        ),
        const SizedBox(height: 4),
        Align(
          alignment: Alignment.center,
          child: TextButton(
            onPressed: _busy ? null : () => unawaited(_resendSms()),
            child: const Text('重新发送验证码', style: TextStyle(fontSize: 13)),
          ),
        ),
      ],
    );
  }

  Widget _buildCaptchaStep(BuildContext context, PanLoginStep step) {
    final cs = Theme.of(context).colorScheme;
    final image = panLoginCaptchaImage(step);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (step.message.isNotEmpty) ...[
          Text(
            step.message,
            style: TextStyle(
              fontSize: 13,
              height: 1.4,
              color: AppColors.text2,
            ),
          ),
          const SizedBox(height: 10),
        ],
        if (image != null) ...[
          Center(child: image),
          const SizedBox(height: 10),
        ],
        ClearableTextField(
          controller: _captchaCtrl,
          keyboardType: TextInputType.text,
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => unawaited(_pollCaptcha()),
          clearIconColor: AppColors.danger,
          clearIconSize: 20,
          style: const TextStyle(fontSize: 14),
          decoration: panLoginInputDeco(cs, hint: '请输入图片验证码'),
        ),
        const SizedBox(height: 12),
        panLoginPrimaryButton(
          label: '提交验证',
          icon: Icons.verified_outlined,
          onPressed: _busy ? null : () => unawaited(_pollCaptcha()),
        ),
      ],
    );
  }

  /// 图1 第一屏：「选择登录方式」+ 蓝色箭头方式行（内容高度自适应，弹窗不铺满屏）
  Widget _buildMethodList(BuildContext context, PanAccount? account) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        20,
        2,
        20,
        18 + MediaQuery.paddingOf(context).bottom,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (account != null && account.invalid) ...[
            panLoginBanner(
              context,
              Icons.warning_amber_outlined,
              '该账号登录已失效，请重新登录。',
              color: AppColors.warning,
            ),
            const SizedBox(height: 10),
          ],
          Text(
            '选择登录方式',
            style: TextStyle(fontSize: 13, color: AppColors.text3),
          ),
          const SizedBox(height: 4),
          if (_loadingModes)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 14),
              child: Center(
                child: SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            ),
          if (_modesHint.isNotEmpty) ...[
            const SizedBox(height: 8),
            panLoginBanner(context, Icons.info_outline, _modesHint,
                color: cs.primary),
            const SizedBox(height: 4),
          ],
          // 图1 保持干净（标题 + 选择登录方式 + 方式行）；服务未就绪的
          // 「一键修复」放到点方式后的错误卡里，不改变图1 形态。
          for (final m in _modes)
            InkWell(
              key: ValueKey('pan_login_mode_${m.name}'),
              borderRadius: BorderRadius.circular(8),
              onTap: _busy ? null : () => _selectMethod(m),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 14),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        m.label,
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w500,
                          color: AppColors.text1,
                        ),
                      ),
                    ),
                    const Icon(
                      Icons.chevron_right,
                      size: 26,
                      color: _skyBlueDeep,
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.provider;
    return Obx(() {
      // 同步段读取 Rx：accounts 映射变化自动刷新账号视图
      final account = PanStore.instance.accounts[p.key];
      final logged = account != null && account.hasCredential;
      final showAccount = logged && !_showLoginForm;
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 18, 10, 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '${p.name} · 登录',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 19,
                      fontWeight: FontWeight.w700,
                      color: AppColors.text1,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: '关闭',
                  visualDensity: VisualDensity.compact,
                  onPressed: () => Navigator.of(context).pop(),
                  icon: Icon(
                    Icons.close,
                    size: 26,
                    color: AppColors.danger,
                  ),
                ),
              ],
            ),
          ),
          if (_busy) const LinearProgressIndicator(minHeight: 2),
          Flexible(
            child: showAccount
                ? _buildAccountView(context, account)
                : (_selectingMethod
                    ? _buildMethodList(context, account)
                    : _buildLoginForm(context, account)),
          ),
        ],
      );
    });
  }
}
