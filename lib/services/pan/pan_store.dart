import 'dart:async' show unawaited;

import 'package:ds_player/services/pan/pan_provider.dart';
import 'package:ds_player/services/pan/quark_cookie_sync.dart';
import 'package:ds_player/utils/json_utils.dart';
import 'package:ds_player/utils/storage.dart';
import 'package:ds_player/utils/storage_key.dart';
import 'package:get/get.dart';

/// 一家网盘的登录凭据（骨架期：只保存 + 展示 + 失效标记，取流适配接入后
/// 才真正用于解析）。密码/Cookie 明文只落本机 setting box，不上传、不写日志。
class PanAccount {
  const PanAccount({
    required this.providerKey,
    this.user = '',
    this.secret = '',
    this.cookie = '',
    this.auth = const {},
    this.checkedAt = 0,
    this.invalid = false,
  });

  final String providerKey;

  /// 账号/昵称（登录成功后由 pan-driver `account.name` 回填）
  final String user;

  /// 旧骨架字段（密码；新流程凭据统一进 [auth]）
  final String secret;

  /// 网页采集到的 Cookie（旧骨架字段；新流程统一进 [auth]）
  final String cookie;

  /// pan-driver 返回的凭据对象（`credentials`，如 primary/cookies/token 等）。
  /// 只落本机 setting box，不上传、不写日志、不在 UI 明文展示。
  final Map<String, dynamic> auth;

  /// 最近一次校验时间（毫秒；0 = 从未校验）
  final int checkedAt;

  /// 服务端判定失效（列表标红提示重新登录）
  final bool invalid;

  bool get hasCredential =>
      auth.isNotEmpty || user.isNotEmpty || cookie.isNotEmpty;

  /// 列表状态文案（未登录 / 账号名 / 已失效）
  String get statusLabel {
    if (!hasCredential) return '未登录';
    if (invalid) return '登录已失效';
    return user.isNotEmpty ? user : '已登录';
  }

  PanAccount copyWith({
    String? user,
    String? secret,
    String? cookie,
    Map<String, dynamic>? auth,
    int? checkedAt,
    bool? invalid,
  }) =>
      PanAccount(
        providerKey: providerKey,
        user: user ?? this.user,
        secret: secret ?? this.secret,
        cookie: cookie ?? this.cookie,
        auth: auth ?? this.auth,
        checkedAt: checkedAt ?? this.checkedAt,
        invalid: invalid ?? this.invalid,
      );

  Map<String, dynamic> toJson() => {
        'providerKey': providerKey,
        'user': user,
        'secret': secret,
        'cookie': cookie,
        'auth': auth,
        'checkedAt': checkedAt,
        'invalid': invalid,
      };

  static PanAccount? fromJson(Map<String, dynamic> json) {
    final key = json['providerKey'];
    if (key is! String || key.isEmpty) return null;
    final rawAuth = json['auth'];
    return PanAccount(
      providerKey: key,
      user: json['user'] is String ? json['user'] as String : '',
      secret: json['secret'] is String ? json['secret'] as String : '',
      cookie: json['cookie'] is String ? json['cookie'] as String : '',
      auth: rawAuth is Map
          ? Map<String, dynamic>.from(rawAuth)
          : const <String, dynamic>{},
      checkedAt: json['checkedAt'] is int ? json['checkedAt'] as int : 0,
      invalid: json['invalid'] == true,
    );
  }
}

/// 内置网盘凭据与「解析接管」开关的唯一读写口（Hive setting box 持久化）。
/// UI / 推送接管 / 之后的取流适配都从这里读，避免三处各存一份。
class PanStore {
  PanStore._();

  static final PanStore instance = PanStore._();

  /// providerKey → 凭据
  final accounts = <String, PanAccount>{}.obs;

  /// providerKey → 解析接管开关（缺省 = 开，与对照版「默认接管已登录那一家」一致）
  final takeover = <String, bool>{}.obs;

  bool _loaded = false;

  /// 幂等装载（页面/解析入口首次使用前调用；Hive 未初始化时静默跳过）
  void ensureLoaded() {
    if (_loaded) return;
    _loaded = true;
    try {
      final raw = GStorage.setting.get(SettingBoxKey.panAccounts);
      final list = JsonUtils.parse(raw is String ? raw : '[]');
      if (list is List) {
        for (final item in list) {
          if (item is Map) {
            final a = PanAccount.fromJson(Map<String, dynamic>.from(item));
            if (a != null) accounts[a.providerKey] = a;
          }
        }
      }
      final rawSwitch = GStorage.setting.get(SettingBoxKey.panTakeover);
      final map = JsonUtils.parse(rawSwitch is String ? rawSwitch : '{}');
      if (map is Map) {
        map.forEach((k, v) {
          if (k is String && v is bool) takeover[k] = v;
        });
      }
    } catch (_) {
      // 首次启动 / 测试环境无 Hive：当作空表，不影响其余功能
    }
  }

