/// 壳子夸克登录态 → aowu jar 登录门同步（网盘第三轮子任务 C）。
///
/// 背景（JAR_REVERSE §4/§6 逆向实证）：aowu jar 的 Hgdh/Hggg
/// `playerContent` 先读夸克配置单例的 cookie 串（文件
/// `<context.getFilesDir()>/aowu/quark.cookie`，纯 cookie 串，每次
/// 播放现读文件、无内存缓存），为空或不含 `__puus` 就 toast
/// 「请到配置中心登录夸夸云盘」直接返回；过门后播放 URL 由其自有
/// play 接口返回、本地代理包装，不创建分享不转存。真机壳子夸克已
/// 登录（接管 17/17）仍被 toast，缺的就是把壳子自己的夸克 cookie
/// 同步到 jar 期望的位置。
///
/// 壳子凭据形态：pan-driver 登录返回的 `credentials` 原样存
/// [PanAccount.auth]（Hive setting box）。夸克网页登录的就绪条件即
/// cookie 含 `__pus`+`__puus`（pan-driver `readyWhen: cookie_has`），
/// 返回的 `credentials.cookies` 就是含 `__puus` 的完整 cookie 串；
/// 扫码/短信/直填 Cookie 等方式的字段形态未逐一实证，故提取走
/// 递归候选扫描（见 [extractQuarkCookie]），只认含非空 `__puus=`
/// 的串，拿不到就不写（判型边界见 NOTES）。
///
/// 目录映射：Android 上 path_provider 的
/// `getApplicationSupportDirectory()` 即 `context.getFilesDir()`
/// （path_provider_android 实现；本仓 service_manager 注释同口径），
/// 故目标 = `<appSupport>/aowu/quark.cookie`，与 jar 读取路径一致，
/// 无需新增 MethodChannel。`aowu/` 目录壳子 jar 宿主已在用。
///
/// `quark.auth`（thread/chunk/super_vip_exp_at/line_names/viptype）
/// 不写：jar 读取时文件缺失走空对象默认（thread 默认 16、线路名
/// 默认夸夸原畫/無限/智能，逆向实证），且已有文件可能是用户在 jar
/// 配置中心自设的线程/线路，覆盖反而有害。
///
/// 安全口径：只写主人自己在壳子登录的 cookie；不读 jar 的任何凭据
/// （仅比对目标文件现有内容决定是否重写）；cookie 原文绝不进日志，
/// 诊断行只记结果形态。
library;

import 'dart:io' show Directory, File, Platform;

import 'package:ds_player/services/log/log_bus.dart';
import 'package:ds_player/services/log/log_level.dart';
import 'package:ds_player/services/pan/pan_store.dart';
import 'package:path_provider/path_provider.dart';

/// 一次同步的结果形态（诊断/测试用，不含任何凭据内容）
enum QuarkCookieSyncResult {
  /// 已写入（文件缺失或内容不一致）
  written,

  /// 文件内容已与壳子 cookie 一致，未重写
  unchanged,

  /// 已删除目标文件（登出/失效清理）
  cleared,

  /// 壳子无夸克账号且未要求清理：保留 jar 配置中心原生登录不动
  keptNoAccount,

  /// 壳子已登录但凭据里提取不到含 `__puus` 的 cookie 串，未写入
  /// （不覆盖已有文件，避免把 jar 原生有效登录冲掉）
  noPuus,

  /// 非 Android（jar 仅安卓宿主）且未注入目录，跳过
  skippedNonAndroid,

  /// IO 异常（已吞，绝不阻断登录/播放）
  failed,
}

abstract final class QuarkCookieSync {
  /// jar 期望的相对路径（`<getFilesDir>/aowu/quark.cookie`）
  static const String relativePath = 'aowu/quark.cookie';

  /// 诊断行去重：同一结果形态连续出现只记首条（点集兜底每次都跑，
  /// 不能刷日志）；形态变化才再记。
  static String _lastDiag = '';

  /// cookie 串是否含非空 `__puus=`（jar 登录门的判据，须与之一致：
  /// jar 只查子串 `__puus`，这里更严——要求键值对且值非空，避免把
  /// `__puus=` 空值或其它字段值里偶含的字样误判为可过门）。
  static bool hasPuus(String cookie) {
    for (final part in cookie.split(';')) {
      final i = part.indexOf('=');
      if (i <= 0) continue;
      if (part.substring(0, i).trim() != '__puus') continue;
      final v = part.substring(i + 1).trim();
      if (v.isNotEmpty && v != 'null' && v != 'undefined') return true;
    }
    return false;
  }

