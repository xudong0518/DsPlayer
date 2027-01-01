import 'dart:async';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_inappwebview/flutter_inappwebview.dart' as iaw;

/// WebView 过盾取页（1.4.5 对齐项 3）。
///
/// 给 py 源 `self.webview_fetch()` / dr3 源 `request({webview:true})` 提供
/// 真 WebView 通道：无头 WebView 打开目标页，JS 挑战（Cloudflare 等）由
/// 页面自身在真浏览器环境里完成，本服务只等待挑战结束并回传 HTML +
/// Cookie + UA 供源复用。不绕验证码本身：挑战超时未过明确报错，提示
/// 用户在内置浏览器手动打开一次（手动过盾后 Cookie 同域复用）。
///
/// 串行执行（单飞队列）：多源并发过盾排队，避免多 WebView 抢资源。
class WebviewFetchException implements Exception {
  WebviewFetchException(this.message);
  final String message;
  @override
  String toString() => message;
}

class WebviewFetchResult {
  const WebviewFetchResult({
    required this.content,
    required this.finalUrl,
    required this.cookie,
    required this.userAgent,
  });
  final String content;
  final String finalUrl;
  final String cookie;
  final String userAgent;

  Map<String, dynamic> toJson() => {
        'content': content,
        'final_url': finalUrl,
        'cookie': cookie,
        'user_agent': userAgent,
        'headers': {
          'cookie': cookie,
          'user-agent': userAgent,
          'x-final-url': finalUrl,
        },
      };
}

abstract final class WebviewFetchService {
  static Future<void> _queue = Future.value();

  /// 挑战页特征（纯函数，单测覆盖）：命中任一即仍在过盾中。
  static bool isChallengeHtml(String html) {
    final h = html.toLowerCase();
    return h.contains('cf-challenge') ||
        h.contains('challenge-platform') ||
        h.contains('just a moment') ||
        h.contains('checking your browser') ||
        h.contains('attention required') && h.contains('cloudflare');
  }

  static Future<WebviewFetchResult> fetch(
    String url, {
    Map<String, String> headers = const {},
    Duration timeout = const Duration(seconds: 45),
  }) {
    final run = _queue.then((_) => _fetch(url, headers, timeout));
    // 队列尾吞错保链，调用方仍拿到原始结果/异常
    _queue = run.then((_) {}, onError: (_) {});
    return run;
  }

  static Future<WebviewFetchResult> _fetch(
    String url,
    Map<String, String> headers,
    Duration timeout,
  ) async {
    final uri = Uri.tryParse(url);
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      throw WebviewFetchException('webview_fetch 仅支持 http(s) 地址：$url');
    }
    final ua = headers.entries
        .where((e) => e.key.toLowerCase() == 'user-agent')
        .map((e) => e.value)
        .firstOrNull;
    final done = Completer<WebviewFetchResult>();
    iaw.HeadlessInAppWebView? headless;
    Timer? deadline;
    var settled = false;

    Future<void> finish(WebviewFetchResult? r, Object? err) async {
      if (settled) return;
      settled = true;
      deadline?.cancel();
      try {
        await headless?.dispose();
      } catch (_) {}
      if (err != null) {
        done.completeError(err);
      } else {
        done.complete(r);
      }
    }

    Future<void> poll(iaw.InAppWebViewController c) async {
      // 挑战页会自行跳转/刷新：轮询 HTML 直到挑战特征消失或超时
      final end = DateTime.now().add(timeout);
      while (!settled && DateTime.now().isBefore(end)) {
        try {
          final html = await c.evaluateJavascript(
              source: 'document.documentElement.outerHTML');
          final text = html?.toString() ?? '';
          if (text.isNotEmpty && !isChallengeHtml(text)) {
            final finalUrl = (await c.getUrl())?.toString() ?? url;
            var cookie = '';
            try {
              final list = await iaw.CookieManager.instance()
                  .getCookies(url: iaw.WebUri(finalUrl));
              cookie = list
                  .where((e) => e.name.isNotEmpty)
                  .map((e) => '${e.name}=${e.value}')
                  .join('; ');
            } catch (e) {
              debugPrint('[webview_fetch] cookie read failed: $e');
            }
            final agent = await c.evaluateJavascript(
                source: 'navigator.userAgent');
            await finish(
              WebviewFetchResult(
                content: text,
                finalUrl: finalUrl,
                cookie: cookie,
                userAgent: agent?.toString() ?? ua ?? '',
              ),
              null,
            );
            return;
          }
        } catch (e) {
          debugPrint('[webview_fetch] poll failed: $e');
        }
        await Future<void>.delayed(const Duration(seconds: 1));
      }
      if (!settled) {
        await finish(
          null,
          WebviewFetchException(
              '过盾未完成（${timeout.inSeconds}s 内仍在挑战页）：$url，'
              '请先在内置浏览器手动打开一次该站后重试'),
        );
      }
    }

    headless = iaw.HeadlessInAppWebView(
      initialUrlRequest: iaw.URLRequest(
        url: iaw.WebUri(url),
        headers: headers.isEmpty ? null : headers,
      ),
      initialSettings: iaw.InAppWebViewSettings(
        javaScriptEnabled: true,
        userAgent: ua,
      ),
      onLoadStop: (c, _) => unawaited(poll(c)),
      onReceivedError: (c, req, err) {
        if (req.isForMainFrame == true) {
          unawaited(finish(
            null,
            WebviewFetchException('WebView 加载失败：${err.description}（$url）'),
          ));
        }
      },
    );
    deadline = Timer(timeout + const Duration(seconds: 5), () {
      unawaited(finish(
        null,
        WebviewFetchException('webview_fetch 超时（${timeout.inSeconds}s）：$url'),
      ));
    });
    try {
      await headless.run();
    } catch (e) {
      await finish(null, WebviewFetchException('WebView 启动失败：$e'));
    }
    return done.future;
  }
}
