/// 网盘管理（v1.3.10 对照版，入口在实验室页底部）：
/// - 「内置网盘」：17 家网盘接管开关 + 账号登录 / 校验 / 退出（走本机 pan-driver）；
/// - 「自建网盘」：WebDAV / Alist / Emby 三协议账号添加、连接测试与编辑删除；
///   保存即由 SiteController 派生 `pan_<id>` 虚拟点播源（点播页逐层浏览目录、直接播放）。
library;

import 'dart:async' show unawaited;

import 'package:ds_player/common/density.dart';
import 'package:ds_player/common/widgets/app_sheet.dart';
import 'package:ds_player/common/widgets/clearable_text_field.dart';
import 'package:ds_player/common/widgets/dialog_actions.dart';
import 'package:ds_player/pages/settings/pan/pan_builtin_tab.dart';
import 'package:ds_player/pages/common/focus/page_first_focus.dart';
import 'package:ds_player/pages/shell/shell_page.dart';
import 'package:ds_player/services/automation/ui_actions.dart';
import 'package:ds_player/services/log/log_bus.dart';
import 'package:ds_player/services/log/log_level.dart';
import 'package:ds_player/services/pan/pan_drive.dart';
import 'package:ds_player/services/pan/pan_driver_bootstrap.dart';
import 'package:ds_player/services/pan/pan_drive_client.dart';
import 'package:ds_player/services/site/site_service.dart';
import 'package:ds_player/utils/app_background.dart';
import 'package:ds_player/utils/app_colors.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart';
import 'package:material_ui/material_ui.dart';

// 对照图里的蓝色云朵 / 加号 / 展开箭头是装饰插画色；主按钮、开关、分段
// 选中态仍走 ColorScheme.primary，随用户主题色（截图中的棕色即主题色）。
const _skyBlueLight = Color(0xFFD8F1FF);
const _skyBlueMid = Color(0xFF7FC6FF);
const _skyBlueDeep = Color(0xFF3B95EE);

/// 网盘账号增删改后刷新虚拟源（站点列表 / 点播选源即时可见）
void refreshPanDriveSites() {
  if (Get.isRegistered<SiteController>()) {
    SiteController.to.refreshPanSites();
  }
  // v1.3.60：账号增删/启停联动底栏托管「网盘」tab
  if (Get.isRegistered<ShellController>()) {
    ShellController.to.syncPanTab();
  }
}

/// 渐变厚加号（对照图 AppBar「+」与「添加账号」按钮图标）
class _GlossyPlusIcon extends StatelessWidget {
  const _GlossyPlusIcon({this.size = 24});

  final double size;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(size * 0.14);
    const gradient = LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [_skyBlueLight, _skyBlueMid, _skyBlueDeep],
      stops: [0.0, 0.45, 1.0],
    );
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        alignment: Alignment.center,
        children: [
          SizedBox(
            width: size * 0.82,
            height: size * 0.28,
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: radius,
                gradient: gradient,
              ),
            ),
          ),
          SizedBox(
            width: size * 0.28,
            height: size * 0.82,
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: radius,
                gradient: gradient,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 渐变蓝云朵（对照图空态图标）
class _GradientCloudIcon extends StatelessWidget {
  const _GradientCloudIcon({this.size = 64});

  final double size;

  @override
  Widget build(BuildContext context) {
    return ShaderMask(
      blendMode: BlendMode.srcIn,
      shaderCallback: (bounds) => const LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [_skyBlueLight, _skyBlueMid, _skyBlueDeep],
        stops: [0.0, 0.45, 1.0],
      ).createShader(bounds),
      child: Icon(Icons.cloud, size: size, color: Colors.white),
    );
  }
}

class PanManagePage extends StatefulWidget {
  const PanManagePage({super.key});

  /// 「网盘驱动服务是否已注册」判定。默认走 ServiceManager 真实注册表；
  /// 可注入以便契约测试在空服务仓库下验证双页签形态。
  /// 用户卸载 `svc-mkt-pan-driver` 后应返回 false ⇒ 网盘管理只剩自建网盘。
  static Future<bool> Function() driverInstalledCheck =
      PanDriverBootstrap.isInstalled;

  @override
  State<PanManagePage> createState() => _PanManagePageState();
}