  /// 从壳子夸克账号凭据里提取含 `__puus` 的完整 cookie 串。
  ///
  /// 候选来源（优先级从高到低）：`auth` 里键名为 cookies/cookie 的
  /// 字符串 → 旧骨架字段 [PanAccount.cookie] → `auth` 递归任意
  /// 字符串值 → name/value 形态的 Map/List → cookie 名→值 Map
  /// （含 `__puus` 键时拼串）。只返回 [hasPuus] 为真的候选；
  /// 提取不到返回 null（调用方判型为 [QuarkCookieSyncResult.noPuus]，
  /// 不写文件）。
  static String? extractQuarkCookie(PanAccount? account) {
    if (account == null) return null;
    final candidates = <(int, String)>[];
    void add(int priority, Object? value) {
      if (value is String && value.trim().isNotEmpty) {
        candidates.add((priority, _normalize(value)));
      }
    }

    void walk(Object? node, int depth) {
      if (depth > 4 || node == null) return;
      if (node is String) {
        add(2, node);
        return;
      }
      if (node is Map) {
        // name/value 形态：{name: '__puus', value: '...'} 单独不成串，
        // 由上层 List 收集；这里只处理 cookie 名→值 Map。
        if (node.containsKey('__puus')) {
          final pairs = <String>[];
          node.forEach((k, v) {
            if (k is String && v is String && v.trim().isNotEmpty) {
              pairs.add('$k=${v.trim()}');
            }
          });
          if (pairs.isNotEmpty) add(3, pairs.join('; '));
        }
        node.forEach((k, v) {
          if ((k == 'cookies' || k == 'cookie') && v is String) {
            add(0, v);
          } else {
            walk(v, depth + 1);
          }
        });
        return;
      }
      if (node is List) {
        // [{name, value}, ...] 形态拼串
        final pairs = <String>[];
        for (final e in node) {
          if (e is Map && e['name'] is String && e['value'] is String) {
            final name = (e['name'] as String).trim();
            final value = (e['value'] as String).trim();
            if (name.isNotEmpty && value.isNotEmpty) {
              pairs.add('$name=$value');
            }
          }
        }
        if (pairs.isNotEmpty) add(3, pairs.join('; '));
        for (final e in node) {
          walk(e, depth + 1);
        }
      }
    }

    walk(account.auth, 0);
    add(1, account.cookie);
    candidates.sort((a, b) => a.$1.compareTo(b.$1));
    for (final (_, cookie) in candidates) {
      if (hasPuus(cookie)) return cookie;
    }
    return null;
  }

  static String _normalize(String raw) {
    var s = raw.trim();
    // 直填 Cookie 时用户可能连 'Cookie:' 前缀一起粘进来
    if (s.toLowerCase().startsWith('cookie:')) {
      s = s.substring('cookie:'.length).trim();
    }
    return s;
  }

  /// 从 PanStore 现读夸克账号并同步（启动已登录 / 点集播放前兜底）。
  static Future<QuarkCookieSyncResult> syncFromStore({
    Directory? baseDir,
  }) {
    return sync(
      account: PanStore.instance.accountOf('quark'),
      baseDir: baseDir,
    );
  }

  /// 执行一次同步。永不抛异常（失败返回
  /// [QuarkCookieSyncResult.failed]），不阻断登录/播放。
  ///
  /// - [account] 已登录且提取到含 `__puus` 的 cookie：目标文件缺失
  ///   或内容不一致才写（临时文件 + rename，避免 jar 读到半截）；
  /// - [account] 失效/无凭据：删除目标文件，不留过期 cookie；
  /// - [account] 为 null：默认不动文件（保留 jar 配置中心原生
  ///   登录）；仅 [clearWhenNoAccount] 为真（壳子登出动作）时删除；
  /// - 已登录但无 `__puus`：不写不删（见枚举说明）；
  /// - [baseDir] 注入点（单测用临时目录）；为空时 Android 走
  ///   `getApplicationSupportDirectory()`（= getFilesDir），
  ///   非 Android 跳过。
  static Future<QuarkCookieSyncResult> sync({
    required PanAccount? account,
    Directory? baseDir,
    bool clearWhenNoAccount = false,
  }) async {
    try {
      final base = baseDir ??
          (Platform.isAndroid
              ? await getApplicationSupportDirectory()
              : null);
      if (base == null) return QuarkCookieSyncResult.skippedNonAndroid;
      final file = File('${base.path}/$relativePath');

      if (account == null && !clearWhenNoAccount) {
        return _diag(QuarkCookieSyncResult.keptNoAccount,
            '壳子未登录夸克，保留 jar 原生登录态不动');
      }
      if (account == null || account.invalid || !account.hasCredential) {
        if (await file.exists()) {
          await file.delete();
          return _diag(QuarkCookieSyncResult.cleared,
              '壳子夸克已登出/失效，已清理 jar 登录门 cookie 文件');
        }
        return QuarkCookieSyncResult.unchanged;
      }
      final cookie = extractQuarkCookie(account);
      if (cookie == null) {
        return _diag(QuarkCookieSyncResult.noPuus,
            '壳子夸克凭据未含 __puus，未同步 jar 登录门（需网页/扫码重新登录补抓）',
            warn: true);
      }
      if (await file.exists()) {
        final existing = (await file.readAsString()).trim();
        if (existing == cookie) return QuarkCookieSyncResult.unchanged;
      }
      await file.parent.create(recursive: true);
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsString(cookie, flush: true);
      await tmp.rename(file.path);
      return _diag(QuarkCookieSyncResult.written,
          '壳子夸克 cookie 已同步 jar 登录门（aowu/quark.cookie）');
    } catch (_) {
      // IO/平台通道异常只降级为未同步，jar 侧至多维持原 toast，
      // 绝不反噬登录与播放主链路；不记异常原文（可能含路径外信息
      // 之外的凭据片段风险，一律不打）。
      return _diag(QuarkCookieSyncResult.failed,
          '夸克 cookie 同步 jar 登录门失败（已降级，不阻断播放）',
          warn: true);
    }
  }

  static QuarkCookieSyncResult _diag(
    QuarkCookieSyncResult result,
    String message, {
    bool warn = false,
  }) {
    if (_lastDiag != result.name) {
      _lastDiag = result.name;
      try {
        LogBus.instance
            .log(warn ? LogLevel.warn : LogLevel.info, 'pan', message);
      } catch (_) {
        // 日志管道未就绪（启动早期/单测）不反噬同步
      }
    }
    return result;
  }
}
