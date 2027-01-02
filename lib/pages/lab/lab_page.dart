import 'dart:async' show unawaited;
import 'dart:convert' show utf8;
import 'dart:io' show HttpClient, Platform;

import 'package:ds_player/app/catalog.dart' show ProCatalog;
import 'package:ds_player/common/widgets/clearable_text_field.dart';
import 'package:ds_player/pages/browser/browser_controller.dart'
    show BrowserController;
import 'package:ds_player/pages/common/focus/ds_focusable.dart'
    show DsFocusable;
import 'package:ds_player/pages/lab/lab_sniff_page.dart' show LabSniffPageArgs;
import 'package:ds_player/pages/shell/shell_page.dart' show ShellController;
import 'package:ds_player/pages/sniff/sniff_runner.dart'
    show SniffRunner, SniffOutcome;
import 'package:ds_player/pages/vod/widgets/push_sheet.dart'
    show pushContentViaAgent;
import 'package:ds_player/plugin/player_kernel/hdr_detect.dart';
import 'package:ds_player/plugin/player_kernel/utils/fullscreen.dart'
    show applyUiFormOrientation;
import 'package:ds_player/router/app_pages.dart';
import 'package:ds_player/services/automation/ui_actions.dart';
import 'package:ds_player/utils/app_colors.dart';
import 'package:ds_player/utils/platform_utils.dart';
import 'package:ds_player/utils/storage_pref.dart';
import 'package:ds_player/utils/theme_utils.dart' show ThemeUtils;
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart';
import 'package:material_ui/material_ui.dart';

/// 实验室（2026-10-13 用户需求）：孵化中功能的收口页——
/// ① 浏览器自动嗅探（v1.3.10 对照：开关 + 网址直达首页浏览器自动嗅探，
///    嗅到候选工具栏亮数字红点，可推送播放）；
/// ② 源代理设置（v1.3.10 对照：Clash 订阅添加/切换 + 源白名单分流）；
/// ③ 朗读音色包（v1.3.10 对照：内置微软 Edge 精选音色批量导入 + 已有包管理）；
/// ④ 网盘管理（v1.3.10 对照：内置网盘 17 家登录/分享接管 + 自建网盘
///    WebDAV / Alist / Emby 三协议账号添加与连接测试）；
/// ⑤ 编程测试（自「我的」页迁入，TV 拦截随迁）；
/// ⑥ Linux 沙盒（PRoot，Android 专用，沙盒环境安装/快速命令/服务注册）；
/// ⑦ py 源管理（2026-10-20 用户需求：自「我的」页迁入，孵化能力收口）；
/// ⑧ 壳转 T4 服务（选中源打包成标准 T4 接口）；
/// ⑨ 嗅探测试（输入任意网址跑全链嗅探提取直链，直链可直接「播放」——
///    取巧复用点播页推送链 pushContentViaAgent：push_agent 源直达详情页自动播）。
/// 卡片顺序由用户拍板定稿（2026-10-20）：编程测试→Linux 沙盒→py 源管理
/// →壳转 T4→嗅探测试；v1.3.10 对照新增三张卡置顶（自动嗅探/源代理/音色包），
/// 网盘管理按用户要求（2026-12-24）移到实验室最下面。
/// 本页同时作为常驻底部导航 tab（`showLabTab`，默认关）与路由页
/// `Routes.lab` 存在——tab 形态下由壳提供底栏，路由形态下自带 AppBar 返回。
/// ⑩ 强制 TV 模式（遥控基建）：手机上按电视遥控口径走焦点测试，桌面
/// 隐藏（桌面走 tvLike 对齐 TV，不需要也不生效）。
/// UiActions id：lab.autosniff / lab.autosniff.toggle / lab.proxy /
/// lab.voicepack / lab.pan / lab.sniff / lab.playground / lab.sandbox /
/// lab.pysources / lab.t4 / lab.forcetv.toggle
class LabPage extends StatefulWidget {
  const LabPage({super.key});

  @override
  State<LabPage> createState() => _LabPageState();
}

class _LabPageState extends State<LabPage> {
  final _urlCtrl = TextEditingController();

