import 'dart:io' show Platform;

import 'package:collection/collection.dart' show IterableExtension;
import 'package:ds_player/common/widgets/app_sheet.dart' show showAppSheet;
import 'package:ds_player/common/widgets/confirm.dart';
import 'package:ds_player/common/widgets/clearable_text_field.dart';
import 'package:ds_player/pages/common/focus/ds_focus_box.dart';
import 'package:ds_player/pages/plugins/widgets/plugin_card.dart';
import 'package:ds_player/pages/plugins/widgets/vpm_import_flow.dart';
import 'package:ds_player/pages/shell/shell_page.dart' show ShellController;
import 'package:ds_player/services/site/site_service.dart';
import 'package:ds_player/services/automation/ui_actions.dart';
import 'package:ds_player/services/vpm_plugin/vpm_plugin_manager.dart';
import 'package:ds_player/utils/app_colors.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart';
import 'package:material_ui/material_ui.dart';

/// 插件中心第 5 tab「模块」：VPM 模块（.vpm 包）列表与管理——
/// 导入（预检→首装信任确认→安装，见 vpm_import_flow）、启停开关、
/// 打开模块页面、日志查看、卸载。数据经 VpmPluginManager.modules
/// ValueNotifier 广播，本 tab 只订阅呈现，不自持列表副本。
///
/// 桌面（Windows 等非 Android）诚实提示「VPM 模块仅 Android 支持」，
/// 不渲染假列表/假按钮（能力边界诚实表达）。
class VpmModulesTab extends StatefulWidget {
  const VpmModulesTab({super.key});

  @override
  State<VpmModulesTab> createState() => _VpmModulesTabState();
}

class _VpmModulesTabState extends State<VpmModulesTab> {
  /// 首次加载完成标记（区分「加载中」与「已确认 0 个模块」空态）
  bool _loaded = false;

  /// 正在执行启停/卸载的模块 id（卡片按钮 busy 态，防重复点）
  final Set<String> _busyIds = {};

  /// 已展开敏感能力授权区的模块 id
  final Set<String> _expandedIds = {};

  @override
  void initState() {
    super.initState();
    if (Platform.isAndroid) {
      _refresh();
    } else {
      _loaded = true;
    }
  }

  @override
  void dispose() {
    UiActions.unbindOwner('plugins_vpm');
    super.dispose();
  }

  Future<void> _refresh() async {
    await VpmPluginManager.listModules();
    if (mounted) setState(() => _loaded = true);
  }

  Future<void> _import() async {
    final ok = await pickAndImportVpmPackage(context);
    if (ok && mounted) setState(() => _loaded = true);
  }

  Future<void> _toggle(VpmModuleInfo module, bool enabled) async {
    if (_busyIds.contains(module.id)) return;
    setState(() {
      _busyIds.add(module.id);
    });
    final r = await VpmPluginManager.setEnabled(module.id, enabled: enabled);
    if (!mounted) return;
    setState(() {
      _busyIds.remove(module.id);
    });
    SmartDialog.showToast(
      r.ok
          ? (enabled
              ? '模块「${module.displayName}」已启用'
              : '模块「${module.displayName}」已停用')
          : r.displayError,
    );
  }

  Future<void> _openPage(VpmModuleInfo module) async {
    if (!module.enabled) {
      SmartDialog.showToast('模块已停用，请先启用');
      return;
    }
    final r = await VpmPluginManager.openPage(module.id);
    if (!r.ok) SmartDialog.showToast(r.displayError);
  }

  Future<void> _uninstall(VpmModuleInfo module) async {
    if (_busyIds.contains(module.id)) return;
    final ok = await confirmAction(
      context,
      content: '卸载模块「${module.displayName}」？模块数据与信任记录将一并删除，'
          '再次导入需重新确认签名信任。',
      confirmText: '卸载',
    );
    if (!ok || !mounted) return;
    setState(() {
      _busyIds.add(module.id);
    });
    final r = await VpmPluginManager.uninstall(module.id);
    if (!mounted) return;
    setState(() {
      _busyIds.remove(module.id);
    });
    SmartDialog.showToast(
      r.ok ? '模块「${module.displayName}」已卸载' : r.displayError,
    );
  }