class _PanManagePageState extends State<PanManagePage>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  /// 未安装网盘驱动服务时只显示「自建网盘」（对照图2：无页签栏、无 17 家
  /// 品牌卡）。初值 false 是**安全侧**：未装时不构建内置页，避免进页自愈
  /// 链路在用户未确认时触发市场安装提示。宁可先出单页再异步切双页。
  bool _driverInstalled = false;
  late TabController _tab = _makeTab(1);

  TabController _makeTab(int length) => TabController(
        length: length,
        vsync: this,
      )..addListener(_onTabChanged);

  @override
  void initState() {
    super.initState();
    // 自建账号表懒加载（Hive setting box；重复调用幂等）
    PanDriveStore.instance.ensureLoaded();
    WidgetsBinding.instance.addObserver(this);
    _bindActions();
    unawaited(_syncDriverState());
  }

  /// 服务安装态复检：进页一次 + 回前台一次（用户在市场装/卸服务后返回，
  /// 页签数量即时对齐，无需重启 App）。
  Future<void> _syncDriverState() async {
    bool installed;
    try {
      installed = await PanManagePage.driverInstalledCheck();
    } catch (_) {
      installed = false;
    }
    if (!mounted || installed == _driverInstalled) return;
    _tab
      ..removeListener(_onTabChanged)
      ..dispose();
    _tab = _makeTab(installed ? 2 : 1);
    _driverInstalled = installed;
    setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_syncDriverState());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _tab.removeListener(_onTabChanged);
    _tab.dispose();
    UiActions.unbindOwner('pan_manage_page');
    super.dispose();
  }

  void _onTabChanged() {
    if (!mounted) return;
    setState(() {});
  }

  void _bindActions() {
    UiActions.bindScope('pan_manage_page', <String, VoidCallback>{
      'pan.manage.tab.builtin': () => _tab.animateTo(0),
      // 单页（服务已卸载）时没有 index 1，落在唯一的自建页即可
      'pan.manage.tab.self': () => _tab.animateTo(_driverInstalled ? 1 : 0),
      'pan.manage.add': _openAdd,
      'pan.manage.refresh': () => unawaited(_syncDriverState()),
    });
  }

  void _openAdd() {
    if (_driverInstalled && _tab.index != 1) _tab.animateTo(1);
    showPanDriveEditor(context);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final hasBuiltin = _driverInstalled;
    // 单页时空态自带「添加账号」大按钮，AppBar 不再重复放入口（对照图2）
    final showAdd = hasBuiltin && _tab.index == 1;
    return Scaffold(
      backgroundColor: AppBackground.scaffoldColor,
      appBar: AppBar(
        titleSpacing: 16,
        title: const Text('网盘管理'),
        actions: [
          if (showAdd)
            IconButton(
              tooltip: '添加账号',
              icon: const _GlossyPlusIcon(size: 26),
              onPressed: () => showPanDriveEditor(context),
            ),
          if (showAdd) const SizedBox(width: 4),
        ],
        bottom: hasBuiltin
            ? TabBar(
                controller: _tab,
                labelColor: cs.primary,
                unselectedLabelColor: AppColors.text2,
                labelStyle: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
                unselectedLabelStyle: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w400,
                ),
                indicatorColor: cs.primary,
                dividerColor: cs.outlineVariant.withValues(alpha: 0.5),
                tabs: const [
                  Tab(text: '内置网盘'),
                  Tab(text: '自建网盘'),
                ],
              )
            : null,
      ),
      // 未安装服务时直接给自建页：不建 TabBarView，也不构建
      // PanBuiltinTab（驱动需用户确认后从市场安装，见一键修复入口）。
      // 页级首焦：进页/切页签落该页首个可聚焦项（内置=工具条首钮，
      // 自建=首账号卡控件/空态添加钮；active 门防预构建抢焦）
      body: hasBuiltin
          ? TabBarView(
              controller: _tab,
              children: [
                PageFirstFocus(active: _tab.index == 0, child: const PanBuiltinTab()),
                PageFirstFocus(active: _tab.index == 1, child: const _SelfBuiltTab()),
              ],
            )
          : const PageFirstFocus(child: _SelfBuiltTab()),
    );
  }
}

class _SelfBuiltTab extends StatelessWidget {
  const _SelfBuiltTab();

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final drives = List.of(PanDriveStore.instance.drives);
      if (drives.isEmpty) {
        return _PanEmptyView(
          onAdd: () => showPanDriveEditor(context),
        );
      }
      return ListView.separated(
        padding: EdgeInsets.fromLTRB(
          12,
          12,
          12,
          24 + MediaQuery.paddingOf(context).bottom,
        ),
        itemCount: drives.length,
        separatorBuilder: (_, _) => const SizedBox(height: 8),
        itemBuilder: (_, i) => _PanDriveCard(
          key: ValueKey(drives[i].id),
          account: drives[i],
        ),
      );
    });
  }
}

