import 'dart:async' show unawaited;

import 'package:ds_player/common/density.dart';
import 'package:ds_player/common/widgets/app_sheet.dart';
import 'package:ds_player/common/widgets/clearable_text_field.dart';
import 'package:ds_player/common/widgets/dialog_actions.dart';
import 'package:ds_player/models/t4/t4.dart';
import 'package:ds_player/services/automation/ui_actions.dart';
import 'package:ds_player/services/proxy/source_proxy.dart';
import 'package:ds_player/services/site/site_service.dart';
import 'package:ds_player/utils/app_colors.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart';
import 'package:material_ui/material_ui.dart';

/// 源代理设置（v1.3.10 对照）：
/// ① Clash 订阅添加/切换（粘贴订阅地址自动解析节点，免手动编辑配置文件）；
/// ② 代理路由开关 + 本机正向代理地址（Clash/mihomo 混合端口）；
/// ③ 白名单管理哪些源走代理（HTTP T4 / CMS 源经本机代理发出）。
///
/// 诚实边界：本页不拉起 Clash 内核，实际转发依赖用户本机已运行的代理；
/// py/qjs/drpy3/jar 引擎内部各自建网络栈，Dart 侧无法按源分流，列表里
/// 置灰说明。
/// UiActions：labproxy.add / labproxy.route
class SourceProxyPage extends StatefulWidget {
  const SourceProxyPage({super.key});

  @override
  State<SourceProxyPage> createState() => _SourceProxyPageState();
}

class _SourceProxyPageState extends State<SourceProxyPage> {
  final _proxyCtrl = TextEditingController();
  final Set<String> _refreshing = <String>{};
  bool _adding = false;

  @override
  void initState() {
    super.initState();
    SourceProxyStore.instance.ensureLoaded();
    _proxyCtrl.text = SourceProxyStore.instance.localProxy.value;
    UiActions.bindScope('labproxy', {
      'labproxy.add': _addSubscription,
      'labproxy.route': () => _onRouteToggle(!SourceProxyStore.instance.routeEnabled.value),
    });
  }

  @override
  void dispose() {
    UiActions.unbindOwner('labproxy');
    _proxyCtrl.dispose();
    super.dispose();
  }

  Future<void> _addSubscription() async {
    if (_adding) return;
    final draft = await showAppSheet<_SubDraft>(
      context,
      title: '添加 Clash 订阅',
      heightFactor: 0.52,
      child: const _AddSubscriptionSheet(),
    );
    if (draft == null || !mounted) return;
    setState(() => _adding = true);
    try {
      final sub = await SourceProxyStore.instance.addSubscription(
        url: draft.url,
        name: draft.name,
      );
      if (!mounted) return;
      SmartDialog.showToast('已添加「${sub.name}」：${sub.proxyNames.length} 个节点');
    } on SourceProxyException catch (e) {
      if (mounted) SmartDialog.showToast(e.message);
    } catch (e) {
      if (mounted) SmartDialog.showToast('添加失败：$e');
    } finally {
      if (mounted) setState(() => _adding = false);
    }
  }

  Future<void> _refresh(ProxySubscription sub) async {
    if (_refreshing.contains(sub.id)) return;
    setState(() => _refreshing.add(sub.id));
    try {
      final next = await SourceProxyStore.instance.refreshSubscription(sub.id);
      if (mounted) {
        SmartDialog.showToast('已刷新「${next.name}」：${next.proxyNames.length} 个节点');
      }
    } on SourceProxyException catch (e) {
      if (mounted) SmartDialog.showToast(e.message);
    } catch (e) {
      if (mounted) SmartDialog.showToast('刷新失败：$e');
    } finally {
      if (mounted) setState(() => _refreshing.remove(sub.id));
    }
  }

