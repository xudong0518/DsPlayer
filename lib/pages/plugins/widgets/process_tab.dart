import 'dart:async' show StreamSubscription;
import 'dart:io' show File, Platform, pid;

import 'package:ds_player/pages/common/focus/ds_focus_box.dart';
import 'package:ds_player/pages/plugins/widgets/binary_sheets.dart'
    show showProcessLogSheet;
import 'package:ds_player/services/automation/ui_actions.dart';
import 'package:ds_player/services/binary_plugin/binary_plugin_manager.dart';
import 'package:ds_player/services/binary_plugin/binary_plugin_model.dart'
    show BinaryPluginStatus;
import 'package:ds_player/services/binary_plugin/service_manager.dart';
import 'package:ds_player/services/binary_plugin/service_model.dart';
import 'package:ds_player/services/gateway/local_gateway.dart';
import 'package:ds_player/services/gateway/media_proxy_isolate.dart';
import 'package:ds_player/services/global_actions.dart' show ClearCacheAction;
import 'package:ds_player/services/py_plugin/py_plugin_manager.dart';
import 'package:ds_player/services/py_plugin/py_worker_client.dart';
import 'package:ds_player/services/qjs_plugin/qjs_engine_ipc.dart';
import 'package:ds_player/utils/app_colors.dart';
import 'package:ds_player/utils/storage_pref.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:material_ui/material_ui.dart';

/// 插件中心「进程」Tab：本应用进程/端口总览（用户截图形态）。
///
/// 数据全部读现存真源，不做估算、不落占位常量：
/// - 主进程 pid = dart:io `pid`；RSS = `/proc/<pid>/status` 的 VmRSS
///  （Android/Linux 同 uid 可读；读不到显示 `-`，其余平台恒 `-`）；
/// - 网关端口 = [LocalGateway.port]；mediaProxy 状态 = [MediaProxyIsolate]；
/// - QJS 引擎 = [QjsEngineIpc.pid] + `Pref.qjsIpcEnabled`（开关即隔离档）；
/// - py 引擎 = [PyPluginManager]（绑定态/版本）+ [PyWorkerClient]（桌面 worker）；
/// - DrPyS 服务 = [ServiceManager] 里的 drpys 实体（状态/pid/端口/错误）；
/// - 端口表 = 整机 `/proc/net/tcp{,6}` 的 LISTEN 计数（读不到按 ROM 限制降级
///   为本应用已知端口静态视图）。
///
/// 刷新沿用 services_tab 做法：ServiceManager.stream 事件联动 + 顶部手动刷新，
/// 不引入定时轮询。停用时取消订阅，避免打到 disposed State。
class ProcessTab extends StatefulWidget {
  const ProcessTab({super.key, this.onPortCleanup});

  /// 端口清理动作（复用 plugins_page 的 `_portCleanup`：二次确认 + 双管理器
  /// stopAll + PortReaper 对账）。null = 不渲染该按钮（独立预览场景）
  final Future<void> Function()? onPortCleanup;

  @override
  State<ProcessTab> createState() => _ProcessTabState();
}

class _ProcessTabState extends State<ProcessTab> {
  /// 服务/插件事件订阅（启停状态、pid、端口联动刷新）
  StreamSubscription? _svcSub;
  StreamSubscription? _binarySub;

  /// 主进程 RSS（bytes；null = 本机读不到）
  int? _rssSelf;

  /// QJS 引擎进程 pid / RSS（pid 来自 QjsEngineIpc，null = 未拉起）
  int? _qjsPid;
  int? _rssQjs;

  /// DrPyS 服务进程 RSS（null = 未运行或读不到）
  int? _rssDrpys;

  /// py 引擎安装态（PyPluginManager.isInstalled 实查）
  bool _pyInstalled = false;

  /// 本应用已知端口（网关/mediaProxy/服务/插件，去重升序）
  List<_PortRow> _ports = const [];

  /// 整机 LISTEN 端口数（null = /proc/net 读不到，ROM 安全策略限制）
  int? _listenCount;

  bool _refreshing = false;

