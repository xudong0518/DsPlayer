/// 网盘驱动「随时可用」前台看护。
///
/// 背景（2026-12-25 用户反馈「网盘链接还是不稳定，做不到随时打开软件，
/// 随时能进」）：此前服务可用性只靠两层**被动**机制——
/// · 冷启动时 `LocalGateway.start()` 里 `ServiceManager.autoStartAll()` 拉起
///   一次（pan-driver 是 `autoStart:true` 但 `keepAlive:false`）；
/// · 进网盘管理页 / 点登录方式时才走 `PanDriverBootstrap.ensure()` 自愈。
///
/// Android 在 App 退后台一段时间后会回收没有前台服务承载的 node 子进程，
/// 而 `adoptOrphans()` 对非 keepAlive 的遗留 PID 文件是**主动清杀**语义；
/// 回前台时 Dart 内存里的 `running` 状态与真实进程根本不对齐，且没有任何
/// 钩子重新拉起。用户「过段时间再打开」就必须先撞一次失败、再等自愈链
/// 跑完（最长 35s），表现为「点了没反应 / 有时能用有时不能」。
///
/// 本类把可用性从「被动按需修」改成「前台持续保」：
/// 1. `install()` 随 App 启动挂一次：注册前台周期看护（默认 20s，仅
///    resumed 时工作）+ 注册 `PanDriverClient.onTransportFailure`；
/// 2. `onResume()` 回前台立刻做一次真实就绪复验，不健康就自愈；
/// 3. 判定口径统一为 `PanDriverBootstrap.isServiceReady()`：
///    `/health` + Bearer token 双检，**不信任** `ServiceManager.statusOf`；
/// 4. 看护只在「确实不健康」时才重启服务，健康时绝不打扰正在进行的登录
///    flow（服务端 flows 是内存 Map，重启会清空导致 `flow_expired`）。
library;

import 'dart:async' show Future, Timer, unawaited;

import 'package:ds_player/services/pan/pan_driver_bootstrap.dart';
import 'package:ds_player/services/pan/pan_driver_client.dart';

abstract final class PanDriverGuard {
  /// 前台看护周期。足够短以在用户点进网盘管理前恢复，又不会频繁探活
  /// （`isHealthy` 是 2s 超时的本机 /health，开销可忽略）。
  static const Duration checkInterval = Duration(seconds: 20);

  /// 两次看护之间的最小间隔（防止 resume 与 tick 叠加重复触发）
  static const Duration minCheckGap = Duration(seconds: 3);

  /// 单次自愈上限。比 `PanDriverBootstrap.ensureTimeout` 略长，留给
  /// guard 自身就绪复验的余量。
  static const Duration ensureTimeout = Duration(seconds: 45);

  static Timer? _ticker;
  static Future<bool>? _inflight;
  static bool _foreground = true;
  static DateTime? _lastCheck;
  static bool _installed = false;

  static bool get installed => _installed;

  /// 随 App 启动挂一次（幂等）。只注册定时器与回调，不做 IO、不阻塞首帧。
  static void install() {
    if (_installed) return;
    _installed = true;
    _foreground = true;
    PanDriverClient.onTransportFailure = () async {
      // 客户端在 /drives、/login/start、分享解析/取直链等请求上撞到
      // connect_failed / service_missing / token_missing 时回调。这里
      // 必须 await 自愈完成，让 `_request` 的第二次重试真的落在可用服务上
      //（不能 unawaited，否则重试仍撞死端口）。
      await ensureReady();
    };
    _ticker ??= Timer.periodic(checkInterval, (_) => unawaited(_tick()));
    // 冷启动首检：网关的 ServiceManager.autoStartAll() 是 unawaited 异步链，
    // 用户可能立刻进网盘管理。4s 后先做一次真实复验，失败才自愈，健康时
    // 绝不重启服务（避免打断 autoStart 与正在进行中的登录 flow）。
    Timer(const Duration(seconds: 4), () => unawaited(_tick()));
  }

  /// 回前台：立刻复验一次（内部先判定，健康就直接返回，不会重启服务）。
  static void onResume() {
    _foreground = true;
    unawaited(ensureReady());
  }

  /// 退后台：只停看护判定，不动服务进程（避免主动杀掉正在用的驱动）。
  static void onPause() {
    _foreground = false;
  }

  /// 真实就绪口径：`/health` + 访问令牌。状态机里的 running 不算数。
  static Future<bool> isReady() => PanDriverBootstrap.isServiceReady();

  /// 幂等自愈入口，返回是否就绪。并发调用复用同一次执行；[force] 跳过
  /// 最小间隔节流（UI 显式刷新时用）。
  static Future<bool> ensureReady({bool force = false}) {
    final inflight = _inflight;
    if (inflight != null) return inflight;
    final now = DateTime.now();
    if (!force) {
      final last = _lastCheck;
      if (last != null && now.difference(last) < minCheckGap) {
        return isReady();
      }
    }
    _lastCheck = now;
    final f = _doEnsure().timeout(
      ensureTimeout,
      onTimeout: () => false,
    ).whenComplete(() => _inflight = null);
    _inflight = f;
    return f;
  }

  static Future<bool> _doEnsure() async {
    // 用户主动卸载网盘驱动服务（删掉 svc-mkt-pan-driver 配置）后，前台
    // 看护**不得**再自动从市场装回：未确认下载时 ensure() 只返回
    // needRuntime，看护直接短路。自愈只服务于「已安装但没跑起来」。
    if (!await PanDriverBootstrap.isInstalled()) return false;
    if (await isReady()) return true;
    // 走完整自愈链：已装服务 → nodejs 运行时 → 无条件 stop→start →
    // /health + token 复验。bootstrap 自带 35s 整链超时与单飞复位。
    final r = await PanDriverBootstrap.ensure();
    if (!r.ok) return false;
    return isReady();
  }

  static Future<void> _tick() async {
    if (!_foreground || _inflight != null) return;
    final now = DateTime.now();
    final last = _lastCheck;
    if (last != null && now.difference(last) < minCheckGap) return;
    _lastCheck = now;
    try {
      // 未安装时连 /health 都不必探（省掉每 20s 一次 2s 超时请求）
      if (!await PanDriverBootstrap.isInstalled()) return;
      if (await isReady()) return;
      await ensureReady(force: true);
    } catch (_) {
      // 看护失败只留到下一次 tick / resume，不抛到 zone 里影响 UI
    }
  }
}
