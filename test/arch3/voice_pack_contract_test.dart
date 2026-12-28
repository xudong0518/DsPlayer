import 'package:ds_player/services/tts/voice_pack.dart';
import 'package:ds_player/utils/json_utils.dart';
import 'package:ds_player/utils/storage.dart';
import 'package:ds_player/utils/storage_key.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/test_env.dart';

void main() {
  setUpAll(initTestEnv);
  setUp(() async {
    await resetAllBoxes();
    VoicePackStore.instance
      ..ensureLoaded()
      ..packs.clear();
  });

  group('内置 Edge 音色', () {
    test('清单非空、短名唯一、字段齐全', () {
      expect(edgeBuiltinVoices.length, greaterThanOrEqualTo(20));
      final seen = <String>{};
      for (final v in edgeBuiltinVoices) {
        expect(v.voice, isNotEmpty);
        expect(v.name, isNotEmpty);
        expect(v.locale, isNotEmpty);
        expect(v.style, isNotEmpty);
        expect(seen.add(v.voice), isTrue, reason: '重复音色：${v.voice}');
      }
      expect(seen.contains('zh-CN-XiaoxiaoNeural'), isTrue);
      expect(seen.contains('en-US-AriaNeural'), isTrue);
      expect(voiceRateMin, 0.5);
      expect(voiceRateMax, 2.0);
      expect(voicePitchMin, -20);
      expect(voicePitchMax, 20);
    });
  });

  group('VoicePack JSON', () {
    test('往返保留字段与缺省值', () {
      const pack = VoicePack(
        id: 'vp1',
        name: '晓晓 · 普通话',
        voice: 'zh-CN-XiaoxiaoNeural',
        locale: '普通话',
        style: '温暖女声',
        rate: 1.3,
        pitch: 4,
        enabled: false,
        createdAt: 77,
      );
      final back = VoicePack.fromJson(pack.toJson())!;
      expect(back.id, 'vp1');
      expect(back.name, '晓晓 · 普通话');
      expect(back.voice, 'zh-CN-XiaoxiaoNeural');
      expect(back.locale, '普通话');
      expect(back.style, '温暖女声');
      expect(back.rate, 1.3);
      expect(back.pitch, 4.0);
      expect(back.enabled, isFalse);
      expect(back.createdAt, 77);

      final min = VoicePack.fromJson({'id': 'vp2', 'voice': 'v'})!;
      expect(min.name, 'v');
      expect(min.locale, '');
      expect(min.rate, 1.0);
      expect(min.pitch, 0.0);
      expect(min.enabled, isTrue);
      expect(min.createdAt, 0);

      expect(VoicePack.fromJson({'id': '', 'voice': 'v'}), isNull);
      expect(VoicePack.fromJson({'id': 'vp3'}), isNull);
    });

    test('rate / pitch 越界夹紧', () {
      final hi = VoicePack.fromJson({
        'id': 'a',
        'voice': 'v',
        'rate': 99,
        'pitch': 999,
      })!;
      expect(hi.rate, voiceRateMax);
      expect(hi.pitch, voicePitchMax);

      final lo = VoicePack.fromJson({
        'id': 'b',
        'voice': 'v',
        'rate': 0.1,
        'pitch': -999,
      })!;
      expect(lo.rate, voiceRateMin);
      expect(lo.pitch, voicePitchMin);
    });
  });

  group('VoicePackStore', () {
    test('批量导入去重返回新增数，启用/编辑/删除落 setting box', () {
      final store = VoicePackStore.instance;
      final batch = edgeBuiltinVoices.take(3).toList();
      expect(store.importBuiltins(batch), 3);
      expect(store.packs.length, 3);
      expect(store.importBuiltins(batch), 0);
      expect(
        store.importBuiltins(edgeBuiltinVoices),
        edgeBuiltinVoices.length - 3,
      );
      expect(store.packs.length, edgeBuiltinVoices.length);
      expect(
        store.packs.map((p) => p.id).toSet().length,
        edgeBuiltinVoices.length,
      );

      final first = store.packs.first;
      expect(first.voice, batch.first.voice);
      expect(first.name, '${batch.first.name} · ${batch.first.locale}');
      expect(first.locale, batch.first.locale);
      expect(first.style, batch.first.style);
      expect(first.enabled, isTrue);
      expect(store.containsVoice(batch.first.voice), isTrue);
      expect(store.containsVoice('not-a-voice'), isFalse);

      store.setEnabled(first.id, false);
      expect(store.packs.first.enabled, isFalse);

      final current = store.packs.first;
      store.save(current.copyWith(name: '自定义名称', rate: 1.5, pitch: 5));
      final edited = store.packs.first;
      expect(edited.name, '自定义名称');
      expect(edited.rate, 1.5);
      expect(edited.pitch, 5);
      expect(edited.voice, first.voice);
      expect(edited.enabled, isFalse);
      expect(store.packs.length, edgeBuiltinVoices.length);

      final persisted = JsonUtils.parse(
        GStorage.setting.get(SettingBoxKey.ttsVoicePacks) as String,
      ) as List;
      expect(persisted.length, edgeBuiltinVoices.length);
      final firstJson = Map<String, dynamic>.from(persisted.first as Map);
      expect(firstJson['name'], '自定义名称');
      expect(firstJson['rate'], 1.5);
      expect(firstJson['enabled'], isFalse);

      store.remove(first.id);
      expect(store.packs.length, edgeBuiltinVoices.length - 1);
      expect(store.containsVoice(first.voice), isFalse);
      final after = JsonUtils.parse(
        GStorage.setting.get(SettingBoxKey.ttsVoicePacks) as String,
      ) as List;
      expect(after.length, edgeBuiltinVoices.length - 1);
    });
  });
}
