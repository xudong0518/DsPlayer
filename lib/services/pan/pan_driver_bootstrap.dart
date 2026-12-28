/// 网盘驱动服务（pan-driver）自愈引导。
///
/// 背景：内置网盘的**全部**登录方式（网页 / 扫码 / 短信 / Cookie / Token）
/// 都要经本机 pan-driver 服务（默认 127.0.0.1:5870，动态端口由
/// `ServiceManager` 捕获 stdout 监听日志后回写）拿 `login/start` 步骤；
/// 服务未安装或未启动时，弹窗只能显示静态登记方式，点「打开登录页」/
/// 「扫码登录」拿不到 web/qrcode 步骤，用户看到的就是「打不开」（2026-12-25
/// 实测：网盘管理页提示「未安装『网盘驱动』服务」）。
///
/// 本类把「安装 → 运行时 → 启动 → 探活」收成一条幂等链路（对齐 1.4.3，
/// 驱动包不随 APK 内置）：
/// 1. 服务未注册时从官方市场索引找 id=[marketEntryId] 的条目安装
///    （`MarketManager.install` 标准链：代理/md5 校验 + 落盘注册服务配置，
///    id 恰为 [panDriverServiceId] = `svc-mkt-pan-driver`），版本随市场迭代；
/// 2. 驱动包与 nodejs 运行时（市场 import 包，约 31MB）都**不静默下载**：
///    缺任一时返回 [PanDriverBootstrapStatus.needRuntime]，由 UI 给
///    「一键安装并启动」按钮，用户确认后带 [allowRuntimeDownload] 再走
///    市场标准安装链；
/// 3. `ServiceManager.start` 拉起并以 [PanDriverClient.isHealthy] 复验。
/// 已装旧版服务只做启动/探活，不动其配置与凭据。
///
/// 只做服务侧自愈，不触碰 PanStore 凭据、不改动用户已编辑的服务配置。
library;

import 'dart:io';

import 'package:ds_player/services/binary_plugin/binary_plugin_model.dart'
    show BinaryPluginStatus;
import 'package:ds_player/services/binary_plugin/service_manager.dart';
import 'package:ds_player/services/pan/pan_driver_client.dart';
import 'package:ds_player/services/plugin_center/plugin_descriptor.dart'
    show DeviceAbis;
import 'package:ds_player/services/plugin_market/market_manager.dart';
import 'package:ds_player/services/plugin_market/market_model.dart';

/// 自愈结果阶段
enum PanDriverBootstrapStatus {
  /// 服务已就绪（/health 200），可以直接登录
  ready,

  /// 缺驱动包或 nodejs 运行时（需用户确认从市场下载安装）
  needRuntime,

  /// 其它失败（市场安装 / 服务启动 / 探活 / 运行时下载失败）
  failed,
}

class PanDriverBootstrapResult {
  const PanDriverBootstrapResult(this.status, this.message);

  final PanDriverBootstrapStatus status;
  final String message;

  bool get ok => status == PanDriverBootstrapStatus.ready;
  bool get needRuntime => status == PanDriverBootstrapStatus.needRuntime;
}

abstract final class PanDriverBootstrap {
  /// 官方市场网盘驱动条目 id（安装后注册为 [panDriverServiceId]）
  static const marketEntryId = 'pan-driver';

  static Future<PanDriverBootstrapStatus>? _running;

  /// 自愈整链硬超时。App 退到后台一段时间再回来时，ServiceManager 的内存
  /// 状态 / adoptOrphans 收养句柄可能与真实 node 进程不一致，启动或探活偶发
  /// 长时间无响应；没有上限时 `_running` 单飞会永久挂住，所有登录入口
  /// （`_busy` 已置 true）都表现为「点网页登录没反应」（2026-12-25 实测）。
  static const Duration ensureTimeout = Duration(seconds: 35);

  /// 最近一次阶段文案（失败时给 UI 展示具体原因，不只是一句「失败」）
  static String _lastStage = '';

  /// 当前服务是否已注册（供 UI 决定要不要显示修复按钮）
  static Future<bool> isInstalled() async {
    await ServiceManager.ensureLoaded();
    return ServiceManager.byId(panDriverServiceId) != null;
  }

  /// 当前进程 ABI 对应的 nodejs 运行时市场条目 id
  static String get runtimeId {
    if (!Platform.isAndroid) return 'nodejs-win';
    final abi = DeviceAbis.processAbi();
    return abi == 'armeabi-v7a' ? 'nodejs-arm32' : 'nodejs';
  }

