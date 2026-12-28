// 网盘登录「图1 / 图2」改版契约（2026-12-25）：
// ① 登录入口为居中「选择登录方式」弹窗，不再是底部弹层；
// ② 网页登录 WebView 不再对所有 cookie 采集页开同步请求拦截，
//    并补齐桌面模式 / 混合内容 / 多窗口 / 加载失败可见兜底。
import 'dart:io' show File;

import 'package:ds_player/services/pan/pan_provider.dart';
import 'package:flutter_test/flutter_test.dart';

const _dialogPath = 'lib/pages/settings/pan/pan_login_sheet.dart';
const _webPath = 'lib/pages/settings/pan/pan_web_login_page.dart';

void main() {
  test('登录弹窗：showDialog 居中 + 红色关闭叉 + 选择登录方式 + 蓝色箭头方式行', () {
    final s = File(_dialogPath).readAsStringSync();
    expect(s.contains('await showDialog<void>'), isTrue);
    expect(s.contains('showAppSheetBox'), isFalse);
    expect(s.contains("'选择登录方式'"), isTrue);
    expect(s.contains("'\${p.name} · 登录'"), isTrue);
    expect(s.contains('AppColors.danger'), isTrue);
    expect(s.contains('Icons.chevron_right'), isTrue);
    expect(s.contains('_skyBlueDeep'), isTrue);
    expect(s.contains('_buildMethodList'), isTrue);
    expect(s.contains("'切换登录方式'"), isTrue);
    // 方式从服务 /drives 动态取，失败回落静态登记
    expect(s.contains('_client.drives()'), isTrue);
    expect(s.contains('_modesHint'), isTrue);
  });

  test('登录弹窗：UiActions 方式/提交/重开动作与模板命名一致', () {
    final s = File(_dialogPath).readAsStringSync();
    expect(s.contains("'pan.login.mode."), isTrue);
    expect(s.contains("'pan.login.submit'"), isTrue);
    expect(s.contains("'pan.login.restart'"), isTrue);
    expect(s.contains('AppBackground.glassDialog'), isTrue);
  });

  test('PanLoginKind：弹窗文案与 pan-driver loginModes 名一致', () {
    expect(PanLoginKind.fromMode('web'), PanLoginKind.web);
    expect(PanLoginKind.fromMode('cookie'), PanLoginKind.cookie);
    expect(PanLoginKind.fromMode('unknown'), isNull);
    expect(PanLoginKind.web.label, '网页登录');
    expect(PanLoginKind.qrcode.label, '扫码登录');
    expect(PanLoginKind.sms.label, '短信验证码');
    expect(PanLoginKind.cookie.label, '直填 Cookie');
    expect(PanLoginKind.token.label, '直填 Token');
  });

  test('图1 点方式直接执行：不再落到图2 网页中转表单', () {
    final s = File(_dialogPath).readAsStringSync();
    // 网页/扫码无输入 → 选中即 loginStart，web step 直接 push、qrcode 直接出码
    expect(s.contains('if (m == PanLoginKind.web || m == PanLoginKind.qrcode)'),
        isTrue);
    expect(s.contains('unawaited(_start());'), isTrue);
    // 图2 的三要素：方式 chips、说明文字、打开登录页/获取二维码按钮
    expect(s.contains('ChoiceChip('), isFalse);
    expect(s.contains("'将打开官方登录页"), isFalse);
    expect(s.contains("label: '打开登录页'"), isFalse);
    expect(s.contains("label: '获取二维码'"), isFalse);
    // 输入类方式仍保留专属表单（短信/密码/Cookie/Token）
    expect(s.contains("label: '获取验证码'"), isTrue);
    expect(s.contains("label: 'Cookie'"), isTrue);
  });

  test('网页登录：请求拦截只在需要 Browser-Id 指纹时启用', () {
    final s = File(_webPath).readAsStringSync();
    expect(s.contains('_needsRequestHeaders'), isTrue);
    expect(s.contains("d.toLowerCase().contains('189.cn')"), isTrue);
    expect(s.contains('useShouldInterceptRequest: _needHeaders'), isTrue);
    // 旧实现：所有 capture=cookie 都拦截（会把整页压在跨线程同步等待上）
    expect(s.contains('_interceptHeaders'), isFalse);
    expect(s.contains('_capture == \'cookie\''), isFalse);
  });

  test('网页登录：桌面视口 / 混合内容 / Cookie 设置由 _settings 单点生成', () {
    final s = File(_webPath).readAsStringSync();
    expect(s.contains('iaw.InAppWebViewSettings _settings()'), isTrue);
    expect(s.contains('initialSettings: _settings()'), isTrue);
    expect(s.contains('iaw.MixedContentMode.MIXED_CONTENT_ALWAYS_ALLOW'), isTrue);
    expect(s.contains('useWideViewPort: _desktopViewport'), isTrue);
    expect(s.contains('loadWithOverviewMode: _desktopViewport'), isTrue);
    expect(s.contains('thirdPartyCookiesEnabled: true'), isTrue);
    expect(s.contains('sharedCookiesEnabled: true'), isTrue);
    expect(s.contains('transparentBackground: false'), isTrue);
    expect(s.contains('c.setSettings(settings: _settings())'), isTrue);
  });

  test('网页登录：首载拦截闭环下线，改为创建后显式 loadUrl', () {
    final s = File(_webPath).readAsStringSync();
    // 旧实现：initialUrlRequest 首载被 shouldOverrideUrlLoading 拦下，
    // 异步等 Dart 返回 ALLOW 后 loadUrl 重放；回调不回来就是空白页。
    expect(s.contains('initialUrlRequest:'), isFalse);
    expect(s.contains('shouldOverrideUrlLoading: (controller, action)'), isFalse);
    expect(s.contains('onCreateWindow:'), isFalse);
    expect(s.contains('supportMultipleWindows: false'), isTrue);
    expect(s.contains('useShouldOverrideUrlLoading: false'), isTrue);
    expect(s.contains('onWebViewCreated:'), isTrue);
    expect(s.contains('unawaited(_navigate())'), isTrue);
    expect(s.contains('c.loadUrl(urlRequest:'), isTrue);
  });

  test('网页登录：UA 三档降级 + DOM 空白检测 + 绝对时钟看门狗', () {
    final s = File(_webPath).readAsStringSync();
    expect(s.contains('_effectiveUa()'), isTrue);
    expect(s.contains('BrowserUa.winChrome'), isTrue);
    expect(s.contains('BrowserUa.mob'), isTrue);
    expect(s.contains('_uaFallback++'), isTrue);
    expect(s.contains('_tryFallback('), isTrue);
    expect(s.contains('_verifyDom()'), isTrue);
    expect(s.contains('_contentSeen'), isTrue);
    expect(s.contains('Timer.periodic(const Duration(seconds: 1)'), isTrue);
    expect(s.contains('_firstStartAt'), isTrue);
    // 有真实内容后必须撤掉看门狗，不能覆盖用户正在操作的登录页
    expect(s.contains('_watchdog?.cancel();\n        _watchdog = null;'), isTrue);
  });

  test('网页登录：加载看门狗 + onReceivedError 可见错误页 + 重试/返回/浏览器', () {
    final s = File(_webPath).readAsStringSync();
    expect(s.contains('_startWatchdog'), isTrue);
    expect(s.contains('onReceivedError:'), isTrue);
    expect(s.contains('onConsoleMessage:'), isTrue);
    expect(s.contains('_diagnosticText()'), isTrue);
    expect(s.contains('_buildErrorView'), isTrue);
    expect(s.contains("'登录页无法打开'"), isTrue);
    expect(s.contains("'重新加载'"), isTrue);
    expect(s.contains("'换浏览器标识重试'"), isTrue);
    expect(s.contains("'用浏览器打开'"), isTrue);
    expect(s.contains('_openExternal'), isTrue);
  });
}