class _PanEmptyView extends StatelessWidget {
  const _PanEmptyView({required this.onAdd});

  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const _GradientCloudIcon(size: 64),
            const SizedBox(height: 18),
            Text(
              '还没有网盘账号',
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w500,
                color: cs.onSurface.withValues(alpha: 0.72),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              '支持 WebDAV / Alist / Emby 三协议',
              style: TextStyle(
                fontSize: 13.5,
                color: cs.onSurface.withValues(alpha: 0.55),
              ),
            ),
            const SizedBox(height: 22),
            FilledButton.icon(
              onPressed: onAdd,
              icon: const _GlossyPlusIcon(size: 20),
              label: const Text('添加账号'),
              style: FilledButton.styleFrom(
                shape: const StadiumBorder(),
                minimumSize: const Size(0, 46),
                padding: const EdgeInsets.symmetric(
                  horizontal: 26,
                  vertical: 12,
                ),
                textStyle: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PanDriveCard extends StatefulWidget {
  const _PanDriveCard({super.key, required this.account});

  final PanDriveAccount account;

  @override
  State<_PanDriveCard> createState() => _PanDriveCardState();
}

class _PanDriveCardState extends State<_PanDriveCard> {
  bool _testing = false;

  PanDriveAccount get a => widget.account;

  IconData get _icon => switch (a.protocol) {
        PanDriveProtocol.webdav => Icons.folder_shared_outlined,
        PanDriveProtocol.alist => Icons.storage_outlined,
        PanDriveProtocol.emby => Icons.play_circle_outline,
      };

  Color _statusColor(ColorScheme cs) {
    if (_testing) return cs.primary;
    if (a.checkedAt == 0) return cs.outline;
    return a.ok ? AppColors.success : AppColors.danger;
  }

  String get _statusText => _testing ? '测试中…' : a.statusLabel;

  Future<void> _test() async {
    if (_testing) return;
    setState(() => _testing = true);
    final now = DateTime.now().millisecondsSinceEpoch;
    var ok = false;
    var message = '连接正常';
    try {
      await PanDriveClient.of(a).test();
      ok = true;
    } catch (e) {
      message = '连接失败：${e is PanDriveException ? e.message : e}';
    }
    // 测试期间账号可能被删除/修改：按 id 取当前最新记录再落结果
    final cur = PanDriveStore.instance.byId(a.id);
    if (cur != null) {
      PanDriveStore.instance.save(cur.copyWith(checkedAt: now, ok: ok));
    }
    if (mounted) {
      setState(() => _testing = false);
      SmartDialog.showToast(message);
    }
  }

  Future<void> _delete() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('删除账号'),
        content: Text('确定删除「${a.name}」？删除后对应网盘源一并移除。'),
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
    if (confirmed != true) return;
    PanDriveStore.instance.remove(a.id);
    refreshPanDriveSites();
    SmartDialog.showToast('已删除');
  }

  void _edit() => showPanDriveEditor(context, editing: a);

  /// v1.3.60 启用开关：关 = 虚拟源下线、网盘 tab 隐藏该账号
  void _toggleEnabled(bool v) {
    PanDriveStore.instance.save(a.copyWith(enabled: v));
    refreshPanDriveSites();
  }

  /// v1.3.60 浏览：切底栏网盘 tab 并选中该源落根目录
  /// （tab 被停用时退化点播页选源，见 ShellController.openPanSite）
  void _browse() {
    if (!a.enabled) {
      SmartDialog.showToast('账号已停用，先打开开关再浏览');
      return;
    }
    refreshPanDriveSites();
    if (!Get.isRegistered<ShellController>() ||
        !ShellController.to.openPanSite(panSiteKeyOf(a.id))) {
      SmartDialog.showToast('网盘源未就绪，请稍后重试');
      return;
    }
    Navigator.of(context).popUntil((r) => r.isFirst);
  }

  Widget _actionBtn(
    IconData icon,
    String label,
    VoidCallback? onPressed, {
    Color? color,
  }) {
    return TextButton.icon(
      onPressed: onPressed,
      icon: Icon(icon, size: 17),
      label: Text(label, style: const TextStyle(fontSize: 13)),
      style: TextButton.styleFrom(
        foregroundColor: color,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        minimumSize: Size.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        visualDensity: VisualDensity.compact,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final statusColor = _statusColor(cs);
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
          onTap: _edit,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: cs.primary.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(_icon, size: 22, color: cs.primary),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              a.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 5,
                              vertical: 1,
                            ),
                            decoration: BoxDecoration(
                              color: cs.onSurface.withValues(alpha: 0.06),
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Text(
                              a.protocol.label,
                              style: TextStyle(
                                fontSize: Ds.fsBadge,
                                color: cs.outline,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        a.url,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11.5, color: cs.outline),
                      ),
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          if (_testing)
                            SizedBox(
                              width: 9,
                              height: 9,
                              child: CircularProgressIndicator(
                                strokeWidth: 1.5,
                                color: statusColor,
                              ),
                            )
                          else
                            Container(
                              width: 7,
                              height: 7,
                              decoration: BoxDecoration(
                                color: statusColor,
                                shape: BoxShape.circle,
                              ),
                            ),
                          const SizedBox(width: 5),
                          Text(
                            _statusText,
                            style: TextStyle(
                              fontSize: 11,
                              color: statusColor,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                Switch(
                  value: a.enabled,
                  onChanged: _toggleEnabled,
                ),
                ],
                ),
                const SizedBox(height: 4),
                // v1.3.60 操作行平铺（借鉴图1）：测试/浏览/编辑/删除
                Row(
                  children: [
                    _actionBtn(Icons.radar_outlined, '测试',
                        _testing ? null : () => unawaited(_test())),
                    _actionBtn(Icons.folder_open_outlined, '浏览', _browse),
                    _actionBtn(Icons.edit_outlined, '编辑', _edit),
                    const Spacer(),
                    _actionBtn(Icons.delete_outline, '删除',
                        () => unawaited(_delete()),
                        color: cs.error),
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

/// 添加/编辑账号弹层（对照版 §添加账号：协议分段 + 字段 + 开关 + 高级折叠）。
Future<void> showPanDriveEditor(
  BuildContext context, {
  PanDriveAccount? editing,
}) async {
  final brightness = Theme.of(context).colorScheme.brightness;
  final account = await showAppSheetBox<PanDriveAccount>(
    context,
    backgroundColor: AppBackground.sheetColor(brightness),
    builder: (sheetContext) {
      final mq = MediaQuery.of(sheetContext);
      final kbd = mq.viewInsets.bottom;
      final maxHeight = mq.size.height * 0.9;
      final height = kbd > 0
          ? (maxHeight - kbd).clamp(mq.size.height * 0.3, maxHeight).toDouble()
          : maxHeight;
      return Padding(
        padding: EdgeInsets.only(bottom: kbd),
        child: SizedBox(
          height: height,
          child: AppBackground.glassSheet(
            sheetContext,
            _PanDriveEditor(editing: editing),
          ),
        ),
      );
    },
  );
  if (account == null) return;
  // 诊断（v1.3.63）：开关保存实值
  LogBus.instance.log(LogLevel.info, 'pan',
      '保存账号 ${account.name} showAll=${account.showAll} protocol=${account.protocol.key}');
  PanDriveStore.instance.save(account);
  refreshPanDriveSites();
  SmartDialog.showToast(editing == null ? '已添加账号' : '已保存');
  // 保存后静默测试一次连接，卡片状态点自动更新
  unawaited(_testSavedAccount(account.id));
}

Future<void> _testSavedAccount(String id) async {
  final store = PanDriveStore.instance;
  final account = store.byId(id);
  if (account == null) return;
  final now = DateTime.now().millisecondsSinceEpoch;
  var ok = false;
  try {
    await PanDriveClient.of(account).test();
    ok = true;
  } catch (_) {
    ok = false;
  }
  final cur = store.byId(id);
  if (cur != null) {
    store.save(cur.copyWith(checkedAt: now, ok: ok));
  }
}

class _PanDriveEditor extends StatefulWidget {
  const _PanDriveEditor({this.editing});

  final PanDriveAccount? editing;

  @override
  State<_PanDriveEditor> createState() => _PanDriveEditorState();
}

class _PanDriveEditorState extends State<_PanDriveEditor> {
  late PanDriveProtocol _protocol;
  late bool _showAll;
  late bool _allowSelfSigned;
  late final TextEditingController _nameCtrl;
  late final TextEditingController _urlCtrl;
  late final TextEditingController _userCtrl;
  late final TextEditingController _passCtrl;
  late final TextEditingController _tokenCtrl;
  late final TextEditingController _rootCtrl;
  late final TextEditingController _mediaRootCtrl;
  late final TextEditingController _dirPassCtrl;
  late final TextEditingController _headersCtrl;

  @override
  void initState() {
    super.initState();
    final e = widget.editing;
    _protocol = e?.protocol ?? PanDriveProtocol.webdav;
    _showAll = e?.showAll ?? false;
    _allowSelfSigned = e?.allowSelfSigned ?? true;
    _nameCtrl = TextEditingController(text: e?.name ?? '');
    _urlCtrl = TextEditingController(text: e?.url ?? '');
    _userCtrl = TextEditingController(text: e?.user ?? '');
    _passCtrl = TextEditingController(text: e?.pass ?? '');
    _tokenCtrl = TextEditingController(text: e?.token ?? '');
    _rootCtrl = TextEditingController(text: e?.root ?? '/');
    _mediaRootCtrl = TextEditingController(text: e?.mediaRoot ?? '');
    _dirPassCtrl = TextEditingController(text: e?.dirPassword ?? '');
    _headersCtrl = TextEditingController(text: e?.headers ?? '');
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _urlCtrl.dispose();
    _userCtrl.dispose();
    _passCtrl.dispose();
    _tokenCtrl.dispose();
    _rootCtrl.dispose();
    _mediaRootCtrl.dispose();
    _dirPassCtrl.dispose();
    _headersCtrl.dispose();
    super.dispose();
  }

  String get _urlHint => switch (_protocol) {
        PanDriveProtocol.webdav => 'http://192.168.1.10:5005/dav',
        PanDriveProtocol.alist => 'http://192.168.1.10:5244',
        PanDriveProtocol.emby => 'http://192.168.1.20:8096',
      };

  Widget _field(
    TextEditingController controller, {
    required String label,
    String? hint,
    bool obscure = false,
    TextInputType? keyboardType,
    int? maxLines,
  }) {
    final cs = Theme.of(context).colorScheme;
    final radius = BorderRadius.circular(10);
    final border = OutlineInputBorder(
      borderRadius: radius,
      borderSide: BorderSide(color: cs.outline.withValues(alpha: 0.75)),
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w500,
              color: cs.onSurface,
            ),
          ),
          const SizedBox(height: 7),
          ClearableTextField(
            controller: controller,
            obscureText: obscure,
            keyboardType: keyboardType,
            textInputAction: TextInputAction.next,
            maxLines: obscure ? 1 : (maxLines ?? 1),
            clearIconColor: AppColors.danger,
            clearIconSize: 20,
            style: const TextStyle(fontSize: 14),
            decoration: InputDecoration(
              isDense: true,
              hintText: hint,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 12,
                vertical: 14,
              ),
              border: border,
              enabledBorder: border,
              focusedBorder: OutlineInputBorder(
                borderRadius: radius,
                borderSide: BorderSide(color: cs.primary, width: 1.5),
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _submit() {
    var url = _urlCtrl.text.trim();
    if (url.isEmpty) {
      SmartDialog.showToast('请填写地址');
      return;
    }
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      url = 'http://$url';
    }
    final uri = Uri.tryParse(url);
    if (uri == null || uri.host.isEmpty) {
      SmartDialog.showToast('请输入正确地址（如 http://192.168.1.10:5244）');
      return;
    }
    final name = _nameCtrl.text.trim();
    final account = PanDriveAccount(
      id: widget.editing?.id ?? PanDriveStore.instance.newId(),
      protocol: _protocol,
      name: name.isEmpty ? _protocol.label : name,
      url: url,
      user: _userCtrl.text.trim(),
      pass: _passCtrl.text,
      token: _tokenCtrl.text.trim(),
      root: panNormalizeDir(_rootCtrl.text),
      mediaRoot: _mediaRootCtrl.text.trim().isEmpty ? '' : panNormalizeDir(_mediaRootCtrl.text),
      showAll: _showAll,
      allowSelfSigned: _allowSelfSigned,
      dirPassword: _dirPassCtrl.text,
      headers: _headersCtrl.text.trim(),
      checkedAt: widget.editing?.checkedAt ?? 0,
      ok: widget.editing?.ok ?? false,
      enabled: widget.editing?.enabled ?? true,
    );
    Navigator.of(context).pop(account);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final e = widget.editing;
    return Column(
      children: [
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 2, 16, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '协议',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                    color: cs.onSurface,
                  ),
                ),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: SegmentedButton<PanDriveProtocol>(
                    segments: const [
                      ButtonSegment(
                        value: PanDriveProtocol.webdav,
                        label: Text('WebDAV'),
                      ),
                      ButtonSegment(
                        value: PanDriveProtocol.alist,
                        label: Text('Alist'),
                      ),
                      ButtonSegment(
                        value: PanDriveProtocol.emby,
                        label: Text('Emby'),
                      ),
                    ],
                    selected: {_protocol},
                    showSelectedIcon: false,
                    style: const ButtonStyle(
                      visualDensity: VisualDensity.compact,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      minimumSize: WidgetStatePropertyAll(Size(72, 42)),
                      padding: WidgetStatePropertyAll(
                        EdgeInsets.symmetric(horizontal: 16),
                      ),
                      textStyle: WidgetStatePropertyAll(
                        TextStyle(fontSize: 14),
                      ),
                    ),
                    onSelectionChanged: (s) =>
                        setState(() => _protocol = s.first),
                  ),
                ),
                const SizedBox(height: 18),
                _field(_nameCtrl, label: '名称', hint: '我的 WebDAV'),
                _field(
                  _urlCtrl,
                  label: '地址（含 dav 路径）',
                  hint: _urlHint,
                  keyboardType: TextInputType.url,
                ),
                _field(_userCtrl, label: '用户名（可空）', hint: 'anonymous'),
                _field(_passCtrl, label: '密码（可空）', obscure: true),
                _field(
                  _tokenCtrl,
                  label: '令牌 token（可空，免密直连）',
                  hint: 'emby api_key',
                ),
                _field(_rootCtrl, label: '起始目录', hint: '/'),
                _field(_mediaRootCtrl, label: '媒体库目录（可空，空=起始目录）', hint: '/影视'),
                const SizedBox(height: 2),
                SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: const Text(
                    '显示全部文件',
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
                  ),
                  subtitle: const Text(
                    '关 = 只显示音视频（文件夹始终显示，保存即刷新列表）',
                    style: TextStyle(fontSize: 12),
                  ),
                  value: _showAll,
                  onChanged: (v) => setState(() => _showAll = v),
                ),
                const SizedBox(height: 4),
                SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: const Text(
                    '容忍自签证书',
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
                  ),
                  subtitle: const Text(
                    '局域网自签 HTTPS 服务需开启（默认开）',
                    style: TextStyle(fontSize: 12),
                  ),
                  value: _allowSelfSigned,
                  onChanged: (v) => setState(() => _allowSelfSigned = v),
                ),
                const SizedBox(height: 8),
                Theme(
                  data: Theme.of(context)
                      .copyWith(dividerColor: Colors.transparent),
                  child: ExpansionTile(
                    tilePadding: EdgeInsets.zero,
                    childrenPadding: const EdgeInsets.only(top: 4),
                    dense: true,
                    controlAffinity: ListTileControlAffinity.leading,
                    initiallyExpanded: e != null &&
                        (e.dirPassword.isNotEmpty || e.headers.isNotEmpty),
                    iconColor: _skyBlueDeep,
                    collapsedIconColor: _skyBlueDeep,
                    title: Text(
                      '高级（目录密码 / 自定义请求头）',
                      style: TextStyle(
                        fontSize: 13.5,
                        color: cs.onSurface.withValues(alpha: 0.65),
                      ),
                    ),
                    children: [
                      _field(
                        _dirPassCtrl,
                        label: '目录密码',
                        hint: 'Alist 私有目录密码（可空）',
                        obscure: true,
                      ),
                      _field(
                        _headersCtrl,
                        label: '自定义请求头',
                        hint: '每行一条，如 Cookie: xxx',
                        maxLines: 3,
                        keyboardType: TextInputType.multiline,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(
            16,
            8,
            16,
            12 + MediaQuery.paddingOf(context).bottom,
          ),
          child: SizedBox(
            height: 52,
            child: FilledButton(
              onPressed: _submit,
              style: FilledButton.styleFrom(
                shape: const StadiumBorder(),
                textStyle: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w500,
                ),
              ),
              child: Text(e == null ? '添加' : '保存'),
            ),
          ),
        ),
      ],
    );
  }
}
