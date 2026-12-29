/// 网盘管理 ·「内置网盘」页签（对照版 v1.3.10 形态）：
/// 工具条「接管 x/17 + 全部开启/全部关闭 + 刷新」、说明文案、
/// 17 家网盘品牌卡（状态点 / 登录方式 / 接管开关 / 进入登录面板）。
///
/// 数据来源：
/// - 网盘静态元数据 → pan_provider.dart（顺序与 pan-driver ORDER 一致）
/// - 凭据 / 接管开关 → PanStore（仅本机 setting box）
/// - 服务探活 / 驱动元数据 / 登录校验 → 本机 pan-driver 服务 HTTP
library;

import 'dart:async' show unawaited;

import 'package:ds_player/common/density.dart';
import 'package:ds_player/pages/settings/pan/pan_brand_tile.dart';
import 'package:ds_player/pages/settings/pan/pan_login_sheet.dart';
import 'package:ds_player/services/automation/ui_actions.dart';
import 'package:ds_player/services/binary_plugin/service_manager.dart';
import 'package:ds_player/services/pan/pan_driver_adapter.dart'
    show isPanAuthError;
import 'package:ds_player/services/pan/pan_driver_bootstrap.dart';
import 'package:ds_player/services/pan/pan_driver_client.dart';
import 'package:ds_player/services/pan/pan_driver_guard.dart';
import 'package:ds_player/services/pan/pan_provider.dart';
import 'package:ds_player/services/pan/pan_store.dart';
import 'package:ds_player/utils/app_colors.dart';
import 'package:get/get.dart';
import 'package:material_ui/material_ui.dart';

const _skyBlueDeep = Color(0xFF3B95EE);

class PanBuiltinTab extends StatefulWidget {
  const PanBuiltinTab({super.key});

  @override
  State<PanBuiltinTab> createState() => _PanBuiltinTabState();
}

class _PanBuiltinTabState extends State<PanBuiltinTab> {
  final PanDriverClient _client = PanDriverClient.instance;

  bool _refreshing = false;
  String _hint = '';
  bool _needRuntime = false;
  bool _fixing = false;
  String _fixStage = '';

