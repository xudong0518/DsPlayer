import 'package:ds_player/models/common/custom_tab.dart';
import 'package:ds_player/pages/pan_library/media_library_page.dart';
import 'package:ds_player/pages/vod/vod_page.dart';
import 'package:material_ui/material_ui.dart';

/// 特化标签页薄壳：包 VodPage 注入 scope（docs/ui/CUSTOM-NAV-TAB-DESIGN.md
/// §三）。LazyIndexedStack 冻结缓存按 runtimeType(+key) 键控，壳用
/// ValueKey(config.id) 区分；壳内不写逻辑防点播页副本跑偏。
/// 例外（v1.3.64）：系统网盘 tab 双视图「媒体库/资源库」，
/// 资源库仍是原 VodPage，媒体库为刮削海报墙。
class ScopedVodPage extends StatelessWidget {
  const ScopedVodPage({super.key, required this.config});

  final CustomTabConfig config;

  @override
  Widget build(BuildContext context) {
    if (config.id != panTabId) return VodPage(scope: config);
    return _PanDualView(config: config);
  }
}

class _PanDualView extends StatefulWidget {
  const _PanDualView({required this.config});
  final CustomTabConfig config;

  @override
  State<_PanDualView> createState() => _PanDualViewState();
}

class _PanDualViewState extends State<_PanDualView> {
  bool _library = true;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        SafeArea(
          bottom: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: SegmentedButton<bool>(
              segments: const [
                ButtonSegment(value: true, label: Text('媒体库')),
                ButtonSegment(value: false, label: Text('资源库')),
              ],
              selected: {_library},
              onSelectionChanged: (s) => setState(() => _library = s.first),
            ),
          ),
        ),
        Expanded(
          child: IndexedStack(
            index: _library ? 0 : 1,
            children: [
              const MediaLibraryPage(),
              VodPage(scope: widget.config),
            ],
          ),
        ),
      ],
    );
  }
}
