import 'package:ds_player/common/density.dart';
import 'package:ds_player/common/widgets/app_sheet.dart';
import 'package:ds_player/common/widgets/clearable_text_field.dart';
import 'package:ds_player/common/widgets/dialog_actions.dart';
import 'package:ds_player/pages/common/focus/tv_slider.dart';
import 'package:ds_player/services/automation/ui_actions.dart';
import 'package:ds_player/services/tts/voice_pack.dart';
import 'package:ds_player/utils/app_colors.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart';
import 'package:material_ui/material_ui.dart';

/// 朗读音色包（v1.3.10 对照）：
/// ① 内置微软 Edge 精选音色，勾选即批量导入（配「Edge 朗读 TTS」服务即可
///    离线听书）；② 已有包集中启用/编辑/删除。
/// 本页只管理音色包配置（音色/语速/音调/启用态），不内置 TTS 引擎。
/// UiActions：labvoice.import
class VoicePackPage extends StatefulWidget {
  const VoicePackPage({super.key});

  @override
  State<VoicePackPage> createState() => _VoicePackPageState();
}

class _VoicePackPageState extends State<VoicePackPage> {
  final Set<String> _selected = <String>{};

  @override
  void initState() {
    super.initState();
    VoicePackStore.instance.ensureLoaded();
    UiActions.bindScope('labvoice', {
      'labvoice.import': _importSelected,
    });
  }

  @override
  void dispose() {
    UiActions.unbindOwner('labvoice');
    super.dispose();
  }

  void _importSelected() {
    if (_selected.isEmpty) {
      SmartDialog.showToast('请先勾选要导入的音色');
      return;
    }
    final voices = edgeBuiltinVoices
        .where((v) => _selected.contains(v.voice))
        .toList(growable: false);
    final added = VoicePackStore.instance.importBuiltins(voices);
    setState(_selected.clear);
    SmartDialog.showToast(
      added == 0 ? '所选音色都已导入' : '已导入 $added 个音色包',
    );
  }

  Future<void> _edit(VoicePack pack) async {
    final next = await showAppSheet<VoicePack>(
      context,
      title: '编辑音色包',
      heightFactor: 0.55,
      child: _VoicePackEditor(pack: pack),
    );
    if (next == null) return;
    VoicePackStore.instance.save(next);
    SmartDialog.showToast('已保存');
  }