  /// 真实就绪口径：`/health` 通过**且**访问令牌已落盘。
  /// `ServiceManager.statusOf` / `adoptOrphans` 收养出的「假 running」
  ///（只有 pid 没有 proc 句柄）一概不信任 —— 端口已死但状态仍 running
  /// 是「随时打开软件却进不去」的主要来源。
  static Future<bool> isServiceReady() async {
    if (!await PanDriverClient.instance.isHealthy()) return false;
    final ep = await PanDriverClient.resolveEndpoint();
    return ep != null && ep.token.isNotEmpty;
  }

  /// 幂等自愈入口（并发复用同一次执行，避免弹窗/页面同时触发重复安装）。
  ///
  /// [allowRuntimeDownload] = true 时允许从市场下载驱动包与 nodejs
  /// 运行时（约 31MB），UI 应在用户点击「一键安装并启动」后才置 true。
  /// [onProgress] 回传阶段文案，供按钮上方展示进度。
  static Future<PanDriverBootstrapResult> ensure({
    bool allowRuntimeDownload = false,
    void Function(String stage)? onProgress,
  }) async {
    final inflight = _running;
    if (inflight != null) {
      final s = await inflight.timeout(
        ensureTimeout,
        onTimeout: () => PanDriverBootstrapStatus.failed,
      );
      return PanDriverBootstrapResult(s, _resultMessage(s));
    }
    _lastStage = '';
    Future<PanDriverBootstrapStatus> work() async {
      try {
        await ServiceManager.ensureLoaded();
        // 双检口径：只看 /health 会在 token 未落盘时放行，随后的
        // /drives、/login/start 抛 token_missing，用户仍看到「没反应」。
        if (await isServiceReady()) {
          _stage('网盘驱动已就绪', onProgress);
          return PanDriverBootstrapStatus.ready;
        }

        // 1) 服务未注册 → 需用户确认后从官方市场安装驱动包（不静默下载）
        if (ServiceManager.byId(panDriverServiceId) == null) {
          if (!allowRuntimeDownload) {
            return PanDriverBootstrapStatus.needRuntime;
          }
          _stage('正在从市场安装网盘驱动…', onProgress);
          if (!await _installFromMarket(marketEntryId)) {
            _stage('市场索引未找到网盘驱动条目，请到「插件中心 → 市场」手动安装', onProgress);
            return PanDriverBootstrapStatus.failed;
          }
          await ServiceManager.ensureLoaded();
          if (ServiceManager.byId(panDriverServiceId) == null) {
            _stage('网盘驱动安装后未注册，请到「插件中心 → 服务」查看', onProgress);
            return PanDriverBootstrapStatus.failed;
          }
        }

        // 2) 运行时缺失 → 需用户确认下载（无网络/无索引时给手动指引）
        final names = await ServiceManager.installedPluginNames();
        if (!names.contains(runtimeId)) {
          if (!allowRuntimeDownload) {
            return PanDriverBootstrapStatus.needRuntime;
          }
          _stage('正在下载 Node.js 运行时（约 31MB）…', onProgress);
          final installed = await _installRuntime();
          if (!installed) return PanDriverBootstrapStatus.failed;
          await ServiceManager.installedPluginNames();
        }

        // 3) 复位 + 启动 + 探活（start 自带 6 轮 tcp 探活；这里再复验 /health）
        // /health 已证明不可用，此时 statusOf 可能是冷启动 adoptOrphans 收养来
        // 的 running（只有 pid、没有 proc 句柄，真实 node 进程已僵死）。旧逻辑
        // 见 running/starting 就跳过 start，5 轮探活全失败后只留一句提示 ——
        // 用户即为「过段时间再打开软件，点网页登录没反应」。一律先 stop 清
        // 句柄与 PID 文件，再 start，让状态与真实进程重新对齐。
        _stage('检测到网盘驱动未就绪，正在重启服务…', onProgress);
        try {
          await ServiceManager.stop(panDriverServiceId);
        } catch (_) {}
        var started = false;
        try {
          await ServiceManager.start(panDriverServiceId,
              userInitiated: false);
          started = true;
        } catch (e) {
          _stage('服务启动失败：$e', onProgress);
        }
        // 动态端口落定确认：ServiceManager.start 内立即消费 stdout 捕获
        // `listening on http://127.0.0.1:<port>` 并回写 env PORT / TCP 探活
        // 目标（超时或失败回退 5870），正常返回前句柄端口已落定。若并发
        // autoStart 抢先拉起导致 start 抛「已在运行」，此时 status 可能是
        // starting，必须等同一条捕获链落定后再进入 /health + token 复验。
        final st = ServiceManager.statusOf(panDriverServiceId);
        final mayStillCapturing = started ||
            st == BinaryPluginStatus.starting ||
            st == BinaryPluginStatus.running;
        if (mayStillCapturing) {
          for (var i = 0;
              i < 25 && ServiceManager.portOf(panDriverServiceId) == null;
              i++) {
            await Future<void>.delayed(const Duration(milliseconds: 200));
          }
        }
        var ready = false;
        for (var i = 0; i < 5; i++) {
          ready = await isServiceReady();
          if (ready) break;
          await Future<void>.delayed(const Duration(milliseconds: 600));
        }
        if (!ready) {
          _stage('服务已启动但探活或访问令牌未通过，请到「插件中心 → 服务」查看日志', onProgress);
          return PanDriverBootstrapStatus.failed;
        }
        // /health 公开无需 token，但 /drives、/login/start 都要 Bearer token。
        // 服务重启后 token 文件可能尚未落盘，放行会让 loginStart 抛
        // token_missing，同样只表现为「点了没反应」。按客户端同一口径复验。
        final ep = await PanDriverClient.resolveEndpoint();
        if (ep == null || ep.token.isEmpty) {
          _stage('网盘驱动访问令牌尚未就绪，请点「一键修复网盘驱动」重试', onProgress);
          return PanDriverBootstrapStatus.failed;
        }
        _stage('网盘驱动已就绪', onProgress);
        return PanDriverBootstrapStatus.ready;
      } catch (e) {
        _stage('网盘驱动自愈失败：$e', onProgress);
        return PanDriverBootstrapStatus.failed;
      }
    }

    final future = work().timeout(
      ensureTimeout,
      onTimeout: () {
        _stage('网盘驱动自愈超时，请点「一键修复网盘驱动」重试', onProgress);
        return PanDriverBootstrapStatus.failed;
      },
    );
    _running = future;
    try {
      final status = await future;
      return PanDriverBootstrapResult(status, _resultMessage(status));
    } finally {
      // 单飞标记必须在所有出口（含超时 / 异常）复位，否则后续每次登录
      // 都会撞上已挂死的旧 future。
      _running = null;
    }
  }