  PanAccount? accountOf(String providerKey) {
    ensureLoaded();
    return accounts[providerKey];
  }

  /// 是否已登录（有任意凭据且未失效）
  bool isLoggedIn(String providerKey) {
    final a = accountOf(providerKey);
    return a != null && a.hasCredential && !a.invalid;
  }

  void saveAccount(PanAccount account) {
    ensureLoaded();
    accounts[account.providerKey] = account;
    accounts.refresh();
    _persistAccounts();
    // 夸克凭据变更（登录成功/探测刷新/失效标记都汇到这里）即同步
    // aowu jar 登录门 cookie 文件；失效时同步逻辑负责删文件。
    if (account.providerKey == 'quark') {
      unawaited(QuarkCookieSync.sync(account: account));
    }
  }

  /// pan-driver 登录/探测成功：保存最新凭据与账号名，清除失效标记
  void saveLogin(
    String providerKey, {
    required Map<String, dynamic> credentials,
    String displayName = '',
  }) {
    saveAccount(PanAccount(
      providerKey: providerKey,
      user: displayName.trim(),
      auth: Map<String, dynamic>.from(credentials),
      checkedAt: DateTime.now().millisecondsSinceEpoch,
    ));
  }

  /// 探测成功返回的 authPatch 增量合并（刷新后的 token/cookie 回写）
  void markChecked(
    String providerKey, {
    Map<String, dynamic>? authPatch,
    String displayName = '',
  }) {
    final a = accountOf(providerKey);
    if (a == null) return;
    final merged = <String, dynamic>{
      ...a.auth,
      ...?authPatch,
    };
    saveAccount(a.copyWith(
      auth: merged,
      user: displayName.trim().isNotEmpty ? displayName.trim() : a.user,
      checkedAt: DateTime.now().millisecondsSinceEpoch,
      invalid: false,
    ));
  }

  void removeAccount(String providerKey) {
    ensureLoaded();
    if (accounts.remove(providerKey) == null) return;
    accounts.refresh();
    _persistAccounts();
    // 壳子登出夸克：删 jar 登录门 cookie 文件，不留过期登录态
    //（启动/点集的无账号同步默认保留 jar 原生登录，唯登出动作清理）。
    if (providerKey == 'quark') {
      unawaited(QuarkCookieSync.sync(
        account: null,
        clearWhenNoAccount: true,
      ));
    }
  }

  /// 校验结果回写（失效标红，重新登录后由 [saveAccount] 复位）
  void setInvalid(String providerKey, bool invalid) {
    final a = accountOf(providerKey);
    if (a == null) return;
    saveAccount(a.copyWith(
      invalid: invalid,
      checkedAt: DateTime.now().millisecondsSinceEpoch,
    ));
  }

  /// 该家网盘是否允许内置解析接管（未登录的从不接管——原样交给接口）
  bool takeoverEnabled(String providerKey) {
    ensureLoaded();
    if (!isLoggedIn(providerKey)) return false;
    return takeover[providerKey] ?? true;
  }

  bool rawTakeover(String providerKey) {
    ensureLoaded();
    return takeover[providerKey] ?? true;
  }

  void setTakeover(String providerKey, bool on) {
    ensureLoaded();
    takeover[providerKey] = on;
    takeover.refresh();
    _persistTakeover();
    // 方案 A（2026-12-29 主人拍板）：夸克接管开关同时管 cookie
    // 同步——关→删已同步的 jar 登录门文件（jar 自己弹登录提示），
    // 开→立即同步一次（已登录才写）。同步内部现读开关门控。
    if (providerKey == 'quark') {
      unawaited(QuarkCookieSync.syncFromStore());
    }
  }

  /// 一键全部开启/关闭（对照版「可一键全部开启或关闭」）
  void setAllTakeover(bool on) {
    ensureLoaded();
    for (final p in panProviders) {
      takeover[p.key] = on;
    }
    takeover.refresh();
    _persistTakeover();
    // 一键全开/全关同样触发夸克 cookie 同步门控（见 setTakeover）
    unawaited(QuarkCookieSync.syncFromStore());
  }

  void _persistAccounts() {
    try {
      final list = [for (final a in accounts.values) a.toJson()];
      GStorage.setting
          .put(SettingBoxKey.panAccounts, JsonUtils.encode(list));
    } catch (_) {}
  }

  void _persistTakeover() {
    try {
      GStorage.setting
          .put(SettingBoxKey.panTakeover, JsonUtils.encode(Map.of(takeover)));
    } catch (_) {}
  }
}