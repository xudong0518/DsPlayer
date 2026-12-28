/// HLS（m3u8）清单改写纯逻辑（2026-12-24 内置极速播放代理）：
/// 把清单内的分片 / 子清单 / 密钥 / 初始化段 URI 改写成经本机代理拉取的地址，
/// 从而在「不改变播放器解析基准」的前提下统一附带源站请求头与分段能力。
///
/// 规则：
/// - 相对 URI 以最终清单地址（重定向后）为基准 `Uri.resolve` 成绝对地址；
/// - 非注释行（分片或子清单）：主清单（含 `#EXT-X-STREAM-INF`）内视为子清单
///   （带 `hls=1` 提示），媒体清单内视为媒体分片；
/// - 标签内的 `URI="..."` 属性（EXT-X-KEY / EXT-X-MAP / EXT-X-MEDIA /
///   EXT-X-I-FRAME-STREAM-INF 等）：EXT-X-MEDIA / EXT-X-I-FRAME-STREAM-INF
///   的 URI 是子清单，其余按媒体资源处理；
/// - data:/skd: 等非 http(s) 引用原样保留。
library;

/// 改写清单正文；[proxyUrl] 负责把绝对 http(s) 地址包装成代理地址，
/// 第二个参数 `hls` 表示该引用本身是清单（需再次改写）。
String rewriteHlsManifest(
  String body,
  Uri baseUri,
  String Function(Uri absolute, bool hls) proxyUrl,
) {
  final isMaster = body.contains('#EXT-X-STREAM-INF') ||
      body.contains('#EXT-X-I-FRAME-STREAM-INF');
  String? rewriteRef(String raw, {required bool hls}) {
    final ref = raw.trim();
    if (ref.isEmpty) return null;
    final lower = ref.toLowerCase();
    if (lower.startsWith('data:') ||
        lower.startsWith('skd:') ||
        lower.startsWith('blob:')) {
      return null;
    }
    Uri resolved;
    try {
      resolved = baseUri.resolve(ref);
    } catch (_) {
      return null;
    }
    final scheme = resolved.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') return null;
    return proxyUrl(resolved, hls);
  }

  final uriAttr = RegExp(r'URI="([^"]+)"');
  final out = StringBuffer();
  final lines = body.split('\n');
  for (var i = 0; i < lines.length; i++) {
    var line = lines[i];
    final cr = line.endsWith('\r');
    if (cr) line = line.substring(0, line.length - 1);
    String? next;
    if (line.startsWith('#')) {
      if (line.contains('URI="')) {
        final tag = line.trimLeft();
        // EXT-X-MEDIA / EXT-X-I-FRAME-STREAM-INF 的 URI 指向子清单；
        // EXT-X-KEY / EXT-X-MAP 等指向媒体密钥/初始化段
        final isPlaylistTag = tag.startsWith('#EXT-X-MEDIA:') ||
            tag.startsWith('#EXT-X-I-FRAME-STREAM-INF:') ||
            tag.startsWith('#EXT-X-RENDITION-REPORT:');
        next = line.replaceAllMapped(uriAttr, (m) {
          final raw = m.group(1)!;
          final wrapped = rewriteRef(raw, hls: isPlaylistTag);
          return wrapped == null ? m.group(0)! : 'URI="$wrapped"';
        });
      }
    } else {
      final wrapped = rewriteRef(line, hls: isMaster);
      if (wrapped != null) next = wrapped;
    }
    out.write(next ?? line);
    if (cr) out.write('\r');
    if (i != lines.length - 1) out.write('\n');
  }
  return out.toString();
}

/// 响应是否应按 HLS 清单处理：Content-Type 含 mpegurl / 网址含 m3u8 /
/// 显式 `hls=1` 提示三者任一。
bool looksLikeHls({
  required String url,
  String? contentType,
  bool hinted = false,
}) {
  if (hinted) return true;
  final ct = (contentType ?? '').toLowerCase();
  if (ct.contains('mpegurl') || ct.contains('m3u')) return true;
  return url.toLowerCase().contains('.m3u8');
}