  @override
  void initState() {
    super.initState();
    ServiceManager.ensureLoaded();
    _svcSub = ServiceManager.stream.listen((_) {
      if (!mounted) return;
      _readRuntime(); // pid/端口变化：同步重读 RSS 与端口表
      setState(() {});
    });
    _binarySub = BinaryPluginManager.stream.listen((_) {
      if (mounted) setState(() {});
    });
    QjsEngineIpc.pid.addListener(_onQjsPidChanged);
    _refresh();
  }

  @override
  void dispose() {
    _svcSub?.cancel();
    _binarySub?.cancel();
    QjsEngineIpc.pid.removeListener(_onQjsPidChanged);
    UiActions.unbindOwner('process');
    super.dispose();
  }

  void _onQjsPidChanged() {
    if (mounted) _refresh();
  }

  /// DrPyS 服务实体：名称/实体名/描述含 drpys（大小写不敏感，兼容 drpyS 写法）
  ServiceConfig? get _drpys => findDrpysService(ServiceManager.all);

  // ======== 刷新链 ========

  Future<void> _refresh() async {
    if (!mounted) return;
    setState(() => _refreshing = true);
    final drpys = _drpys;
    final drpysPid = drpys == null ? null : ServiceManager.pidOf(drpys.id);
    final qjsPid = QjsEngineIpc.pid.value;
    final rssSelf = _readRssBytes(pid);
    final rssQjs = qjsPid == null ? null : _readRssBytes(qjsPid);
    final rssDrpys = drpysPid == null ? null : _readRssBytes(drpysPid);
    var pyInstalled = false;
    try {
      pyInstalled = await PyPluginManager.isInstalled();
    } catch (_) {}
    final ports = await _collectPorts();
    final listenCount = _readMachineListenCount();
    if (!mounted) return;
    setState(() {
      _refreshing = false;
      _rssSelf = rssSelf;
      _qjsPid = qjsPid;
      _rssQjs = qjsPid == null ? null : rssQjs;
      _rssDrpys = rssDrpys;
      _pyInstalled = pyInstalled;
      _ports = ports;
      _listenCount = listenCount;
    });
  }

  /// 轻量重读（服务事件到达时只刷 pid/RSS/端口，不重跑 py 安装态查询）
  void _readRuntime() {
    final qjsPid = QjsEngineIpc.pid.value;
    final drpys = _drpys;
    final drpysPid = drpys == null ? null : ServiceManager.pidOf(drpys.id);
    _rssSelf = _readRssBytes(pid);
    _qjsPid = qjsPid;
    _rssQjs = qjsPid == null ? null : _readRssBytes(qjsPid);
    _rssDrpys = drpysPid == null ? null : _readRssBytes(drpysPid);
    _rebuildPorts();
  }

  Future<void> _rebuildPorts() async {
    final ports = await _collectPorts();
    if (!mounted) return;
    setState(() {
      _ports = ports;
      _listenCount = _readMachineListenCount();
    });
  }

  /// `/proc/<pid>/status` 的 VmRSS（bytes）。非 Android/Linux、权限不足或
  /// 字段缺失一律 null（调用方显示 `-`，绝不估算）
  int? _readRssBytes(int id) {
    if (!Platform.isAndroid && !Platform.isLinux) return null;
    try {
      return vmRssBytesOf(File('/proc/$id/status').readAsStringSync());
    } catch (_) {
      return null;
    }
  }

  /// 整机 LISTEN 端口数（解析 `/proc/net/tcp{,6}`，st=0A 即 LISTEN 去重）。
  /// 两个文件都读不到 = null（Android 新 ROM 的 /proc/net 屏蔽实锤）
  int? _readMachineListenCount() {
    if (!Platform.isAndroid && !Platform.isLinux) return null;
    final ports = <int>{};
    var readable = false;
    for (final path in const ['/proc/net/tcp', '/proc/net/tcp6']) {
      String text;
      try {
        text = File(path).readAsStringSync();
      } catch (_) {
        continue;
      }
      readable = true;
      ports.addAll(listenPortsInTable(text));
    }
    return readable ? ports.length : null;
  }

