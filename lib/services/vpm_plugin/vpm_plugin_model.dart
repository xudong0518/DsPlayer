import 'package:ds_player/utils/json_utils.dart';

/// VPM 模块（影视＋手机版 .vpm 包）宿主 Dart 侧纯模型层（第一期）。
///
/// Android 桥契约（MethodChannel `com.dsplayer/vpm_plugin`，原生侧并行
/// 实现，字段以本文件为准对齐）：
/// - 统一返回 Map：`{ok: bool, errorKind: String?, error: String?, ...}`，
///   失败时 ok=false 且 errorKind 给机器可读分类（见 [VpmErrorKind]）、
///   error 给可读细节；Dart 侧不把通道异常抛穿 UI，一律归一为
///   [VpmResult]（见 vpm_plugin_manager.dart）。
/// - `listModules`（无参）→ `{ok, modules: [模块 Map, ...]}`
/// - `inspectPackage`（`{path}`）→ `{ok, ...预检字段}`（字段平铺在返回
///   Map 顶层，见 [VpmInspectResult.fromMap]；也兼容嵌套 `module`/`inspect`
///   子 Map）
/// - `install`（`{path, trusted: bool}`）→ `{ok, module: 模块 Map?}`
///   （trusted=true 仅在用户确认首装信任弹窗后传）
/// - `setEnabled`（`{id, enabled: bool}`）→ `{ok, module: 模块 Map?}`
/// - `uninstall`（`{id}`）→ `{ok}`
/// - `openPage`（`{id, route: String?}`，route 缺省不传）→ `{ok}`
/// - `moduleLogs`（`{id}`）→ `{ok, logs: [String, ...]}`（也兼容
///   `{time, level, message}` Map 条目，Dart 侧拼行）
///
/// 模块 Map 字段（[VpmModuleInfo]）：id / name / version / versionCode /
/// developer / description / fingerprint（签名者公钥指纹）/ enabled /
/// hasPage（是否声明可打开页面）/ sdk / abi / kind / capabilities。
/// 预检 Map 在模块字段外加：isFirstInstall / isDowngrade /
/// signerChanged / installedVersion / installedVersionCode /
/// installedFingerprint。

/// 桥通道名与方法名清单（契约单一事实源，契约测试钉死）
abstract final class VpmBridgeContract {
  static const String channelName = 'com.dsplayer/vpm_plugin';

  static const String listModules = 'listModules';
  static const String inspectPackage = 'inspectPackage';
  static const String install = 'install';
  static const String setEnabled = 'setEnabled';
  static const String uninstall = 'uninstall';
  static const String openPage = 'openPage';
  static const String moduleLogs = 'moduleLogs';
  static const String setPinned = 'setPinned';
  static const String clearData = 'clearData';
  static const String importConfig = 'importConfig';
  static const String assignConfig = 'assignConfig';
  static const String getConfig = 'getConfig';
  static const String setSensitiveGrant = 'setSensitiveGrant';
  static const String createShortcut = 'createShortcut';
  static const String openSource = 'openSource';

  /// 站源 Spider 调用（第二期业务映射）：{id, instanceId, method, args}
  /// → {ok, data: String?}，method ∈ home/homeVideo/category/detail/
  /// search/play/action，args 为字符串数组（与 jar 桥同构）。
  static const String spiderCall = 'spiderCall';

  /// 播放会话上报：{id, instanceId, itemId, reference, event,
  /// positionMs, paused} → {ok}，event ∈ START/PROGRESS/STOP。
  static const String playbackReport = 'playbackReport';

  /// 就绪握手（Dart→原生）：首帧后调用，原生补发暂存的外部打开事件。
  static const String markReady = 'markReady';

  /// 外部 .vpm 打开事件（原生→Dart）：payload {name, path}。
  static const String openedVpm = 'openedVpm';

  /// 模块页 host.play 请求（原生→Dart）：
  /// payload {moduleId, instanceId, url, title}，url 可为 dlv:// 集串
  /// （站源 Spider playerContent 解析）或 http 直链。
  static const String playRequest = 'playRequest';

  /// 模块页 host.openDetail 请求（原生→Dart）：
  /// payload {moduleId, instanceId, sourceKey, mediaId, title, poster}。
  static const String openDetailRequest = 'openDetailRequest';

  static const List<String> methods = [
    listModules,
    inspectPackage,
    install,
    setEnabled,
    uninstall,
    openPage,
    moduleLogs,
    setPinned,
    clearData,
    importConfig,
    assignConfig,
    getConfig,
    setSensitiveGrant,
    createShortcut,
    openSource,
    spiderCall,
    playbackReport,
  ];
}

