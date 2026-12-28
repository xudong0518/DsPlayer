import 'package:ds_player/models/common/fast_play_backend.dart';
import 'package:ds_player/services/player/fast_play_service.dart';
import 'package:flutter_test/flutter_test.dart';

/// 极速播放（2026-12-24 内置代理重构）：
/// - 内置后端（默认）仅豁免本地文件/回环，HLS 点播由内置代理改写清单加速；
/// - 外部 Go 后端额外豁免 m3u8/HLS（Go 代理不改写清单）；
/// - 本地文件（file:// / 裸绝对路径）两后端一律豁免。
void main() {
  group('本地文件豁免（file:// / 裸绝对路径）', () {
    test('file:// 一律豁免（两后端同口径）', () {
      for (final b in FastPlayBackend.values) {
        for (final u in [
          'file:///storage/emulated/0/Movies/a.mp4',
          'file:///storage/emulated/0/a.m3u8',
          'file:///storage/emulated/0/Music/b.flac',
          'file:///storage/emulated/0/no_ext_file',
        ]) {
          expect(FastPlayService.skipReason(u, backend: b),
              FastPlaySkip.localFile,
              reason: '$b $u');
          expect(FastPlayService.exempt(u, backend: b), isTrue,
              reason: '$b $u');
        }
      }
    });

    test('裸绝对路径同样豁免（非标准源不给 file:// 头）', () {
      expect(
        FastPlayService.skipReason('/storage/emulated/0/Movies/a.mp4'),
        FastPlaySkip.localFile,
      );
    });

    test('网关 /file 转出的本机 http 地址按回环豁免（不是 http 就照常包）', () {
      const viaGateway =
          'http://127.0.0.1:9978/file/storage/emulated/0/Movies/a.mp4';
      expect(FastPlayService.skipReason(viaGateway), FastPlaySkip.loopback);
    });

    test('本地 m3u8 优先报 localFile（文案更贴近原因）', () {
      expect(
        FastPlayService.skipReason('file:///sdcard/a.m3u8'),
        FastPlaySkip.localFile,
      );
    });
  });

  group('m3u8 / HLS 豁免仅外部 Go 后端', () {
    test('内置后端（默认）：HLS 不豁免（代理支持清单改写）', () {
      for (final u in [
        'https://cdn.x/a/index.m3u8',
        'https://cdn.x/a/index.m3u8?token=abc',
        'https://cdn.x/a/hls.m3u8/path/seg',
        'https://cdn.x/A/INDEX.M3U8',
        'https://upstream.example/proxy?url=aHR0cHM6Ly9jZG4ueC9h&type=m3u8',
      ]) {
        expect(FastPlayService.skipReason(u), isNull, reason: u);
        expect(FastPlayService.exempt(u), isFalse, reason: u);
        expect(
          FastPlayService.skipReason(u, backend: FastPlayBackend.builtin),
          isNull,
          reason: u,
        );
      }
      // 回环地址即便带 m3u8 也按回环豁免（不再经本机代理）
      const loopback =
          'http://127.0.0.1:9978/fixad?url=https%3A%2F%2Fcdn.x%2Fa.m3u8';
      expect(
        FastPlayService.skipReason(loopback),
        FastPlaySkip.loopback,
      );
      expect(FastPlayService.exempt(loopback), isTrue);
    });

    test('外部 Go 后端：.m3u8 任意位置/编码/fixad/type=m3u8 均豁免', () {
      for (final u in [
        'https://cdn.x/a/index.m3u8',
        'https://cdn.x/a/index.m3u8?token=abc',
        'https://cdn.x/a/hls.m3u8/path/seg',
        'https://cdn.x/A/INDEX.M3U8',
        'https://upstream.example/proxy?url=aHR0cHM6Ly9jZG4ueC9h&type=m3u8',
        'http://127.0.0.1:9978/fixad'
            '?url=https%3A%2F%2Fcdn.x%2Fa.m3u8&headers=%7B%7D',
      ]) {
        expect(
          FastPlayService.skipReason(u, backend: FastPlayBackend.external),
          FastPlaySkip.hls,
          reason: u,
        );
        expect(FastPlayService.exempt(u, backend: FastPlayBackend.external),
            isTrue,
            reason: u);
      }
    });

    test('本地回环地址一律豁免（本机端点再经本机代理零收益）', () {
      for (final b in FastPlayBackend.values) {
        for (final u in [
          'http://127.0.0.1:9978/file?p=x.mp4',
          'http://localhost:8080/video.mp4',
          'http://[::1]:9978/x.mp4',
        ]) {
          expect(FastPlayService.exempt(u, backend: b), isTrue,
              reason: '$b $u');
        }
      }
    });
  });

  group('不该豁免的（普通直链仍走极速播放）', () {
    test('mp4 / flv / ts / 无后缀（非 m3u 关键字）', () {
      for (final b in FastPlayBackend.values) {
        for (final u in [
          'https://cdn.x/movie.mp4',
          'https://cdn.x/live.flv?sign=1',
          'https://cdn.x/seg.ts',
          'https://cdn.x/api/play?id=42',
        ]) {
          expect(FastPlayService.exempt(u, backend: b), isFalse,
              reason: '$b $u');
        }
      }
    });

    test('畸形 URL 不抛：按不豁免处理（照常走代理判定）', () {
      expect(FastPlayService.exempt(''), isFalse);
      expect(FastPlayService.exempt('not a url'), isFalse);
      expect(FastPlayService.exempt('http://'), isFalse);
    });
  });

  group('upstream 补判（自定义代理模板未带 {type}）', () {
    test('外部后端：改写后的地址判不出时靠 upstream 豁免', () {
      const rewritten =
          'https://upstream.example/p?u=aHR0cHM6Ly9jZG4ueC9hLm0zdTg';
      const upstream = 'https://cdn.x/a.m3u8';
      expect(
        FastPlayService.exempt(rewritten,
            backend: FastPlayBackend.external),
        isFalse,
        reason: '本身判不出（base64 里才是清单地址）',
      );
      expect(
        FastPlayService.exempt(upstream, backend: FastPlayBackend.external),
        isTrue,
      );
    });
  });

  group('resolveForPlay 直连兜底', () {
    test('开关关闭返回直连，不触发代理', () async {
      final r = await FastPlayService.resolveForPlay(
        'https://cdn.x/movie.mp4',
        const {'Referer': 'https://site.x'},
        enabledOverride: false,
        backendOverride: FastPlayBackend.builtin,
      );
      expect(r.playUrl, 'https://cdn.x/movie.mp4');
      expect(r.proxied, isFalse);
      expect(r.backend, FastPlayBackend.builtin);
      expect(r.hls, isFalse);
    });

    test('外部后端 HLS 豁免直连且标记 hls', () async {
      final r = await FastPlayService.resolveForPlay(
        'https://cdn.x/a/index.m3u8?token=1',
        const {},
        enabledOverride: true,
        backendOverride: FastPlayBackend.external,
      );
      expect(r.playUrl, 'https://cdn.x/a/index.m3u8?token=1');
      expect(r.directUrl, r.playUrl);
      expect(r.proxied, isFalse);
      expect(r.backend, FastPlayBackend.external);
      expect(r.hls, isTrue);
    });

    test('本地文件始终直连', () async {
      final r = await FastPlayService.resolveForPlay(
        'file:///sdcard/a.mp4',
        const {},
        enabledOverride: true,
        backendOverride: FastPlayBackend.builtin,
      );
      expect(r.proxied, isFalse);
      expect(r.playUrl, 'file:///sdcard/a.mp4');
    });
  });
}
