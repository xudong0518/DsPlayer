import 'package:ds_player/services/site/deep_link_router.dart';
import 'package:flutter_test/flutter_test.dart';

/// dsplayer:// 全量深链纯解析单测（确认/落地走真机验收，不在此覆盖）。
void main() {
  group('DeepLinkRouter.parse', () {
    test('plugin/market 带与不带 id 均可解析', () {
      expect(DeepLinkRouter.parse('plugin', {'id': 'mpv'}).$1?.kind,
          DeepLinkKind.plugin);
      expect(DeepLinkRouter.parse('market', {}).$1?.kind,
          DeepLinkKind.market);
    });
    test('vpm 缺 id 拒绝，带 route 保留', () {
      expect(DeepLinkRouter.parse('vpm', {}).$1, isNull);
      final t = DeepLinkRouter.parse('vpm', {'id': 'm1', 'route': '/x'}).$1;
      expect(t?.route, '/x');
    });
    test('browser 只放行 http(s)', () {
      expect(DeepLinkRouter.parse('browser', {'url': 'file:///etc'}).$1,
          isNull);
      expect(
          DeepLinkRouter.parse('browser', {'url': 'https://a.b/c'}).$1?.url,
          'https://a.b/c');
    });
    test('install 只放行 https，不放明文', () {
      expect(DeepLinkRouter.parse('install', {'url': 'http://a.b/x.zip'}).$1,
          isNull);
      expect(
          DeepLinkRouter.parse('install', {'url': 'https://a.b/x.zip'}).$1,
          isNotNull);
    });
    test('未知 host 拒绝并给原因', () {
      final (t, reason) = DeepLinkRouter.parse('nope', {});
      expect(t, isNull);
      expect(reason, contains('不支持'));
    });
  });
}