  Future<void> _delete(VoicePack pack) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('删除音色包'),
        content: Text('确定删除「${pack.name}」？'),
        actions: [
          dialogActionRow([
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('删除'),
            ),
          ]),
        ],
      ),
    );
    if (ok != true) return;
    VoicePackStore.instance.remove(pack.id);
    SmartDialog.showToast('已删除音色包');
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final store = VoicePackStore.instance;
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 16,
        title: const Text('朗读音色包'),
      ),
      body: Obx(() {
        final packs = List.of(store.packs);
        final imported = {for (final p in packs) p.voice};
        final importable = edgeBuiltinVoices
            .where((v) => !imported.contains(v.voice))
            .toList(growable: false);
        final allSelected = importable.isNotEmpty &&
            importable.every((v) => _selected.contains(v.voice));
        return ListView(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
          children: [
            _banner(cs),
            const SizedBox(height: 8),
            _card(
              cs,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '内置精选音色（${edgeBuiltinVoices.length}）',
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      TextButton(
                        onPressed: importable.isEmpty
                            ? null
                            : () {
                                setState(() {
                                  if (allSelected) {
                                    _selected.clear();
                                  } else {
                                    _selected
                                      ..clear()
                                      ..addAll(importable.map((v) => v.voice));
                                  }
                                });
                              },
                        child: Text(allSelected ? '取消全选' : '全选'),
                      ),
                    ],
                  ),
                  Text(
                    '微软 Edge TTS 音色（勾选后点下方按钮批量导入）',
                    style: TextStyle(fontSize: 11, color: cs.outline),
                  ),
                  const SizedBox(height: 4),
                  for (final v in edgeBuiltinVoices)
                    _voiceTile(cs, v, imported.contains(v.voice)),
                  const SizedBox(height: 8),
                  SizedBox(
                    width: double.infinity,
                    height: 40,
                    child: FilledButton.icon(
                      onPressed: _selected.isEmpty ? null : _importSelected,
                      icon: const Icon(Icons.download_done, size: 18),
                      label: Text(
                        _selected.isEmpty
                            ? '导入所选'
                            : '导入所选（${_selected.length}）',
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            _card(
              cs,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '已有音色包（${packs.length}）',
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 4),
                  if (packs.isEmpty)
                    Text(
                      '还没有音色包：在上方勾选内置音色后点「导入所选」',
                      style: TextStyle(fontSize: 12, color: cs.outline),
                    )
                  else
                    for (final p in packs) ...[
                      _packCard(cs, p),
                      if (p != packs.last) const SizedBox(height: 8),
                    ],
                ],
              ),
            ),
          ],
        );
      }),
    );
  }

  Widget _banner(ColorScheme cs) => Container(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
        decoration: BoxDecoration(
          color: cs.primaryContainer,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Text(
          '内置微软 Edge 精选音色，勾选即批量导入（配「Edge 朗读 TTS」服务即可'
          '离线听书）；已有包集中启用/编辑/删除',
          style: TextStyle(
            fontSize: 12.5,
            color: cs.onPrimaryContainer,
            height: 1.45,
          ),
        ),
      );

  Widget _card(ColorScheme cs, {required Widget child}) => Container(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
        decoration: BoxDecoration(
          color: cs.surface,
          borderRadius: BorderRadius.circular(12),
          border: AppColors.cardBorder,
        ),
        child: child,
      );

  Widget _voiceTile(ColorScheme cs, BuiltinVoice v, bool imported) {
    final checked = imported || _selected.contains(v.voice);
    return CheckboxListTile(
      contentPadding: EdgeInsets.zero,
      dense: true,
      controlAffinity: ListTileControlAffinity.leading,
      value: checked,
      onChanged: imported
          ? null
          : (on) {
              setState(() {
                if (on == true) {
                  _selected.add(v.voice);
                } else {
                  _selected.remove(v.voice);
                }
              });
            },
      title: Row(
        children: [
          Flexible(
            child: Text(
              v.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          const SizedBox(width: 6),
          Text(
            v.locale,
            style: TextStyle(fontSize: 11, color: cs.outline),
          ),
          if (imported) ...[
            const SizedBox(width: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
              decoration: BoxDecoration(
                color: AppColors.success.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                '已导入',
                style: TextStyle(fontSize: 10, color: AppColors.success),
              ),
            ),
          ],
        ],
      ),
      subtitle: Text(
        '${v.style} · ${v.voice}',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(fontSize: 10.5, color: cs.outline),
      ),
    );
  }

  Widget _packCard(ColorScheme cs, VoicePack p) {
    final pitch = '${p.pitch >= 0 ? '+' : ''}${p.pitch.toStringAsFixed(0)}';
    final extra = [
      if (p.locale.isNotEmpty) p.locale,
      if (p.style.isNotEmpty) p.style,
    ].join(' · ');
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 8, 4),
      decoration: BoxDecoration(
        color: cs.onSurface.withValues(alpha: 0.03),
        borderRadius: BorderRadius.circular(Ds.r3),
        border: Border.all(color: cs.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.record_voice_over_outlined,
                size: 20,
                color: cs.primary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      p.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      p.voice,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 10.5, color: cs.outline),
                    ),
                  ],
                ),
              ),
              Switch(
                value: p.enabled,
                onChanged: (v) => VoicePackStore.instance.setEnabled(p.id, v),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '语速 ${p.rate.toStringAsFixed(2)}x · 音调 $pitch'
            '${extra.isEmpty ? '' : ' · $extra'}',
            style: TextStyle(fontSize: 11, color: cs.outline),
          ),
          Row(
            children: [
              const Spacer(),
              TextButton.icon(
                onPressed: () => _edit(p),
                icon: const Icon(Icons.edit_outlined, size: 16),
                label: const Text('编辑', style: TextStyle(fontSize: 12.5)),
              ),
              TextButton.icon(
                onPressed: () => _delete(p),
                icon: const Icon(Icons.delete_outline, size: 16),
                label: const Text('删除', style: TextStyle(fontSize: 12.5)),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 编辑音色包：名称 + 语速 + 音调
class _VoicePackEditor extends StatefulWidget {
  const _VoicePackEditor({required this.pack});

  final VoicePack pack;

  @override
  State<_VoicePackEditor> createState() => _VoicePackEditorState();
}

class _VoicePackEditorState extends State<_VoicePackEditor> {
  late final TextEditingController _nameCtrl =
      TextEditingController(text: widget.pack.name);
  late double _rate = widget.pack.rate;
  late double _pitch = widget.pack.pitch;

  @override
  void dispose() {
    _nameCtrl.dispose();
    super.dispose();
  }

  String get _pitchLabel =>
      '${_pitch >= 0 ? '+' : ''}${_pitch.toStringAsFixed(0)}';

  void _submit() {
    final name = _nameCtrl.text.trim();
    Navigator.of(context).pop(
      widget.pack.copyWith(
        name: name.isEmpty ? widget.pack.name : name,
        rate: _rate,
        pitch: _pitch,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ClearableTextField(
            controller: _nameCtrl,
            textInputAction: TextInputAction.done,
            style: const TextStyle(fontSize: 13),
            decoration: const InputDecoration(
              isDense: true,
              labelText: '名称',
              contentPadding:
                  EdgeInsets.symmetric(horizontal: 12, vertical: 12),
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              const Text('语速', style: TextStyle(fontSize: 13)),
              const Spacer(),
              Text(
                '${_rate.toStringAsFixed(2)}x',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: cs.primary,
                ),
              ),
            ],
          ),
          TvSlider(
            value: _rate,
            min: voiceRateMin,
            max: voiceRateMax,
            divisions: 30,
            label: '${_rate.toStringAsFixed(2)}x',
            onChanged: (v) => setState(() => _rate = v),
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              const Text('音调', style: TextStyle(fontSize: 13)),
              const Spacer(),
              Text(
                _pitchLabel,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: cs.primary,
                ),
              ),
            ],
          ),
          TvSlider(
            value: _pitch,
            min: voicePitchMin,
            max: voicePitchMax,
            divisions: 40,
            label: _pitchLabel,
            onChanged: (v) => setState(() => _pitch = v),
          ),
          const SizedBox(height: 14),
          SizedBox(
            height: 44,
            child: FilledButton(
              onPressed: _submit,
              child: const Text('保存'),
            ),
          ),
        ],
      ),
    );
  }
}
