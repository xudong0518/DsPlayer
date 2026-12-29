import 'dart:io' show Platform;

import 'package:collection/collection.dart' show IterableExtension;
import 'package:ds_player/common/widgets/dialog_actions.dart';
import 'package:ds_player/services/automation/ui_actions.dart';
import 'package:ds_player/services/plugin_center/plugin_descriptor.dart'
    show DeviceAbis;
import 'package:ds_player/services/vpm_plugin/vpm_import_check.dart';
import 'package:ds_player/services/vpm_plugin/vpm_plugin_manager.dart';
import 'package:ds_player/utils/app_colors.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart';
import 'package:material_ui/material_ui.dart';

/// VPM 模块导入 UI 编排（插件中心「模块」tab、插件 tab 统一导入、
/// 「用 DsPlayer 打开」.vpm 三入口共用同一流程，防信任确认口径漂移）：
/// inspectPackage 预检 → 降级/换钥明确拒绝 → 首装信任确认弹窗
/// （名称/版本/开发者/指纹）→ install（首装 trusted=true）。
/// 返回 true = 已安装成功。

/// 选文件并导入（模块 tab 导入按钮 / FAB 用）：.vpm 为主，兼容改名 .zip
Future<bool> pickAndImportVpmPackage(BuildContext context) async {
  if (!Platform.isAndroid) {
    SmartDialog.showToast('VPM 模块仅 Android 支持');
    return false;
  }
  // FileType.any + 选后校验：.vpm 无注册 MIME，custom 扩展名过滤
  // 会让系统选择器把 .vpm 置灰选不了（见 vpm_import_check.dart）。
  final res = await FilePicker.pickFiles(type: FileType.any);
  final path = res.singleOrNull?.path;
  if (path == null) return false; // 用户取消静默
  if (!isVpmImportablePath(path)) {
    SmartDialog.showToast('请选择 .vpm 模块包（兼容改名 .zip）');
    return false;
  }
  if (!context.mounted) return false;
  return importVpmPackage(context, path);
}

/// 导入指定路径的 .vpm 包（预检→信任确认→安装全流程）
Future<bool> importVpmPackage(BuildContext context, String path) async {
  if (!Platform.isAndroid) {
    SmartDialog.showToast('VPM 模块仅 Android 支持');
    return false;
  }
  SmartDialog.showLoading(msg: '正在校验模块包…');
  final inspectResult = await VpmPluginManager.inspectPackage(path);
  SmartDialog.dismiss(status: SmartStatus.loading);
  if (!inspectResult.ok) {
    // 降级/换钥/签名无效等由 errorKind 映射明确中文提示
    SmartDialog.showToast(inspectResult.displayError);
    return false;
  }
  final inspect = inspectResult.value!;
  final module = inspect.module;
  // abi 与设备不匹配明确提示（原生侧 abiIncompatible 兜底，此处
  // 提前拦并报出模块声明架构，免用户装完才发现用不了）
  if (!vpmAbiMatches(module.abi, DeviceAbis.processAbi())) {
    SmartDialog.showToast(
      '模块架构（${module.abi}）与当前设备'
      '（${DeviceAbis.processAbi() ?? '未知架构'}）不兼容，无法安装',
    );
    return false;
  }
  // 预检放行但关系判定为降级/换钥：同样明确拒绝，不进信任弹窗
  // （换钥靠 trusted=true 放行等于绕过签名信任，绝不提供该入口；
  // 降级同理。原生侧若已以 errorKind 拒绝，上面已提示。）
  if (inspect.signerChanged) {
    SmartDialog.showToast(VpmErrorKind.describe(VpmErrorKind.signerMismatch));
    return false;
  }
  if (inspect.isDowngrade) {
    SmartDialog.showToast(
      '${VpmErrorKind.describe(VpmErrorKind.downgrade)}'
      '（已装 ${inspect.installedVersion}，包内 ${module.version}）',
    );
    return false;
  }
  var trusted = false;
  if (inspect.isFirstInstall) {
    if (!context.mounted) return false;
    final ok = await _showVpmTrustDialog(context, inspect);
    if (!ok) return false;
    trusted = true;
  }
  SmartDialog.showLoading(msg: '正在安装模块「${module.displayName}」…');
  final result = await VpmPluginManager.install(path, trusted: trusted);
  SmartDialog.dismiss(status: SmartStatus.loading);
  if (!result.ok) {
    SmartDialog.showToast(result.displayError);
    return false;
  }
  SmartDialog.showToast(
    '模块「${module.displayName}」已安装'
    '${module.versionLabel.isEmpty ? '' : '（版本 ${module.versionLabel}）'}',
  );
  return true;
}

/// 首装信任确认弹窗：展示名称/版本/开发者/指纹，用户确认后才以
/// trusted=true 安装。指纹是后续升级换钥判定的信任锚，必须完整展示。
Future<bool> _showVpmTrustDialog(
  BuildContext context,
  VpmInspectResult inspect,
) async {
  final module = inspect.module;
  // 自动化语义 id（真机确认框无法坐标盲点）：弹窗期间注册、关闭即注销
  UiActions.bindScope('plugins_vpm_trust', {
    'plugins.vpm.trust.confirm': () => Get.back<bool>(result: true),
    'plugins.vpm.trust.cancel': () => Get.back<bool>(result: false),
  });
  try {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('信任此模块？'),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '首次安装「${module.displayName}」。模块代码将在应用内运行，'
                '请确认来源可信；确认后将信任该签名者，后续升级若签名者'
                '变更会被拒绝。',
                style: TextStyle(
                  fontSize: 13,
                  height: 1.5,
                  color: AppColors.text2,
                ),
              ),
              const SizedBox(height: 12),
              _trustRow('名称', module.displayName),
              if (module.versionLabel.isNotEmpty)
                _trustRow('版本', module.versionLabel),
              if (module.developer.isNotEmpty)
                _trustRow('开发者', module.developer),
              if (module.description.isNotEmpty)
                _trustRow('描述', module.description),
              if (module.sdk > 0) _trustRow('SDK', '${module.sdk}'),
              if (module.abi.isNotEmpty) _trustRow('架构', module.abi),
              if (module.capabilities.isNotEmpty)
                _trustRow('能力', module.capabilities.join('、')),
              const SizedBox(height: 8),
              Text(
                '签名指纹',
                style: TextStyle(fontSize: 12, color: AppColors.text3),
              ),
              const SizedBox(height: 2),
              SelectableText(
                module.fingerprint.isEmpty ? '（未提供）' : module.fingerprint,
                style: const TextStyle(fontSize: 11, fontFamily: 'monospace'),
              ),
            ],
          ),
        ),
        actions: [
          dialogActionRow([
            TextButton(
              autofocus: true,
              onPressed: () => Get.back<bool>(result: false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Get.back<bool>(result: true),
              child: const Text('信任并安装'),
            ),
          ]),
        ],
      ),
    );
    return ok == true;
  } finally {
    UiActions.unbindOwner('plugins_vpm_trust');
  }
}

Widget _trustRow(String label, String value) {
  return Padding(
    padding: const EdgeInsets.only(bottom: 4),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 52,
          child: Text(
            label,
            style: TextStyle(fontSize: 12, color: AppColors.text3),
          ),
        ),
        Expanded(
          child: Text(
            value,
            style: TextStyle(fontSize: 13, color: AppColors.text1),
          ),
        ),
      ],
    ),
  );
}