  /// 本应用已知端口静态视图：网关 → mediaProxy → 服务（实占优先，回落配置
  /// 端口）→ 插件（BinaryPluginManager 配置端口全集）。同端口只留首条
  Future<List<_PortRow>> _collectPorts() async {
    final rows = <int, _PortRow>{};
    void add(int? port, String owner) {
      if (port == null || port <= 0) return;
      rows.putIfAbsent(port, () => _PortRow(port, owner));
    }

    add(LocalGateway.instance.port, '本地网关');
    add(MediaProxyIsolate.port, 'mediaProxy');
    for (final c in ServiceManager.all) {
      add(ServiceManager.portOf(c.id) ?? c.resolvePort(), c.name);
    }
    try {
      final pluginPorts =
          await BinaryPluginManager.configuredPorts(includeRunning: true);
      for (final p in pluginPorts) {
        add(p.port, p.name);
      }
    } catch (_) {}
    final out = rows.values.toList()
      ..sort((a, b) => a.port.compareTo(b.port));
    return out;
  }

  // ======== 取值 ========

  bool get _qjsOn => Pref.qjsIpcEnabled;
  bool get _qjsRunning => _qjsOn && _qjsPid != null;

  bool get _pyRunning => PyPluginManager.isBound || PyWorkerClient.isRunning;

  String get _drpysStatusText => switch (_drpys == null
      ? BinaryPluginStatus.stopped
      : ServiceManager.statusOf(_drpys!.id)) {
        BinaryPluginStatus.running => '运行中',
        BinaryPluginStatus.unhealthy => '异常',
        BinaryPluginStatus.crashed => '异常',
        BinaryPluginStatus.starting => '启动中',
        BinaryPluginStatus.stopped => '已停止',
      };

  bool get _drpysRunning {
    final c = _drpys;
    if (c == null) return false;
    final st = ServiceManager.statusOf(c.id);
    return st == BinaryPluginStatus.running || st == BinaryPluginStatus.unhealthy;
  }

  /// MB 显示（null → `-`，不估算）
  String _mb(int? bytes) =>
      bytes == null ? '-' : (bytes / 1024 / 1024).toStringAsFixed(1);

  /// 运行中计数 = 本体 1 + 引擎 + 插件进程（页面内卡片口径）
  int get _runningCount =>
      1 +
      (_qjsRunning ? 1 : 0) +
      (_pyRunning ? 1 : 0) +
      (_drpysRunning ? 1 : 0);

  int? get _rssTotal {
    final vals = [_rssSelf, _rssQjs, _rssDrpys].whereType<int>().toList();
    if (vals.isEmpty) return null;
    return vals.reduce((a, b) => a + b);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    UiActions.bindScope('process', {
      'process.refresh': _refresh,
      'process.cache.clear': _clearCache,
      if (widget.onPortCleanup != null)
        'process.portcleanup': () => widget.onPortCleanup!(),
      'process.qjs.toggle': _toggleQjs,
      'process.drpys.card': _openDrpysDetail,
    });
    return ListView(
      padding: EdgeInsets.fromLTRB(
        12,
        0,
        12,
        24 + MediaQuery.paddingOf(context).bottom,
      ),
      children: [
        _summaryBar(cs),
        _sectionHeader(cs, '本体', 1),
        _mainProcessCard(cs),
        _sectionHeader(cs, '引擎', 1),
        _qjsCard(cs),
        _sectionHeader(cs, '插件', 2),
        _pyCard(cs),
        _drpysCard(cs),
        _portSection(cs),
      ],
    );
  }

  // ======== 顶部汇总条 ========

