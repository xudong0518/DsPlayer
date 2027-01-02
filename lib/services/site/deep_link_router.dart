import 'dart:async' show unawaited;
import 'dart:io' show File;

import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import 'package:ds_player/pages/web/webview_page.dart' show WebviewPageArgs;
import 'package:ds_player/router/app_pages.dart' show Routes;
import 'package:ds_player/services/plugin_market/opened_zip_handler.dart';
import 'package:ds_player/services/site/sub_link_import.dart';
import 'package:ds_player/services/vpm_plugin/vpm_plugin_manager.dart';

/// dsplayer:// 全量深链路由（1.4.5 对齐项 1）。
///
/// 订阅导入仍走既有 dsplayer://sub（SubLinkImport / ImportGate 原生闭环，
/// 本文件不接管、不改行为）。新增四类 host：
/// - `dsplayer://plugin?id=<插件id>`        插件中心插件 tab
/// - `dsplayer://market[?id=<市场条目id>]`  插件中心市场 tab
/// - `dsplayer://install?url=<https直链>[&name=<文件名>]`
///     下载 zip 包后交 OpenedZipHandler 分流安装（插件包/备份包/VPM 均由
///     其内部再确认）；本层先弹确认，绝不静默下载/安装
/// - `dsplayer://vpm?id=<模块id>[&route=<模块内路由>]`
///     打开已装 VPM 模块页（未装时 VpmPluginManager 返回失败并提示）
/// - `dsplayer://browser?url=<http(s)地址>[&title=<标题>]`
///     内置浏览器打开
///
/// 所有路由落地前统一弹确认框（展示目标），取消即终止；参数非法直接
/// toast 原因，不猜测修复。
enum DeepLinkKind { plugin, market, install, vpm, browser }

class DeepLinkTarget {
  const DeepLinkTarget({
    required this.kind,
    this.id = '',
    this.url = '',
    this.name = '',
    this.route = '',
    this.title = '',
  });

  final DeepLinkKind kind;
  final String id;
  final String url;
  final String name;
  final String route;
  final String title;

  /// 确认框里给用户看的目标描述
  String get describe => switch (kind) {
        DeepLinkKind.plugin => '打开插件中心（插件${id.isEmpty ? '' : '：$id'}）',
        DeepLinkKind.market => '打开插件市场${id.isEmpty ? '' : '（条目：$id）'}',
        DeepLinkKind.install => '下载并安装包\n$url',
        DeepLinkKind.vpm => '打开 VPM 模块：$id',
        DeepLinkKind.browser => '用内置浏览器打开\n$url',
      };
}

abstract final class DeepLinkRouter {
  static const hosts = <String>{'plugin', 'market', 'install', 'vpm', 'browser'};

  /// 深链串行队列：逐条弹确认，前一条未决不吞后一条。旧实现 _inFlight
  /// 布尔 + await _land（Get.toNamed 直到页面弹出才完成）会把后续深链
  /// 全部静默丢弃/无确认直跳（真机实锤：只有第一条 market 弹确认）。
  static Future<void> _chain = Future<void>.value();

  /// 纯解析（单测覆盖）：host+query → 目标；非法返回 (null, 原因)。
  static (DeepLinkTarget?, String?) parse(
    String host,
    Map<String, String> q,
  ) {
    String v(String k) => (q[k] ?? '').trim();
    switch (host.trim().toLowerCase()) {
      case 'plugin':
        return (DeepLinkTarget(kind: DeepLinkKind.plugin, id: v('id')), null);
      case 'market':
        return (DeepLinkTarget(kind: DeepLinkKind.market, id: v('id')), null);
      case 'vpm':
        if (v('id').isEmpty) return (null, 'vpm 深链缺 id 参数');
        return (
          DeepLinkTarget(
              kind: DeepLinkKind.vpm, id: v('id'), route: v('route')),
          null
        );
      case 'browser':
        final url = v('url');
        if (!url.startsWith('http://') && !url.startsWith('https://')) {
          return (null, 'browser 深链 url 必须是 http(s) 地址');
        }
        return (
          DeepLinkTarget(
              kind: DeepLinkKind.browser, url: url, title: v('title')),
          null
        );
      case 'install':
        final url = v('url');
        // 包安装只放行 https：明文链路可被篡改注入恶意包（与 sub 深链
        // 公网 http 拦截同口径，且包比源更敏感，不放局域网例外）
        if (!url.startsWith('https://')) {
          return (null, 'install 深链 url 必须是 https 直链');
        }
        return (
          DeepLinkTarget(
              kind: DeepLinkKind.install, url: url, name: v('name')),
          null
        );
      default:
        return (null, '不支持的深链：dsplayer://$host');
    }
  }