  Future<void> _delete(ProxySubscription sub) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('删除订阅'),
        content: Text('确定删除「${sub.name}」？'),
        actions: [
          dialogActionRow([
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('删除'),
            ),
          ]),
        ],
      ),
    );
    if (ok != true) return;
    SourceProxyStore.instance.removeSubscription(sub.id);
    SmartDialog.showToast('已删除订阅');
  }

  void _activate(ProxySubscription sub) {
    SourceProxyStore.instance.setActive(sub.id);
    SmartDialog.showToast('已切换到「${sub.name}」');
  }

  void _onRouteToggle(bool v) {
    final store = SourceProxyStore.instance;
    if (!v) {
      store.setRouteEnabled(false);
      return;
    }
    if (_proxyCtrl.text.trim().isNotEmpty) {
      final ok = store.setLocalProxy(_proxyCtrl.text);
      if (!ok) {
        SmartDialog.showToast('代理地址格式不对，应为 host:port（如 127.0.0.1:7890）');
        return;
      }
    }
    if (store.localProxy.value.isEmpty) {
      SmartDialog.showToast('请先填写本机代理地址（如 127.0.0.1:7890）');
      return;
    }
    store.setRouteEnabled(true);
    if (List.of(store.whitelist).isEmpty) {
      SmartDialog.showToast('已开启路由：请在下方勾选要走代理的源');
    }
  }

  void _saveProxy() {
    final store = SourceProxyStore.instance;
    final ok = store.setLocalProxy(_proxyCtrl.text);
    if (!ok) {
      SmartDialog.showToast('代理地址格式不对，应为 host:port（如 127.0.0.1:7890）');
      return;
    }
    final cur = store.localProxy.value;
    SmartDialog.showToast(cur.isEmpty ? '已清除本机代理' : '已保存本机代理：$cur');
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final store = SourceProxyStore.instance;
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 16,
        title: const Text('源代理设置'),
      ),
      body: Obx(() {
        final subs = List.of(store.subscriptions);
        final activeId = store.activeId.value;
        final routeOn = store.routeEnabled.value;
        final curProxy = store.localProxy.value;
        final wl = List.of(store.whitelist);
        final sites = Get.isRegistered<SiteController>()
            ? List.of(SiteController.to.sites)
            : <T4Site>[];
        final routable = sites
            .where((s) => !s.isPan && !s.isWeb)
            .toList(growable: false);
        return ListView(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
          children: [
            _banner(cs),
            const SizedBox(height: 8),
            _section(
              cs,
              title: 'Clash 订阅',
              trailing: TextButton.icon(
                onPressed: _adding ? null : _addSubscription,
                icon: _adding
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.add, size: 18),
                label: Text(_adding ? '拉取中…' : '添加'),
              ),
              children: [
                if (subs.isEmpty)
                  Text(
                    '还没有订阅：点「添加」粘贴 Clash 订阅地址，自动解析配置里的节点，免手动编辑配置文件',
                    style: TextStyle(fontSize: 12, color: cs.outline, height: 1.5),
                  )
                else
                  for (final sub in subs) ...[
                    _SubscriptionCard(
                      key: ValueKey(sub.id),
                      sub: sub,
                      active: sub.id == activeId,
                      refreshing: _refreshing.contains(sub.id),
                      onActivate: () => _activate(sub),
                      onRefresh: () => unawaited(_refresh(sub)),
                      onDelete: () => unawaited(_delete(sub)),
                    ),
                    if (sub != subs.last) const SizedBox(height: 8),
                  ],
              ],
            ),
            const SizedBox(height: 8),
            _section(
              cs,
              title: '代理路由',
              children: [
                Row(
                  children: [
                    const Icon(Icons.alt_route, size: 20),
                    const SizedBox(width: 8),
                    const Expanded(
                      child: Text(
                        '启用源代理路由',
                        style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
                      ),
                    ),
                    Switch(
                      value: routeOn,
                      onChanged: _onRouteToggle,
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  '本机代理地址（Clash / mihomo 混合端口，如 127.0.0.1:7890）',
                  style: TextStyle(fontSize: 11, color: cs.outline),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: ClearableTextField(
                        controller: _proxyCtrl,
                        keyboardType: TextInputType.url,
                        textInputAction: TextInputAction.done,
                        onSubmitted: (_) => _saveProxy(),
                        style: const TextStyle(fontSize: 12.5),
                        decoration: const InputDecoration(
                          isDense: true,
                          hintText: '127.0.0.1:7890',
                          contentPadding:
                              EdgeInsets.symmetric(horizontal: 12, vertical: 11),
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton.tonal(
                      onPressed: _saveProxy,
                      child: const Text('保存'),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  curProxy.isEmpty ? '当前未配置本机代理' : '当前本机代理：$curProxy',
                  style: TextStyle(
                    fontSize: 11,
                    color: curProxy.isEmpty ? cs.outline : AppColors.success,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '仅白名单内的 HTTP 协议源（T4 接口 / CMS 采集）请求经本机代理发出；'
                  'py/qjs/drpy3/jar 源的网络在引擎内部，无法按源分流。',
                  style: TextStyle(fontSize: 10.5, color: cs.outline, height: 1.5),
                ),
              ],
            ),
            const SizedBox(height: 8),
            _section(
              cs,
              title: '走代理的源（白名单 · ${wl.length}）',
              children: [
                if (routable.isEmpty)
                  Text(
                    '还没有可选源：先在「设置 → 接口配置」添加源',
                    style: TextStyle(fontSize: 12, color: cs.outline),
                  )
                else
                  for (final s in routable)
                    _whitelistTile(cs, s, wl.contains(s.key)),
              ],
            ),
          ],
        );
      }),
    );
  }

  Widget _banner(ColorScheme cs) => Container(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
        decoration: BoxDecoration(
          color: cs.primaryContainer,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Text(
          '订阅与白名单只负责「哪些源走哪个本机代理」；实际代理转发由你本机运行的 '
          'Clash / mihomo 等提供（填其 HTTP 混合端口）',
          style: TextStyle(fontSize: 12, color: cs.onPrimaryContainer, height: 1.45),
        ),
      );

  Widget _section(
    ColorScheme cs, {
    required String title,
    required List<Widget> children,
    Widget? trailing,
  }) {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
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
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              ?trailing,
            ],
          ),
          const SizedBox(height: 8),
          ...children,
        ],
      ),
    );
  }

  bool _routableSite(T4Site s) =>
      !s.isPy && !s.isQjs && !s.isDrpy3 && !s.isJar && !s.isPan && !s.isWeb;

  String _sourceLabel(T4Site s) {
    if (s.isPy) return 'py 引擎 · 引擎内置网络，不参与代理分流';
    if (s.isQjs) return 'qjs 引擎 · 引擎内置网络，不参与代理分流';
    if (s.isDrpy3) return 'drpy3 引擎 · 引擎内置网络，不参与代理分流';
    if (s.isJar) return 'jar 引擎 · 引擎内置网络，不参与代理分流';
    if (s.isCms) return 'CMS 采集 · HTTP 请求走本机代理';
    return 'HTTP T4 接口 · 请求走本机代理';
  }

  Widget _whitelistTile(ColorScheme cs, T4Site s, bool on) {
    final enabled = _routableSite(s);
    return SwitchListTile(
      contentPadding: EdgeInsets.zero,
      dense: true,
      value: on && enabled,
      title: Text(
        s.name.isEmpty ? s.key : s.name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 13.5,
          color: enabled ? null : cs.outline,
        ),
      ),
      subtitle: Text(
        _sourceLabel(s),
        style: TextStyle(fontSize: 10.5, color: cs.outline),
      ),
      onChanged: enabled
          ? (v) {
              SourceProxyStore.instance.setWhitelisted(s.key, v);
            }
          : null,
    );
  }
}

