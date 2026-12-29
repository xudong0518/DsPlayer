/// 内置网盘服务商登记表（对齐市场 pan-driver 1.0.1 的 17 家驱动）。
///
/// 这里只登记静态元数据：**分享域名匹配**、**登录方式**、**是否支持分享接管**。
/// 真正的登录 / 校验 / 取流全部经 [PanDriverClient] 调用本机 pan-driver 服务，
/// 具体实现在 `pan_driver_adapter.dart`。
library;

/// 登录方式（按 pan-driver 各驱动 `loginModes` 展示）
enum PanLoginKind {
  web('网页登录', '网页'),
  qrcode('扫码登录', '扫码'),
  sms('短信验证码', '短信'),
  cookie('直填 Cookie', 'Cookie'),
  password('账号密码', '密码'),
  token('直填 Token', 'Token');

  const PanLoginKind(this.label, this.shortLabel);

  /// 「选择登录方式」弹窗里的完整方式名（对照图形态，2026-12-25）
  final String label;

  /// 按 pan-driver `loginModes` 的字符串取枚举（未知方式忽略）
  static PanLoginKind? fromMode(String mode) {
    for (final k in PanLoginKind.values) {
      if (k.name == mode) return k;
    }
    return null;
  }

  /// 列表副标题里的短标签（对照图：网页 / 扫码 / 短信 / Cookie）
  final String shortLabel;

  /// pan-driver `login/start` 的 `mode`
  String get mode => name;
}

/// 一家网盘
class PanProvider {
  const PanProvider({
    required this.key,
    required this.name,
    required this.hosts,
    required this.logins,
    this.adapterReady = true,
  });

  /// 稳定标识（与 pan-driver `/pan/share/*` 的 `type` 一致，勿改）
  final String key;

  final String name;

  /// 分享链接域名（后缀匹配，含各家的备用域名）
  final List<String> hosts;

  final List<PanLoginKind> logins;

  /// 取流适配已接入（weiyun / ilanzou 的驱动不支持分享解析 → false）
  final bool adapterReady;
}