/// 桥错误分类（errorKind 词表）：原生侧失败时回填，Dart 侧本地失败
/// （非 Android 平台 / 通道不可用）也用同一词表，UI 按分类给明确文案，
/// 不把英文异常原文直接甩给用户。
abstract final class VpmErrorKind {
  /// 非 Android 平台（桌面诚实不支持，不近似）
  static const String unsupportedPlatform = 'unsupportedPlatform';

  /// 通道未注册 / 原生侧无响应 / 返回形态异常
  static const String channelUnavailable = 'channelUnavailable';

  /// 包结构非法（缺三件套 / manifest 解析失败等）
  static const String invalidPackage = 'invalidPackage';

  /// 签名校验失败（包被篡改或签名损坏）
  static const String signatureInvalid = 'signatureInvalid';

  /// 换钥：同 id 已装模块的签名者与新包不一致
  static const String signerMismatch = 'signerMismatch';

  /// 降级：新包 versionCode 低于已装版本
  static const String downgrade = 'downgrade';

  /// 首装未信任：需用户确认信任后以 trusted=true 重装
  static const String untrusted = 'untrusted';

  /// 模块声明的 SDK 与宿主不兼容
  static const String sdkIncompatible = 'sdkIncompatible';

  /// 模块 ABI 与设备不兼容
  static const String abiIncompatible = 'abiIncompatible';

  /// 模块不存在（id 未安装）
  static const String notFound = 'notFound';

  /// 模块已停用（停用状态下打开页面等）
  static const String disabled = 'disabled';

  /// 模块未声明可打开页面
  static const String noPage = 'noPage';

  /// 模块尚未注册站源
  static const String noSource = 'noSource';

  /// 未分类失败
  static const String unknown = 'unknown';

  /// errorKind → 中文说明（UI 提示主句；原生 error 细节附在其后）
  static String describe(String? kind) => switch (kind) {
        VpmErrorKind.unsupportedPlatform => 'VPM 模块仅 Android 支持',
        VpmErrorKind.channelUnavailable => '模块宿主未就绪（原生通道无响应）',
        VpmErrorKind.invalidPackage => '不是有效的 VPM 模块包',
        VpmErrorKind.signatureInvalid => '模块包签名校验失败，包可能已被篡改',
        VpmErrorKind.signerMismatch => '模块签名者已变更（换钥），已拒绝安装；'
            '如确需更换，请先卸载已装的同名模块再导入',
        VpmErrorKind.downgrade => '模块版本低于已装版本（降级），已拒绝安装',
        VpmErrorKind.untrusted => '该模块尚未被信任，请确认签名指纹后再安装',
        VpmErrorKind.sdkIncompatible => '模块声明的 SDK 与当前宿主不兼容',
        VpmErrorKind.abiIncompatible => '模块架构与当前设备不兼容',
        VpmErrorKind.notFound => '模块不存在（可能已被卸载）',
        VpmErrorKind.disabled => '模块已停用，请先启用',
        VpmErrorKind.noPage => '该模块未提供可打开的页面',
        VpmErrorKind.noSource => '该模块尚未注册站源',
        _ => '模块操作失败',
      };
}

/// 桥调用统一结果：成功带 [value]，失败带 [errorKind]/[error]。
/// UI 只消费本对象，不 catch 通道异常。
class VpmResult<T> {
  final bool ok;
  final String? errorKind;
  final String? error;
  final T? value;

  const VpmResult.success(this.value)
      : ok = true,
        errorKind = null,
        error = null;

  const VpmResult.failure({this.errorKind, this.error})
      : ok = false,
        value = null;

  /// 给用户看的完整提示：分类中文主句 + 原生细节（细节与主句不同才附）
  String get displayError {
    final head = VpmErrorKind.describe(errorKind);
    final detail = (error ?? '').trim();
    if (detail.isEmpty || detail == head) return head;
    return '$head：$detail';
  }
}

/// 模块注册的站源（ModuleSource 的 Dart 镜像，listModules/openSource
/// 的 sources 数组元素）。key 为站源稳定键 `module:<moduleId>:<instanceId>`，
/// 收藏/历史/搜索勾选均以此为锚，模块更新不换 key（热替换天然成立）。
class VpmSourceInfo {
  final String moduleId;
  final String instanceId;
  final String name;
  final String api;
  final String extension;

  const VpmSourceInfo({
    required this.moduleId,
    required this.instanceId,
    this.name = '',
    this.api = '',
    this.extension = '',
  });

  String get key => 'module:$moduleId:$instanceId';

