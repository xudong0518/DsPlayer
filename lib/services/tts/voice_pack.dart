import 'package:ds_player/utils/json_utils.dart';
import 'package:ds_player/utils/storage.dart';
import 'package:ds_player/utils/storage_key.dart';
import 'package:get/get.dart';

/// 内置微软 Edge 精选音色（勾选即批量导入；配「Edge 朗读 TTS」服务即可
/// 离线听书）。音色短名与 Edge TTS 的 voice 参数一致。
class BuiltinVoice {
  const BuiltinVoice({
    required this.voice,
    required this.name,
    required this.locale,
    required this.style,
  });

  final String voice;
  final String name;
  final String locale;
  final String style;
}

/// curated 内置音色清单（中文主推 + 常用外语；均为 Edge TTS 在线服务名）
const List<BuiltinVoice> edgeBuiltinVoices = [
  BuiltinVoice(
    voice: 'zh-CN-XiaoxiaoNeural',
    name: '晓晓',
    locale: '普通话',
    style: '温暖女声 · 听书常用',
  ),
  BuiltinVoice(
    voice: 'zh-CN-XiaoyiNeural',
    name: '晓伊',
    locale: '普通话',
    style: '活泼女声',
  ),
  BuiltinVoice(
    voice: 'zh-CN-YunxiNeural',
    name: '云希',
    locale: '普通话',
    style: '阳光男声 · 小说常用',
  ),
  BuiltinVoice(
    voice: 'zh-CN-YunjianNeural',
    name: '云健',
    locale: '普通话',
    style: '沉稳男声 · 旁白',
  ),
  BuiltinVoice(
    voice: 'zh-CN-YunyangNeural',
    name: '云扬',
    locale: '普通话',
    style: '新闻男声',
  ),
  BuiltinVoice(
    voice: 'zh-CN-YunxiaNeural',
    name: '云夏',
    locale: '普通话',
    style: '少年音',
  ),
  BuiltinVoice(
    voice: 'zh-CN-liaoning-XiaobeiNeural',
    name: '晓北',
    locale: '东北方言',
    style: '方言女声',
  ),
  BuiltinVoice(
    voice: 'zh-CN-shaanxi-XiaoniNeural',
    name: '晓妮',
    locale: '陕西方言',
    style: '方言女声',
  ),
  BuiltinVoice(
    voice: 'zh-HK-HiuGaaiNeural',
    name: '晓佳',
    locale: '粤语',
    style: '粤语女声',
  ),
  BuiltinVoice(
    voice: 'zh-HK-HiuMaanNeural',
    name: '晓曼',
    locale: '粤语',
    style: '粤语女声',
  ),
  BuiltinVoice(
    voice: 'zh-HK-WanLungNeural',
    name: '云龙',
    locale: '粤语',
    style: '粤语男声',
  ),
  BuiltinVoice(
    voice: 'zh-TW-HsiaoChenNeural',
    name: '晓臻',
    locale: '台湾国语',
    style: '温柔女声',
  ),
  BuiltinVoice(
    voice: 'zh-TW-HsiaoYuNeural',
    name: '晓雨',
    locale: '台湾国语',
    style: '清亮女声',
  ),
  BuiltinVoice(
    voice: 'zh-TW-YunJheNeural',
    name: '云哲',
    locale: '台湾国语',
    style: '男声',
  ),
  BuiltinVoice(
    voice: 'en-US-AriaNeural',
    name: 'Aria',
    locale: '美式英语',
    style: '自然女声',
  ),
  BuiltinVoice(
    voice: 'en-US-JennyNeural',
    name: 'Jenny',
    locale: '美式英语',
    style: '亲切女声',
  ),
  BuiltinVoice(
    voice: 'en-US-GuyNeural',
    name: 'Guy',
    locale: '美式英语',
    style: '沉稳男声',
  ),
  BuiltinVoice(
    voice: 'en-US-AvaMultilingualNeural',
    name: 'Ava',
    locale: '多语',
    style: '多语女声',
  ),
  BuiltinVoice(
    voice: 'en-US-AndrewMultilingualNeural',
    name: 'Andrew',
    locale: '多语',
    style: '多语男声',
  ),
  BuiltinVoice(
    voice: 'en-GB-SoniaNeural',
    name: 'Sonia',
    locale: '英式英语',
    style: '英式女声',
  ),
  BuiltinVoice(
    voice: 'en-GB-RyanNeural',
    name: 'Ryan',
    locale: '英式英语',
    style: '英式男声',
  ),
  BuiltinVoice(
    voice: 'ja-JP-NanamiNeural',
    name: '七海',
    locale: '日语',
    style: '日语女声',
  ),
  BuiltinVoice(
    voice: 'ja-JP-KeitaNeural',
    name: '圭太',
    locale: '日语',
    style: '日语男声',
  ),
  BuiltinVoice(
    voice: 'ko-KR-SunHiNeural',
    name: '善熙',
    locale: '韩语',
    style: '韩语女声',
  ),
  BuiltinVoice(
    voice: 'ko-KR-InJoonNeural',
    name: '仁俊',
    locale: '韩语',
    style: '韩语男声',
  ),
];

const double voiceRateMin = 0.5;
const double voiceRateMax = 2.0;
const double voicePitchMin = -20;
const double voicePitchMax = 20;