  Widget _summaryBar(ColorScheme cs) {
    return Container(
      margin: const EdgeInsets.fromLTRB(0, 12, 0, 8),
      padding: const EdgeInsets.fromLTRB(16, 4, 4, 4),
      decoration: BoxDecoration(
        color: cs.primaryContainer,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        children: [
          Flexible(
            child: Text.rich(
              TextSpan(
                text: '运行中 ',
                children: [
                  TextSpan(
                    text: '$_runningCount',
                    style: TextStyle(
                      color: cs.primary,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const TextSpan(text: ' · RSS 合计 '),
                  TextSpan(
                    text: _mb(_rssTotal),
                    style: TextStyle(
                      color: cs.primary,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const TextSpan(text: ' MB'),
                ],
              ),
              style: TextStyle(fontSize: 13, color: cs.onPrimaryContainer),
              overflow: TextOverflow.ellipsis,
              maxLines: 1,
            ),
          ),
          DsFocusBox(borderRadius: 8, onActivate: _refreshing ? null : _refresh, child: IconButton(
            tooltip: '刷新进程信息',
            visualDensity: const VisualDensity(horizontal: -4, vertical: -2),
            constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
            padding: const EdgeInsets.only(left: 4, right: 2),
            onPressed: _refreshing ? null : _refresh,
            icon: Icon(
              _refreshing ? Icons.hourglass_empty : Icons.refresh,
              size: 18,
              color: cs.onPrimaryContainer,
            ),
          )),
        ],
      ),
    );
  }

  Widget _sectionHeader(ColorScheme cs, String title, int count) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 12, 4, 6),
      child: Row(
        children: [
          Text(
            title,
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
          ),
          const SizedBox(width: 6),
          Text(
            '$count',
            style: TextStyle(
              fontSize: 12,
              color: cs.primary,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }

  Widget _dot(ColorScheme cs, Color color) => Container(
        width: 10,
        height: 10,
        decoration: BoxDecoration(color: color, shape: BoxShape.circle),
      );

  Widget _chip(ColorScheme cs, String text, {bool mono = false}) => Container(
        margin: const EdgeInsets.only(right: 8),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        decoration: BoxDecoration(
          color: cs.secondaryContainer,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Text(
          text,
          style: TextStyle(
            fontSize: 11,
            color: cs.onSecondaryContainer,
            fontFamily: mono ? 'monospace' : null,
          ),
        ),
      );

  Widget _hint(ColorScheme cs, String text, {bool error = false}) => Padding(
        padding: const EdgeInsets.only(top: 4, right: 8),
        child: Text(
          text,
          style: TextStyle(
            fontSize: 12,
            color: error ? cs.error : cs.onSurfaceVariant,
          ),
        ),
      );

  // ======== 本体 ========

  Widget _mainProcessCard(ColorScheme cs) {
    final gatewayPort = LocalGateway.instance.port;
    final mediaProxy = MediaProxyIsolate.running;
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                _dot(cs, AppColors.success),
                const SizedBox(width: 10),
                const Expanded(
                  child: Text(
                    '主进程（本体）',
                    style:
                        TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: Text(
                    'pid $pid',
                    style: const TextStyle(
                      fontSize: 11,
                      fontFamily: 'monospace',
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                _chip(cs, gatewayPort == null ? ':网关未启动' : ':$gatewayPort',
                    mono: true),
                _chip(cs, 'RSS ${_mb(_rssSelf)} MB'),
              ],
            ),
            _hint(
              cs,
              '网关 ${gatewayPort ?? '-'} · mediaProxy ${mediaProxy ? '运行中' : '未启动'}',
            ),
            const SizedBox(height: 4),
            Align(
              alignment: Alignment.centerLeft,
              child: DsFocusBox(borderRadius: 8, onActivate: _clearCache, child: TextButton.icon(
                onPressed: _clearCache,
                icon: const Icon(Icons.cleaning_services_outlined, size: 16),
                label: const Text('清理缓存', style: TextStyle(fontSize: 13)),
              )),
            ),
          ],
        ),
      ),
    );
  }

  // ======== 引擎 ========

  Widget _qjsCard(ColorScheme cs) {
    final running = _qjsRunning;
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                _dot(cs, running ? AppColors.success : cs.outline),
                const SizedBox(width: 10),
                const Expanded(
                  child: Text(
                    'QJS 引擎进程隔离',
                    style:
                        TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: Text(
                    running ? '运行中' : '已停止',
                    style: TextStyle(
                      fontSize: 12,
                      color: running ? cs.primary : cs.onSurfaceVariant,
                    ),
                  ),
                ),
                DsFocusBox(
                  borderRadius: 16,
                  onActivate: () => _toggleQjs(!_qjsOn),
                  child: Switch(value: _qjsOn, onChanged: _toggleQjs),
                ),
              ],
            ),
            _hint(
              cs,
              _qjsOn
                  ? '已开启，引擎进程懒启动（用到 qjs 源才拉起）'
                      '${_qjsPid == null ? '' : ' · pid $_qjsPid'}'
                  : '已关闭，qjs 源回落主进程内执行',
            ),
          ],
        ),
      ),
    );
  }

  // ======== 插件 ========

