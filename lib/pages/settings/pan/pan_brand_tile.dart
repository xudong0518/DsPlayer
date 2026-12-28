/// 内置网盘品牌小图（列表行与登录面板共用）：品牌色圆角方块 + 单字徽标。
/// 品牌色是装饰插画色，不承载主题语义；文字/状态仍走 AppColors。
library;

import 'package:material_ui/material_ui.dart';

class PanBrandStyle {
  const PanBrandStyle(this.color, this.glyph);

  final Color color;
  final String glyph;
}

const Map<String, PanBrandStyle> _brandStyles = {
  'quark': PanBrandStyle(Color(0xFF2F7CF6), '夸'),
  'uc': PanBrandStyle(Color(0xFFFF7A1A), 'UC'),
  'xunlei': PanBrandStyle(Color(0xFF2C7CFF), '迅'),
  'baidu': PanBrandStyle(Color(0xFF2B6BF3), '百'),
  '123': PanBrandStyle(Color(0xFF0E6FFF), '123'),
  'c139': PanBrandStyle(Color(0xFF19A15F), '移'),
  'tianyi': PanBrandStyle(Color(0xFF3B7BF5), '天'),
  'guangya': PanBrandStyle(Color(0xFFFF9F1C), '光'),
  'aliyun': PanBrandStyle(Color(0xFFFF6A00), '阿'),
  'lanzou': PanBrandStyle(Color(0xFF3B95EE), '蓝'),
  'wopan': PanBrandStyle(Color(0xFFE5484D), '联'),
  '115': PanBrandStyle(Color(0xFF16A34A), '115'),
  'ctfile': PanBrandStyle(Color(0xFFF59E0B), '城'),
  'ilanzou': PanBrandStyle(Color(0xFF6366F1), '优'),
  'weiyun': PanBrandStyle(Color(0xFF2F7CF6), '微'),
  'feijipan': PanBrandStyle(Color(0xFF0EA5E9), '飞'),
  'pikpak': PanBrandStyle(Color(0xFF111827), 'P'),
};

PanBrandStyle panBrandStyleOf(String providerKey) {
  final hit = _brandStyles[providerKey];
  if (hit != null) return hit;
  final glyph = providerKey.isEmpty
      ? '网'
      : providerKey.substring(0, 1).toUpperCase();
  return PanBrandStyle(const Color(0xFF3B95EE), glyph);
}

class PanBrandTile extends StatelessWidget {
  const PanBrandTile({
    super.key,
    required this.providerKey,
    this.size = 44,
  });

  final String providerKey;
  final double size;

  @override
  Widget build(BuildContext context) {
    final style = panBrandStyleOf(providerKey);
    final glyph = style.glyph;
    final fontSize = glyph.length >= 3
        ? size * 0.25
        : (glyph.length == 2 ? size * 0.33 : size * 0.42);
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: style.color,
        borderRadius: BorderRadius.circular(size * 0.26),
      ),
      child: Text(
        glyph,
        maxLines: 1,
        style: TextStyle(
          fontSize: fontSize,
          fontWeight: FontWeight.w700,
          color: Colors.white,
          height: 1,
        ),
      ),
    );
  }
}