  static VpmSourceInfo? fromMap(String moduleId, Map<dynamic, dynamic> map) {
    final instanceId = _str(map['instanceId']);
    if (instanceId.isEmpty) return null;
    return VpmSourceInfo(
      moduleId: _str(map['moduleId']).isEmpty ? moduleId : _str(map['moduleId']),
      instanceId: instanceId,
      name: _str(map['name']),
      api: _str(map['api']),
      extension: _str(map['extension']),
    );
  }
}

/// 已安装 VPM 模块信息（listModules / install / setEnabled 返回）
class VpmModuleInfo {
  final String id;
  final String name;
  final String version;
  final int versionCode;
  final String developer;
  final String description;

  /// 签名者公钥指纹（首装信任确认展示与换钥判定依据）
  final String fingerprint;
  final bool enabled;

  /// 是否声明可打开的模块页面（openPage 可用性）
  final bool hasPage;

  /// 模块声明的宿主 SDK 版本（0 = 未声明）
  final int sdk;

  /// 模块 ABI 声明（如 arm64-v8a；空 = 未声明/不限）
  final String abi;

  /// 模块类型声明（空 = 未声明）
  final String kind;

  /// 能力声明清单（如 page / content / proxy）
  final List<String> capabilities;

  /// 卡片置顶（原生持久化，置顶排前）
  final bool pinned;

  /// 敏感能力授权：配置接管（默认关，安装不等于授权）
  final bool configTakeover;

  /// 是否已分配配置
  final bool hasAssignedConfig;
  final int configUpdatedAt;

  /// 已注册站源名（registerSource 落注册表；业务映射第二期）
  final List<String> sourceNames;

  /// 已注册站源全字段（站源业务映射数据源，SiteController 派生用）
  final List<VpmSourceInfo> sources;

  const VpmModuleInfo({
    required this.id,
    this.name = '',
    this.version = '',
    this.versionCode = 0,
    this.developer = '',
    this.description = '',
    this.fingerprint = '',
    this.enabled = true,
    this.hasPage = false,
    this.sdk = 0,
    this.abi = '',
    this.kind = '',
    this.capabilities = const [],
    this.pinned = false,
    this.configTakeover = false,
    this.hasAssignedConfig = false,
    this.configUpdatedAt = 0,
    this.sourceNames = const [],
    this.sources = const [],
  });

  /// 展示名：name 缺省回退 id
  String get displayName => name.isNotEmpty ? name : id;

  /// 版本展示：`1.2.0 (12)`；version 缺省只显 versionCode，反之亦然
  String get versionLabel {
    if (version.isNotEmpty && versionCode > 0) {
      return '$version ($versionCode)';
    }
    if (version.isNotEmpty) return version;
    return versionCode > 0 ? '$versionCode' : '';
  }

  /// UiActions id 后缀：id 只保留 `[A-Za-z0-9_.-]`，其余字符归一为 `_`
  /// （模块 id 多为反域名形态，点号合法保留；空格/斜杠等会破坏 id 语义）
  String get actionSuffix => id.replaceAll(RegExp(r'[^A-Za-z0-9_.\-]'), '_');

  VpmModuleInfo copyWith({bool? enabled, bool? pinned, bool? configTakeover}) =>
      VpmModuleInfo(
        id: id,
        name: name,
        version: version,
        versionCode: versionCode,
        developer: developer,
        description: description,
        fingerprint: fingerprint,
        enabled: enabled ?? this.enabled,
        hasPage: hasPage,
        sdk: sdk,
        abi: abi,
        kind: kind,
        capabilities: capabilities,
        pinned: pinned ?? this.pinned,
        configTakeover: configTakeover ?? this.configTakeover,
        hasAssignedConfig: hasAssignedConfig,
        configUpdatedAt: configUpdatedAt,
        sourceNames: sourceNames,
        sources: sources,
      );

  /// 从桥返回的模块 Map 解析（类型容错：数字/布尔可为字符串形态，
  /// capabilities 可为 List 或逗号分隔字符串）；id 缺失返回 null。
  static VpmModuleInfo? fromMap(Map<dynamic, dynamic>? map) {
    if (map == null) return null;
    final id = _str(map['id']);
    if (id.isEmpty) return null;
    return VpmModuleInfo(
      id: id,
      name: _str(map['name']),
      version: _str(map['version']),
      versionCode: _int(map['versionCode']),
      developer: _str(map['developer']),
      description: _str(map['description']),
      fingerprint: _str(map['fingerprint']),
      enabled: _bool(map['enabled'], fallback: true),
      hasPage: _bool(map['hasPage']),
      sdk: _int(map['sdk']),
      abi: _str(map['abi']),
      kind: _str(map['kind']),
      capabilities: _stringList(map['capabilities']),
      pinned: _bool(map['pinned']),
      configTakeover: _bool(map['configTakeover']),
      hasAssignedConfig: _bool(map['hasAssignedConfig']),
      configUpdatedAt: _int(map['configUpdatedAt']),
      sourceNames: [
        if (map['sources'] is List)
          for (final e in map['sources'] as List)
            if (e is Map &&
                _str(e['instanceId']).isNotEmpty &&
                _str(e['name']).isNotEmpty)
              _str(e['name']),
      ],
      sources: [
        if (map['sources'] is List)
          for (final e in map['sources'] as List)
            if (e is Map && VpmSourceInfo.fromMap(id, e) != null)
              VpmSourceInfo.fromMap(id, e)!,
      ],
    );
  }

