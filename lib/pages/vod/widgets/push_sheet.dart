import 'dart:async' show unawaited;

import 'package:flutter/services.dart'
    show Clipboard, TextInputAction, TextInputType;
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart';

import 'package:ds_player/models/t4/t4.dart';
import 'package:ds_player/pages/detail/detail_controller.dart' show DetailArgs;
import 'package:ds_player/router/app_pages.dart';
import 'package:ds_player/services/pan/pan_driver_client.dart';
import 'package:ds_player/services/pan/pan_resolver.dart';
import 'package:ds_player/services/pan/pan_share.dart';
import 'package:ds_player/services/site/site_service.dart';
import 'package:ds_player/utils/app_colors.dart';
import 'package:ds_player/utils/text_sanitize.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ds_player/common/widgets/clearable_text_field.dart';
import 'package:ds_player/common/widgets/dialog_actions.dart';

/// 点播页「推送」入口（docs/ui/VOD-PUSH-ENTRY-DESIGN.md）：
/// 输入直链/网盘分享/待嗅探链接，确认后以 push_agent 源跳详情页自动播放
/// （详情页 _fetchDetail 拉完即 playEpisode，无需额外自动播逻辑）。
/// 对齐 DrPlayer 主动推送语义：多行取第一行非空；无 push_agent 显式报错。
///
/// 形态 = **居中 AlertDialog**（2026-11-04 用户拍板改版）：原底部 sheet 在
/// autofocus 拉起 IME 后被 viewInsets 避让顶成「半屏中间浮层」，观感是弹层
/// 从底部弹起又上跳一截。Dialog 自身按 viewInsets 收缩可用区，键盘弹出时
/// 弹窗始终居中于可视区，无二次位移。
Future<void> showPushSheet(BuildContext context) async {
  final pushAgent = SiteController.to.pushAgent;
  if (pushAgent == null) {
    SmartDialog.showToast('未找到 push_agent 源，请检查接口配置');
    return;
  }
  final controller = TextEditingController();
  // 剪贴板预填：恰好是 http(s) 链接时省一次粘贴（其他内容不带进来）
  try {
    final clip = await Clipboard.getData(Clipboard.kTextPlain);
    final text = clip?.text?.trim() ?? '';
    if (text.startsWith('http://') || text.startsWith('https://')) {
      controller.text = text;
    }
  } catch (_) {}

  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (dialogContext) {
      final cs = Theme.of(dialogContext).colorScheme;
      return AlertDialog(
        title: Row(
          children: [
            const Text('推送到播放器'),
            const Spacer(),
            Icon(Icons.send_outlined, size: 20, color: cs.primary),
          ],
        ),
        // AlertDialog 的 content 自带 Flexible 包裹 + 键盘 viewInsets 避让，
        // 矮屏/大键盘下内容可收缩不溢出
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ClearableTextField(
              controller: controller,
              autofocus: true,
              keyboardType: TextInputType.url,
              textInputAction: TextInputAction.go,
              onSubmitted: (_) => unawaited(_confirm(dialogContext, controller)),
              maxLines: 3,
              minLines: 2,
              style: const TextStyle(fontSize: 13),
              decoration: InputDecoration(
                isDense: true,
                hintText: '粘贴直链 / 网盘分享链接 / 页面链接',
                hintStyle: TextStyle(
                    fontSize: 12, color: cs.outline.withValues(alpha: 0.9)),
                filled: true,
                fillColor: cs.surfaceContainerHigh,
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              '支持直链 · 网盘分享 · 待嗅探页面链接，经 push_agent 源解析',
              style: TextStyle(fontSize: 11, color: AppColors.text3),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
          FilledButton.icon(
            onPressed: () => unawaited(_confirm(dialogContext, controller)),
            icon: const Icon(Icons.send_outlined, size: 18),
            label: const Text('确认推送'),
          ),
        ],
      );
    },
  );
  // 勿 dispose controller：showDialog future 在 pop 即完成（不等退出动画），
  // 动画期 TextField 仍持引用（2026-10-22 实锤），交 GC
}

/// 推送内容到电视播放（push_agent 源直达详情页自动播，docs/t4/PUSH-PROTOCOL.md）。
/// push_sheet 与网关推送路由（PushInbox.onPush）共用入口；返回 false =
/// 未配置 push_agent 源（已 toast 提示）。
bool pushContentViaAgent(String raw) {
  // 多行输入（长链接换行显示）取第一行非空，DrPlayer 同语义
  final lines = raw
      .split('\n')
      .map((l) => l.trim())
      .where((l) => l.isNotEmpty)
      .toList();
  if (lines.isEmpty) {
    SmartDialog.showToast('推送内容不能为空');
    return false;
  }
  final pushAgent = SiteController.to.pushAgent;
  if (pushAgent == null) {
    SmartDialog.showToast('未找到 push_agent 源，请检查接口配置');
    return false;
  }
  final content = lines.first;
  SmartDialog.showToast(
      '正在推送：${safeEllipsis(content, 40)}');
  Get.toNamed(
    Routes.detail,
    arguments: DetailArgs(
      siteKey: pushAgent.key,
      vod: T4Vod(vodId: content, vodName: '推送内容'),
    ),
  );
  return true;
}

