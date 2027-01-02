import 'package:ds_player/plugin/player_kernel/play_stats.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('PlayStatsMode', () {
    test('两档循环，旧详细版存量值回落简版', () {
      expect(PlayStatsMode.off.next, PlayStatsMode.simple);
      expect(PlayStatsMode.simple.next, PlayStatsMode.off);
      expect(PlayStatsMode.fromIndex(null), PlayStatsMode.simple);
      expect(PlayStatsMode.fromIndex(2), PlayStatsMode.simple);
      expect(PlayStatsMode.fromIndex(99), PlayStatsMode.simple);
    });
  });
}