  /// 外部 intent 入口（PyIncomingService 转发 kind=deeplink 时调用）。
  static Future<void> handle(Map<String, dynamic> args) {
    // 入队串行：确认弹窗逐条出现，落地（导航/下载）不阻塞下一条确认
    final run = _chain.then((_) => _handleOne(args));
    _chain = run.catchError((_) {});
    return run;
  }

  static Future<void> _handleOne(Map<String, dynamic> args) async {
    try {
      final host = args['host']?.toString() ?? '';
      final raw = args['params'];
      final q = <String, String>{
        if (raw is Map)
          for (final e in raw.entries) e.key.toString(): e.value.toString(),
      };
      final (target, reason) = parse(host, q);
      if (target == null) {
        SmartDialog.showToast('深链无效：$reason');
        return;
      }
      final ok = await SmartDialog.show<bool>(
        builder: (ctx) => AlertDialog(
          title: const Text('检测到 DsPlayer 深链',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
          content: Text(target.describe,
              style: const TextStyle(fontSize: 13, height: 1.5)),
          actions: [
            TextButton(
              onPressed: () =>
                  SmartDialog.dismiss(status: SmartStatus.dialog, result: false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () =>
                  SmartDialog.dismiss(status: SmartStatus.dialog, result: true),
              child: const Text('打开'),
            ),
          ],
        ),
      );
      if (ok != true) return;
      // 落地不 await：Get.toNamed 的 Future 要等目标页弹出才完成，
      // await 会卡住队列让后续深链无确认（真机实锤）
      unawaited(_land(target).catchError((Object e) {
        SmartDialog.showToast('深链打开失败：$e');
      }));
    } catch (e) {
      SmartDialog.showToast('深链处理失败：$e');
    }
  }

  static Future<void> _land(DeepLinkTarget t) async {
    switch (t.kind) {
      case DeepLinkKind.plugin:
        await Get.toNamed(Routes.plugins, arguments: {'tab': 0});
      case DeepLinkKind.market:
        await Get.toNamed(Routes.plugins, arguments: {'tab': 3});
      case DeepLinkKind.browser:
        await Get.toNamed(
          Routes.actionWebview,
          arguments: WebviewPageArgs(
            url: t.url,
            title: t.title.isEmpty ? '网页' : t.title,
          ),
        );
      case DeepLinkKind.vpm:
        final r = await VpmPluginManager.openPage(t.id, route: t.route);
        if (!r.ok) {
          SmartDialog.showToast('VPM 模块打开失败：${r.displayError}');
        }
      case DeepLinkKind.install:
        await _downloadAndHandOff(t);
    }
  }

  /// install：确认后才下载到临时目录，交 OpenedZipHandler 按包内容分流
  /// （其内部对插件/备份/VPM 各有二次确认与验签，本层不直接安装）。
  static Future<void> _downloadAndHandOff(DeepLinkTarget t) async {
    try {
      SmartDialog.showLoading(msg: '下载中…');
      final bytes = await SubLinkImport.fetch(t.url);
      final tmp = await getTemporaryDirectory();
      var name = t.name;
      if (name.isEmpty) {
        final seg = Uri.parse(t.url).pathSegments;
        name = seg.isEmpty ? '' : seg.last;
      }
      if (!name.toLowerCase().endsWith('.zip') &&
          !name.toLowerCase().endsWith('.vpm')) {
        name = 'deeplink_install.zip';
      }
      // 文件名只取末段，防路径穿越写出临时目录
      name = name.replaceAll('\\', '/').split('/').last;
      final f = File('${tmp.path}/$name');
      await f.writeAsBytes(bytes, flush: true);
      SmartDialog.dismiss(status: SmartStatus.loading);
      await OpenedZipHandler.handle(name: name, path: f.path);
    } catch (e) {
      SmartDialog.dismiss(status: SmartStatus.loading);
      SmartDialog.showToast('深链包下载失败：$e');
    }
  }
}