  Widget _pyCard(ColorScheme cs) {
    final running = _pyRunning;
    final port = PyWorkerClient.activePort;
    final version = PyPluginManager.pluginVersion ?? PyPluginManager.version;
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                _dot(cs, running ? AppColors.success : cs.outline),
                const SizedBox(width: 10),
                const Expanded(
                  child: Text(
                    'py 爬虫引擎（独立进程）',
                    style:
                        TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: Text(
                    running ? '运行中' : '已停止',
                    style: TextStyle(
                      fontSize: 12,
                      color: running ? cs.primary : cs.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
            if (port != null) ...[
              const SizedBox(height: 8),
              Wrap(children: [_chip(cs, ':$port', mono: true)]),
            ],
            _hint(
              cs,
              !_pyInstalled
                  ? '未检测到 py 引擎插件（安装后首次使用 py 源才绑定）'
                  : '${version == null ? '' : '引擎 $version · '}'
                      '懒绑定：首次使用 py 源才拉起引擎进程',
            ),
          ],
        ),
      ),
    );
  }

  Widget _drpysCard(ColorScheme cs) {
    final c = _drpys;
    final status = c == null
        ? BinaryPluginStatus.stopped
        : ServiceManager.statusOf(c.id);
    final running = status == BinaryPluginStatus.running ||
        status == BinaryPluginStatus.unhealthy;
    final abnormal =
        status == BinaryPluginStatus.crashed || status == BinaryPluginStatus.unhealthy;
    final dotColor = switch (status) {
      BinaryPluginStatus.running => AppColors.success,
      BinaryPluginStatus.unhealthy => AppColors.warning,
      BinaryPluginStatus.crashed => cs.error,
      BinaryPluginStatus.starting => cs.primary,
      BinaryPluginStatus.stopped => cs.outline,
    };
    final procId = c == null ? null : ServiceManager.pidOf(c.id);
    final port =
        (c == null ? null : ServiceManager.portOf(c.id) ?? c.resolvePort());
    final err = c == null ? null : ServiceManager.lastErrorOf(c.id);
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: DsFocusBox(borderRadius: 8, onActivate: _openDrpysDetail, child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: _openDrpysDetail,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  _dot(cs, dotColor),
                  const SizedBox(width: 10),
                  const Expanded(
                    child: Text(
                      'DrPyS Python 服务（独立进程）',
                      style:
                          TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: Text(
                      _drpysStatusText,
                      style: TextStyle(
                        fontSize: 12,
                        color: abnormal
                            ? cs.error
                            : running
                                ? cs.primary
                                : cs.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  _chip(cs, 'pid ${procId ?? '-'}', mono: true),
                  _chip(cs, port == null ? '端口 -' : ':$port', mono: true),
                  _chip(cs, 'RSS ${_mb(_rssDrpys)} MB'),
                ],
              ),
              _hint(
                cs,
                c == null
                    ? '未检测到 DrPyS 服务配置，可在「服务」页导入示例服务'
                    : '首次使用 DrPyS 源时自动拉起'
                        '${running ? ' · 点击查看运行日志' : ''}'
                        '${err == null ? '' : ' · $err'}',
                error: abnormal,
              ),
            ],
          ),
        ),
      )),
    );
  }

  // ======== 端口表 ========

  Widget _portSection(ColorScheme cs) {
    final count = _listenCount;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 16, 4, 6),
          child: Row(
            children: [
              Text(
                '端口表（整机 LISTEN，${count ?? '—'}）',
                style:
                    const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
              ),
              const Spacer(),
              if (widget.onPortCleanup != null)
                DsFocusBox(borderRadius: 8, onActivate: () => widget.onPortCleanup!(), child: TextButton.icon(
                  onPressed: () => widget.onPortCleanup!(),
                  icon: const Icon(Icons.cleaning_services, size: 16),
                  label: const Text('端口清理', style: TextStyle(fontSize: 13)),
                )),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(left: 4, right: 8, bottom: 8),
          child: Text(
            count == null
                ? '本机限制读取 /proc/net（ROM 安全策略），'
                    '以下为本应用已知端口静态视图'
                : '以下为本应用已知端口静态视图（/proc/net 整机表已读取）',
            style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
          ),
        ),
        Card(
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 8, 8),
            child: _ports.isEmpty
                ? Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Text(
                      '暂无本应用已知端口（网关未启动且无服务/插件配置端口）',
                      style: TextStyle(
                          fontSize: 12, color: cs.onSurfaceVariant),
                    ),
                  )
                : Column(
                    children: [
                      for (final r in _ports)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          child: Row(
                            children: [
                              SizedBox(
                                width: 64,
                                child: Text(
                                  '${r.port}',
                                  style: const TextStyle(
                                    fontSize: 12,
                                    fontFamily: 'monospace',
                                  ),
                                ),
                              ),
                              Expanded(
                                child: Text(
                                  r.owner,
                                  style: const TextStyle(fontSize: 12),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              Padding(
                                padding: const EdgeInsets.only(right: 8),
                                child: Text(
                                  '（本应用）',
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: cs.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
          ),
        ),
      ],
    );
  }

  // ======== 动作 ========

  /// 清理缓存：复用壳子内置动作（T4ImageCache 磁盘 + 内存表，toast 结果）
  void _clearCache() => const ClearCacheAction().run(context);

  /// QJS 引擎进程隔离开关（Pref.qjsIpcEnabled 唯一真源；关闭需重启源调用生效）。
  /// 无参调用（UiActions `process.qjs.toggle`）= 取反
  void _toggleQjs([bool? value]) {
    final v = value ?? !_qjsOn;
    Pref.setQjsIpcEnabled(v);
    SmartDialog.showToast(v ? '已开启引擎进程隔离，下次调用 qjs 源时拉起引擎进程' : '已关闭，qjs 源回落主进程内执行');
    setState(() {});
  }

  /// DrPyS 卡片点击：运行中打开现有进程日志 sheet（binary 插件与服务共用骨架）；
  /// 未运行给可读原因，不弹空白面板
  void _openDrpysDetail() {
    final c = _drpys;
    if (c == null) {
      SmartDialog.showToast('未检测到 DrPyS 服务配置，请到「服务」页导入示例服务');
      return;
    }
    if (!_drpysRunning) {
      SmartDialog.showToast('${c.name} 服务未运行，首次使用 DrPyS 源时会自动拉起');
      return;
    }
    showProcessLogSheet(
      context,
      title: '运行日志 · ${c.name}',
      logsOf: () => ServiceManager.logsOf(c.id),
      onClear: () => ServiceManager.clearLogs(c.id),
    );
  }
}

/// 端口表行（端口号 / 归属进程名；均由本应用真源产出）
class _PortRow {
  const _PortRow(this.port, this.owner);

  final int port;
  final String owner;
}

// ======== 纯函数（离线可单测，避免把解析逻辑埋在 UI 里） ========

/// 从服务仓库中挑 DrPyS 实体：名称/实体 id/描述含 `drpys`（大小写不敏感，
/// 兼容存量 `drpyS` 命名）。无则 null（卡片回落「已停止 + 未检测到配置」）
ServiceConfig? findDrpysService(List<ServiceConfig> services) {
  for (final c in services) {
    final hay = '${c.name}\n${c.id}\n${c.desc}'.toLowerCase();
    if (hay.contains('drpys')) return c;
  }
  return null;
}

/// `/proc/<pid>/status` 文本 → VmRSS 字节数（字段缺失/null，不做估算）。
/// 行样例：`VmRSS:\t  184320 kB`
int? vmRssBytesOf(String statusText) {
  for (final line in statusText.split('\n')) {
    if (!line.startsWith('VmRSS:')) continue;
    final m = RegExp(r'\d+').firstMatch(line);
    if (m == null) return null;
    return int.parse(m.group(0)!) * 1024;
  }
  return null;
}

/// `/proc/net/tcp{,6}` 表文本 → LISTEN（st=0A）端口集合（十进制）。整机
/// 视图只统计端口数；本应用归属由 [ServiceManager]/[LocalGateway] 真源给
Set<int> listenPortsInTable(String table) {
  final out = <int>{};
  for (final line in table.split('\n')) {
    final t = line.trim().split(RegExp(r'\s+'));
    if (t.length < 4 || t[3] != '0A') continue;
    final local = t[1].split(':');
    if (local.length != 2) continue;
    final port = int.tryParse(local[1], radix: 16);
    if (port != null) out.add(port);
  }
  return out;
}