  @override
  void initState() {
    super.initState();
    PanStore.instance.ensureLoaded();
    _bindActions();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_refresh());
    });
  }

  @override
  void dispose() {
    UiActions.unbindOwner('pan_builtin');
    super.dispose();
  }

  void _bindActions() {
    final actions = <String, VoidCallback>{
      'pan.builtin.refresh': () => unawaited(_refresh()),
      'pan.builtin.all_on': () => PanStore.instance.setAllTakeover(true),
      'pan.builtin.all_off': () => PanStore.instance.setAllTakeover(false),
    };
    for (final p in panProviders) {
      actions['pan.builtin.item.${p.key}'] = () => _openLogin(p);
      actions['pan.builtin.switch.${p.key}'] = () => PanStore.instance
          .setTakeover(p.key, !PanStore.instance.rawTakeover(p.key));
    }
    UiActions.bindScope('pan_builtin', actions);
  }

  void _openLogin(PanProvider provider) {
    // 图1 形态：居中「选择登录方式」弹窗（原底部弹层已下线）
    unawaited(showPanLoginDialog(context, provider));
  }

  Future<void> _refresh() async {
    if (_refreshing) return;
    setState(() {
      _refreshing = true;
      _hint = '';
    });
    var hint = '';
    Map<String, PanDriverDrive>? loaded;
    try {
      // 进页先自愈：已装服务直接启动/探活；缺驱动包或 nodejs 运行时
      // 给一键修复（用户确认后从市场安装，不静默下载）。
      final boot = await PanDriverBootstrap.ensure();
      if (!mounted) return;
      _needRuntime = boot.needRuntime;
      if (!boot.ok) {
        setState(() {
          _refreshing = false;
          _hint = boot.message;
        });
        return;
      }
      await ServiceManager.ensureLoaded();
      if (ServiceManager.byId(panDriverServiceId) == null) {
        hint = '未安装「网盘驱动」服务：请到「插件中心 → 市场」安装并启动，再点右上角刷新';
      } else {
        // 不信任 ServiceManager 的内存状态：App 回前台后 node 子进程常被
        // 系统回收，而 statusOf 仍是 running/unhealthy。统一走前台看护的
        // 真实就绪口径（/health + token），不健康当场自愈，不再要求用户
        // 手动去「插件中心 → 服务」启动或反复点刷新。
        var healthy = await PanDriverGuard.isReady();
        if (!healthy) {
          await PanDriverGuard.ensureReady(force: true);
          healthy = await PanDriverGuard.isReady();
        }
        if (!healthy) {
          hint = '网盘驱动服务未运行：请点「一键修复网盘驱动」，或到「插件中心 → 服务」查看日志';
        } else {
          final list = await _client.drives();
          loaded = {for (final d in list) d.id: d};
        }
      }
    } on PanDriverException catch (e) {
      hint = e.message.isNotEmpty ? e.message : '网盘驱动服务暂不可用，请稍后重试';
    } catch (_) {
      hint = '网盘驱动服务暂不可用，请稍后重试';
    }
    if (!mounted) return;
    setState(() {
      _refreshing = false;
      _hint = hint;
    });
    final drives = loaded;
    if (drives != null) unawaited(_probeAccounts(drives));
  }

  /// 「一键安装并启动」：允许从市场下载驱动包与 nodejs 运行时后刷新
  Future<void> _fixDriver() async {
    if (_fixing) return;
    setState(() {
      _fixing = true;
      _fixStage = '正在检查网盘驱动…';
    });
    final r = await PanDriverBootstrap.ensure(
      allowRuntimeDownload: true,
      onProgress: (s) {
        if (mounted) setState(() => _fixStage = s);
      },
    );
    if (!mounted) return;
    setState(() {
      _fixing = false;
      _fixStage = r.message;
      _needRuntime = r.needRuntime;
      _hint = r.ok ? '' : r.message;
    });
    if (r.ok) await _refresh();
  }

  /// 进页静默校验已登录账号（仅支持 probe 的驱动、且未标记失效的）
  Future<void> _probeAccounts(Map<String, PanDriverDrive> drives) async {
    final store = PanStore.instance;
    final snapshot = Map<String, PanAccount>.from(store.accounts);
    for (final p in panProviders) {
      final drive = drives[p.key];
      if (drive == null || !drive.probeable) continue;
      final acc = snapshot[p.key];
      if (acc == null || !acc.hasCredential || acc.invalid) continue;
      try {
        final res = await _client.probe(p.key, acc.auth);
        if (!mounted) return;
        final cur = store.accountOf(p.key);
        if (!identical(cur, acc)) continue;
        if (!res.ok) {
          store.setInvalid(p.key, true);
          continue;
        }
        store.markChecked(
          p.key,
          authPatch: res.authPatch.isEmpty ? null : res.authPatch,
          displayName: res.accountName,
        );
      } on PanDriverException catch (e) {
        if (!mounted) return;
        final cur = store.accountOf(p.key);
        if (!identical(cur, acc)) continue;
        if (isPanAuthError(e)) store.setInvalid(p.key, true);
      } catch (_) {
        // 探活失败不影响列表展示
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Obx(() {
      // 同步段快照：Obx 依赖注册只在同步执行期有效
      final accounts = Map<String, PanAccount>.from(PanStore.instance.accounts);
      final takeover =
          Map<String, bool>.from(PanStore.instance.takeover);
      var onCount = 0;
      for (final p in panProviders) {
        if (takeover[p.key] ?? true) onCount++;
      }
      return Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 8, 2),
            child: Row(
              children: [
                Text(
                  '接管 $onCount/${panProviders.length}',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: AppColors.text1,
                  ),
                ),
                const Spacer(),
                _toolButton(
                  '全部开启',
                  () => PanStore.instance.setAllTakeover(true),
                ),
                _toolButton(
                  '全部关闭',
                  () => PanStore.instance.setAllTakeover(false),
                ),
                IconButton(
                  tooltip: '刷新',
                  visualDensity: VisualDensity.compact,
                  iconSize: 22,
                  onPressed: _refreshing ? null : () => unawaited(_refresh()),
                  icon: _refreshing
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.refresh),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                '开：该家网盘链接由内置网盘解析播放，夸克登录态同步给接口；关：原样交给接口的网盘解析，不同步',
                style: TextStyle(
                  fontSize: 12,
                  height: 1.35,
                  color: AppColors.text3,
                ),
              ),
            ),
          ),
          if (_hint.isNotEmpty)
            Container(
              width: double.infinity,
              margin: const EdgeInsets.fromLTRB(12, 0, 12, 8),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: cs.primary.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(top: 1),
                        child: Icon(Icons.info_outline,
                            size: 16, color: cs.primary),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _hint,
                          style: TextStyle(
                            fontSize: 12,
                            height: 1.35,
                            color: AppColors.text2,
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (_fixStage.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 6, left: 24),
                      child: Text(
                        _fixStage,
                        style:
                            TextStyle(fontSize: 11.5, color: AppColors.text3),
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: FilledButton.icon(
                        key: const ValueKey('pan_builtin_fix_driver'),
                        onPressed: _fixing ? null : () => unawaited(_fixDriver()),
                        icon: _fixing
                            ? const SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(
                                    strokeWidth: 2),
                              )
                            : const Icon(Icons.build_outlined, size: 17),
                        label: Text(_needRuntime
                            ? '一键安装并启动（约 31MB）'
                            : '一键修复网盘驱动'),
                        style: FilledButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          textStyle: const TextStyle(fontSize: 12.5),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          Expanded(
            child: ListView.separated(
              padding: EdgeInsets.fromLTRB(
                12,
                2,
                12,
                24 + MediaQuery.paddingOf(context).bottom,
              ),
              itemCount: panProviders.length,
              separatorBuilder: (_, _) => const SizedBox(height: 8),
              itemBuilder: (_, i) {
                final p = panProviders[i];
                return _PanProviderCard(
                  key: ValueKey('pan_builtin_${p.key}'),
                  provider: p,
                  account: accounts[p.key],
                  takeoverOn: takeover[p.key] ?? true,
                  onTap: () => _openLogin(p),
                  onTakeoverChanged: (v) =>
                      PanStore.instance.setTakeover(p.key, v),
                );
              },
            ),
          ),
        ],
      );
    });
  }

  Widget _toolButton(String label, VoidCallback onTap) {
    return TextButton(
      onPressed: onTap,
      style: TextButton.styleFrom(
        visualDensity: VisualDensity.compact,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        minimumSize: const Size(0, 32),
        padding: const EdgeInsets.symmetric(horizontal: 8),
        textStyle: const TextStyle(fontSize: 12.5),
      ),
      child: Text(label),
    );
  }
}