  /// 浏览器自动嗅探卡的网址输入（与下方「嗅探测试」互不干扰）
  final _browserUrlCtrl = TextEditingController();
  final _hdrCtrl = TextEditingController();
  String _hdrResult = '';
  bool _hdrAuto = Pref.hdrAutoDirect;
  bool _sniffing = false;
  SniffOutcome? _outcome;

  /// 嗅探模式（2026-10-17 用户需求）：后台 = 屏外自动嗅探（原有行为）；
  /// 前台 = 打开可交互 WebView，用户手动点播放触发资源后再取回直链
  /// （应对站长给播放器加密、必须真人点击才加载流的站）
  bool _foreground = Pref.labSniffForeground;

  /// 浏览器自动嗅探总开关（v1.3.10 对照；与 Pref 双写）
  bool _autoSniff = Pref.browserAutoSniff;

  /// 强制 TV 模式开关（与 Pref 双写；setter 内已双写 PlatformUtils
  /// 镜像，切换即时生效，重启由 main 回填同样生效）
  bool _forceTv = Pref.forceTvMode;

  @override
  void initState() {
    super.initState();
    UiActions.bindScope('lab', {
      'lab.autosniff': _startBrowserSniff,
      'lab.autosniff.toggle': () => _setAutoSniff(!_autoSniff),
      'lab.proxy': _openSourceProxy,
      'lab.voicepack': _openVoicePack,
      'lab.pan': _openPanManage,
      'lab.sniff': _startSniff,
      'lab.sniff.foreground': () => _setForeground(true),
      'lab.sniff.background': () => _setForeground(false),
      'lab.playground': _openPlayground,
      'lab.sandbox': _openSandbox,
      'lab.pysources': _openPySources,
      'lab.t4': _openShellT4,
      'lab.forcetv.toggle': () => _setForceTv(!_forceTv),
    });
    // 剪贴板预填：恰为 http(s) 链接时省一次粘贴（push_sheet 同款语义）
    () async {
      try {
        final clip = await Clipboard.getData(Clipboard.kTextPlain);
        final text = clip?.text?.trim() ?? '';
        if (text.startsWith('http://') || text.startsWith('https://')) {
          _urlCtrl.text = text;
          _browserUrlCtrl.text = text;
        }
      } catch (_) {}
    }();
  }

  @override
  void dispose() {
    UiActions.unbindOwner('lab');
    _urlCtrl.dispose();
    _browserUrlCtrl.dispose();
    _hdrCtrl.dispose();
    super.dispose();
  }

  /// 切换浏览器自动嗅探开关并落盘（通知已挂载的首页浏览器即时刷新）
  void _setAutoSniff(bool v) {
    if (_autoSniff == v) return;
    setState(() => _autoSniff = v);
    unawaited(Pref.setBrowserAutoSniff(v));
    if (Get.isRegistered<BrowserController>()) {
      Get.find<BrowserController>().notifyAutoSniffChanged();
    }
    SmartDialog.showToast(v ? '已开启浏览器自动嗅探' : '已关闭浏览器自动嗅探');
  }

  /// 切换强制 TV 模式并即时生效：落盘（setter 双写 PlatformUtils
  /// 镜像 + 焦点高亮策略）→ 方向锁按新形态重算（界面模式 auto 时
  /// 强制 TV=横屏、关=回竖屏；手动选过竖/横屏则尊重手动值）→
  /// bumpRevision 全树重建刷新各页形态分叉（isTv 是普通 bool 读，
  /// 不重建已构建页面不会自己变）。真 TV 上开关无副作用（原生判定
  /// 本就 true，关掉也仍是 TV）。
  void _setForceTv(bool v) {
    if (_forceTv == v) return;
    setState(() => _forceTv = v);
    Pref.forceTvMode = v;
    applyUiFormOrientation();
    ThemeUtils.bumpRevision();
    SmartDialog.showToast(
      v ? '已开启强制 TV 模式（即时生效）' : '已关闭强制 TV 模式，恢复自动判定',
    );
  }