double _clampDouble(Object? raw, double fallback, double min, double max) {
  final v = raw is num ? raw.toDouble() : double.tryParse('${raw ?? ''}');
  if (v == null || v.isNaN || v.isInfinite) return fallback;
  return v.clamp(min, max).toDouble();
}

/// 一个已导入的朗读音色包
class VoicePack {
  const VoicePack({
    required this.id,
    required this.name,
    required this.voice,
    this.locale = '',
    this.style = '',
    this.rate = 1.0,
    this.pitch = 0.0,
    this.enabled = true,
    this.createdAt = 0,
  });

  final String id;
  final String name;

  /// Edge TTS 音色短名（如 zh-CN-XiaoxiaoNeural）
  final String voice;
  final String locale;
  final String style;

  /// 语速倍率（0.5 ~ 2.0）
  final double rate;

  /// 音调偏移（-20 ~ +20）
  final double pitch;
  final bool enabled;
  final int createdAt;

  VoicePack copyWith({
    String? name,
    String? locale,
    String? style,
    double? rate,
    double? pitch,
    bool? enabled,
  }) =>
      VoicePack(
        id: id,
        name: name ?? this.name,
        voice: voice,
        locale: locale ?? this.locale,
        style: style ?? this.style,
        rate: rate ?? this.rate,
        pitch: pitch ?? this.pitch,
        enabled: enabled ?? this.enabled,
        createdAt: createdAt,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'voice': voice,
        'locale': locale,
        'style': style,
        'rate': rate,
        'pitch': pitch,
        'enabled': enabled,
        'createdAt': createdAt,
      };

  static VoicePack? fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final voice = json['voice'];
    if (id is! String || id.isEmpty || voice is! String || voice.isEmpty) {
      return null;
    }
    final rawName = json['name'];
    final name = rawName is String && rawName.trim().isNotEmpty
        ? rawName.trim()
        : voice;
    return VoicePack(
      id: id,
      name: name,
      voice: voice,
      locale: json['locale'] is String ? json['locale'] as String : '',
      style: json['style'] is String ? json['style'] as String : '',
      rate: _clampDouble(json['rate'], 1.0, voiceRateMin, voiceRateMax),
      pitch: _clampDouble(json['pitch'], 0, voicePitchMin, voicePitchMax),
      enabled: json['enabled'] != false,
      createdAt: json['createdAt'] is int ? json['createdAt'] as int : 0,
    );
  }
}

/// 朗读音色包库（Hive setting box 持久化；内置批量导入 + 已有包管理共用）
class VoicePackStore {
  VoicePackStore._();

  static final VoicePackStore instance = VoicePackStore._();

  final packs = <VoicePack>[].obs;

  bool _loaded = false;

  void ensureLoaded() {
    if (_loaded) return;
    _loaded = true;
    try {
      final raw = GStorage.setting.get(SettingBoxKey.ttsVoicePacks);
      final list = raw is String ? JsonUtils.parse(raw) : null;
      if (list is List) {
        for (final item in list) {
          if (item is Map) {
            final p = VoicePack.fromJson(Map<String, dynamic>.from(item));
            if (p != null) packs.add(p);
          }
        }
      }
    } catch (_) {
      // 首次启动 / 测试环境无 Hive：当空表
    }
  }

  /// 新音色包 id（毫秒时间戳；同毫秒追加序号防撞）
  String newId() {
    ensureLoaded();
    var id = 'vp_${DateTime.now().millisecondsSinceEpoch}';
    var i = 0;
    while (packs.any((p) => p.id == id)) {
      id = 'vp_${DateTime.now().millisecondsSinceEpoch}_${i++}';
    }
    return id;
  }

  bool containsVoice(String voice) {
    ensureLoaded();
    return packs.any((p) => p.voice == voice);
  }

  /// 批量导入内置音色（同 voice 已存在则跳过），返回实际新增数
  int importBuiltins(Iterable<BuiltinVoice> voices) {
    ensureLoaded();
    final now = DateTime.now().millisecondsSinceEpoch;
    var added = 0;
    for (final v in voices) {
      if (packs.any((p) => p.voice == v.voice)) continue;
      packs.add(
        VoicePack(
          id: newId(),
          name: '${v.name} · ${v.locale}',
          voice: v.voice,
          locale: v.locale,
          style: v.style,
          createdAt: now,
        ),
      );
      added++;
    }
    if (added > 0) {
      packs.refresh();
      _persist();
    }
    return added;
  }

  /// 新增或更新（同 id 覆盖）
  void save(VoicePack pack) {
    ensureLoaded();
    final i = packs.indexWhere((p) => p.id == pack.id);
    if (i >= 0) {
      packs[i] = pack;
    } else {
      packs.add(pack);
    }
    packs.refresh();
    _persist();
  }

  void remove(String id) {
    ensureLoaded();
    final before = packs.length;
    packs.removeWhere((p) => p.id == id);
    if (packs.length == before) return;
    _persist();
  }

  void setEnabled(String id, bool on) {
    ensureLoaded();
    final i = packs.indexWhere((p) => p.id == id);
    if (i < 0 || packs[i].enabled == on) return;
    packs[i] = packs[i].copyWith(enabled: on);
    packs.refresh();
    _persist();
  }

  void _persist() {
    try {
      GStorage.setting.put(
        SettingBoxKey.ttsVoicePacks,
        JsonUtils.encode([for (final p in packs) p.toJson()]),
      );
    } catch (_) {}
  }
}
