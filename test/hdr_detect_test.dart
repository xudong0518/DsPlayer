import 'package:ds_player/plugin/player_kernel/hdr_detect.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('fromM3u8', () {
    test('DV CODECS 命中杜比视界', () {
      expect(
          HdrDetect.fromM3u8(
              '#EXT-X-STREAM-INF:BANDWIDTH=1,CODECS="dvh1.05.06,mp4a.40.2"'),
          HdrKind.dolbyVision);
      expect(HdrDetect.fromM3u8('CODECS="dva1.10.09"'),
          HdrKind.dolbyVision);
    });
    test('VIDEO-RANGE PQ/HLG', () {
      expect(
          HdrDetect.fromM3u8(
              '#EXT-X-STREAM-INF:CODECS="hvc1.2.4",VIDEO-RANGE=PQ'),
          HdrKind.hdr10);
      expect(HdrDetect.fromM3u8('VIDEO-RANGE=HLG'), HdrKind.hlg);
    });
    test('SDR 不误报', () {
      expect(HdrDetect.fromM3u8('CODECS="avc1.640028,mp4a.40.2"'),
          HdrKind.none);
    });
  });
  group('fromMpvProps', () {
    test('gamma pq/hlg 与 sig-peak 佐证', () {
      expect(HdrDetect.fromMpvProps({'gamma': 'pq'}), HdrKind.hdr10);
      expect(HdrDetect.fromMpvProps({'gamma': 'hlg'}), HdrKind.hlg);
      expect(
          HdrDetect.fromMpvProps(
              {'primaries': 'bt.2020', 'sig-peak': '4.0'}),
          HdrKind.hdr10);
      expect(HdrDetect.fromMpvProps({'gamma': 'bt.1886'}), HdrKind.none);
    });
  });
  group('fromName', () {
    test('弱标记', () {
      expect(HdrDetect.fromName('Movie.2024.HDR10.mkv'), HdrKind.hdr10);
      expect(HdrDetect.fromName('Movie.Dolby.Vision.mkv'),
          HdrKind.dolbyVision);
      expect(HdrDetect.fromName('Movie.1080p.mkv'), HdrKind.none);
    });
  });
}
