// 极速播放对齐 1.4.1 契约（2026-12-28）：面板三档（普通/内置/外部Go）
// + 并发/分块就地调整，只对本次播放生效、不改全局 Pref；参数真正下发
// 内置代理分段拉取，外部 Go 只下发 thread、分块明示不支持；目录页
// 一键推送全部视频走预置选集。网盘分享接管沿用 pan_play_first 既有链。
import 'dart:io' show File;

import 'package:ds_player/models/common/fast_play_backend.dart';
import 'package:flutter_test/flutter_test.dart';

String _read(String path) => File(path).readAsStringSync();

void main() {
  test('三档模式与全局推导', () {
    expect(
      FastPlayMode.fromGlobal(
          enabled: false, backend: FastPlayBackend.external),
      FastPlayMode.normal,
    );
    expect(
      FastPlayMode.fromGlobal(enabled: true, backend: FastPlayBackend.builtin),
      FastPlayMode.builtin,
    );
    expect(
      FastPlayMode.fromGlobal(
          enabled: true, backend: FastPlayBackend.external),
      FastPlayMode.external,
    );
    expect(FastPlayMode.normal.enabled, isFalse);
    expect(FastPlayMode.external.backend, FastPlayBackend.external);
  });

  test('面板切换只写会话态，不写全局 Pref', () {
    final ctrl = _read('lib/pages/detail/detail_controller.dart');
    expect(ctrl, contains('fastPlaySessionMode'));
    expect(ctrl, contains('Future<void> setFastPlayMode'));
    expect(ctrl, contains('Future<void> setFastPlayParams'));
    // 会话切换/调参不得写全局开关与后端
    final start = ctrl.indexOf('Future<void> setFastPlayMode');
    final body = ctrl.substring(start);
    expect(body, isNot(contains('SettingBoxKey.fastPlay,')));
    expect(body, isNot(contains('Pref.fastPlay =')));
    expect(body, isNot(contains('Pref.fastPlayBackend =')));
    expect(body, isNot(contains('Pref.fastPlayThread =')));
    expect(body, isNot(contains('Pref.fastPlayChunkMb =')));
    // 起播收口传会话覆盖
    expect(ctrl, contains('enabledOverride: fastPlayMode.enabled'));
    expect(ctrl, contains('threadOverride: fastPlayThread'));
    expect(ctrl, contains('chunkMbOverride: fastPlayChunkMb'));
  });

  test('面板三档 + 并发/分块滑条 + UiActions id', () {
    final sheet = _read('lib/pages/detail/widgets/player_settings_sheet.dart');
    expect(sheet, contains('SegmentedButton<FastPlayMode>'));
    expect(sheet, contains("label: Text('普通')"));
    expect(sheet, contains("label: Text('内置')"));
    expect(sheet, contains("label: Text('外部Go')"));
    expect(sheet, contains("'播放并发'"));
    expect(sheet, contains("'分块大小'"));
    expect(sheet, contains('外部 Go 不支持分块大小调整'));
    for (final id in [
      'sheet.fast_play.normal',
      'sheet.fast_play.builtin',
      'sheet.fast_play.external',
      'sheet.fast_play.thread_up',
      'sheet.fast_play.thread_down',
      'sheet.fast_play.chunk_up',
      'sheet.fast_play.chunk_down',
    ]) {
      expect(sheet, contains(id), reason: id);
    }
    // 面板不再有写全局的开关
    expect(sheet, isNot(contains('setFastPlay(!Pref.fastPlay)')));
  });

  test('参数下发：内置 thread+chunk，外部只 thread', () {
    final svc = _read('lib/services/player/fast_play_service.dart');
    expect(svc, contains('int? threadOverride'));
    expect(svc, contains('int? chunkMbOverride'));
    expect(svc, contains('&thread=\$thread&chunk='));
    // 外部分支不拼 chunk
    final ext = svc.substring(svc.indexOf('外部 Go 协议只认 thread'));
    expect(ext, isNot(contains('&chunk=')));
  });

  test('内置代理按 chunk 切段 + 并发窗口', () {
    final proxy = _read('lib/services/gateway/media_proxy_isolate.dart');
    expect(proxy, contains("int.tryParse(q['chunk'] ?? '')"));
    expect(proxy, contains('chunkBytes > 0 ? chunkBytes'));
    expect(proxy, contains('inflight.length < thread'));
  });

  test('全局默认并发/分块：Pref + 设置页滑条', () {
    final pref = _read('lib/utils/storage_pref.dart');
    expect(pref, contains('static int get fastPlayThread'));
    expect(pref, contains('static int get fastPlayChunkMb'));
    final tab = _read('lib/pages/settings/tabs/player_tab.dart');
    expect(tab, contains("'播放并发'"));
    expect(tab, contains("'极速分块大小'"));
    expect(tab, contains('_intSliderTile'));
  });

  test('目录一键推送全部视频 + 预置选集跳过源 detail', () {
    final folder = _read('lib/pages/folder/folder_page.dart');
    expect(folder, contains('_pushAllVideos'));
    expect(folder, contains('presetEpisodes: true'));
    expect(folder, contains('folder.push_all.d'));
    final ctrl = _read('lib/pages/detail/detail_controller.dart');
    expect(ctrl, contains('_presetEpisodes && entryVod.lines.isNotEmpty'));
  });

  test('网盘分享接管沿用 pan_play_first（不重复造）', () {
    final pan = _read('lib/services/pan/pan_play_first.dart');
    expect(pan, contains('class PanPlayFirst'));
  });
}
