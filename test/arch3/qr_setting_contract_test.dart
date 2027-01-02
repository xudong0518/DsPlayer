import 'dart:io';
import 'dart:math';

import 'package:ds_player/services/gateway/push_inbox.dart'
    show PendingSitePreset;
import 'package:ds_player/services/gateway/qr_setting_session.dart';
import 'package:flutter_test/flutter_test.dart';

/// 扫码添加接口契约：一次性 token 生命周期、二维码直达参数、
/// 网络三态判定、多网卡选址、预填事件驱动、旧推送兼容（源码钉死）。

String _src(String path) => File(path).readAsStringSync();

void main() {
  group('token 生命周期', () {
    test('begin 生成 16 字节 hex，5 分钟有效', () {
      final s = QrSettingSession.instance;
      final t0 = DateTime(2026, 12, 29, 14);
      final tok = s.begin(now: t0, random: Random(42));
      expect(tok, hasLength(32));
      expect(RegExp(r'^[0-9a-f]{32}$').hasMatch(tok), isTrue);
      expect(s.remainingSeconds(t0), 300);
      expect(s.remainingSeconds(t0.add(const Duration(minutes: 4))), 60);
      s.invalidate();
    });

    test('consume 匹配一次成功，重复提交拒绝', () {
      final s = QrSettingSession.instance;
      final tok = s.begin(random: Random(7));
      expect(s.consume('0' * 32), isFalse);
      expect(s.isActive, isTrue, reason: '不匹配不消费现会话');
      expect(s.consume(tok), isTrue);
      expect(s.lastConsumed, isTrue);
      expect(s.consume(tok), isFalse, reason: '一次性，防重复提交');
    });

    test('过期拒绝且清会话；invalidate 离页失效', () {
      final s = QrSettingSession.instance;
      final t0 = DateTime(2026, 12, 29, 14);
      final tok = s.begin(now: t0, random: Random(1));
      expect(
        s.consume(tok, now: t0.add(const Duration(minutes: 5, seconds: 1))),
        isFalse,
      );
      expect(s.token, isNull);
      final tok2 = s.begin(random: Random(2));
      s.invalidate();
      expect(s.consume(tok2), isFalse);
    });

    test('刷新 begin 后旧 token 失效', () {
      final s = QrSettingSession.instance;
      final old = s.begin(random: Random(3));
      final fresh = s.begin(random: Random(4));
      expect(s.consume(old), isFalse);
      expect(s.consume(fresh), isTrue);
    });
  });

  group('直达参数与三态', () {
    test('二维码 URL 直达 tab=2 带 tok', () {
      expect(
        QrSettingSession.qrUrl('192.168.1.8', 9978, 'abc'),
        'http://192.168.1.8:9978/push?tab=2&tok=abc',
      );
    });

    test('网络三态优先级：网关 > WiFi > 局域网 IP', () {
      expect(qrNetStateOf(port: null, onLan: true, ip: '192.168.1.8'),
          QrNetState.gatewayDown);
      expect(qrNetStateOf(port: 9978, onLan: false, ip: null),
          QrNetState.noWifi);
      expect(qrNetStateOf(port: 9978, onLan: true, ip: null),
          QrNetState.noLanIp);
      expect(qrNetStateOf(port: 9978, onLan: true, ip: '192.168.1.8'),
          QrNetState.ready);
    });

    test('多网卡优先 wlan，其次 eth', () {
      expect(
        pickLanAddress([('tun0', '10.0.0.2'), ('wlan0', '192.168.1.8')]),
        '192.168.1.8',
      );
      expect(pickLanAddress([('eth0', '192.168.1.9')]), '192.168.1.9');
      expect(pickLanAddress(const []), isNull);
    });
  });

  group('预填事件驱动', () {
    test('put 递增 revision，consume 一次性', () {
      final before = PendingSitePreset.revision.value;
      PendingSitePreset.put('测试接口', 'https://example.com/config');
      expect(PendingSitePreset.revision.value, before + 1);
      expect(PendingSitePreset.consume(),
          ('测试接口', 'https://example.com/config', ''));
      expect(PendingSitePreset.consume(), isNull);
    });
  });

  group('兼容与接线（源码钉死）', () {
    test('网关仅带 tok 时校验，无 tok 旧行为不变', () {
      final router = _src('lib/services/gateway/push_router.dart');
      expect(router, contains("params.containsKey('tok')"));
      expect(router, contains('QrSettingSession.instance.consume'));
      expect(router, contains('403'));
    });

    test('手机页 tok 透传与过期提示', () {
      final html = _src('assets/web/push/index.html');
      expect(html, contains("qs.get('tok')"));
      expect(html, contains('kv.tok = qrTok'));
      expect(html, contains('二维码已过期'));
    });

    test('设置入口与扫码页首焦关闭', () {
      final tab = _src('lib/pages/settings/tabs/site_manage_tab.dart');
      expect(tab, contains('扫码添加接口'));
      expect(tab, contains('showInterfaceConfigDialog'));
      expect(tab, contains('PendingSitePreset.revision.addListener'));
      final page = _src('lib/pages/push/qr_setting_page.dart');
      expect(page, contains('autofocus: true'));
      expect(page, contains('同一 WiFi'));
    });
  });
}
