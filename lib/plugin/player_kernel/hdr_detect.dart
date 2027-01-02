/// HDR/杜比视界探测（1.4.5 对齐项 5，只检测+提示，不重做渲染接线）。
///
/// 三路信号，置信度递减：
/// 1. m3u8 master playlist CODECS / VIDEO-RANGE（确证）
/// 2. MPV video-params（gamma=pq/hlg、primaries=bt.2020+sig-peak>1）（确证）
/// 3. 文件名/URL 标记 HDR10/HLG/Dolby Vision（弱提示，仅提示不自动切）
enum HdrKind {
  none('SDR'),
  hdr10('HDR10'),
  hdr10Plus('HDR10+'),
  hlg('HLG'),
  dolbyVision('杜比视界');

  const HdrKind(this.label);
  final String label;
  bool get isHdr => this != HdrKind.none;
}

abstract final class HdrDetect {
  /// m3u8 文本 → HDR 类型。CODECS 首段 dvh1/dvh0/dva1/dva2/dvhe = DV；
  /// VIDEO-RANGE=PQ 且 hvc1/hev1 = HDR10；VIDEO-RANGE=HLG = HLG。
  static HdrKind fromM3u8(String text) {
    final t = text.toLowerCase();
    if (RegExp(r'codecs="[^"]*\b(dvh1|dvh0|dva1|dva2|dvhe)\.').hasMatch(t)) {
      return HdrKind.dolbyVision;
    }
    if (t.contains('video-range=hlg')) return HdrKind.hlg;
    if (t.contains('video-range=pq')) {
      return t.contains('hdr10+') ? HdrKind.hdr10Plus : HdrKind.hdr10;
    }
    return HdrKind.none;
  }

  /// MPV 属性 → HDR 类型。gamma: pq/hlg；sig-peak>1 佐证 PQ。
  static HdrKind fromMpvProps(Map<String, String?> p) {
    final gamma = (p['gamma'] ?? '').toLowerCase();
    if (gamma == 'hlg' || gamma.contains('arib-std-b67')) return HdrKind.hlg;
    if (gamma == 'pq' || gamma.contains('smpte2084')) return HdrKind.hdr10;
    final peak = double.tryParse(p['sig-peak'] ?? '');
    final prim = (p['primaries'] ?? '').toLowerCase();
    if (peak != null && peak > 1 && prim.contains('2020')) {
      return HdrKind.hdr10;
    }
    return HdrKind.none;
  }

  /// 文件名/URL 弱标记（弱提示：只提示，不触发自动直绘）。
  static HdrKind fromName(String name) {
    final n = name.toLowerCase();
    if (n.contains('dolby vision') ||
        n.contains('dolby.vision') ||
        n.contains('dolby_vision') ||
        n.contains('dolbyvision') ||
        RegExp(r'\bdv\b').hasMatch(n) ||
        n.contains('dovi')) {
      return HdrKind.dolbyVision;
    }
    if (n.contains('hdr10+') || n.contains('hdr10plus')) {
      return HdrKind.hdr10Plus;
    }
    if (n.contains('hdr10') || n.contains('.hdr.') || n.contains(' hdr ')) {
      return HdrKind.hdr10;
    }
    if (n.contains('hlg')) return HdrKind.hlg;
    return HdrKind.none;
  }
}