class _PanProviderCard extends StatelessWidget {
  const _PanProviderCard({
    super.key,
    required this.provider,
    required this.account,
    required this.takeoverOn,
    required this.onTap,
    required this.onTakeoverChanged,
  });

  final PanProvider provider;
  final PanAccount? account;
  final bool takeoverOn;
  final VoidCallback onTap;
  final ValueChanged<bool> onTakeoverChanged;

  Color get _dotColor {
    final acc = account;
    if (acc == null || !acc.hasCredential) {
      return AppColors.text3.withValues(alpha: 0.5);
    }
    return acc.invalid ? AppColors.danger : AppColors.success;
  }

  String get _statusLabel {
    final acc = account;
    if (acc == null) return '未登录';
    return acc.statusLabel;
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final modes = provider.logins.map((k) => k.shortLabel).join(' / ');
    return DecoratedBox(
      decoration: BoxDecoration(
        color: cs.surface,
        borderRadius: BorderRadius.circular(12),
        border: AppColors.cardBorder,
      ),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
            child: Row(
              children: [
                PanBrandTile(providerKey: provider.key, size: 42),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              provider.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 14.5,
                                fontWeight: FontWeight.w600,
                                color: AppColors.text1,
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          Container(
                            width: 7,
                            height: 7,
                            decoration: BoxDecoration(
                              color: _dotColor,
                              shape: BoxShape.circle,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '$_statusLabel · $modes',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: AppColors.text3,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 4),
                Switch(
                  value: takeoverOn,
                  onChanged: onTakeoverChanged,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                const Padding(
                  padding: EdgeInsets.only(left: 2, right: 4),
                  child: Icon(
                    Icons.chevron_right,
                    size: Ds.ic4 + 2,
                    color: _skyBlueDeep,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