  Future<void> _showLogs(VpmModuleInfo module) async {
    final r = await VpmPluginManager.moduleLogs(module.id);
    if (!mounted) return;
    if (!r.ok) {
      SmartDialog.showToast(r.displayError);
      return;
    }
    final lines = r.value ?? const <String>[];
    // 自动化语义 id：日志弹层关闭（弹层期间注册、关闭即注销）
    UiActions.bindScope('plugins_vpm_logs', {
      'plugins.vpm.logs.close.${module.actionSuffix}': Get.back<void>,
    });
    try {
      await showAppSheet<void>(
        context,
        title: '模块日志 · ${module.displayName}',
        heightFactor: 0.6,
        child: lines.isEmpty
            ? Center(
                child: Text(
                  '暂无日志',
                  style: TextStyle(fontSize: 13, color: AppColors.text3),
                ),
              )
            : ListView.builder(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                itemCount: lines.length,
                itemBuilder: (_, i) => SelectableText(
                  lines[i],
                  style: TextStyle(
                    fontSize: 11,
                    height: 1.5,
                    fontFamily: 'monospace',
                    color: AppColors.text2,
                  ),
                ),
              ),
      );
    } finally {
      UiActions.unbindOwner('plugins_vpm_logs');
    }
  }

  Future<void> _run(VpmModuleInfo m, Future<VpmResult<dynamic>> Function() op,
      String okText) async {
    if (_busyIds.contains(m.id)) return;
    setState(() => _busyIds.add(m.id));
    final r = await op();
    if (!mounted) return;
    setState(() => _busyIds.remove(m.id));
    SmartDialog.showToast(r.ok ? okText : r.displayError);
  }

  Future<void> _pin(VpmModuleInfo m) => _run(
        m,
        () => VpmPluginManager.setPinned(m.id, pinned: !m.pinned),
        m.pinned ? '已取消置顶' : '已置顶',
      );

  /// 打开站源（第二期业务映射）：查注册站源 → 同步注入点播列表 →
  /// 选中该站源并切到点播页。未注册/停用给明确提示。
  Future<void> _openSource(VpmModuleInfo m) async {
    // 点击必有可见反馈：任何失败/异常都 toast 说明，绝不静默
    // （真机实证：旧版只切后台 tab 不退插件路由页，成功也像没反应）。
    try {
      final r = await VpmPluginManager.openSourceSites(m.id);
      if (!mounted) return;
      if (!r.ok) {
        SmartDialog.showToast(r.displayError);
        return;
      }
      final sources = r.value ?? const [];
      if (sources.isEmpty) {
        SmartDialog.showToast('该模块尚未注册站源');
        return;
      }
      // 模块列表可能未含最新 sources：先刷新再派生注入
      await VpmPluginManager.listModules();
      if (!mounted) return;
      final site = SiteController.to.byKey(sources.first.key);
      if (site == null) {
        SmartDialog.showToast('站源注入失败，请确认模块已启用后重试');
        return;
      }
      SiteController.to.setCurrent(site);
      // 插件中心是压在壳上的路由页：先退回壳再切点播 tab，
      // 只 switchToId 会切后台 tab、当前页纹丝不动（假死感）。
      Get.until((route) => route.isFirst);
      final switched = ShellController.to.switchToId('nav.vod');
      SmartDialog.showToast(
        switched
            ? '已切换到站源「${site.name}」，回点播页可见'
            : '已切换到站源「${site.name}」，点播页未开启请在外观设置打开',
      );
    } catch (e) {
      if (mounted) SmartDialog.showToast('打开站源失败：$e');
    }
  }