Future<void> _confirm(
  BuildContext sheetContext,
  TextEditingController controller,
) async {
  // 多行输入（长链接换行显示）取第一行非空，DrPlayer 同语义
  final lines = controller.text
      .split('\n')
      .map((l) => l.trim())
      .where((l) => l.isNotEmpty)
      .toList();
  if (lines.isEmpty) {
    SmartDialog.showToast('推送内容不能为空');
    return;
  }
  final content = lines.first;
  // 弹窗 pop 后仍需一个挂载的上下文来做「补提取码」弹窗
  final hostContext =
      Get.key.currentContext ?? Navigator.of(sheetContext).context;
  Navigator.of(sheetContext).pop();
  // 内置网盘接管（对照版 v1.3.10）：识别到分享链接时先问内置网盘；
  // 未登录/适配待接入的家一律原样交给 push_agent（既有链路零变化）
  final share = PanResolver.instance.detect(content);
  if (share != null) {
    if (!share.provider.adapterReady) {
      SmartDialog.showToast(
          '已识别${share.provider.name}分享，暂不支持内置分享解析，已原样交给接口');
      pushContentViaAgent(content);
      return;
    }
    if (PanResolver.instance.shouldTakeover(share)) {
      var link = share;
      PanResolveResult? resolved;
      String? failure;
      try {
        resolved = await PanResolver.instance.resolveShare(link);
      } on PanDriverException catch (e) {
        failure = e.message;
        if (!link.hasPwd &&
            _looksLikePanPasswordError(e.message) &&
            hostContext.mounted) {
          final pwd =
              await _promptPanPassword(hostContext, share.provider.name);
          if (pwd != null && pwd.trim().isNotEmpty) {
            link = PanShareLink(
              provider: share.provider,
              url: share.url,
              pwd: pwd.trim(),
            );
            try {
              resolved = await PanResolver.instance.resolveShare(link);
              failure = null;
            } on PanDriverException catch (e2) {
              failure = e2.message;
            } catch (_) {
              failure = '解析失败，请稍后重试';
            }
          }
        }
      } catch (_) {
        failure = '解析失败，请稍后重试';
      }
      final first = resolved?.episodes.isNotEmpty == true
          ? resolved!.episodes.first
          : null;
      if (first != null) {
        SmartDialog.showToast(
            '已接管${share.provider.name}分享：共 ${resolved!.episodes.length} 集');
        pushContentViaAgent(first.url);
        return;
      }
      final msg = failure ?? '未解析出可播放的视频';
      SmartDialog.showToast(
          '内置网盘解析失败：$msg，已原样交给接口');
    }
  }
  pushContentViaAgent(content);
}

bool _looksLikePanPasswordError(String message) {
  final lower = message.toLowerCase();
  return message.contains('提取码') ||
      message.contains('访问码') ||
      message.contains('密码') ||
      message.contains('口令') ||
      lower.contains('passcode') ||
      lower.contains('password');
}

Future<String?> _promptPanPassword(
  BuildContext context,
  String providerName,
) async {
  final controller = TextEditingController();
  final result = await showDialog<String>(
    context: context,
    builder: (dialogContext) {
      final cs = Theme.of(dialogContext).colorScheme;
      return AlertDialog(
        title: Text('$providerName 分享需要提取码'),
        content: ClearableTextField(
          controller: controller,
          autofocus: true,
          keyboardType: TextInputType.text,
          textInputAction: TextInputAction.done,
          onSubmitted: (v) => Navigator.of(dialogContext).pop(v.trim()),
          style: const TextStyle(fontSize: 14),
          decoration: InputDecoration(
            isDense: true,
            hintText: '请输入提取码',
            hintStyle: TextStyle(
                fontSize: 13, color: cs.outline.withValues(alpha: 0.9)),
            filled: true,
            fillColor: cs.surfaceContainerHigh,
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide.none,
            ),
          ),
        ),
        actions: [
          dialogActionRow([
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () =>
                  Navigator.of(dialogContext).pop(controller.text),
              child: const Text('重试解析'),
            ),
          ]),
        ],
      );
    },
  );
  // 与 showPushSheet 同：不主动 dispose，交给 GC（退场动画期控件仍持引用）
  return result?.trim();
}