  /// 从 JSON 文本解析（统一走 JsonUtils，禁止直连 jsonDecode）
  static VpmModuleInfo? fromJsonString(String raw) =>
      fromMap(JsonUtils.parseMap(raw));

  Map<String, Object?> toMap() => {
        'id': id,
        'name': name,
        'version': version,
        'versionCode': versionCode,
        'developer': developer,
        'description': description,
        'fingerprint': fingerprint,
        'enabled': enabled,
        'hasPage': hasPage,
        'sdk': sdk,
        'abi': abi,
        'kind': kind,
        'capabilities': capabilities,
        'pinned': pinned,
        'configTakeover': configTakeover,
        'hasAssignedConfig': hasAssignedConfig,
        'configUpdatedAt': configUpdatedAt,
      };
}

/// inspectPackage 预检结果：包身份 + 与已装模块的关系判定。
/// UI 据此分流：首装弹信任确认、降级/换钥明确拒绝、升级直接安装。
class VpmInspectResult {
  final VpmModuleInfo module;

  /// 首次安装（同 id 未装）：必须经信任确认弹窗后 trusted=true 安装
  final bool isFirstInstall;

  /// 降级（versionCode 低于已装）：拒绝安装并明确提示
  final bool isDowngrade;

  /// 换钥（同 id 已装但签名者指纹不一致）：拒绝安装并明确提示
  final bool signerChanged;

  /// 已装版本（首装为空）
  final String installedVersion;
  final int installedVersionCode;

  /// 已装模块的签名者指纹（首装为空）
  final String installedFingerprint;

  const VpmInspectResult({
    required this.module,
    this.isFirstInstall = false,
    this.isDowngrade = false,
    this.signerChanged = false,
    this.installedVersion = '',
    this.installedVersionCode = 0,
    this.installedFingerprint = '',
  });

  /// 从桥返回 Map 解析：模块字段可平铺在顶层，也可嵌套在
  /// `module` / `inspect` 子 Map（两种形态都认，防原生侧组装口径漂移）。
  /// 模块 id 缺失返回 null（视为预检失败）。
  static VpmInspectResult? fromMap(Map<dynamic, dynamic>? map) {
    if (map == null) return null;
    final nested = map['module'] ?? map['inspect'];
    final moduleMap = nested is Map ? nested : map;
    final module = VpmModuleInfo.fromMap(moduleMap);
    if (module == null) return null;
    // 关系判定字段以顶层为准，嵌套形态下回退子 Map
    Object? pick(String key) => map[key] ?? moduleMap[key];
    return VpmInspectResult(
      module: module,
      isFirstInstall: _bool(pick('isFirstInstall')),
      isDowngrade: _bool(pick('isDowngrade')),
      signerChanged: _bool(pick('signerChanged')),
      installedVersion: _str(pick('installedVersion')),
      installedVersionCode: _int(pick('installedVersionCode')),
      installedFingerprint: _str(pick('installedFingerprint')),
    );
  }

  /// 从 JSON 文本解析（统一走 JsonUtils）
  static VpmInspectResult? fromJsonString(String raw) =>
      fromMap(JsonUtils.parseMap(raw));
}

String _str(Object? v) => v?.toString().trim() ?? '';

int _int(Object? v) {
  if (v is int) return v;
  if (v is num) return v.toInt();
  return int.tryParse(v?.toString().trim() ?? '') ?? 0;
}

bool _bool(Object? v, {bool fallback = false}) {
  if (v is bool) return v;
  if (v is num) return v != 0;
  final s = v?.toString().trim().toLowerCase();
  if (s == 'true' || s == '1') return true;
  if (s == 'false' || s == '0') return false;
  return fallback;
}

List<String> _stringList(Object? v) {
  if (v is List) {
    return [
      for (final e in v)
        if (e.toString().trim().isNotEmpty) e.toString().trim(),
    ];
  }
  if (v is String && v.trim().isNotEmpty) {
    return [
      for (final e in v.split(','))
        if (e.trim().isNotEmpty) e.trim(),
    ];
  }
  return const [];
}