  Future<void> _importConfig(VpmModuleInfo m) async {
    final res = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['json', 'txt'],
    );
    final path = res.singleOrNull?.path;
    if (path == null || !mounted) return;
    await _run(m, () => VpmPluginManager.importConfig(m.id, path), '配置已导入并分配');
  }

  Future<void> _assignConfig(VpmModuleInfo m) async {
    final current = await VpmPluginManager.getConfig(m.id);
    if (!mounted) return;
    final controller = TextEditingController(text: current.value ?? '');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('分配配置 · ${m.displayName}'),
        content: ClearableTextField(
          controller: controller,
          // 长 JSON 配置不给一键清除（误触整段丢失）；TV 自绘键盘
          // 接管不受 clearable 影响。注：自绘键盘单次追加上限 500 字
          // （存量文本不截断，超长追加走键盘内系统输入法解锁通道）
          clearable: false,
          maxLines: 12,
          style: const TextStyle(fontSize: 12, fontFamily: 'monospace'),
          decoration: const InputDecoration(
            hintText: '粘贴或编辑 JSON 配置',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('保存分配')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await _run(m, () => VpmPluginManager.assignConfig(m.id, controller.text), '配置已分配');
  }

  Future<void> _clearData(VpmModuleInfo m) async {
    final ok = await confirmAction(
      context,
      content: '清除模块「${m.displayName}」的数据与缓存？安装与已分配配置保留，模块内账号/进度等数据将被删除。',
      confirmText: '清除数据',
    );
    if (!ok || !mounted) return;
    await _run(m, () => VpmPluginManager.clearData(m.id), '模块数据已清除');
  }

  Future<void> _shortcut(VpmModuleInfo m) => _run(
        m,
        () => VpmPluginManager.createShortcut(m.id),
        '已请求添加桌面快捷方式（桌面可能弹确认）',
      );

  Future<void> _grant(VpmModuleInfo m, bool granted) => _run(
        m,
        () => VpmPluginManager.setSensitiveGrant(
          m.id,
          grant: 'configTakeover',
          granted: granted,
        ),
        granted ? '已授权配置接管' : '已撤销配置接管授权',
      );

  /// 自动化语义 id（真机禁坐标盲点）：导入/刷新 + 每模块操作。
  /// 每模块 id 形如 plugins.vpm.toggle.<模块id>（模块 id 的非法字符
  /// 已在 actionSuffix 归一，点号保留）。必须在列表 builder 内调用——
  /// modules 变化只重建 builder 子树，外层 build 不重跑，放外层会让
  /// 新装模块的 id 缺席、已卸模块的 id 残留。
  void _bindActions(List<VpmModuleInfo> modules) {
    UiActions.bindScope('plugins_vpm', {
      'plugins.vpm.import': _import,
      'plugins.vpm.refresh': _refresh,
      for (final m in modules) ...{
        'plugins.vpm.toggle.${m.actionSuffix}': () => _toggle(m, !m.enabled),
        'plugins.vpm.open.${m.actionSuffix}': () => _openPage(m),
        'plugins.vpm.logs.${m.actionSuffix}': () => _showLogs(m),
        'plugins.vpm.uninstall.${m.actionSuffix}': () => _uninstall(m),
        'plugins.vpm.pin.${m.actionSuffix}': () => _pin(m),
        'plugins.vpm.source.${m.actionSuffix}': () => _openSource(m),
        'plugins.vpm.importConfig.${m.actionSuffix}': () => _importConfig(m),
        'plugins.vpm.assignConfig.${m.actionSuffix}': () => _assignConfig(m),
        'plugins.vpm.clearData.${m.actionSuffix}': () => _clearData(m),
        'plugins.vpm.shortcut.${m.actionSuffix}': () => _shortcut(m),
        'plugins.vpm.grant.${m.actionSuffix}': () => _grant(m, !m.configTakeover),
      },
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!Platform.isAndroid) {
      _bindActions(const []);
      return _unsupportedBody();
    }
    return ValueListenableBuilder<List<VpmModuleInfo>>(
      valueListenable: VpmPluginManager.modules,
      builder: (context, list, _) {
        _bindActions(list);
        return ValueListenableBuilder<bool>(
          valueListenable: VpmPluginManager.loading,
          builder: (context, loading, _) {
            return ValueListenableBuilder<String?>(
              valueListenable: VpmPluginManager.lastError,
              builder: (context, error, _) =>
                  _androidBody(list, loading: loading, error: error),
            );
          },
        );
      },
    );
  }

  /// 非 Android 诚实空态：只说明边界，不给假入口
  Widget _unsupportedBody() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.extension_outlined, size: 40, color: AppColors.text3),
            const SizedBox(height: 12),
            Text(
              'VPM 模块仅 Android 支持',
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: AppColors.text1,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '桌面端无法安装与运行 .vpm 模块包，请在 Android 设备上导入使用。',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12,
                height: 1.5,
                color: AppColors.text2,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _androidBody(
    List<VpmModuleInfo> list, {
    required bool loading,
    required String? error,
  }) {
    final cs = Theme.of(context).colorScheme;
    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 88),
      children: [
        // 摘要横幅（与插件 tab 同款 tonal 形态）：已装数 + 刷新 + 导入
        Container(
          margin: const EdgeInsets.fromLTRB(0, 12, 0, 8),
          padding: const EdgeInsets.fromLTRB(16, 6, 8, 6),
          decoration: BoxDecoration(
            color: cs.primaryContainer,
            borderRadius: BorderRadius.circular(16),
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '已装 ${list.length} 个模块',
                  style: TextStyle(
                    fontSize: 13,
                    color: cs.onPrimaryContainer,
                  ),
                ),
              ),
              // TV 焦点可见框（2026-12-29 真机：横幅刷新钮只能下移、
              // 上不到顶部——裸按钮焦点落点弱且逃逸落点不可见；
              // DsFocusBox 原子化 + 描边光晕 + OK 激活，触摸不变）
              DsFocusBox(
                borderRadius: 10,
                onActivate: loading ? null : _refresh,
                child: IconButton(
                  tooltip: '刷新模块列表',
                  visualDensity: VisualDensity.compact,
                  onPressed: loading ? null : _refresh,
                  icon: loading
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : Icon(
                          Icons.refresh,
                          size: 18,
                          color: cs.onPrimaryContainer,
                        ),
                ),
              ),
              DsFocusBox(
                borderRadius: 10,
                onActivate: _import,
                child: FilledButton.icon(
                  onPressed: _import,
                  icon: const Icon(Icons.add, size: 16),
                  label: const Text('导入模块', style: TextStyle(fontSize: 13)),
                ),
              ),
            ],
          ),
        ),
        if (error != null)
          Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: AppColors.danger.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: AppColors.danger.withValues(alpha: 0.35),
              ),
            ),
            child: Text(
              error,
              style: TextStyle(fontSize: 12, color: AppColors.danger),
            ),
          ),
        if (!_loaded && loading)
          const Padding(
            padding: EdgeInsets.only(top: 48),
            child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
          )
        else if (list.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 48),
            child: Column(
              children: [
                Icon(
                  Icons.extension_outlined,
                  size: 40,
                  color: AppColors.text3,
                ),
                const SizedBox(height: 12),
                Text(
                  '尚未安装任何模块',
                  style: TextStyle(fontSize: 14, color: AppColors.text2),
                ),
                const SizedBox(height: 6),
                Text(
                  '点「导入模块」选择 .vpm 包，首次安装需确认签名信任。',
                  style: TextStyle(fontSize: 12, color: AppColors.text3),
                ),
              ],
            ),
          )
        else
          for (final m in list)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: _moduleCard(m),
            ),
      ],
    );
  }

  Widget _moduleCard(VpmModuleInfo m) {
    final busy = _busyIds.contains(m.id);
    final expanded = _expandedIds.contains(m.id);
    final status = [
      'VPM 模块',
      if (m.versionLabel.isNotEmpty) 'v${m.versionLabel}',
      if (m.fingerprint.isNotEmpty)
        '发布者 ${m.fingerprint.length > 8 ? m.fingerprint.substring(0, 8) : m.fingerprint}',
      m.enabled ? '已启用' : '已停用',
      if (m.pinned) '已置顶',
    ].join(' · ');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PluginCard(
          icon: Icons.extension_outlined,
          title: m.displayName,
          enabled: m.enabled,
          onToggle: busy ? null : (v) => _toggle(m, v),
          statusLine: status,
          description: m.description.isNotEmpty ? m.description : m.id,
          hints: [
            if (m.sourceNames.isNotEmpty)
              PluginCardHint('站源：${m.sourceNames.join('、')}'),
            if (m.fingerprint.isNotEmpty)
              PluginCardHint('签名指纹 ${m.fingerprint}'),
            PluginCardHint(
              m.hasAssignedConfig ? '已分配配置' : '尚未分配配置',
            ),
            if (!m.hasPage) const PluginCardHint('该模块未提供可打开的页面'),
          ],
          specialActions: [
            PluginCardAction(
              m.pinned ? '取消置顶' : '置顶',
              m.pinned ? Icons.push_pin : Icons.push_pin_outlined,
              () => _pin(m),
              busy: busy,
            ),
            if (m.hasPage)
              PluginCardAction('打开', Icons.open_in_new, () => _openPage(m), busy: busy),
            PluginCardAction('打开站源', Icons.travel_explore, () => _openSource(m), busy: busy),
            PluginCardAction('查看日志', Icons.article_outlined, () => _showLogs(m), busy: busy),
            PluginCardAction('导入配置', Icons.upload_file, () => _importConfig(m), busy: busy),
            PluginCardAction('分配配置', Icons.assignment_outlined, () => _assignConfig(m), busy: busy),
            PluginCardAction('添加到桌面', Icons.add_to_home_screen, () => _shortcut(m), busy: busy),
            PluginCardAction('清除数据', Icons.cleaning_services_outlined, () => _clearData(m),
                danger: true, busy: busy),
            PluginCardAction(
              expanded ? '收起授权' : '敏感能力授权',
              Icons.admin_panel_settings_outlined,
              () => setState(() {
                expanded ? _expandedIds.remove(m.id) : _expandedIds.add(m.id);
              }),
            ),
          ],
          uninstall: PluginCardAction(
            '卸载',
            Icons.delete_outline,
            () => _uninstall(m),
            danger: true,
            busy: busy,
          ),
        ),
        if (expanded)
          Container(
            margin: const EdgeInsets.only(top: 6),
            padding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surfaceContainerLow,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  '敏感能力授权（默认关，安装不等于授权）',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                ),
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text('配置接管', style: TextStyle(fontSize: 13)),
                          Text(
                            '允许模块接管已分配配置的 normalizeConfig',
                            style: TextStyle(fontSize: 12, color: AppColors.text3),
                          ),
                        ],
                      ),
                    ),
                    DsFocusBox(
                      borderRadius: 16,
                      onActivate:
                          busy ? null : () => _grant(m, !m.configTakeover),
                      child: Switch(
                        value: m.configTakeover,
                        onChanged: busy ? null : (v) => _grant(m, v),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
      ],
    );
  }
}
