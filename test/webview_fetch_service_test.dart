import 'package:ds_player/services/web/webview_fetch_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('isChallengeHtml', () {
    test('CF 挑战页特征命中', () {
      expect(WebviewFetchService.isChallengeHtml(
          '<title>Just a moment...</title>'), isTrue);
      expect(WebviewFetchService.isChallengeHtml(
          '<script src="/cdn-cgi/challenge-platform/x.js">'), isTrue);
    });
    test('正常页面不命中', () {
      expect(WebviewFetchService.isChallengeHtml(
          '<html><title>电影</title><body>列表</body></html>'), isFalse);
    });
  });
  test('结果 JSON 带 cookie/ua 回传字段', () {
    const r = WebviewFetchResult(
        content: '<html/>',
        finalUrl: 'https://a.b/',
        cookie: 'cf_clearance=x',
        userAgent: 'UA');
    final j = r.toJson();
    expect(j['cookie'], 'cf_clearance=x');
    expect((j['headers'] as Map)['user-agent'], 'UA');
  });
}