  static String _resultMessage(PanDriverBootstrapStatus s) =>
      (s == PanDriverBootstrapStatus.failed && _lastStage.isNotEmpty)
          ? _lastStage
          : _messageOf(s);

  static void _stage(String text, void Function(String stage)? onProgress) {
    _lastStage = text;
    onProgress?.call(text);
  }

  static String _messageOf(PanDriverBootstrapStatus s) => switch (s) {
        PanDriverBootstrapStatus.ready => '网盘驱动已就绪',
        PanDriverBootstrapStatus.needRuntime =>
          '网盘驱动需从官方市场安装（驱动包 + Node.js 运行时约 31MB），点下方按钮一键安装并启动',
        PanDriverBootstrapStatus.failed =>
          '网盘驱动未能启动，请到「插件中心 → 服务」查看日志后重试',
      };

  /// 从市场索引找到指定条目并安装（复用代理/md5/落盘标准链）。
  /// 索引未拉取时先 refreshAll；仍找不到返回 false。
  static Future<bool> _installFromMarket(String entryId) async {
    await MarketManager.ensureLoaded();
    var hit = _offerById(entryId);
    if (hit == null) {
      await MarketManager.refreshAll();
      hit = _offerById(entryId);
    }
    if (hit == null) return false;
    await MarketManager.install(hit);
    return true;
  }

  /// 从市场索引找到当前 ABI 的 nodejs 运行时并安装。
  static Future<bool> _installRuntime() async {
    if (!await _installFromMarket(runtimeId)) return false;
    return (await ServiceManager.installedPluginNames()).contains(runtimeId);
  }

  static MarketOffer? _offerById(String id) {
    for (final m in MarketManager.merged()) {
      if (m.id == id) return m.best;
    }
    return null;
  }
}
