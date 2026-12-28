/// 内置网盘登录面板通用控件（从 pan_login_sheet 拆出，保持单文件 ≤1200 行）：
/// 提示条、主按钮、输入框、账号信息行、Token 占位符与验证码图片。
library;

import 'dart:convert' show base64Decode;

import 'package:ds_player/common/widgets/clearable_text_field.dart';
import 'package:ds_player/services/pan/pan_driver_client.dart';
import 'package:ds_player/utils/app_colors.dart';
import 'package:material_ui/material_ui.dart';

String panLoginTokenHint(String providerKey) {
  switch (providerKey) {
    case 'aliyun':
      return '粘贴 refresh_token 或 access_token';
    case '123':
      return '粘贴 authorToken';
    case 'wopan':
      return '粘贴 refresh_token 或凭据 JSON';
    case 'guangya':
      return '粘贴光鸭凭据 JSON';
    case 'ctfile':
      return '粘贴城通网盘 Token';
    case 'ilanzou':
      return '粘贴蓝奏云优享版 appToken / uuid 凭据 JSON';
    case 'feijipan':
      return '粘贴小飞机 Token 或凭据 JSON';
    case 'pikpak':
      return '粘贴 PikPak Token 或凭据 JSON';
    default:
      return '粘贴 Token 凭据';
  }
}

TextStyle panLoginHintStyle() => TextStyle(
      fontSize: 12.5,
      height: 1.4,
      color: AppColors.text2,
    );

Widget panLoginBanner(
  BuildContext context,
  IconData icon,
  String text, {
  Color? color,
}) {
  final c = color ?? Theme.of(context).colorScheme.primary;
  return Container(
    width: double.infinity,
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
    decoration: BoxDecoration(
      color: c.withValues(alpha: 0.1),
      borderRadius: BorderRadius.circular(8),
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 1),
          child: Icon(icon, size: 16, color: c),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            text,
            style: TextStyle(
              fontSize: 12,
              height: 1.35,
              color: AppColors.text2,
            ),
          ),
        ),
      ],
    ),
  );
}

Widget panLoginPrimaryButton({
  required String label,
  required IconData icon,
  VoidCallback? onPressed,
}) {
  return SizedBox(
    height: 44,
    child: FilledButton.icon(
      onPressed: onPressed,
      icon: Icon(icon, size: 18),
      label: Text(label),
      style: FilledButton.styleFrom(
        shape: const StadiumBorder(),
        textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
      ),
    ),
  );
}

InputDecoration panLoginInputDeco(
  ColorScheme cs, {
  String? hint,
  Widget? suffixIcon,
}) {
  final radius = BorderRadius.circular(10);
  final border = OutlineInputBorder(
    borderRadius: radius,
    borderSide: BorderSide(color: cs.outline.withValues(alpha: 0.75)),
  );
  return InputDecoration(
    isDense: true,
    hintText: hint,
    hintStyle: TextStyle(fontSize: 13, color: AppColors.text3),
    contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 13),
    border: border,
    enabledBorder: border,
    focusedBorder: OutlineInputBorder(
      borderRadius: radius,
      borderSide: BorderSide(color: cs.primary, width: 1.5),
    ),
    suffixIcon: suffixIcon,
  );
}

Widget panLoginField({
  required BuildContext context,
  required TextEditingController controller,
  required String label,
  String? hint,
  bool obscure = false,
  int maxLines = 1,
  int? minLines,
  TextInputType? keyboardType,
  TextInputAction? textInputAction,
  ValueChanged<String>? onSubmitted,
  Widget? suffixIcon,
}) {
  final cs = Theme.of(context).colorScheme;
  return Padding(
    padding: const EdgeInsets.only(bottom: 14),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w500,
            color: AppColors.text2,
          ),
        ),
        const SizedBox(height: 6),
        ClearableTextField(
          controller: controller,
          obscureText: obscure,
          maxLines: obscure ? 1 : maxLines,
          minLines: obscure ? null : minLines,
          keyboardType: keyboardType,
          textInputAction: textInputAction,
          onSubmitted: onSubmitted,
          clearIconColor: AppColors.danger,
          clearIconSize: 20,
          style: const TextStyle(fontSize: 14),
          decoration:
              panLoginInputDeco(cs, hint: hint, suffixIcon: suffixIcon),
        ),
      ],
    ),
  );
}

Widget panLoginInfoRow(String label, String value) {
  return Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      SizedBox(
        width: 68,
        child: Text(
          label,
          style: TextStyle(fontSize: 12.5, color: AppColors.text3),
        ),
      ),
      Expanded(
        child: Text(
          value,
          style: TextStyle(fontSize: 13, color: AppColors.text1),
        ),
      ),
    ],
  );
}

String panLoginFormatTime(int ms) {
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  String two(int n) => n.toString().padLeft(2, '0');
  return '${d.year}-${two(d.month)}-${two(d.day)} '
      '${two(d.hour)}:${two(d.minute)}';
}

String panLoginMaskMobile(String raw) {
  final s = raw.trim();
  if (s.length >= 8) {
    return '${s.substring(0, 3)}****${s.substring(s.length - 4)}';
  }
  if (s.length >= 3) {
    return '${s.substring(0, 1)}****${s.substring(s.length - 1)}';
  }
  return s;
}

Widget? panLoginCaptchaImage(PanLoginStep step) {
  final src = step.image.trim();
  if (src.isEmpty) return null;
  if (src.startsWith('http://') || src.startsWith('https://')) {
    final headers = <String, String>{};
    final raw = step.raw['imageHeaders'];
    if (raw is Map) {
      raw.forEach((k, v) {
        if (k is String && v != null) headers[k] = '$v';
      });
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: Image.network(
        src,
        headers: headers.isEmpty ? null : headers,
        height: 56,
        fit: BoxFit.contain,
        errorBuilder: (_, _, _) => const Icon(Icons.broken_image_outlined),
      ),
    );
  }
  if (src.startsWith('data:')) {
    final idx = src.indexOf(',');
    if (idx > 0) {
      try {
        final bytes = base64Decode(src.substring(idx + 1));
        return Image.memory(
          bytes,
          height: 56,
          fit: BoxFit.contain,
          errorBuilder: (_, _, _) => const Icon(Icons.broken_image_outlined),
        );
      } catch (_) {}
    }
  }
  return null;
}
