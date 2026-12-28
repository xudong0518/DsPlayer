import 'package:ds_player/services/gateway/hls_manifest_rewriter.dart';
import 'package:flutter_test/flutter_test.dart';

String proxy(Uri abs, bool hls) =>
    'http://127.0.0.1:9999/mediaProxy?url=${Uri.encodeComponent(abs.toString())}'
    '${hls ? '&hls=1' : ''}';

void main() {
  group('rewriteHlsManifest 媒体清单', () {
    test('相对分片/绝对分片/带查询分片均改写到代理，保留标签与 CRLF', () {
      const body = '#EXTM3U\r\n'
          '#EXT-X-VERSION:3\r\n'
          '#EXT-X-TARGETDURATION:6\r\n'
          '#EXTINF:5.0,\r\n'
          'seg1.ts\r\n'
          '#EXTINF:5.0,\r\n'
          'http://cdn.x/path/seg2.ts?token=abc\r\n'
          '#EXT-X-ENDLIST\r\n';
      final out = rewriteHlsManifest(
        body,
        Uri.parse('http://cdn.x/path/index.m3u8?sign=1'),
        proxy,
      );
      expect(out, contains('#EXTINF:5.0,'));
      expect(out, contains(proxy(Uri.parse('http://cdn.x/path/seg1.ts'), false)));
      expect(
        out,
        contains(proxy(
            Uri.parse('http://cdn.x/path/seg2.ts?token=abc'), false)),
      );
      expect(out.endsWith('\r\n'), isTrue, reason: 'CRLF 行尾保留');
    });

    test('EXT-X-KEY / EXT-X-MAP 的 URI 属性改写为非清单资源', () {
      const body = '#EXTM3U\n'
          '#EXT-X-KEY:METHOD=AES-128,URI="keys/k.bin",IV=0x1\n'
          '#EXT-X-MAP:URI="../init.mp4"\n'
          'seg.ts\n';
      final out = rewriteHlsManifest(
        body,
        Uri.parse('https://cdn.x/a/b/index.m3u8'),
        proxy,
      );
      expect(
        out,
        contains('URI="${proxy(Uri.parse('https://cdn.x/a/b/keys/k.bin'), false)}"'),
      );
      expect(
        out,
        contains(
            'URI="${proxy(Uri.parse('https://cdn.x/a/init.mp4'), false)}"'),
      );
      expect(out.contains('&hls=1'), isFalse);
    });

    test('data:/skd: 内联引用原样保留', () {
      const body = '#EXTM3U\n'
          '#EXT-X-KEY:METHOD=AES-128,URI="data:text/plain;base64,AAAA"\n'
          '#EXTINF:1,\n'
          'skd://asset-1\n';
      final out = rewriteHlsManifest(
        body,
        Uri.parse('https://cdn.x/a/index.m3u8'),
        proxy,
      );
      expect(out, contains('URI="data:text/plain;base64,AAAA"'));
      expect(out, contains('skd://asset-1'));
    });
  });

  group('rewriteHlsManifest 主清单', () {
    test('EXT-X-STREAM-INF 下的子清单与 EXT-X-MEDIA URI 带 hls=true', () {
      const body = '#EXTM3U\n'
          '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aud",NAME="zh",URI="audio/index.m3u8"\n'
          '#EXT-X-STREAM-INF:BANDWIDTH=800000\n'
          '720p/index.m3u8\n'
          '#EXT-X-I-FRAME-STREAM-INF:BANDWIDTH=80000,URI="iframe.m3u8"\n';
      final out = rewriteHlsManifest(
        body,
        Uri.parse('https://cdn.x/vod/master.m3u8'),
        proxy,
      );
      expect(
        out,
        contains(
            'URI="${proxy(Uri.parse('https://cdn.x/vod/audio/index.m3u8'), true)}"'),
      );
      expect(
        out,
        contains(proxy(Uri.parse('https://cdn.x/vod/720p/index.m3u8'), true)),
      );
      expect(
        out,
        contains(
            'URI="${proxy(Uri.parse('https://cdn.x/vod/iframe.m3u8'), true)}"'),
      );
    });

    test('非 http 协议引用不改写', () {
      const body = '#EXTM3U\n#EXTINF:1,\nblob:http://x/1\n';
      final out = rewriteHlsManifest(
        body,
        Uri.parse('https://cdn.x/a/index.m3u8'),
        proxy,
      );
      expect(out, contains('blob:http://x/1'));
    });
  });

  group('looksLikeHls', () {
    test('content-type / .m3u8 / 显式提示任一命中', () {
      expect(looksLikeHls(url: 'http://a/stream', contentType: 'application/vnd.apple.mpegurl'), isTrue);
      expect(looksLikeHls(url: 'http://a/stream', contentType: 'application/x-mpegURL'), isTrue);
      expect(looksLikeHls(url: 'http://a/x.M3U8?x=1'), isTrue);
      expect(looksLikeHls(url: 'http://a/x', hinted: true), isTrue);
      expect(looksLikeHls(url: 'http://a/x.mp4', contentType: 'video/mp4'), isFalse);
    });
  });
}