  /// 浏览器自动嗅探：网址交给首页浏览器打开（必要时切到浏览器模式与首页
  /// tab），自动嗅探钩子在页面里运行，嗅到候选工具栏亮数字红点
  Future<void> _startBrowserSniff() async {
    final url = _browserUrlCtrl.text.trim();
    if (url.isEmpty) {
      SmartDialog.showToast('请先输入网址');
      return;
    }
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      SmartDialog.showToast('请输入完整网址（http/https）');
      return;
    }
    if (!Pref.browserAutoSniff) {
      if (mounted) setState(() => _autoSniff = true);
      await Pref.setBrowserAutoSniff(true);
      if (Get.isRegistered<BrowserController>()) {
        Get.find<BrowserController>().notifyAutoSniffChanged();
      }
    }
    // 自动嗅探挂在首页浏览器上：首页不是浏览器模式时自动切换
    ProCatalog.setHomeSourceMode(ProCatalog.homeSourceModeBrowser);
    final browser = Get.isRegistered<BrowserController>()
        ? Get.find<BrowserController>()
        : Get.put(BrowserController(), permanent: true);
    // 新标签打开目标页（标签满则回退当前标签）
    if (browser.newTab(url: url, activate: true) == null) {
      browser.openInCurrentTab(url);
    }
    if (Get.isRegistered<ShellController>()) {
      final shell = ShellController.to;
      if (!shell.showHomeTab.value) {
        shell.showHomeTab.value = true;
        Pref.showHomeTab = true;
      }
      // 压栈路由形态的实验室页先退回壳根路由，否则切 tab 看不到首页
      Get.until((route) => route.isFirst);
      shell.switchToId('nav.home');
      if (mounted) {
        SmartDialog.showToast('已打开首页浏览器，嗅到资源将亮数字红点');
      }
    } else {
      Get.until((route) => route.isFirst);
    }
  }

  void _openSourceProxy() => Get.toNamed<void>(Routes.sourceProxy);

  void _openVoicePack() => Get.toNamed<void>(Routes.voicePack);

  void _openPanManage() => Get.toNamed<void>(Routes.panManage);

  /// 切换嗅探模式并落盘（重进实验室页保持用户上次选择）
  void _setForeground(bool fg) {
    if (_foreground == fg) return;
    setState(() => _foreground = fg);
    unawaited(Pref.setLabSniffForeground(fg));
  }

  Future<void> _startSniff() async {
    final url = _urlCtrl.text.trim();
    if (url.isEmpty) {
      SmartDialog.showToast('请先输入网址');
      return;
    }
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      SmartDialog.showToast('请输入完整网址（http/https）');
      return;
    }
    // 前台模式：不在这里嗅，打开可交互 WebView 让用户自己点播放触发
    // 资源加载，再由页面内「取回直链」结算（2026-10-17 用户需求）
    if (_foreground) {
      Get.toNamed(Routes.labSniff, arguments: LabSniffPageArgs(url: url));
      return;
    }
    setState(() {
      _sniffing = true;
      _outcome = null;
    });
    final outcome = await SniffRunner.webSniff(
      url,
      timeoutMs: Pref.snifferTimeoutMs,
      autoRetry: false,
    );
    if (!mounted) return;
    setState(() {
      _sniffing = false;
      _outcome = outcome;
    });
    if (outcome == null || !outcome.isHit) {
      SmartDialog.showToast('未嗅探到直链');
    }
  }

  void _playOutcome(String url) {
    // 推送链复用（用户拍板取巧）：push_agent 源详情页直达自动播，
    // 退出播放回实验室页（本页在路由栈下方）
    pushContentViaAgent(url);
  }

  void _openPlayground() {
    if (PlatformUtils.isTv) {
      SmartDialog.showToast('编程调试请在触屏设备使用');
      return;
    }
    Get.toNamed(Routes.workspace);
  }

  /// ④ Linux 沙盒（Android 专用：桌面有真环境；TV 无键鼠不适合运维型
  /// 操作，同编程调试拦截口径）
  void _openSandbox() {
    if (!Platform.isAndroid) return;
    if (PlatformUtils.isTv) {
      SmartDialog.showToast('Linux 沙盒请在触屏设备使用');
      return;
    }
    Get.toNamed(Routes.sandbox);
  }

  /// ③ py 源管理（2026-10-20 自「我的」页迁入实验室）：在线源缓存清理 +
  /// 本地源导入/编辑/批量设置。全形态可达（源管理是纯列表操作，TV 可用）
  void _openPySources() => Get.toNamed(Routes.pySources);

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    // 底部垫系统导航栏 inset（三大金刚虚拟键机型，2026-10-17 全仓排查）
    final safeBottom = MediaQuery.paddingOf(context).bottom;
    return Scaffold(
      // AppBar 默认按 ModalRoute.canPop 决定是否显返回键：常驻 tab 形态
      // （壳内根路由）无返回键、路由形态（Routes.lab）自动带返回键。
      // titleSpacing 必须显式 16：主题 appBarTheme 设的是 0（给自定义顶栏
      // 页面让位），全仓页面统一在各自 AppBar 覆盖，漏写标题会贴左缘
      // 被裁切（与书架页同款口径）
      appBar: AppBar(
        titleSpacing: 16,
        title: const Text('实验室'),
      ),
      body: ListView(
        padding: EdgeInsets.fromLTRB(12, 12, 12, 24 + safeBottom),
        children: [
          _banner(cs),
          // 强制 TV 模式置顶（遥控测试入口）；桌面隐藏——桌面走 tvLike
          // 对齐 TV 且 isTv 汇口排除强制开关，显示了也无效
          if (!PlatformUtils.isDesktop) ...[
            const SizedBox(height: 8),
            _forceTvCard(cs),
          ],
          const SizedBox(height: 8),
          // v1.3.10 对照新增：浏览器自动嗅探 → 源代理设置 → 朗读音色包
          _autoSniffCard(cs),
          const SizedBox(height: 8),
          _proxyCard(cs),
          const SizedBox(height: 8),
          _voicePackCard(cs),
          const SizedBox(height: 8),
          // 卡片顺序用户拍板定稿（2026-10-20）：编程测试 → Linux 沙盒 →
          // py 源管理 → 壳转 T4 → 嗅探测试 → 网盘管理（置底）
          _playgroundCard(cs),
          if (Platform.isAndroid) ...[
            const SizedBox(height: 8),
            _sandboxCard(cs),
          ],
          // py 源管理卡（open 版恒显示）
          const SizedBox(height: 8),
          _pySourcesCard(cs),
          const SizedBox(height: 8),
          _stubCard(cs),
          const SizedBox(height: 8),
          _sniffCard(context, cs),
          const SizedBox(height: 8),
          _hdrCard(cs),
          const SizedBox(height: 8),
          _panCard(cs),
        ],
      ),
    );
  }

  Widget _banner(ColorScheme cs) => Container(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
        decoration: BoxDecoration(
          color: cs.primaryContainer,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Text(
          '孵化中的实验功能：形态可能调整或移除，有问题欢迎反馈',
          style: TextStyle(fontSize: 12.5, color: cs.onPrimaryContainer),
        ),
      );

  Widget _card(ColorScheme cs, {required Widget child}) => Container(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
        decoration: BoxDecoration(
          color: cs.surface,
          borderRadius: BorderRadius.circular(12),
          border: AppColors.cardBorder,
        ),
        child: child,
      );

  Widget _cardTitle(IconData icon, String title, ColorScheme cs,
      {String? badge}) {
    return Row(
      children: [
        Icon(icon, size: 20, color: cs.primary),
        const SizedBox(width: 8),
        Text(title,
            style:
                const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600)),
        if (badge != null) ...[
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
            decoration: BoxDecoration(
              color: cs.primary.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text(
              badge,
              style: TextStyle(fontSize: 10, color: cs.primary),
            ),
          ),
        ],
      ],
    );
  }

  /// ⑩ 强制 TV 模式：整行 DsFocusable 包裹——强制开启后本行仍可被
  /// 遥控/键盘方向键聚焦、OK/回车切换（Switch 本身被焦点原子化，
  /// 触摸点按开关不受影响）；桌面不渲染本卡（见 build）。
  Widget _forceTvCard(ColorScheme cs) {
    return _card(
      cs,
      child: DsFocusable(
        borderRadius: 12,
        onActivate: () => _setForceTv(!_forceTv),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.tv_outlined, size: 20, color: cs.primary),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    '强制 TV 模式',
                    style:
                        TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600),
                  ),
                ),
                Switch(
                  value: _forceTv,
                  onChanged: _setForceTv,
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              '手机上按电视遥控口径走焦点，配蓝牙键盘方向键/回车/Esc 测试；'
              '切换即时生效（界面模式为「跟随设备」时一并切横屏布局），'
              '重启后保持；关闭恢复自动判定。真电视上开关无副作用。',
              style: TextStyle(fontSize: 11, color: cs.outline),
            ),
          ],
        ),
      ),
    );
  }

  /// ① 浏览器自动嗅探（v1.3.10 对照）：总开关 + 网址 → 首页浏览器嗅探
  Widget _autoSniffCard(ColorScheme cs) {
    return _card(
      cs,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.travel_explore, size: 20, color: cs.primary),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  '浏览器自动嗅探',
                  style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600),
                ),
              ),
              Switch(
                value: _autoSniff,
                onChanged: _setAutoSniff,
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '访问网页时自动嗅探媒体资源，嗅到后显示数字红点，可推送播放（首页浏览器）',
            style: TextStyle(fontSize: 11, color: cs.outline),
          ),
          const SizedBox(height: 10),
          ClearableTextField(
            controller: _browserUrlCtrl,
            keyboardType: TextInputType.url,
            textInputAction: TextInputAction.go,
            onSubmitted: (_) => _startBrowserSniff(),
            style: const TextStyle(fontSize: 12.5),
            decoration: const InputDecoration(
              isDense: true,
              hintText: 'https://…（目标网页地址）',
              contentPadding:
                  EdgeInsets.symmetric(horizontal: 12, vertical: 11),
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            height: 40,
            child: FilledButton.icon(
              onPressed: _startBrowserSniff,
              icon: const Icon(Icons.radar, size: 18),
              label: const Text('开始嗅探'),
            ),
          ),
        ],
      ),
    );
  }

  /// ② 源代理设置（v1.3.10 对照）：Clash 订阅 + 源白名单分流
  Widget _proxyCard(ColorScheme cs) {
    return _card(
      cs,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _cardTitle(Icons.alt_route, '源代理设置', cs),
          const SizedBox(height: 4),
          Text(
            'clash 订阅添加/切换（免手动编辑配置文件）；白名单管理哪些源走代理'
            '——本机 drpyS 源按源分流、远程接口源走正向代理',
            style: TextStyle(fontSize: 11, color: cs.outline),
          ),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            height: 36,
            child: FilledButton.tonalIcon(
              onPressed: _openSourceProxy,
              icon: const Icon(Icons.arrow_forward, size: 16),
              label: const Text('进入源代理设置',
                  style: TextStyle(fontSize: 12.5)),
            ),
          ),
        ],
      ),
    );
  }

  /// ③ 朗读音色包（v1.3.10 对照）：内置 Edge 精选音色批量导入 + 已有包管理
  Widget _voicePackCard(ColorScheme cs) {
    return _card(
      cs,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _cardTitle(Icons.record_voice_over_outlined, '朗读音色包', cs,
              badge: '新'),
          const SizedBox(height: 4),
          Text(
            '内置微软 Edge 精选音色，勾选即批量导入（配「Edge 朗读 TTS」服务'
            '即可离线听书）；已有包集中启用/编辑/删除',
            style: TextStyle(fontSize: 11, color: cs.outline),
          ),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            height: 36,
            child: FilledButton.tonalIcon(
              onPressed: _openVoicePack,
              icon: const Icon(Icons.arrow_forward, size: 16),
              label: const Text('进入朗读音色包',
                  style: TextStyle(fontSize: 12.5)),
            ),
          ),
        ],
      ),
    );
  }

  /// ④ 网盘管理（v1.3.10 对照）：内置网盘 17 家登录/分享接管 +
  /// 自建网盘 WebDAV / Alist / Emby 账号管理
  /// HDR 测试卡：贴 m3u8 直链探测 CODECS/VIDEO-RANGE + 自动直绘开关
  Widget _hdrCard(ColorScheme cs) {
    return _card(
      cs,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _cardTitle(Icons.hdr_on_outlined, 'HDR / 杜比视界探测', cs, badge: '新'),
          const SizedBox(height: 4),
          Text(
            '贴 HLS 直链探测 HDR10/HLG/杜比视界；播放时 Exo 按 playlist、'
            'MPV 按 video-params 自动探测并提示。自动直绘开时探测命中'
            '自动切硬件直绘（下次起播生效），关时只提示。',
            style: TextStyle(fontSize: 11, color: cs.outline),
          ),
          const SizedBox(height: 10),
          ClearableTextField(
            controller: _hdrCtrl,
            keyboardType: TextInputType.url,
            style: const TextStyle(fontSize: 12.5),
            decoration: const InputDecoration(
              isDense: true,
              hintText: 'https://…/index.m3u8',
              contentPadding:
                  EdgeInsets.symmetric(horizontal: 12, vertical: 11),
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              FilledButton(
                onPressed: _probeHdr,
                child: const Text('开始探测'),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(_hdrResult,
                    style: const TextStyle(fontSize: 12.5)),
              ),
            ],
          ),
          SwitchListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: const Text('HDR 内容自动直绘', style: TextStyle(fontSize: 13)),
            value: _hdrAuto,
            onChanged: (v) {
              Pref.hdrAutoDirect = v;
              setState(() => _hdrAuto = v);
            },
          ),
        ],
      ),
    );
  }

  Future<void> _probeHdr() async {
    final url = _hdrCtrl.text.trim();
    if (!url.startsWith('http')) {
      SmartDialog.showToast('请先输入 HLS 直链');
      return;
    }
    setState(() => _hdrResult = '探测中…');
    var kind = HdrKind.none;
    try {
      final client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 5);
      try {
        final req = await client.getUrl(Uri.parse(url));
        final res = await req.close().timeout(const Duration(seconds: 8));
        if (res.statusCode != 200) {
          if (mounted) {
            setState(() => _hdrResult = '探测失败：服务器返回 ${res.statusCode}，请确认是可直达的 m3u8 直链');
          }
          return;
        }
        final bytes = <int>[];
        await for (final chunk in res) {
          bytes.addAll(chunk);
          if (bytes.length > 65536) break;
        }
        // 容错解码：gzip/二进制响应不再抛 FormatException 原始错误
        final text = utf8.decode(bytes, allowMalformed: true);
        if (!text.contains('#EXTM3U')) {
          if (mounted) {
            setState(() => _hdrResult = '探测失败：返回内容不是 m3u8 播放列表，请贴 HLS 直链');
          }
          return;
        }
        kind = HdrDetect.fromM3u8(text);
      } finally {
        client.close(force: true);
      }
    } catch (e) {
      if (mounted) {
        setState(() => _hdrResult = e is FormatException
            ? '探测失败：链接格式不正确，请贴完整的 https m3u8 直链'
            : '探测失败：网络请求未完成，请检查链接可达性后重试');
      }
      return;
    }
    final weak = kind.isHdr ? kind : HdrDetect.fromName(Uri.decodeFull(url));
    if (!mounted) return;
    setState(() => _hdrResult = kind.isHdr
        ? '结果：${kind.label}（playlist 确证）'
        : weak.isHdr
            ? '结果：疑似${weak.label}（仅文件名标记）'
            : '结果：SDR / 未探测到 HDR');
  }

  Widget _panCard(ColorScheme cs) {
    return _card(
      cs,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _cardTitle(Icons.cloud_queue, '网盘管理', cs, badge: '新'),
          const SizedBox(height: 4),
          Text(
            '内置网盘 17 家登录与分享接管；自建 WebDAV / Alist / Emby '
            '账号添加与连接测试，保存即生成可浏览的网盘源',
            style: TextStyle(fontSize: 11, color: cs.outline),
          ),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            height: 36,
            child: FilledButton.tonalIcon(
              onPressed: _openPanManage,
              icon: const Icon(Icons.arrow_forward, size: 16),
              label: const Text('进入网盘管理',
                  style: TextStyle(fontSize: 12.5)),
            ),
          ),
        ],
      ),
    );
  }

  /// ⑤ 嗅探测试：网址输入 → 全链嗅探 → 直链播放（推送链）
  Widget _sniffCard(BuildContext context, ColorScheme cs) {
    final outcome = _outcome;
    return _card(
      cs,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _cardTitle(Icons.travel_explore, '嗅探测试', cs),
          const SizedBox(height: 4),
          Text(
            '输入任意网页地址，跑完整嗅探链提取直连地址，可直接推送使用',
            style: TextStyle(fontSize: 11, color: cs.outline),
          ),
          const SizedBox(height: 10),
          // 嗅探模式（2026-10-17 用户需求）：后台 = 屏外自动嗅探；
          // 前台 = 打开可交互页面，手动点播放触发资源后再取回直链
          Row(
            children: [
              Icon(Icons.tune, size: 16, color: cs.outline),
              const SizedBox(width: 8),
              Text('嗅探模式', style: TextStyle(fontSize: 12, color: cs.outline)),
              const SizedBox(width: 12),
              Expanded(
                child: SegmentedButton<bool>(
                  segments: const [
                    ButtonSegment<bool>(
                      value: false,
                      label: Text('后台', style: TextStyle(fontSize: 12)),
                      icon: Icon(Icons.visibility_off_outlined, size: 15),
                    ),
                    ButtonSegment<bool>(
                      value: true,
                      label: Text('前台', style: TextStyle(fontSize: 12)),
                      icon: Icon(Icons.visibility_outlined, size: 15),
                    ),
                  ],
                  selected: {_foreground},
                  showSelectedIcon: false,
                  style: const ButtonStyle(
                    visualDensity: VisualDensity.compact,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  onSelectionChanged: (s) => _setForeground(s.first),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            _foreground
                ? '前台：打开可交互页面，自己点一次页面上的触发动作（内容出来）后'
                    '点「取回直链」——适合资源被加密、必须手点才加载的站'
                : '后台：页面在屏外自动加载并嗅探，无需操作（默认）',
            style: TextStyle(fontSize: 10.5, color: cs.outline),
          ),
          const SizedBox(height: 10),
          ClearableTextField(
            controller: _urlCtrl,
            keyboardType: TextInputType.url,
            textInputAction: TextInputAction.go,
            onSubmitted: (_) => _startSniff(),
            style: const TextStyle(fontSize: 12.5),
            decoration: const InputDecoration(
              isDense: true,
              hintText: 'https://…（目标网页地址）',
              contentPadding:
                  EdgeInsets.symmetric(horizontal: 12, vertical: 11),
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            height: 40,
            child: FilledButton.icon(
              onPressed: _sniffing ? null : _startSniff,
              icon: _sniffing
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Icon(
                      _foreground ? Icons.open_in_browser : Icons.radar,
                      size: 18,
                    ),
              label: Text(
                _sniffing
                    ? '嗅探中…'
                    : _foreground
                        ? '打开页面嗅探'
                        : '开始嗅探',
              ),
            ),
          ),
          if (outcome != null && outcome.isHit) ...[
            const SizedBox(height: 12),
            Text('嗅探结果（点击可经推送链使用）',
                style: TextStyle(fontSize: 11, color: cs.outline)),
            const SizedBox(height: 6),
            Container(
              padding: const EdgeInsets.fromLTRB(10, 8, 8, 8),
              decoration: BoxDecoration(
                color: cs.primary.withValues(alpha: 0.06),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: SelectableText(
                      outcome.url!,
                      maxLines: 3,
                      style: const TextStyle(
                          fontSize: 11.5, fontFamily: 'monospace'),
                    ),
                  ),
                  const SizedBox(width: 6),
                  IconButton(
                    tooltip: '复制直链',
                    visualDensity: VisualDensity.compact,
                    onPressed: () {
                      Clipboard.setData(
                          ClipboardData(text: outcome.url!));
                      SmartDialog.showToast('已复制直链');
                    },
                    icon: const Icon(Icons.copy, size: 16),
                  ),
                  FilledButton.tonalIcon(
                    onPressed: () => _playOutcome(outcome.url!),
                    icon: const Icon(Icons.play_circle, size: 18),
                    label: const Text('推送', style: TextStyle(fontSize: 12.5)),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// ④ 壳转 T4（docs/lab/SHELL-TO-T4-DESIGN.md）：选中源打包为标准 T4
  /// 接口供其他壳子订阅；TV 拦截同编程调试口径（端点本身与 TV 无关，
  /// 对端消费）
  Future<void> _openShellT4() async {
    if (PlatformUtils.isTv) {
      SmartDialog.showToast('壳转 T4 请在触屏设备使用');
      return;
    }
    await Get.toNamed(Routes.shellT4);
    // 配置页勾选可能已变（入口卡已选徽标）
    if (mounted) setState(() {});
  }

  /// ④ 壳转 T4 服务：已实施——订阅地址 + 选源配置
  Widget _stubCard(ColorScheme cs) {
    final selected = Pref.shellT4Keys.length;
    return _card(
      cs,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _cardTitle(Icons.hub_outlined, '壳转 T4 服务', cs,
              badge: selected > 0 ? '已选 $selected 源' : null),
          const SizedBox(height: 4),
          Text(
            '把壳子内的站点源打包成标准 T4 配置接口，其他设备 / 壳子'
            '（TVBox / FongMi / 另一台 DsPlayer）填一个地址即可直接用——'
            '引擎在本机执行，对端零适配',
            style: TextStyle(fontSize: 11, color: cs.outline),
          ),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            height: 36,
            child: FilledButton.tonalIcon(
              onPressed: _openShellT4,
              icon: const Icon(Icons.settings_ethernet, size: 16),
              label:
                  const Text('进入配置', style: TextStyle(fontSize: 12.5)),
            ),
          ),
        ],
      ),
    );
  }

  /// ① 编程测试（自「我的」页迁入，2026-10-13；TV 拦截随迁）
  Widget _playgroundCard(ColorScheme cs) {
    return _card(
      cs,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _cardTitle(Icons.terminal_outlined, '编程调试', cs),
          const SizedBox(height: 4),
          Text(
            'js / php / py 运行沙盒（自「我的」页迁入实验室）',
            style: TextStyle(fontSize: 11, color: cs.outline),
          ),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            height: 36,
            child: FilledButton.tonalIcon(
              onPressed: _openPlayground,
              icon: const Icon(Icons.arrow_forward, size: 16),
              label: const Text('进入编程调试', style: TextStyle(fontSize: 12.5)),
            ),
          ),
        ],
      ),
    );
  }

  /// ③ py 源管理（2026-10-20 自「我的」页迁入）：在线源缓存 + 本地源
  Widget _pySourcesCard(ColorScheme cs) {
    return _card(
      cs,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _cardTitle(Icons.manage_search, 'py 源管理', cs),
          const SizedBox(height: 4),
          Text(
            '在线源缓存清理与检查更新；本地 py 源扫描/导入/编辑/批量设置'
            '（接口配置里 type=3 的 .py 源自动出现在这里）',
            style: TextStyle(fontSize: 11, color: cs.outline),
          ),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            height: 36,
            child: FilledButton.tonalIcon(
              onPressed: _openPySources,
              icon: const Icon(Icons.arrow_forward, size: 16),
              label: const Text('进入 py 源管理', style: TextStyle(fontSize: 12.5)),
            ),
          ),
        ],
      ),
    );
  }

  /// ② Linux 沙盒（PRoot）：Android 专用完整 Linux 环境与自装服务
  Widget _sandboxCard(ColorScheme cs) {
    return _card(
      cs,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _cardTitle(Icons.dns_outlined, 'Linux 沙盒', cs, badge: '新'),
          const SizedBox(height: 4),
          Text(
            '免 root 在手机上装一套完整 Linux（PRoot），自由安装 node/'
            'python/ffmpeg 等并注册为常驻服务',
            style: TextStyle(fontSize: 11, color: cs.outline),
          ),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            height: 36,
            child: FilledButton.tonalIcon(
              onPressed: _openSandbox,
              icon: const Icon(Icons.arrow_forward, size: 16),
              label: const Text('进入 Linux 沙盒', style: TextStyle(fontSize: 12.5)),
            ),
          ),
        ],
      ),
    );
  }
}