/// 17 家内置网盘（顺序 = pan-driver `ORDER`，与对照版页面一致）
const List<PanProvider> panProviders = [
  PanProvider(
    key: 'quark',
    name: '夸克网盘',
    hosts: ['pan.quark.cn', 'drive.quark.cn'],
    logins: [
      PanLoginKind.web,
      PanLoginKind.qrcode,
      PanLoginKind.sms,
      PanLoginKind.cookie,
    ],
  ),
  PanProvider(
    key: 'uc',
    name: 'UC 网盘',
    hosts: ['drive.uc.cn', 'fast.uc.cn'],
    logins: [PanLoginKind.web, PanLoginKind.cookie],
  ),
  PanProvider(
    key: 'xunlei',
    name: '迅雷网盘',
    hosts: ['pan.xunlei.com'],
    logins: [PanLoginKind.web, PanLoginKind.password, PanLoginKind.sms],
  ),
  PanProvider(
    key: 'baidu',
    name: '百度网盘',
    hosts: ['pan.baidu.com', 'yun.baidu.com'],
    logins: [
      PanLoginKind.web,
      PanLoginKind.sms,
      PanLoginKind.qrcode,
      PanLoginKind.cookie,
    ],
  ),
  PanProvider(
    key: '123',
    name: '123网盘',
    hosts: [
      '123pan.com',
      '123684.com',
      '123865.com',
      '123pan.cn',
      '123912.com',
      '123592.com',
    ],
    logins: [PanLoginKind.web, PanLoginKind.password, PanLoginKind.token],
  ),
  PanProvider(
    key: 'c139',
    name: '中国移动云盘',
    hosts: ['yun.139.com', 'caiyun.139.com'],
    logins: [PanLoginKind.web],
  ),
  PanProvider(
    key: 'tianyi',
    name: '天翼云盘',
    hosts: ['cloud.189.cn'],
    logins: [PanLoginKind.web, PanLoginKind.password],
  ),
  PanProvider(
    key: 'guangya',
    name: '光鸭云盘',
    hosts: ['guangyapan.com'],
    logins: [
      PanLoginKind.web,
      PanLoginKind.sms,
      PanLoginKind.password,
      PanLoginKind.token,
    ],
  ),
  PanProvider(
    key: 'aliyun',
    name: '阿里云盘',
    hosts: ['aliyundrive.com', 'alipan.com'],
    logins: [PanLoginKind.web, PanLoginKind.token],
  ),
  PanProvider(
    key: 'lanzou',
    name: '蓝奏云',
    hosts: [
      'lanzou.com',
      'lanzoui.com',
      'lanzoux.com',
      'lanzoub.com',
      'lanzouw.com',
      'lanzoup.com',
      'lanzouj.com',
      'lanzouf.com',
      'lanzoug.com',
      'lanzouh.com',
      'lanzouk.com',
      'lanzoul.com',
      'lanzoum.com',
      'lanzoun.com',
      'lanzouq.com',
      'lanzour.com',
      'lanzous.com',
      'lanzout.com',
      'lanzouu.com',
      'lanzouv.com',
    ],
    logins: [PanLoginKind.web, PanLoginKind.password, PanLoginKind.cookie],
  ),
  PanProvider(
    key: 'wopan',
    name: '中国联通云盘',
    hosts: ['pan.wo.cn', 'yun.wo.cn'],
    logins: [PanLoginKind.web, PanLoginKind.sms, PanLoginKind.token],
  ),
  PanProvider(
    key: '115',
    name: '115 网盘',
    hosts: ['115.com', '115cdn.com', 'anxia.com'],
    logins: [PanLoginKind.web, PanLoginKind.cookie],
  ),
  PanProvider(
    key: 'ctfile',
    name: '城通网盘',
    hosts: ['545c.com', 'ctfile.com'],
    logins: [PanLoginKind.web, PanLoginKind.password, PanLoginKind.token],
  ),
  PanProvider(
    key: 'ilanzou',
    name: '蓝奏云优享版',
    hosts: ['lanzouy.com', 'ilanzou.com'],
    logins: [PanLoginKind.web, PanLoginKind.password, PanLoginKind.token],
    adapterReady: false,
  ),
  PanProvider(
    key: 'weiyun',
    name: '腾讯微云',
    hosts: ['weiyun.com'],
    logins: [PanLoginKind.web, PanLoginKind.cookie],
    adapterReady: false,
  ),
  PanProvider(
    key: 'feijipan',
    name: '小飞机网盘',
    hosts: ['feijipan.com'],
    logins: [PanLoginKind.web, PanLoginKind.password, PanLoginKind.token],
  ),
  PanProvider(
    key: 'pikpak',
    name: 'PikPak网盘',
    hosts: ['mypikpak.com', 'pikpak.com', 'mypikpak.net'],
    logins: [PanLoginKind.web, PanLoginKind.password, PanLoginKind.token],
  ),
];

/// 按稳定标识取网盘
PanProvider? panProviderByKey(String key) {
  for (final p in panProviders) {
    if (p.key == key) return p;
  }
  return null;
}

/// 按 URL 的 host 匹配网盘（后缀匹配；最长域名优先，避免 `pan.baidu.com`
/// 被更短的条目误命中）
PanProvider? panProviderOfUrl(String url) {
  final host = Uri.tryParse(url)?.host.toLowerCase() ?? '';
  if (host.isEmpty) return null;
  PanProvider? hit;
  var hitLen = 0;
  for (final p in panProviders) {
    for (final h in p.hosts) {
      if (host == h || host.endsWith('.$h')) {
        if (h.length > hitLen) {
          hit = p;
          hitLen = h.length;
        }
      }
    }
  }
  return hit;
}