class _SubDraft {
  const _SubDraft({required this.url, required this.name});

  final String url;
  final String name;
}

/// 添加订阅表单：名称（可空）+ 订阅地址
class _AddSubscriptionSheet extends StatefulWidget {
  const _AddSubscriptionSheet();

  @override
  State<_AddSubscriptionSheet> createState() => _AddSubscriptionSheetState();
}

class _AddSubscriptionSheetState extends State<_AddSubscriptionSheet> {
  final _nameCtrl = TextEditingController();
  final _urlCtrl = TextEditingController();

  @override
  void dispose() {
    _nameCtrl.dispose();
    _urlCtrl.dispose();
    super.dispose();
  }

  void _submit() {
    final url = _urlCtrl.text.trim();
    if (url.isEmpty) {
      SmartDialog.showToast('请填写订阅地址');
      return;
    }
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      SmartDialog.showToast('请输入完整订阅地址（http/https）');
      return;
    }
    Navigator.of(context).pop(
      _SubDraft(url: url, name: _nameCtrl.text.trim()),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '支持 Clash / mihomo 配置（YAML 的 proxies 段）或常见节点订阅链接；'
            '拉取后自动解析节点名，不保存原始配置。',
            style: TextStyle(fontSize: 11.5, color: cs.outline, height: 1.5),
          ),
          const SizedBox(height: 12),
          ClearableTextField(
            controller: _nameCtrl,
            textInputAction: TextInputAction.next,
            style: const TextStyle(fontSize: 13),
            decoration: const InputDecoration(
              isDense: true,
              labelText: '名称（可空）',
              hintText: '例如：机场 A',
              contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 12),
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 10),
          ClearableTextField(
            controller: _urlCtrl,
            keyboardType: TextInputType.url,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _submit(),
            style: const TextStyle(fontSize: 13),
            decoration: const InputDecoration(
              isDense: true,
              labelText: '订阅地址',
              hintText: 'https://…（Clash 订阅链接）',
              contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 12),
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 14),
          SizedBox(
            height: 44,
            child: FilledButton(
              onPressed: _submit,
              child: const Text('添加'),
            ),
          ),
        ],
      ),
    );
  }
}

