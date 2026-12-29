/// VPM 模块导入的纯逻辑校验（无平台依赖，可单测）。
///
/// 背景：file_picker 在 Android 上把 allowedExtensions 换算成 MIME 类型
/// 喂系统选择器（SAF），`.vpm` 没有注册 MIME，换算不出有效类型，
/// 文件在选择器里被置灰/过滤（真机实证）。故选择器改 FileType.any，
/// 选后在本文件做扩展名校验，不对给明确提示。

/// 允许导入的扩展名（.vpm 为主，兼容改名 .zip）
const Set<String> vpmImportExtensions = {'vpm', 'zip'};

/// 取路径扩展名（小写，不含点）；无扩展名返回空串。
String importExtensionOf(String path) {
  final name = path.split(RegExp(r'[/\\]')).last;
  final dot = name.lastIndexOf('.');
  if (dot <= 0 || dot == name.length - 1) return '';
  return name.substring(dot + 1).toLowerCase();
}

/// 该路径是否为可导入的 VPM 包（扩展名判定）。
bool isVpmImportablePath(String path) =>
    vpmImportExtensions.contains(importExtensionOf(path));

/// 模块声明的 abi 是否覆盖当前进程 abi。
/// [moduleAbi] 为 manifest abi 原文（单值或逗号/空格分隔多值，
/// 'any'/'all' 表示不限）；空串视为未声明（纯 dex 包），放行。
/// [processAbi] 未知（null）时放行，交原生侧 abiIncompatible 兜底。
bool vpmAbiMatches(String moduleAbi, String? processAbi) {
  final declared = moduleAbi
      .split(RegExp(r'[,\s]+'))
      .map((s) => s.trim().toLowerCase())
      .where((s) => s.isNotEmpty)
      .toSet();
  if (declared.isEmpty) return true;
  if (declared.contains('any') || declared.contains('all')) return true;
  if (processAbi == null) return true;
  return declared.contains(processAbi.toLowerCase());
}
