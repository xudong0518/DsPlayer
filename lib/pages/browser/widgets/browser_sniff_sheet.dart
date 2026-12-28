/// 自动嗅探结果面板（首页浏览器工具栏数字红点/雷达键打开）：
/// 实时展示当前标签嗅到的媒体候选，支持复制直链与经推送链直接播放。
library;

import 'package:ds_player/common/density.dart';
import 'package:ds_player/pages/browser/browser_controller.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart';
import 'package:material_ui/material_ui.dart';

/// 由 L3 以 `showAppSheetBox` 打开；pop 携带选中的直链（未选中为 null）。
class BrowserSniffSheet extends StatelessWidget {
  const BrowserSniffSheet({
    super.key,
    required this.controller,
    required this.tab,
  });

  final BrowserController controller;
  final BrowserTabRuntime tab;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return SizedBox(
      height: MediaQuery.sizeOf(context).height * 0.6,
      child: SafeArea(
        child: Obx(() {
          // 同步段读 sniffHits：面板打开期间新候选/清空即时刷新
          final hits = List.of(tab.sniffHits);
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 8, 6),
                child: Row(
                  children: [
                    Text(
                      '嗅探结果 (${hits.length})',
                      style: const TextStyle(
                        fontSize: Ds.fsHead,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const Spacer(),
                    if (hits.isNotEmpty)
                      TextButton(
                        onPressed: () {
                          tab.sniffHits.clear();
                          SmartDialog.showToast('已清空嗅探结果');
                        },
                        child: const Text('清空'),
                      ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Text(
                  '自动嗅探到的媒体候选（可能含多个清晰度/分段），点「推送」直接播放',
                  style: TextStyle(fontSize: Ds.fsBadge, color: cs.outline),
                ),
              ),
              Expanded(
                child: hits.isEmpty
                    ? Center(
                        child: Text(
                          '暂无嗅探结果\n浏览网页触发媒体加载后会自动出现在这里',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: Ds.fsBody,
                            color: cs.outline,
                            height: 1.6,
                          ),
                        ),
                      )
                    : ListView.separated(
                        padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                        itemCount: hits.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 6),
                        itemBuilder: (context, i) {
                          final url = hits[i];
                          return Container(
                            padding: const EdgeInsets.fromLTRB(10, 6, 6, 6),
                            decoration: BoxDecoration(
                              color: cs.onSurface.withValues(alpha: 0.04),
                              borderRadius: BorderRadius.circular(Ds.r3),
                              border: Border.all(color: cs.outlineVariant),
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: SelectableText(
                                    url,
                                    maxLines: 2,
                                    style: const TextStyle(
                                      fontSize: 11.5,
                                      fontFamily: 'monospace',
                                      height: 1.3,
                                    ),
                                  ),
                                ),
                                IconButton(
                                  tooltip: '复制直链',
                                  visualDensity: VisualDensity.compact,
                                  iconSize: Ds.ic3,
                                  onPressed: () {
                                    Clipboard.setData(
                                      ClipboardData(text: url),
                                    );
                                    SmartDialog.showToast('已复制直链');
                                  },
                                  icon: const Icon(Icons.copy),
                                ),
                                FilledButton.tonalIcon(
                                  onPressed: () =>
                                      Navigator.of(context).pop(url),
                                  icon: const Icon(
                                    Icons.play_circle,
                                    size: Ds.ic3,
                                  ),
                                  label: const Text(
                                    '推送',
                                    style: TextStyle(fontSize: 12.5),
                                  ),
                                ),
                              ],
                            ),
                          );
                        },
                      ),
              ),
            ],
          );
        }),
      ),
    );
  }
}