/// 单条订阅卡：当前徽标 / 切换 / 刷新 / 删除 / 节点列表
class _SubscriptionCard extends StatelessWidget {
  const _SubscriptionCard({
    super.key,
    required this.sub,
    required this.active,
    required this.refreshing,
    required this.onActivate,
    required this.onRefresh,
    required this.onDelete,
  });

  final ProxySubscription sub;
  final bool active;
  final bool refreshing;
  final VoidCallback onActivate;
  final VoidCallback onRefresh;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final preview = sub.proxyNames.take(60).toList(growable: false);
    final more = sub.proxyNames.length - preview.length;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 6, 4),
      decoration: BoxDecoration(
        color: active
            ? cs.primary.withValues(alpha: 0.06)
            : cs.onSurface.withValues(alpha: 0.03),
        borderRadius: BorderRadius.circular(Ds.r3),
        border: Border.all(
          color: active ? cs.primary : cs.outlineVariant,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            sub.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        if (active) ...[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 1,
                            ),
                            decoration: BoxDecoration(
                              color: cs.primary,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              '当前',
                              style: TextStyle(
                                fontSize: 10,
                                color: cs.onPrimary,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      sub.url,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 10.5, color: cs.outline),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '${sub.proxyNames.length} 个节点'
                      '${sub.updatedAt > 0 ? ' · 更新于 ${_formatTime(sub.updatedAt)}' : ''}',
                      style: TextStyle(fontSize: 11, color: cs.outline),
                    ),
                  ],
                ),
              ),
              if (!active)
                TextButton(
                  onPressed: onActivate,
                  child: const Text('设为当前'),
                ),
              IconButton(
                tooltip: '刷新订阅',
                visualDensity: VisualDensity.compact,
                iconSize: 18,
                onPressed: refreshing ? null : onRefresh,
                icon: refreshing
                    ? const SizedBox(
                        width: 15,
                        height: 15,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh),
              ),
              IconButton(
                tooltip: '删除订阅',
                visualDensity: VisualDensity.compact,
                iconSize: 18,
                onPressed: onDelete,
                icon: const Icon(Icons.delete_outline),
              ),
            ],
          ),
          Theme(
            data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
            child: ExpansionTile(
              tilePadding: EdgeInsets.zero,
              childrenPadding: const EdgeInsets.fromLTRB(0, 0, 6, 8),
              title: Text(
                '节点列表（${sub.proxyNames.length}）',
                style: TextStyle(fontSize: 12, color: cs.outline),
              ),
              children: [
                Align(
                  alignment: Alignment.centerLeft,
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final n in preview)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: cs.surface,
                            borderRadius: BorderRadius.circular(Ds.rCapsule),
                            border: Border.all(color: cs.outlineVariant),
                          ),
                          child: Text(
                            n,
                            style: const TextStyle(fontSize: 11),
                          ),
                        ),
                      if (more > 0)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          child: Text(
                            '…还有 $more 个',
                            style: TextStyle(fontSize: 11, color: cs.outline),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  static String _formatTime(int ms) {
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    String two(int n) => n < 10 ? '0$n' : '$n';
    return '${d.month}-${two(d.day)} ${two(d.hour)}:${two(d.minute)}';
  }
}
