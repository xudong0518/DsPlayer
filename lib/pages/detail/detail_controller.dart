import 'dart:async' show TimeoutException, Timer, unawaited;
import 'dart:math' as math;

import 'package:ds_player/models/common/custom_tab.dart';
import 'package:ds_player/models/common/fast_play_backend.dart'
    show FastPlayMode;
import 'package:ds_player/models/common/play_repeat_mode.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:ds_player/models/t4/action_config.dart';
import 'package:ds_player/models/t4/merge_play_list.dart';
import 'package:ds_player/models/t4/t4.dart';
import 'package:ds_player/pages/action/action_entry.dart'
    show
        ActionOrigin,
        ActionPageArgs,
        ActionRuntimeException,
        cardContextOf,
        fetchActionConfig,
        logActionEvent,
        normalizeActionResponseForOrigin,
        showActionToastForOrigin;
import 'package:ds_player/pages/shared/site_picker_sheet.dart';
import 'package:ds_player/pages/shell/shell_page.dart' show ShellController;
import 'package:ds_player/pages/detail/widgets/detail_dialogs.dart';
import 'package:ds_player/services/gateway/fixad_m3u8.dart' show FixAdService;
import 'package:ds_player/services/player/fast_play_service.dart'
    show FastPlayResolution, FastPlayService;
import 'package:ds_player/utils/json_utils.dart';
import 'package:ds_player/pages/detail/widgets/parser_sheet.dart';
import 'package:ds_player/pages/danmaku/danmaku_view.dart';
import 'package:ds_player/pages/reader/reader_controller.dart';
import 'package:ds_player/pages/sniff/sniff_runner.dart';
import 'package:ds_player/services/media/novel_download_service.dart';
import 'package:ds_player/plugin/mpv_kernel/models/data_source.dart';
import 'package:ds_player/plugin/mpv_kernel/models/data_status.dart';
import 'package:ds_player/plugin/mpv_kernel/models/play_status.dart';
import 'package:ds_player/plugin/player_kernel/exo_kernel.dart';
import 'package:ds_player/plugin/player_kernel/kernel_id.dart';
import 'package:ds_player/plugin/player_kernel/kernel_view_config.dart';
import 'package:ds_player/plugin/player_kernel/play_headers.dart';
import 'package:ds_player/plugin/player_kernel/player_kernel.dart';
import 'package:ds_player/plugin/player_kernel/kernel_view.dart';
import 'package:ds_player/plugin/player_kernel/widgets/kernel_osd_corner.dart'
    show formatOsdEpisodeTitle;
import 'package:ds_player/services/player/background_play.dart';
import 'package:ds_player/services/cast/cast_service.dart';
import 'package:ds_player/services/site/detail_source_queue.dart';
import 'package:ds_player/services/gateway/local_gateway.dart'
    show clearDrpy3SegCache;
import 'package:ds_player/services/music/music_controller.dart';
import 'package:ds_player/services/pan/pan_play_first.dart';
import 'package:ds_player/services/site/local_source_limits.dart';
import 'package:ds_player/services/py_plugin/py_plugin_manager.dart';
import 'package:ds_player/services/music/music_track.dart'
    show isMusicSiteForAudio, musicAudioExtOf;
import 'package:ds_player/services/history_service.dart';
import 'package:ds_player/services/media/traffic_stat.dart';
import 'package:ds_player/services/media/net_speed.dart';
import 'package:ds_player/services/player/kernel_factory.dart';
import 'package:ds_player/services/player/kernel_plugin.dart';
import 'package:ds_player/services/player/kernel_switcher.dart';
import 'package:ds_player/services/diag/degrade_policy.dart';
import 'package:ds_player/services/diag/play_diag.dart';
import 'package:ds_player/services/log/audit_log.dart';
import 'package:ds_player/services/log/log_bus.dart';
import 'package:ds_player/services/log/log_level.dart';
import 'package:ds_player/services/player/pip_service.dart';
import 'package:ds_player/services/site/site_service.dart';
import 'package:ds_player/services/infra/sleep_timer.dart';
import 'package:ds_player/router/app_pages.dart' show Routes;
import 'package:ds_player/services/t4/parse_manager.dart';
import 'package:ds_player/services/t4/play_resolver.dart';
import 'package:ds_player/services/web/web_resolvers.dart' show isDashPlayUrl;
import 'package:ds_player/services/media/idm_downloader.dart';
import 'package:ds_player/services/t4/action_result.dart';
import 'package:ds_player/services/t4/danmaku_match_service.dart';
import 'package:ds_player/services/t4/danmaku_service.dart';
import 'package:ds_player/services/t4/danmaku_spec.dart';
import 'package:ds_player/services/t4/danmaku_live_service.dart';
import 'package:ds_player/services/t4/t4_client.dart';
import 'package:ds_player/services/vpm_plugin/vpm_spider_client.dart';
import 'package:ds_player/utils/platform_utils.dart';
import 'package:ds_player/services/subtitle/external_sub_controller.dart';
import 'package:ds_player/services/subtitle/sub_entry.dart';
import 'package:ds_player/services/infra/path_picker.dart';
import 'package:ds_player/utils/source_kind.dart';
import 'package:ds_player/utils/storage.dart';
import 'package:ds_player/utils/storage_key.dart';
import 'package:ds_player/utils/storage_pref.dart';
import 'package:ds_player/utils/vod_name_text.dart';
import 'package:flutter/widgets.dart' show BuildContext;
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart';
import 'package:share_plus/share_plus.dart';

/// 路由参数
class DetailArgs {
  final String siteKey;
  final T4Vod vod;

  /// mergeList 源的合并上下文（点播页传当前 tid，''=推荐流，docs/t4/MERGE-LIST-DESIGN.md）：
  /// 非 null 且 site.mergeList 时详情页整流并表「合并播放」选集；
  /// null（搜索/收藏/首页等入口）退化普通单集详情
  final String? categoryTid;

  /// 合并线路显示名后缀（来源分类名，如「儿歌」/「推荐」）：线路名 =
  /// 「合并播放-儿歌」形式；null 退化为「合并播放」
  final String? categoryName;

  /// 书架入口标记：解析出阅读内容后自动跳全屏阅读路由（2026-09-17 需求，
  /// 仅书架直达路径；返回键回到详情页内嵌态）。长按菜单「去下载」不传。
  final bool autoReader;

  /// 全新开始（todo9#3 续播下一部）：跳过该部的历史集数/进度恢复，恒从
  /// 第 1 集 0 秒起播。普通入口不传（保持历史续播行为）
  final bool freshStart;

  /// 特化标签页 id（从特化 tab 点卡片进详情时携带，docs/ui/CUSTOM-NAV-TAB-
  /// DESIGN.md §三）：换源收敛在该 tab 过滤域内且不污染全局 current；
  /// 搜索/收藏/历史等入口不传保持全局行为。tab 已删/停用时反查落空退化全局
  final String? tabId;

  /// 初始选中集名（Web 源 fm.vodInline 的 mark 字段映射，
  /// docs/web/WEB-SOURCE-DESIGN.md §14.2）：详情页 lines 就绪后按集名
  /// 精确匹配定位初始集；null/匹配落空 = 默认第一集（历史恢复逻辑不变）
  final String? initialEpisode;

  /// 预置选集（目录一键推送全部视频）：vod.playFrom/playUrl 已是完整
  /// 线路选集时置 true，详情页不再向源发 detail 请求，直接用预置线路
  /// 起播（每集 url 仍走源 play 解析）。普通入口不传。
  final bool presetEpisodes;
  const DetailArgs({
    required this.siteKey,
    required this.vod,
    this.categoryTid,
    this.categoryName,
    this.autoReader = false,
    this.freshStart = false,
    this.tabId,
    this.initialEpisode,
    this.presetEpisodes = false,
  });
}

/// 播放地址获取阶段（2026-09-12 播放器机制优化）：驱动播放区 loading
/// 文案与解析组件显隐——非解析类（直链/嗅探）不再显示「解析中」文案
/// 与解析入口
enum ResolveStage {
  /// 选集接口请求中（类型未知，不显示任何解析组件）
  fetching,

  /// jx 解析器轮询中（唯一显示「解析中」+ 切换解析入口的阶段）
  jx,

  /// 网页嗅探中
  sniff,
}

/// 本集在用的解析（弹窗展示态，2026-09-13）：[_playParserDirect] 命中置值、
/// 兜底直连命中置 name='兜底直连'（parserUrl 空，无解析链接可展示）
class ActiveParse {
  final String name;

  /// 解析接口前缀（模板，含 {url} 占位或尾拼形态）；弹窗「解析链接」
  /// 据此与待解析 url 拼出完整解析请求
  final String parserUrl;

  /// true = json 型（弹窗标签「当前解析JSON链接」），false = web 嗅探型
  final bool isJson;

  const ActiveParse({
    required this.name,
    this.parserUrl = '',
    this.isJson = false,
  });

  /// 完整解析请求串：{url} 占位替换，否则尾拼 encodeURIComponent(待解析 url)
  /// （对齐 T4Parser.buildTargetUrl；兜底直连无前缀返回空串）
  String buildRequestUrl(String target) {
    if (parserUrl.isEmpty) return '';
    final enc = Uri.encodeComponent(target);
    return parserUrl.contains('{url}')
        ? parserUrl.replaceAll('{url}', enc)
        : parserUrl + enc;
  }
}

/// 详情页控制器：详情获取 → 选集 → 播放状态机 → 进度记忆 → 自动连播
/// → 跳过片头片尾（片记忆>全局默认）→ 倍速记忆收口 → Android PiP
class DetailController extends GetxController {
  late T4Site site;
  late T4Vod vod;
  late T4Client client;
  late PlayResolver resolver;

  final loading = true.obs;
  final error = ''.obs;
  final playing = false.obs;
  final resolving = false.obs;

  /// 播放地址获取阶段（resolving=true 期间有意义，见 [ResolveStage]）
  final resolveStage = Rxn<ResolveStage>(ResolveStage.fetching);

  /// 本集播放是否经 jx 解析参与：解析成功后 currentPlayResult 会被直链
  /// 结果覆盖（type=direct），不能以结果类型倒推「这是解析源」——控制栏
  /// 解析按钮与弹窗以此标记为准
  final playedViaParser = false.obs;

  /// 本集在用的解析（2026-09-13 弹窗展示需求）：null = 直链/嗅探集或尚未命中；
  /// 兜底直连命中时 name='兜底直连'（parserUrl 空，无解析链接可展示）
  final activeParse = Rxn<ActiveParse>();

  /// 正在尝试的解析（2026-09-13 弹窗诊断需求）：ParserPoller.onTrying 每个解析
  /// 器开试前写入；轮询结束后保留 = 最后尝试的解析器（失败态可据此知道
  /// 「谁没解出来 + 它的完整解析链接」，复制出来手动复测）。每轮 poll 前
  /// 与 playEpisode 每集重置
  final tryingParse = Rxn<ActiveParse>();

  /// 本集 jx 待解析 url（_playJxResult 入口存；空 = 本集不走解析链路，
  /// 弹窗不显示解析两行）
  final currentParseUrl = ''.obs;

  /// 本集属于 jx 解析类（_playJxResult 入口置真，playEpisode 每轮重置）：
  /// 解析失败（手选嗅探型未命中/解析池全败/兜底也未命中）也保持解析按钮
  /// 可见——否则手选解析器失败后按钮消失，toast 提示的「可尝试其他解析
  /// 接口」无从操作，重试入口丢失（2026-09-13 W1 实锤）
  final isJxEpisode = false.obs;

  final lines = <T4PlayLine>[].obs;

  /// Rx：线路/选集选中态由线路胶囊与选集网格的 Obx 直接订阅，
  /// 普通 int 会导致点击后列表高亮不即时刷新
  final lineIndex = 0.obs;
  final episodeIndex = 0.obs;

  /// 线路查看态（2026-10-07 用户反馈实锤）：点线路胶囊仅预览该线路选集列表，
  /// 不触发播放——此前三处 onLineChanged 全接 playEpisode(line, 0)，播放中
  /// 看一眼其他线路即被打断重播第 0 集。-1 = 跟随播放线路。
  /// 查看态与播放态严格分离：连播（_onEpisodeEnd）/预取/历史记录全读
  /// lineIndex，查看期间当前集播完仍按原线路连播，不被查看动作污染
  final previewLine = (-1).obs;

  /// 选集区当前展示线路（查看态优先，回落播放线路；lines 空时 0 防 clamp 崩）
  int get displayLine {
    if (lines.isEmpty) return 0;
    final p = previewLine.value;
    if (p >= 0 && p < lines.length) return p;
    return lineIndex.value.clamp(0, lines.length - 1);
  }

  /// 切换查看线路：只更新选集区展示，不播放
  void switchPreviewLine(int line) {
    previewLine.value = line.clamp(0, math.max(lines.length - 1, 0));
  }

  final currentPlayResult = Rxn<T4PlayResult>();
  final qualityIndex = 0.obs;

  /// 播放顺序：正序/倒序（选集面板与 playPrev/playNext/自动连播共用，
  /// 翻的是整个播放序列而非仅列表显示——原来倒序只翻 UI，播放仍按原顺序走）
  final orderReversed = false.obs;

  /// 循环模式：播完停止/顺序播放/列表循环/单集循环（控制栏循环按钮切换）
  final repeatMode = PlayRepeatMode.sequence.obs;

  final isFavorite = false.obs;

  /// 当前内核（Rx：控制栏内核切换后播放区 Obx 随 rxKernel 重建视图）
  final rxKernel = Rxn<PlayerKernel>();
  PlayerKernel? get player => rxKernel.value;
  set player(PlayerKernel? value) => rxKernel.value = value;

  // 弹幕（只读，docs/player/DANMAKU-DESIGN.md）
  final danmaku = DanmakuViewController();
  final danmakuHasItems = false.obs;

  /// 实时弹幕订阅（2026-12）：源以 `danmaku` 描述符声明订阅（ws/wss、
  /// `web://` 直播弹幕页）时启用，收到即上屏；换集/退出必停（[stopLiveDanmaku]）
  DanmakuLiveService? _liveDanmaku;

  /// 实时弹幕连接状态文案（'' = 无提示；UI 未消费时仅走 toast）
  final danmakuLiveStatus = ''.obs;

  /// 外挂字幕会话状态（docs/player/SUBTITLE-DESIGN.md §4.1）：纯状态 +
  /// cue 驱动；内核挂载/互斥编排在本类 selectSubtitle 链
  final subtitle = ExternalSubController();

  /// 按设置创建内核（共享 helper，电视页同源，docs/player/LIVE-DESIGN.md）
  Future<PlayerKernel> createKernel() => KernelFactory.create();

  /// 取活内核（2026-10-17 死实例检测）：字段实例可能已被销毁（切内核
  /// release→dispose 窗口、降级重建等）——死实例上 setDataSource 静默
  /// 失败且无报错，是「视频没加载出来/换台失效、切一次内核才恢复」的
  /// 根因之一。检测到即重建（带 [result] 走 DASH 预判分支）并回写字段
  Future<PlayerKernel> ensureLiveKernel({T4PlayResult? result}) async {
    final k = player;
    if (k != null && !k.isClosed) return k;
    final fresh = result != null
        ? await _createKernelFor(result)
        : await createKernel();
    player = fresh;
    return fresh;
  }

  /// 按播放产物预判内核（Web 源设计 §14.5「DASH 选核」）：DASH MPD（.mpd，
  /// Web data: 落盘改写后的形态）仅 Exo 支持解码调度——用户默认内核为
  /// MPV 时本次播放一次性切 Exo（persistPref 不写，RTMP 电视同款纪律；
  /// 降级链不受影响，Exo 起播失败仍走既有 watchdog）。仅内核未建时生效。
  Future<PlayerKernel> _createKernelFor(T4PlayResult result) async {
    if (isDashPlayUrl(qualityUrlOf(result)) &&
        Pref.playerKernel == KernelId.mpv) {
      try {
        final exo = await KernelFactory.createByKernel(KernelId.exo);
        PlayDiag.preset('web.dash.kernel', 'exo');
        return exo;
      } catch (_) {
        // Exo 建失败回落默认链（create 内含插件回退）
      }
    }
    return createKernel();
  }

  int _lastRecordPos = 0;
  bool _autoNextCounting = false;

  /// 页面退出代际（幽灵播放根治，2026-10-01）：onClose 置真后，所有播放
  /// 启动汇聚点（_startPlay / _handlePlayStall / _audioFallbackCheck）与
  /// playEpisode 各长等待后检查此标志直接中止——退出发生在解析/嗅探
  /// 窗口（最长 20s）内时，onClose 的 pause 打在空 player 或打早了，
  /// 迟到的 _startPlay→setDataSource(autoplay) 会把播放拉起，页面已卸
  /// 只剩声音（搜剧快进快出实锤）
  bool _closed = false;

  /// 切集编排中标志（隔集跳过修复，2026-09-13）：playEpisode 同步区置真、
  /// 整个编排结束（含 _startPlay 完成/解析失败提前返回）在 finally 清除。
  /// 编排窗口内旧内核仍在跑（无预解析缓存时解析数秒），其迟到的 completed /
  /// position 事件一律丢弃——否则与已被重置的 _autoNextCounting 叠加造成
  /// 连播状态机双重触发（跳片尾触发 + 迟到 completed、或 ExoKernel
  /// setDataSource 重置 playerStatus=paused 时旧 vc pause tick 重发
  /// completed），实测症状为短剧 1→3→5 隔集跳过 + 进度串集污染。
  bool _switching = false;

  // ---- 代理播放防污染自愈（2026-09-12）----
  /// 代理端点失效（源站不支持 unified-proxy/下线）时全部直链都会打在
  /// 死代理上——某用户设备「同源全部视频无法播」的实锤闭环。本集
  /// 改写前的原始直链由 T4PlayResult.rawUrl 携带，error 后直连重试一次
  Worker? _dsWorker;
  bool _proxyFallbackDone = false;

  /// 当前起播走了极速播放代理时的直连回退目标（null = 未走代理）
  ({String url, Map<String, String> headers})? _fastPlayFallback;

  /// 极速播放本次档位（对齐 1.4.1 面板三档）：null = 跟随全局
  /// Pref.fastPlay/fastPlayBackend；面板切换只写这里，不改全局，
  /// 本详情页会话内（含切集）生效，退出页面即失效
  final fastPlaySessionMode = Rxn<FastPlayMode>();

  /// 本次并发/分块（null = 跟随全局默认 Pref.fastPlayThread/ChunkMb）
  final fastPlaySessionThread = Rxn<int>();
  final fastPlaySessionChunkMb = Rxn<int>();

  /// 当前生效档位（面板展示与起播收口同口径）
  FastPlayMode get fastPlayMode =>
      fastPlaySessionMode.value ??
      FastPlayMode.fromGlobal(
        enabled: Pref.fastPlay,
        backend: Pref.fastPlayBackend,
      );

  int get fastPlayThread =>
      fastPlaySessionThread.value ?? Pref.fastPlayThread;

  int get fastPlayChunkMb =>
      fastPlaySessionChunkMb.value ?? Pref.fastPlayChunkMb;

  /// 预置选集标记（DetailArgs.presetEpisodes 透传）
  bool _presetEpisodes = false;

  /// _startPlay 请求代际：换画质/回退/切集并发时丢弃迟到结果，防旧请求
  /// 把画面串回旧画质
  int _startPlaySeq = 0;

  /// 记录用户最近一次播放意图（播放/暂停），代理失败回退直连时保留
  bool _userWantsPlaying = false;

  // ---- 合并分类（mergeList，docs/t4/MERGE-LIST-DESIGN.md）----
  /// 合并模式生效中（site.mergeList 且有 tid；生效后线路恒为单条「合并播放」）
  bool _mergeMode = false;

  /// 合并分类 tid：入口 categoryTid 优先，历史存档 mergeTid 兜底（历史页
  /// 重进）。'' = 推荐流合并（推荐页入口），null = 无合并上下文
  String? _mergeTid;

  /// 合并线路名后缀（来源分类名/「推荐」）：入口优先，历史存档兜底
  String? _mergeCategoryName;

  /// 入参条目 id：合并列表初始选中锚点（被点条目默认选中开播）
  String? _entryVodId;

  /// 初始选中集名（DetailArgs.initialEpisode 透传，Web fm mark 映射；
  /// lines 就绪后按名匹配优先于历史恢复，miss 回退第 1 集）
  String? _initialEpisode;

  /// 书架入口自动全屏阅读（DetailArgs.autoReader，2026-09-17 需求）
  bool _autoReader = false;

  /// 来源列表快照（todo9#3 续播下一部）：进详情时登记表的状态，播完结点
  /// 查相邻项。收藏/历史/推流等入口不经注册列表 → 空表，续播静默不启用
  late final List<T4Vod> _sourceQueue = DetailSourceQueue.snapshot();

  /// 全新开始（续播下一部标记）：跳过历史集数/进度恢复
  bool _freshStart = false;

  /// 特化标签页 id（DetailArgs.tabId 透传；null = 全局入口）
  String? _tabId;

  /// 书架入口的「过渡态」标志（2026-09-21 用户需求：丝滑进入，无感不闪详情页）。
  ///
  /// true = 正在等解析结果、随后会直接跳全屏阅读 —— 详情页据此**只渲染
  /// 纯色底 + 进度指示，不渲染任何详情内容**（头部/选集/骨架都不出），
  /// 用户感知是"点书 → 转一下 → 直接进阅读"，看不到详情页闪一下。
  ///
  /// 跳转发起即置 false（见 _openReaderForAuto），让用户从阅读返回时能看到
  /// 正常的详情页（此时详情数据已就绪，无需再等）。
  /// 非书架入口恒 false（默认走普通详情页渲染）。
  final rxAutoReaderTransition = false.obs;

  /// merge 集真实播放目标缓存（键 = 合并列表索引）：detail(vodId) 只取一次
  final Map<String, ({String url, String flag})> _mergePlayUrlCache = {};

  /// 合并播放渐进列表（先播后补）：入口条目/历史锚点先播种，后台分页追加
  MergePlayList? _mergeList;

  /// 合并线路显示名（合并播放 / 合并播放-儿歌）
  String _mergeLineName = '合并播放';

  /// 合并后台补页进行中 / 补页失败（失败保留已加载内容，选集区可重试）
  final mergeLoading = false.obs;
  final mergeFailed = false.obs;

  /// 下一个待拉页（失败不推进，重试从失败页续拉）
  int _mergeNextPage = 1;
  bool _mergeHasMore = true;
  bool _mergeTruncatedNotified = false;

  /// 补页代际：换片/换源/退出递增，旧回包直接丢弃
  int _mergeLoadGen = 0;

  /// 动态展示版本号：补页/元数据刷新后递增，驱动标题/封面/屏显更新
  final _displayTick = 0.obs;

  /// 单集播完但后续条目仍在补页：等待新条目到达后自动接着播
  bool _mergeAutoNextWaiting = false;

  /// 合并拉取护栏：翻页 / 条目双上限，防脏源死循环与超大列表卡顿
  static const int _mergeMaxPages = 20;
  static const int _mergeMaxEpisodes = 500;

  // 跳过片头/片尾（秒）：片记忆 > 全局默认 > 0
  int _headSkip = 0;
  int _tailSkip = 0;

  /// 跳过片头（秒），播放视图进度条区段用
  int get headSkip => _headSkip;

  /// 跳过片尾（秒），播放视图进度条区段用
  int get tailSkip => _tailSkip;

  void init(T4Site site, T4Vod input) {
    this.site = site;
    vod = input;
    client = T4Client(site);
    resolver = PlayResolver(client);
    // 主动进入观看 = 解除历史删除墓碑（播放中删除的影片不再被 record 复活）
    HistoryService.to.revive(site.key, input.vodId);
  }

  @override
  void onInit() {
    super.onInit();
    NetSpeedMonitor.start();
    BackgroundPlay.startIfEnabled();
    // 定时关闭服务回调注入（全局单例，DetailController 存续期间有效）：
    // pause/isPlaying 直接走当前内核实例（静态 currentKernel 只有 Exo
    // 赋值，MPV 走静态通道恒 null——真机实测到点暂停失效），
    // flush = 进度记录。注意不能用级联：..onPause = () => ... 的后续
    // 级联会被吃进闭包体
    sleepTimerService.onPause = () {
      player?.pause();
    };
    sleepTimerService.isPlaying = () =>
        player?.playerStatus.value.isPlaying ?? false;
    sleepTimerService.flushProgress = _record;
    final Object? raw = Get.arguments;
    final DetailArgs args;
    if (raw is DetailArgs) {
      args = raw;
    } else if (raw is T4Vod) {
      final cur = SiteController.to.current.value;
      args = DetailArgs(
        siteKey: cur?.key ?? '',
        vod: raw,
      );
    } else {
      loading.value = false;
      error.value = '参数错误';
      return;
    }
    final siteArg = SiteController.to.byKey(args.siteKey);
    if (siteArg == null) {
      loading.value = false;
      error.value = '源不存在或已被删除';
      return;
    }
    init(siteArg, args.vod);
    // 匿名统计埋点（DISCLAIMER.md §9.1）：一次整数比较，绝大多数情况立即返回
    // （services/media/traffic_stat.dart；失败静默、不阻塞交互）
    TrafficStat.onFeatureUse('#detail');
    // mergeList 合并上下文（docs/t4/MERGE-LIST-DESIGN.md §三）：入口 tid 优先，
    // 历史存档 mergeTid 兜底在 _fetchDetail 里补（历史页重进无入口 tid）
    _mergeTid = args.categoryTid;
    _mergeCategoryName = args.categoryName;
    _entryVodId = args.vod.vodId;
    _initialEpisode = args.initialEpisode;
    _presetEpisodes = args.presetEpisodes;
    // 自动全屏阅读触发（2026-10-13 推广到全部入口）：书架直点显式传入 ∨
    // 偏好开且源是小说/漫画类（resolveSourceKind ≠ video，图片源随漫画类）
    _autoReader = args.autoReader ||
        (Pref.readerAutoFullscreen &&
            resolveSourceKind(siteArg) != SourceKind.video);
    _freshStart = args.freshStart;
    _tabId = args.tabId;
    rxAutoReaderTransition.value = _autoReader;
    isFavorite.value = FavoriteService.to.isFav(site.key, vod.vodId);
    // 循环模式：用户显式选过存 playRepeatMode；从未设置则由旧全局开关推导
    final saved = Pref.playRepeatMode;
    repeatMode.value = saved >= 0
        ? PlayRepeatMode.values[saved.clamp(0, PlayRepeatMode.values.length - 1)]
        : (Pref.autoNextEpisode ? PlayRepeatMode.sequence : PlayRepeatMode.stop);
    // 源内动作条目（vod_tag=action，如设置中心的功能卡）不可播：不发
    // detail 请求（避免打在 action id 上，SOURCE-COMPAT #8）。转 action
    // 流程由 detail_page 兜底执行（openActionEntry），此处静默不置错误——
    // action 已全面支持，任何入口漏网到详情也应是「转正确页面」而非报错
    if (vod.isAction) {
      loading.value = false;
      return;
    }
    _fetchDetail();
  }

  /// 影片 id 的常见形态（纯数字 / URL / 播放串）→ 视为普通片，不再补发
  /// ac=action，避免普通源 detail 失败时多一次无谓请求与错误延迟。
  static bool _looksLikeMediaId(String id) {
    if (id.contains('http') || id.contains('/') || id.contains(r'$')) {
      return true;
    }
    return int.tryParse(id) != null;
  }

  /// 错误页「打开配置」按钮：强制再试一次动作兜底（跳过媒体 id 排除，
  /// toast/错误响应给可见反馈后返回列表，不再停在死错误页）。
  Future<void> openConfigAction() async {
    final ok = await _tryActionOnDetailFailure(force: true);
    if (!ok) SmartDialog.showToast('未能打开动作配置');
  }

  /// detail 落空后的动作兜底：疑似「源内动作」条目再试 ac=action 拉配置。
  /// 内联 JSON 形态通常已由 [T4Vod.isAction] 在 onInit 拦下；此处补一层，
  /// 防 hit 不到判定时仍能把配置渲染出来（绝不把整串 JSON 当动作名发源）。
  Future<bool> _tryActionOnDetailFailure({bool force = false}) async {
    final id = vod.vodId.trim();
    if (id.isEmpty) return false;
    if (id.startsWith('{')) {
      final cfg = ActionConfig.tryParse(id);
      if (cfg == null || cfg.raw.isEmpty) return false;
      _openActionPage(cfg);
      return true;
    }
    if (!force && vod.vodTag.trim().isEmpty && _looksLikeMediaId(id)) {
      return false;
    }
    try {
      // 详情误入的 action 卡片同属配置中心卡片来源：空响应视为正常，
      // 不弹「请先打开主界面」类提示。标题不再当第二个动作名重复回源。
      final ctx = cardContextOf(vod,
          origin: ActionOrigin.configCenterCard);
      final raw = await fetchActionConfig(client, id,
          origin: ActionOrigin.configCenterCard, context: ctx);
      final result = dispatchActionResult(ctx.relaxedEmpty
          ? normalizeActionResponseForOrigin(
              raw, origin: ActionOrigin.configCenterCard)
          : raw);
      switch (result) {
        case NextActionResult(:final config, :final toast):
          showActionToastForOrigin(toast,
              origin: ActionOrigin.configCenterCard);
          _openActionPage(config);
          return true;
        case SpecialResult(:final actionId, :final data, :final toast):
          showActionToastForOrigin(toast,
              origin: ActionOrigin.configCenterCard);
          final cfg = ActionConfig.fromJson(data);
          if (!cfg.isSpecial &&
              (cfg.type.isNotEmpty ||
                  cfg.option.isNotEmpty ||
                  cfg.input.isNotEmpty ||
                  cfg.title.isNotEmpty)) {
            _openActionPage(cfg);
            return true;
          }
          if (force) {
            SmartDialog.showToast('未知动作：$actionId');
            Get.back<void>();
            return true;
          }
        case ToastResult(:final text):
          if (force) {
            showActionToastForOrigin(text,
                origin: ActionOrigin.configCenterCard);
            Get.back<void>();
            return true;
          }
        case ErrorResult(:final text):
          if (force) {
            showActionToastForOrigin(text,
                origin: ActionOrigin.configCenterCard);
            Get.back<void>();
            return true;
          }
        default:
          break;
      }
    } on ActionRuntimeException catch (e) {
      logActionEvent('初始化等待', '失败 · $e · id=$id');
      if (force) SmartDialog.showToast('配置初始化失败：$e');
    } catch (_) {
      // 回源失败：保持原「获取详情失败」语义
    }
    return false;
  }

  /// offNamed 替换当前错误详情：返回键直接回来源列表，不留一层死页面
  void _openActionPage(ActionConfig config) {
    Get.offNamed(
      Routes.action,
      arguments: ActionPageArgs(
        site: site,
        config: config,
        fallbackName: vod.vodName,
        origin: ActionOrigin.configCenterCard,
      ),
      preventDuplicates: false,
    );
  }

  Future<void> _fetchDetail() async {
    loading.value = true;
    error.value = '';
    try {
      // 历史提前读：merge 源需先于并行拉取判定合并上下文（入口 tid 优先，
      // 历史存档 mergeTid 兜底——历史页重进无入口 tid；'' 为推荐流存档）
      final entryVod = vod;
      final history = HistoryService.to.get(site.key, entryVod.vodId);
      if (site.mergeList && _mergeTid == null && history != null) {
        final archived = history['mergeTid'] as String?;
        if (archived != null) _mergeTid = archived;
        // 线路名后缀随存档兜底（历史页重进无入口 categoryName）
        _mergeCategoryName ??= history['mergeCategoryName'] as String?;
      }
      final merging = site.mergeList && _mergeTid != null;
      final detail = _presetEpisodes && entryVod.lines.isNotEmpty
          ? entryVod
          : await client.detail(entryVod.vodId);
      if (detail == null) {
        // 配置中心类源：detail 为空也可能是「纯动作名」型动作条目（vod_tag
        // 缺失、vod_id 不是内联 JSON）。补一次 ac=action 拉配置，拿到可渲染
        // 配置就替换当前错误页为 action 页（图3 登录菜单效果），拿不到保持
        // 原「获取详情失败」语义（仅 NextActionResult 接管，toast/错误响应
        // 一律不吞普通源的失败错误）。
        if (await _tryActionOnDetailFailure()) {
          loading.value = false;
          return;
        }
        loading.value = false;
        error.value = '获取详情失败';
        return;
      }
      // 入口名兜底：push_agent 等源 detail 不回 vod_name，覆盖前保存
      // （推送内容实锤：不兜底则详情标题/历史记录片名空白）
      final entryName = entryVod.vodName;
      vod = detail.withPicFallback(entryVod.vodPic); // detail 缺图回退列表卡片图
      if (vod.vodName.isEmpty && entryName.isNotEmpty) {
        vod = vod.copyWith(vodName: entryName);
      }
      // freshStart 一次性消费：**先取局部再重置**（2026-09-23 无限续播实锤：
      // 原先重置在历史恢复判断之前，!_freshStart 恒 true，续播下一部的
      // 「恒第 1 集 0 秒」语义完全失效——每部都恢复到历史集+片尾进度，
      // 8 秒播完又跳下一部无限循环打转，源被打出 500）
      final freshStart = _freshStart;
      _freshStart = false;
      debugPrint('[DSDEBUG] detail-restore: freshStart=$freshStart '
          'history=${history != null} vodId=${vod.vodId}');
      // 索引先归零：换源场景旧源 lineIndex 残留会在单线路新源上越界
      // （lines[旧idx] RangeError → 整详情报错没法播，2026-09-19 todo4#12
      // 实锤根因）；merge 模式恒单线路同理吃残留
      lineIndex.value = 0;
      episodeIndex.value = 0;
      previewLine.value = -1; // 换源后查看态失效：选集区回到播放线路

      if (merging) {
        // 合并播放先播后补（docs/t4/MERGE-LIST-DESIGN.md）：入口条目（或
        // 历史恢复锚点）先播种成单条线路立即起播，后台分页渐进补页；
        // 不再阻塞等待全部页拉完再呈现
        final entryId = (_entryVodId ?? entryVod.vodId).trim();
        final archivedId = history?['mergeVodId'] as String?;
        final restoreId = !freshStart &&
                archivedId != null &&
                archivedId.trim().isNotEmpty
            ? archivedId.trim()
            : null;
        final list = MergePlayList(maxEpisodes: _mergeMaxEpisodes);
        if (restoreId != null && restoreId != entryId) {
          final histName = (history?['vodName'] as String? ?? '').trim();
          final histPic = (history?['vodPic'] as String? ?? '').trim();
          // 历史锚点：先播该条，后续分类页按源顺序插到它前后
          list
            ..seed(
              id: restoreId,
              meta: T4Vod(
                vodId: restoreId,
                vodName: histName,
                vodPic: histPic,
              ),
              fallbackName: histName,
            )
            ..markAnchor(restoreId);
        } else if (entryId.isNotEmpty) {
          final seedName = entryVod.vodName.trim().isNotEmpty
              ? entryVod.vodName
              : vod.vodName;
          final seedPic = entryVod.vodPic.trim().isNotEmpty
              ? entryVod.vodPic
              : vod.vodPic;
          // 入口条目也是锚点：分类页到达时插到其源顺序位置（点第 2 条
          // 时先播它，第 1 条到达插到前面，不破坏源顺序）
          list
            ..seed(
              id: entryId,
              meta: T4Vod(
                vodId: entryId,
                vodName: seedName,
                vodPic: seedPic,
              ),
              fallbackName: seedName,
            )
            ..markAnchor(entryId);
        }
        if (list.episodes.isNotEmpty) {
          _mergeMode = true;
          _mergeList = list;
          _mergePlayUrlCache.clear();
          _mergeLineName = _mergeLineLabel();
          _mergeNextPage = 1;
          _mergeHasMore = true;
          _mergeTruncatedNotified = false;
          _mergeAutoNextWaiting = false;
          mergeFailed.value = false;
          mergeLoading.value = true;
          _displayTick.value++;
          lines.value = [
            T4PlayLine(name: _mergeLineName, episodes: list.episodes),
          ];
        } else {
          // 异常源连入口 id 都为空：静默降级普通详情
          _mergeMode = false;
          _clearMergeRuntime();
          lines.value = detail.lines;
        }
      } else {
        // 普通源 / 无分类上下文（搜索、收藏等入口）：原样单集详情
        _mergeMode = false;
        _mergeTid = null;
        _clearMergeRuntime();
        lines.value = detail.lines;
      }
      loading.value = false;
      if (lines.isEmpty) {
        error.value = '该影片没有可播放的线路';
        return;
      }
      // 恢复历史进度（线路/集数/位置）+ 跳过片头片尾记忆。
      var pos = 0;
      // Web initialEpisode 优先（fm.vodInline mark 映射，Web 源设计 §14.2）：
      // 页面推列表时点开的那集就是目标集——压过历史恢复（mark 语义即
      // 「播这集」，历史锚定的是旧列表）
      final initEp = _initialEpisode;
      if (initEp != null && initEp.isNotEmpty) {
        final eps = lines.first.episodes;
        final hit = eps.indexWhere((e) => e.name == initEp);
        episodeIndex.value = hit < 0 ? 0 : hit;
      } else if (!freshStart && history != null) {
        lineIndex.value =
            (history['lineIndex'] as int? ?? 0).clamp(0, lines.length - 1);
        final eps = lines[lineIndex.value].episodes;
        // merge 模式优先按 mergeVodId 锚定索引（源列表更新导致位置漂移
        // 也不怕错位，vodId 是稳定锚点），miss 回退 episodeIndex
        var idx = -1;
        if (_mergeMode) {
          final mergeVodId = history['mergeVodId'] as String?;
          if (mergeVodId != null && mergeVodId.isNotEmpty) {
            idx = eps.indexWhere((e) => e.url == mergeVodId);
          }
        }
        if (idx < 0) {
          idx = (history['episodeIndex'] as int? ?? 0)
              .clamp(0, eps.isEmpty ? 0 : eps.length - 1);
        }
        episodeIndex.value = idx;
        pos = history['position'] as int? ?? 0;
      } else if (!freshStart && _mergeMode) {
        // 无历史：默认选中被点条目（miss 回退第 1 条）
        final eps = lines.first.episodes;
        final hit = _entryVodId == null
            ? -1
            : eps.indexWhere((e) => e.url == _entryVodId);
        episodeIndex.value = hit < 0 ? 0 : hit;
      }
      _loadSkipMemory(history);
      playEpisode(lineIndex.value, episodeIndex.value, seekSeconds: pos);
      if (_mergeMode) _startMergeLoad();
    } catch (e) {
      loading.value = false;
      error.value = '加载失败：$e';
    }
  }

  /// 片记忆 > 全局默认 > 0
  void _loadSkipMemory(Map<String, dynamic>? history) {
    _headSkip = history?['headSkip'] as int? ?? Pref.skipHeadSeconds;
    _tailSkip = history?['tailSkip'] as int? ?? Pref.skipTailSeconds;
  }

  String _mergeLineLabel() {
    final suffix = _mergeCategoryName?.trim() ?? '';
    return suffix.isEmpty ? '合并播放' : '合并播放-$suffix';
  }

  /// 清理合并播放运行时态（不区分是否处于合并模式）
  void _clearMergeRuntime() {
    _mergeList = null;
    _mergePlayUrlCache.clear();
    mergeLoading.value = false;
    mergeFailed.value = false;
    _mergeNextPage = 1;
    _mergeHasMore = true;
    _mergeTruncatedNotified = false;
    _mergeAutoNextWaiting = false;
    _mergeLineName = '合并播放';
    _displayTick.value++;
  }

  /// 启动后台渐进补页（先播后补）
  void _startMergeLoad() {
    final gen = ++_mergeLoadGen;
    _mergeAutoNextWaiting = false;
    mergeFailed.value = false;
    mergeLoading.value = true;
    unawaited(_pumpMergePages(gen));
  }

  /// 补页失败后从失败页续拉（保留已加载内容）
  void retryMergeLoad() {
    if (!_mergeMode || mergeLoading.value || _mergeList == null) return;
    if (!mergeFailed.value && !_mergeHasMore) return;
    mergeFailed.value = false;
    mergeLoading.value = true;
    final gen = ++_mergeLoadGen;
    unawaited(_pumpMergePages(gen));
  }

  /// 按源顺序逐页拉取分类列表并追加到合并线路：
  /// 最多 [_mergeMaxPages] 页 / [_mergeMaxEpisodes] 条；失败保留已加载内容并
  /// 置 [mergeFailed]（[_mergeNextPage] 不推进，重试从失败页继续）；
  /// 代际变化/页面关闭后旧回包直接丢弃。
  Future<void> _pumpMergePages(int gen) async {
    final tid = _mergeTid;
    final list = _mergeList;
    if (tid == null || list == null || !_mergeMode) {
      if (gen == _mergeLoadGen) mergeLoading.value = false;
      return;
    }
    mergeLoading.value = true;
    try {
      while (gen == _mergeLoadGen && !_closed && _mergeHasMore) {
        if (list.isFull) {
          _mergeHasMore = false;
          _notifyMergeTruncated();
          break;
        }
        if (_mergeNextPage > _mergeMaxPages) {
          _mergeHasMore = false;
          break;
        }
        final pageNo = _mergeNextPage;
        final page = await client.category(tid: tid, pg: pageNo);
        if (gen != _mergeLoadGen || _closed) return;
        _mergeNextPage = pageNo + 1;
        final eps = list.episodes;
        final curIdx = episodeIndex.value;
        final currentId =
            curIdx >= 0 && curIdx < eps.length ? eps[curIdx].url : null;
        final beforeIds = <String>{for (final e in eps) e.url};
        final result = list.appendItems(page.list);
        if (result.changed) {
          lines.refresh();
          _displayTick.value++;
          // 锚点重排/插入后按当前条目 id 重定位索引（保持播放对象不漂移）
          if (currentId != null) {
            final newIdx = list.indexOfId(currentId);
            if (newIdx >= 0 && newIdx != episodeIndex.value) {
              episodeIndex.value = newIdx;
              _prefetched = null;
              _prefetchKey = null;
            }
          }
          if (result.added > 0) {
            final addedIndices = <int>[];
            for (var i = 0; i < list.episodes.length; i++) {
              if (!beforeIds.contains(list.episodes[i].url)) {
                addedIndices.add(i);
              }
            }
            _notifyMusicMergeAppendIndices(addedIndices);
            _resumeMergeAutoNext();
          }
        }
        if (list.isFull) {
          _mergeHasMore = false;
          _notifyMergeTruncated();
        } else if (!page.hasNext) {
          _mergeHasMore = false;
        }
      }
      if (gen != _mergeLoadGen || _closed) return;
      mergeLoading.value = false;
      _resumeMergeAutoNext();
    } catch (_) {
      if (gen != _mergeLoadGen || _closed) return;
      mergeLoading.value = false;
      mergeFailed.value = true;
      _resumeMergeAutoNext();
    }
  }

  void _notifyMergeTruncated() {
    if (_mergeTruncatedNotified) return;
    _mergeTruncatedNotified = true;
    if ((_mergeList?.episodes.length ?? 0) >= _mergeMaxEpisodes) {
      SmartDialog.showToast('已合并前 $_mergeMaxEpisodes 条');
    }
  }

  /// 合并补页到达新条目：音乐接管态下只追加当前条目之后的待播曲目，
  /// 不重播/不打乱队列
  void _notifyMusicMergeAppendIndices(List<int> indices) {
    if (!_musicTakeoverDone || !audioTakeover.value) return;
    if (!Get.isRegistered<MusicController>()) return;
    if (lines.isEmpty) return;
    final eps = lines.first.episodes;
    final cur = episodeIndex.value;
    final future = indices
        .where((i) => i > cur && i >= 0 && i < eps.length)
        .toList()
      ..sort();
    if (future.isEmpty) return;
    final mc = MusicController.to;
    int? runStart;
    int? runEnd;
    void flush() {
      if (runStart == null || runEnd == null) return;
      mc.appendMergedEpisodes(
        site: site,
        vod: vod,
        episodes: eps,
        fromIndex: runStart!,
        toIndex: runEnd!,
        lineName: lines.first.name,
      );
      runStart = null;
      runEnd = null;
    }

    for (final i in future) {
      if (runStart == null) {
        runStart = i;
        runEnd = i + 1;
      } else if (i == runEnd) {
        runEnd = i + 1;
      } else {
        flush();
        runStart = i;
        runEnd = i + 1;
      }
    }
    flush();
  }

  /// 单集播完时后续条目仍在补页：新条目到达后自动接着播；补页结束仍无
  /// 后继时按原循环/播完语义收尾
  void _resumeMergeAutoNext() {
    if (!_mergeAutoNextWaiting || _closed) return;
    if (!_mergeMode || lines.isEmpty) {
      _mergeAutoNextWaiting = false;
      return;
    }
    final next = _seqNeighbor(1);
    if (next != null) {
      _mergeAutoNextWaiting = false;
      SmartDialog.showToast('已自动连播下一集');
      playEpisode(lineIndex.value, next);
      return;
    }
    if (mergeLoading.value && !mergeFailed.value && _mergeHasMore) return;
    _mergeAutoNextWaiting = false;
    _autoNextCounting = false;
    if (mergeFailed.value) {
      SmartDialog.showToast('后续条目加载失败，可在选集区重试');
      _musicVideoStopped();
      _maybeAutoNextVod();
      return;
    }
    if (repeatMode.value == PlayRepeatMode.listLoop && playSequence().isNotEmpty) {
      SmartDialog.showToast('列表循环，从头播放');
      playEpisode(lineIndex.value, playSequence().first);
      return;
    }
    SmartDialog.showToast('播放完毕');
    _musicVideoStopped();
    _maybeAutoNextVod();
  }

  /// merge 集 → 真实播放目标（结果按合并列表索引缓存：切回已看集不再
  /// 重复 detail 请求）。detail 失败/全空线路返回 null（调用方提示换集）
  Future<({String url, String flag})?> _resolveMergePlayUrl(
    int episode, {
    T4Episode? ep,
  }) async {
    final eps = lines[lineIndex.value].episodes;
    final targetEp =
        ep ?? (episode >= 0 && episode < eps.length ? eps[episode] : null);
    if (targetEp == null) return null;
    final vodId = targetEp.url;
    final cached = _mergePlayUrlCache[vodId];
    if (cached != null) return cached;
    final d = await client.detail(vodId);
    final target = d == null ? null : mergedPlayTarget(d);
    if (target == null || target.url.isEmpty) return null;
    _mergePlayUrlCache[vodId] = target;
    return target;
  }

  /// 预解析下一集缓存（移植老三影视 drama_page 的预取思路）：本集开播后
  /// 提前请求下一集解析接口，切集命中时跳过 resolver.resolve 省解析等待。
  /// 仅缓存直连型结果——嗅探型要开 WebView 无法后台预取
  T4PlayResult? _prefetched;
  String? _prefetchKey;

  Future<void> _prefetchNext() async {
    if (!Pref.preloadNextEpisode) return; // 开关关闭：不预取，也自然不命中
    final next = _seqNeighbor(1);
    if (next == null || lineIndex.value >= lines.length) return;
    final key = '${lineIndex.value}:$next';
    if (key == _prefetchKey) return;
    try {
      final line = lines[lineIndex.value];
      var playUrl = line.episodes[next].url;
      var playFlag = line.name;
      // merge 线路：下一集同样先前置换真（缓存命中则零开销）
      if (_mergeMode) {
        final real = await _resolveMergePlayUrl(next);
        if (real == null) return;
        playUrl = real.url;
        playFlag = real.flag;
      }
      // 预取是后台动作，预算可比前台起播更紧：本地引擎源仍跟档位走
      //（档位是用户对「等源多久」的显式选择，后台预取不该偷偷截断它）
      final result = await LocalSourceLimits.runForSite(
        site,
        resolver.resolve(
          playUrl: playUrl,
          flag: playFlag,
          panEpisodeIndex: next,
          panEpisodeName: line.episodes[next].name,
        ),
        'play',
        httpFallback: const Duration(seconds: 20),
      );
      // 嗅探型（parse=1 页面地址 / 非 http 源内标识）后台做不了，不缓存
      if (result.type == PlayType.sniff ||
          (result.type == PlayType.direct &&
              !result.url.startsWith('http') &&
              result.qualities.isEmpty)) {
        return;
      }
      _prefetched = result;
      _prefetchKey = key;
    } catch (_) {
      // 预取失败静默：真切到该集时走正常解析
    }
  }

  Future<void> playEpisode(
    int line,
    int episode, {
    int seekSeconds = 0,
    bool keepPosition = false,
  }) async {
    // 点集入口必留 info 行（debugPrint 在 release 被级别下限挡掉，
    // 上一轮真机日志整段无 play 行无法判型，2026-12-29）
    LogBus.instance.log(LogLevel.info, 'play',
        '${site.name} · 点集 line=$line ep=$episode seek=$seekSeconds');
    if (line >= lines.length) return;
    final episodes = lines[line].episodes;
    if (episode >= episodes.length) return;
    // 匿名统计埋点（DISCLAIMER.md §9.1）：起播=「进详情→播放」主路径的真实
    // 第二行为（services/media/traffic_stat.dart）
    TrafficStat.onFeatureUse('#play');
    lineIndex.value = line;
    episodeIndex.value = episode;
    // 播放动作收口查看态：选集区跳回播放线路
    previewLine.value = -1;
    _mergeAutoNextWaiting = false;
    // 投屏会话接管（DLNA-CAST §6「重进同片投屏钮仍高亮」）：会话是别的
    // 实例留下的、投的还是本片 → 接管（owner 换本实例），本地不起播
    // （电视继续播），播放区显示投屏占位；此后切集走正常编排（换投）。
    // 必须在 _switching=true 之前拦截，防编排标志残留
    if (CastService.to.active &&
        !identical(CastService.to.owner, this) &&
        CastService.to.castVodId == vod.vodId) {
      CastService.to.owner = this;
      castTakeover.value = true;
      resolving.value = false;
      playing.value = false;
      SmartDialog.showToast(
          '该影片正在投屏到 ${CastService.to.device.value?.name ?? '设备'}');
      return;
    }
    final ep = episodes[episode];
    _autoNextCounting = false;
    // 在飞 watchdog 取消 + 降级预算复位：新一轮编排绝不继承旧轮降级态
    //（§5.2-5：降级机制不得成为新的竞态源）
    _disarmFirstFrameWatch();
    _degradeExhausted = false;
    // 切集编排起点：旧内核的迟到 completed/position 事件从此刻起丢弃
    //（详见 _switching 字段注释； finally 收口清除，覆盖全部提前返回路径）
    _switching = true;
    // 字幕清理（SUBTITLE-DESIGN.md §4.5）：换集/换源/换线路统一清外挂
    _clearSubtitleForNewEpisode();
    // 播放链路归因 + 解析耗时计量（审计 play.start 用）
    LogBus.instance.beginTrace('play.start');
    final sw = Stopwatch()..start();
    // 新一轮播放使进行中的旧解析编排过期（解析中切换解析器/切集防竞态）
    final seq = ++_playSeq;
    // 控制栏手选解析器（D6）：单跑语义，取用即清（resolve 非 jx 时自然丢弃）
    final manualParserId = _manualParserId;
    _manualParserId = null;

    // 跳过片头：历史进度未越过片头（< headSkip+5）才生效，取大者防回看被跳
    if (_headSkip > 0 && !keepPosition && seekSeconds < _headSkip + 5) {
      seekSeconds = math.max(seekSeconds, _headSkip);
    }

    // 提前创建内核（2026-09-12 播放器机制优化）：视频源点选集即挂载播放
    // 视图——嗅探/解析中控制栏可正常唤起（旧实现整个播放区被 loading 容器
    // 替换，手势层一起消失）。阅读源豁免（novel/comic 不创建内核）
    resolveStage.value = ResolveStage.fetching;
    playedViaParser.value = false; // 每集重置：直链/嗅探集不该显示解析入口
    activeParse.value = null; // 在用解析每集重置（弹窗展示态）
    tryingParse.value = null; // 尝试中解析每集重置（弹窗诊断态）
    currentParseUrl.value = ''; // jx 待解析 url 每集重置（弹窗两行门控）
    isJxEpisode.value = false; // jx 类标记每集重置（_playJxResult 重新置真）
    _proxyFallbackDone = false; // 代理回退每集一次
    _fastPlayFallback = null;
    _userWantsPlaying = true;
    _musicTakeoverDone = false; // 音乐接管每集一次（分流/兜底共用）
    audioTakeover.value = false; // 播放区封面态每集重置（音乐接管后置真）
    castTakeover.value = false; // 投屏占位态每集重置（换投/本地起播后按需置真）
    if (resolveSourceKind(site) == SourceKind.video) {
      await ensureLiveKernel(); // 死实例（切内核 release 窗口）检测重建
    }
    // 内核创建窗口可慢（插件 dlopen），用户在此窗口退出则链路就地中止
    if (_closed) return;
    resolving.value = true;
    playing.value = true;
    try {
      // merge 线路前置换真（docs/t4/MERGE-LIST-DESIGN.md §三）：episode.url
      // 暂存条目 vodId，先 detail 取首个非空线路第一集（url+线路名 flag）；
      // 换真后直链/嗅探/解析（jx）/push 链路与普通源完全同路径，零改写
      var playUrl = ep.url;
      var playFlag = lines[line].name;
      if (_mergeMode) {
        try {
          final real = await _resolveMergePlayUrl(episode, ep: ep);
          if (real == null) {
            resolving.value = false;
            playing.value = false;
            SmartDialog.showToast('该集获取播放地址失败，可换其他集');
            return;
          }
          playUrl = real.url;
          playFlag = real.flag;
        } catch (_) {
          resolving.value = false;
          playing.value = false;
          SmartDialog.showToast('该集获取播放地址失败，可换其他集');
          return;
        }
      }
      // 命中预解析缓存（_prefetchNext 预取的下一集）直接跳过解析接口
      final prefetchKey = '$line:$episode';
      var result = _prefetchKey == prefetchKey && _prefetched != null
          ? _prefetched!
          // 整体解析超时（2026-10-17 本地源限速全局生效）：本地引擎源
          // （py/qjs/dr3）按档位表裁决——「无限制」档下用户明确选择了等
          // 源自然跑完，这里再用 20s 硬超时就是偷偷截断；HTTP 源（t4/cms）
          // 仍是 20s 快速失败（部分源上游解析接口挂 60-90s，dio 自身
          // 30s×重试会让页面无限转圈）
          : await LocalSourceLimits.runForSite(
              site,
              resolver.resolve(
                playUrl: playUrl,
                flag: playFlag,
                panEpisodeIndex: episode,
                panEpisodeName: ep.name,
                vodId: vod.vodId,
              ),
              'play',
              httpFallback: const Duration(seconds: 20),
            );
      // 解析窗口（最长 20s）是快进快出退出的高发段：迟到结果不再起播
      if (_closed) return;
      _prefetched = null;
      _prefetchKey = null;

      // 嗅探：parse=1 页面地址、或直链解析后仍非 http 的源内标识（如 co_xxx）
      if (result.type == PlayType.sniff ||
          (result.type == PlayType.direct &&
              !result.url.startsWith('http') &&
              result.qualities.isEmpty)) {
        resolveStage.value = ResolveStage.sniff;
        final outcome = await SniffRunner.webSniff(
          result.url.isEmpty ? playUrl : result.url,
          timeoutMs: Pref.snifferTimeoutMs,
          siteKey: site.key,
          headers: result.headers,
        );
        if (outcome?.isHit == true) {
          result = PlayResolver.applyPlayRewrites(
            T4PlayResult(
              type: PlayType.direct,
              url: outcome!.url!,
              // 嗅探 referer 合并（pup-sniffer 同款：候选流 Referer=发起
              // 请求的播放页，防盗链流命中后直接可播）。大小写感知：源侧
              // 已下发任意大小写形态的 Referer 时不注入（防双重头，
              // resolvePlayHeaders 总闸另有归一兜底）
              headers: mergeSniffHeaders(result.headers, outcome.headers),
              danmakuUrl: result.danmakuUrl,
              danmakuSpec: result.danmakuSpec,
              // 嗅探只换 url，源侧下发的字幕轨照常携带（丢 subs 是
              // 「嗅探型源协议字幕不生效」缺口，全引擎字幕覆盖补齐）
              subs: result.subs,
            ),
            site.api,
          );
        } else if (outcome?.switchLine == true) {
          resolving.value = false;
          _switchToNextLineOrToast();
          return;
        } else if (!result.url.startsWith('http')) {
          // co@ 等非 http 标识嗅探失败 → 经 push_agent 兜底一次（docs/t4/PUSH-PROTOCOL.md）。
          // 源 ac=play 返回空 url 时（2026-12-29 真机：配置中心未登录，
          // jar 只 toast 不给地址）改用集地址本身兜底——集地址可能是
          // 分享链接/编码串，push_agent 与内置网盘识别都还有机会；
          // 包空串 push:// 只会白跑一趟 detail。
          try {
            final pushContent =
                result.url.isNotEmpty ? result.url : playUrl;
            final pushed = await resolver.resolvePush(
              'push://$pushContent',
              panEpisodeIndex: episode,
              panEpisodeName: ep.name,
              vodId: vod.vodId,
              flag: playFlag,
              multiForm: true,
            );
            if (pushed != null) {
              result = pushed;
            }
          } on PushAgentMissingException catch (e) {
            resolving.value = false;
            // 识别到网盘分享但内置网盘没接管成（未登录/驱动未装/开关
            // 关）：明说原因 + 跳网盘管理，不只剩源的配置中心提示
            final guidance = PanPlayFirst.instance.takeGuidance();
            if (guidance != null) {
              SmartDialog.showToast(guidance.message);
              Get.toNamed(Routes.panManage);
            } else {
              SmartDialog.showToast(
                  e.message == '该源使用了推送协议，请在接口中提供 push_agent 源'
                      ? '暂不支持该链接'
                      : e.message);
            }
            return;
          } catch (_) {
            resolving.value = false;
            SmartDialog.showToast('暂不支持该链接');
            return;
          }
        }
      }

      // 嗅探窗口同样可长（WebView 加载页面）：结果归属时已退出/已换轮
      // 则中止——过期轮次不写 result（防旧轮产物覆盖新轮）
      if (_closed || seq != _playSeq) return;
      currentPlayResult.value = result;
      _resultGen = seq;

      // 阅读协议分派（docs/reader/READER-DESIGN.md §3.1）：novel/pics 不创建内核，
      // 内容交 detail 域 ReaderController（内嵌视图替换播放区）
      if (result.type == PlayType.novel || result.type == PlayType.pics) {
        resolving.value = false;
        playing.value = false;
        final reader = Get.isRegistered<ReaderController>()
            ? Get.find<ReaderController>()
            : null;
        if (reader == null) {
          SmartDialog.showToast('阅读器不可用');
          return; // 过渡态由 finally 兜底解除
        }
        // 章内进度恢复（旧记录缺字段按 0）：**仅当解析章 == 历史记录章**
        // 才生效——进详情按历史自动恢复时二者相等（回到上次位置）；
        // 用户从选集板切到其他章时必须从头，否则上一章的页码/滚动比例
        // 会被带进新章（实锤：切选集新章从 33/58 开始）。
        // 阅读器内翻章走 ReaderController.openChapter，自带清零，不经此路。
        final history = HistoryService.to.get(site.key, vod.vodId);
        final sameChapter = history != null &&
            (history['episodeIndex'] as int? ?? -1) == episode;
        reader
          ..novelScrollRatio = sameChapter
                ? ((history['readerScrollRatio'] as num?)?.toDouble() ?? 0)
                : 0
          ..comicPage =
              sameChapter ? ((history['readerPage'] as int?) ?? 0) : 0
          ..accept(result);
        // 自动全屏阅读：解析出阅读内容即自动进全屏阅读路由（等价替用户点
        // 「沉浸阅读」）。**只触发一次**（跳转即复位 _autoReader，2026-10-13
        // 用户拍板）：返回详情后点选集是「窗口内嵌预览/换章」意图，不再
        // 强跳全屏——想再全屏点「沉浸阅读」入口即可
        if (_autoReader) {
          // 过渡态结束：跳转发起即置 false，让正文渲染逻辑恢复正常
          // （用户从阅读返回时详情数据已就绪，直接看到详情页而非纯色底）
          _autoReader = false;
          rxAutoReaderTransition.value = false;
          Get.toNamed(Routes.reader);
        }
        return;
      }

      // 弹幕：切集/换源 clear + 重载（清三件套须在音乐接管 return 之前，
      // 防上一集弹幕残留到封面态）。装载点在各视频分派分支内——音乐接管
      // 不碰弹幕（2026-09-22 实锤：音乐播放曾误触发接口匹配）
      stopLiveDanmaku(); // 实时订阅随集停（新集起播再按描述符重建）
      danmaku.clear();
      danmakuHasItems.value = false;
      danmakuCandidates.clear();
      if (result.type == PlayType.direct && result.url.isNotEmpty) {
        // 音乐播放器单点分流（docs/music/MUSIC-PLAYER-DESIGN.md §四）：开关开且
        // 产物为音频直链 → MusicController 接管（整季懒解析入队），不创建
        // 视频内核。分流判定收口此处，禁止散落选集面板/列表入口
        if (await _tryMusicTakeover(result)) return;
        _startDanmakuLoad(result);
        // 视频内容才创建内核（阅读源预判豁免，docs/reader/READER-DESIGN.md §3.6）
        final plPlayer = await ensureLiveKernel(result: result);
        qualityIndex.value = 0;
        await _startPlay(
          qualityUrlOf(result),
          result.headers,
          seekSeconds: keepPosition ? plPlayer.position.value : seekSeconds,
        );
        Audit.log('play.start',
            target: '${site.name}·${vod.vodName} ${ep.name}',
            after: {'resolve': '${sw.elapsedMilliseconds}ms'});
        unawaited(_prefetchNext());
      } else if (result.type == PlayType.parse && result.parseUrl != null) {
        _startDanmakuLoad(result);
        await _playJxResult(
          result,
          seq: seq,
          manualParserId: manualParserId,
          keepPosition: keepPosition,
          seekSeconds: seekSeconds,
        );
      } else {
        resolving.value = false;
        // 网盘引导优先于泛化文案：识别到分享没接管成 / 分享根本
        // 没到壳子手里时明说原因 + 跳网盘管理（此前只有嗅探 push
        // 分支取引导，结果形态不进该分支时引导永不触发）
        final guidance = PanPlayFirst.instance.takeGuidance();
        LogBus.instance.log(LogLevel.warn, 'play',
            '${site.name} · 播放链最终失败 type=${result.type} '
            'url形态 ${PanPlayFirst.describeShape(result.url)} '
            '引导=${guidance?.message ?? '无'}');
        if (guidance != null) {
          SmartDialog.showToast(guidance.message);
          Get.toNamed(Routes.panManage);
        } else {
          SmartDialog.showToast(
            result.type == PlayType.sniff
                ? '嗅探失败：该源需网页播放，可尝试换线路或换源'
                : '未获取到有效播放地址，可尝试换线路',
          );
        }
      }
    } catch (e) {
      resolving.value = false;
      if (e is PushAgentMissingException) {
        final guidance = PanPlayFirst.instance.takeGuidance();
        LogBus.instance.log(LogLevel.warn, 'play',
            '${site.name} · 播放链推送兜底失败 ${e.message} '
            '引导=${guidance?.message ?? '无'}');
        if (guidance != null) {
          SmartDialog.showToast(guidance.message);
          Get.toNamed(Routes.panManage);
        } else {
          SmartDialog.showToast(e.message);
        }
      } else if (e is TimeoutException) {
        SmartDialog.showToast('解析超时，该源响应过慢，可重试或切换线路/源');
      } else {
        SmartDialog.showToast('播放失败：$e');
        if (Pref.proxyPlayEnabled) {
          SmartDialog.showToast('代理不可用，可关闭代理播放');
        }
      }
    } finally {
      // 编排终局（新源已接管或失败返回）恢复事件处理。正常路径此时
      // _startPlay 已完成、监听器已重绑到新源；解析失败路径也必须清，
      // 否则状态机永久短路（后续手动切集播完不再连播）。
      // 代际守卫：本编排已被更新的切集取代（seq 过期）时不清——快速连点
      // 切集下旧编排的 finally 晚于新编排启动执行，抢先清会重开事件窗口
      if (seq == _playSeq) _switching = false;
      // 过渡态兜底（书架入口）：编排结束仍未跳走 = 解析失败/被换线路拦下/
      // 源类型不是阅读 —— 必须解除，否则详情页停在纯色底空转。
      // 成功跳转的路径已在跳转前置 false（幂等，重复置无副作用）；
      // 代际守卫同样适用：过期编排不得解除新一代的过渡态。
      if (seq == _playSeq && rxAutoReaderTransition.value) {
        rxAutoReaderTransition.value = false;
      }
    }
  }

  /// 控制栏手选解析器待消费 id（switchParser 置入，playEpisode 取用即清）
  String? _manualParserId;

  /// 播放代际号：每次 playEpisode 递增。解析中用户切换解析器/切集会重入
  /// playEpisode，旧编排的迟到结果按 seq 过期丢弃（防旧解析抢内核双开播）
  int _playSeq = 0;

  /// 当前 [currentPlayResult] 的归属代际（2026-10-17 切内核竞态根修）：
  /// result 赋值时记 `_playSeq`，换片清 -1。切内核据此判断 result 是否
  /// 属当前轮——属当前轮走「同源续播」快路径；换集/解析/嗅探编排进行中
  /// （result 还是上一集的）走「重走当前集完整编排」，防旧集起播覆盖
  int _resultGen = -1;

  // ---- 首帧 watchdog 与静默降级状态机（HARMONY-DIAG-DESIGN §5，宿主编排层，
  //      播放逻辑不进内核基类以下）----
  /// 首帧 watchdog：_startPlay 完成后武装，12s 无首帧触发降级；playEpisode
  /// 重入即取消——在飞 watchdog 绝不跨轮存活（§5.2-5，降级自身不造竞态）
  Timer? _firstFrameWatch;

  /// 连续降级计数（出画即清零；≥2 停止，防降级风暴 §5.2-1）
  int _degradeCount = 0;

  /// 降级预算耗尽：已落 error 态呈 ErrorRetry，本轮不再重入
  bool _degradeExhausted = false;

  /// 最近一次 _startPlay 的 URL/headers（降级重试同 URL 复现用）
  String? _lastPlayUrl;
  Map<String, String> _lastPlayHeaders = const {};

  /// 投屏消费（docs/player/DLNA-CAST-DESIGN.md §3/§5）：最近一次起播的
  /// URL/headers——投屏只消费解析产物，与内核选择无关（勿动 play_resolver）
  String? get lastPlayUrl => _lastPlayUrl;
  Map<String, String> get lastPlayHeaders => _lastPlayHeaders;

  /// 播放区/详情标题跟随当前播放条目（合并模式取分类列表元数据）
  String get displayVodName {
    if (_mergeMode) {
      _displayTick.value;
      final id = _currentMergeVodId;
      if (id != null) {
        final n = _mergeList?.displayNameOfId(id)?.trim() ?? '';
        if (n.isNotEmpty) return n;
      }
      final fallback = _currentEpisodeName;
      if (fallback.isNotEmpty) return fallback;
    }
    return vod.vodName;
  }

  /// 海报/播放区封面跟随当前播放条目（分类列表原图，无图回退详情封面）
  String get displayVodPic {
    if (_mergeMode) {
      _displayTick.value;
      final id = _currentMergeVodId;
      if (id != null) {
        final pic = _mergeList?.displayPicOfId(id) ?? '';
        if (pic.isNotEmpty) return pic;
      }
    }
    return vod.vodPic;
  }

  String get _currentEpisodeName {
    if (lines.isEmpty) return '';
    final li = lineIndex.value;
    if (li < 0 || li >= lines.length) return '';
    final eps = lines[li].episodes;
    final ei = episodeIndex.value;
    if (ei < 0 || ei >= eps.length) return '';
    return eps[ei].name.trim();
  }

  /// 播放屏显标题：「片名 · 第 N 集」，随换集/合并条目切换动态更新
  String get osdTitle {
    final name = stripNameHtml(displayVodName);
    final hasEp = lines.isNotEmpty &&
        lineIndex.value >= 0 &&
        lineIndex.value < lines.length &&
        episodeIndex.value >= 0 &&
        episodeIndex.value < lines[lineIndex.value].episodes.length;
    return formatOsdEpisodeTitle(name, hasEp ? episodeIndex.value + 1 : null);
  }

  /// 投屏面板/设备显示标题（片名 · 集名）
  String get castDisplayTitle {
    _displayTick.value;
    final name = stripNameHtml(displayVodName);
    final line = lineIndex.value;
    if (line < 0 || line >= lines.length) return name;
    final eps = lines[line].episodes;
    final ep = episodeIndex.value;
    if (ep < 0 || ep >= eps.length) return name;
    if (_mergeMode) {
      return formatOsdEpisodeTitle(name, ep + 1);
    }
    return '$name · ${eps[ep].name}';
  }

  /// 武装首帧 watchdog：捕获当轮代际号，触发前二次校验（§5.2-5）
  void _armFirstFrameWatch() {
    _firstFrameWatch?.cancel();
    final seq = _playSeq;
    _firstFrameWatch = Timer(const Duration(seconds: 12), () {
      unawaited(_handlePlayStall(seq, '首帧超时12s'));
    });
  }

  void _disarmFirstFrameWatch() {
    _firstFrameWatch?.cancel();
    _firstFrameWatch = null;
  }

  /// watchdog 超时 / 内核显式 error 共同降级入口（§5.1 状态机，决策在
  /// degrade_policy 纯函数）。代际守卫：seq != _playSeq 直接放弃——解析
  /// 窗口内用户已切集/换解析器的，旧轮 watchdog 严禁抢占新轮内核（§5.2-5）
  Future<void> _handlePlayStall(int seq, String reason) async {
    // 页面已退出：不再 rebuild 内核/换内核/起播（onClose 与 watchdog 武装
    // 存在交错窗口，仅靠 disarm 不能全挡）
    if (_closed || seq != _playSeq) return;
    if (_switching || _degradeExhausted) return;
    final kernel = player;
    if (kernel == null) return;
    // 已出画判定补兜底（连播中断回归修复）：firstFrameAt 挂在 Exo 尺寸
    // 事件上，HLS 流尺寸可能迟到/恒 0x0 而画面正常（exo_kernel 内注释
    // 实锤的常态），单看它会把健康播放误判成静默挂起 → 误降级打断连播。
    // 位置在走即在播；真正起播挂死的视频位置恒 0。中途卡顿另有
    // _stallTicks/refreshPlayer 重试链兜底，不归 watchdog 管
    if (kernel.firstFrameAt != null || kernel.positionInMilliseconds > 0) {
      return;
    }
    // 代理断流/无首帧：先尝试回退一次直连（保留播放状态），成功则不再
    // 进入内核降级，避免代理故障被误判成解码故障
    if (_fastPlayFallback != null && _fallbackToDirectOnce()) return;
    final url = _lastPlayUrl;
    if (url == null) return;
    final kernelId = KernelId.parse(
        PlayDiag.current?.kernel ?? Pref.playerKernel.name);
    final sig = PlayDiag.sanitizeUrl(url);
    final action = degradeDecide(
      kernelId: kernelId,
      hwRenderOn: Pref.hwRender,
      // mpv 路径已可用（正在跑）；exo 路径才探测插件
      mpvAvailable: kernelId == KernelId.mpv ||
          await KernelPluginManager.ensureMpvLoaded() == null,
      degradeCount: _degradeCount,
      autoSwitchAllowed: Pref.autoSwitchKernel,
    );
    // 代际复检（§5.2-5）：ensureMpvLoaded 的 await 窗口内用户已切集/换
    // 解析器的，此轮降级整体作废——决策后必须复查才能执行
    if (seq != _playSeq) return;
    // 换内核快照（对齐控制栏 switchKernel resume 契约）：降级换面后
    // 原位续播不丢进度/倍速/全屏与方向。倍速取 basePlaybackSpeed：
    // 长按加压中降级，临时 3x 不能带进新内核
    final positionMs = kernel.positionInMilliseconds;
    final speed = kernel.basePlaybackSpeed;
    final wasFullScreen = kernel.isFullScreen.value;
    final wasVertical = kernel.isVertical.value;
    switch (action) {
      case DegradeAction.none:
        return;
      case DegradeAction.giveUp:
        PlayDiag.event('degrade.exhausted', '预算耗尽/不可降级');
        _surfaceDegradeFailure(
          kernel,
          Pref.autoSwitchKernel ? '连续降级仍无画面' : '播放失败（自动切换内核已关）',
        );
      case DegradeAction.hintExo:
        // D3：软解仍无首帧——不自动反向切 Exo（§5.2-1），提示用户
        PlayDiag.event('degrade.exhausted', 'mpv 软解仍无首帧');
        _surfaceDegradeFailure(kernel, '播放持续无画面，可切换 Exo 内核重试');
      case DegradeAction.softRebuild:
        // D1：硬解→软解重建（§5.1）。会话内记住该源须软解，重进免超时
        _degradeCount++;
        PlayDiag.event('degrade.trigger',
            'from=$kernelId reason=$reason count=$_degradeCount');
        PlayDiag.sessionEnd('timeout');
        _disarmFirstFrameWatch();
        PlayDiag.memoPut(sig, 'soft');
        await kernel.pause(notify: false);
        kernel.releasePlayCount();
        final fresh = await KernelFactory.rebuildSoftDecode();
        if (seq != _playSeq) return; // 重建窗口内已重入切集
        _restoreKernelViewState(fresh,
            wasFullScreen: wasFullScreen, wasVertical: wasVertical);
        player = fresh;
        // D6 设备级记忆登记（§5）：降级成功收口才计数，distinct 源去重
        PlayDiag.deviceMemoPut(sig);
        PlayDiag.preset('degrade.retry', 'D1 mpv硬解→软解 reason=$reason');
        await _startPlay(
          url,
          _lastPlayHeaders,
          seekSeconds: positionMs ~/ 1000,
          speed: speed,
          silent: true,
        );
        _armFirstFrameWatch();
      case DegradeAction.switchMpv:
        // D2：Exo→MPV 单向静默切换（§5.1）
        _degradeCount++;
        PlayDiag.event('degrade.trigger',
            'from=$kernelId reason=$reason count=$_degradeCount');
        PlayDiag.sessionEnd('timeout');
        _disarmFirstFrameWatch();
        final err = await KernelPluginManager.ensureMpvLoaded();
        if (err != null) {
          PlayDiag.event('degrade.exhausted', 'mpv 插件不可用: $err');
          _surfaceDegradeFailure(kernel, '播放失败，可安装 MPV 内核插件后重试');
          return;
        }
        if (seq != _playSeq) return; // 插件加载窗口内已重入切集
        PlayDiag.memoPut(sig, 'mpv');
        PlayDiag.preset('degrade.retry', 'D2 exo→mpv reason=$reason');
        await KernelSwitcher.switchKernel(
          current: kernel,
          target: KernelId.mpv,
          currentKey: KernelId.exo,
          // 静默降级不持久化：不改写用户的默认内核选择（本次混乱实锤：
          // 降级把用户设的 Exo 静默写成 MPV，重启后仍是 MPV）
          persistPref: false,
          resume: _kernelSwapResume(wasFullScreen, wasVertical),
        );
        if (seq != _playSeq) return; // 切换窗口内用户已重入切集
        // D6 设备级记忆登记（§5）：D2 切换收口才计数
        PlayDiag.deviceMemoPut(sig);
        SmartDialog.showToast('已切换兼容内核');
        await _startPlay(
          url,
          _lastPlayHeaders,
          seekSeconds: positionMs ~/ 1000,
          speed: speed,
          silent: true,
        );
        _armFirstFrameWatch();
    }
  }

  /// 换内核视图态回填（对齐控制栏 switchKernel resume 契约 §4.2）：全屏
  /// 标志先于 player 赋值落位——全屏路由页随 rxKernel 原位重建时直接按
  /// 全屏形态渲染，方向延续防竖屏源被误判横屏闪错
  void _restoreKernelViewState(
    PlayerKernel fresh, {
    required bool wasFullScreen,
    required bool wasVertical,
  }) {
    if (wasFullScreen) {
      fresh.isFullScreen.value = true;
      fresh.isVertical.value = wasVertical;
    }
  }

  /// 换内核换面回调（D2 降级 / memo 快路径同构上提，P2-2）：视图态回填 +
  /// player 换面；续播由调用方随后的 _startPlay 接管。
  Future<void> Function(PlayerKernel fresh) _kernelSwapResume(
          bool wasFullScreen, bool wasVertical) =>
      (fresh) async {
        _restoreKernelViewState(fresh,
            wasFullScreen: wasFullScreen, wasVertical: wasVertical);
        player = fresh;
      };

  /// 当前画质直链（qualities 空/越界回退 result.url）——起播/手动切内核/
  /// 播放链接弹窗/IDM 下载的统一取值口径（P2-2 上提，四处重复归一）
  String qualityUrlOf(T4PlayResult result) {
    final qs = result.qualities;
    if (qs.isEmpty) return result.url;
    return qs[qualityIndex.value.clamp(0, qs.length - 1)].url;
  }

  /// 批量下载直链解析（IDM+ url_list）：只解析用户勾选的 episodeIdxs
  /// （线路默认播放线路，可传查看线路——所见即所得）。逐集 resolve 只收
  /// direct http 直链（jx/嗅探集链接短期有效或非直链，跳过不阻塞），
  /// 与播放同路径 applyProxy 包代理（headers 编进 URL，IDM 直达实测可用）。
  /// onProgress(done,total) 报进度；cancelRequested 返回 true 时中止
  /// （已完成部分保留由调用方决定去向）。逐集 8s 超时快失败。
  Future<({List<String> urls, List<String> names, int skipped})>
      resolveDownloadUrls(
    List<int> episodeIdxs, {
    int? line,
    void Function(int done, int total)? onProgress,
    bool Function()? cancelRequested,
  }) async {
    final urls = <String>[];
    final names = <String>[];
    var skipped = 0;
    if (lines.isEmpty || episodeIdxs.isEmpty) {
      return (urls: urls, names: names, skipped: skipped);
    }
    final lineIdx = (line ?? lineIndex.value).clamp(0, lines.length - 1);
    final playLine = lines[lineIdx];
    final eps = playLine.episodes;
    for (var k = 0; k < episodeIdxs.length; k++) {
      final i = episodeIdxs[k];
      if (cancelRequested?.call() == true) break;
      if (i < 0 || i >= eps.length) {
        skipped++;
        onProgress?.call(k + 1, episodeIdxs.length);
        continue;
      }
      var playUrl = eps[i].url;
      // flag 与 playEpisode 同口径：merge 线路换真 flag（按 flag 路由的源
      // 如 DS音乐不带真 flag 会拿到不同结果），普通源 = 线路名
      var playFlag = playLine.name;
      if (_mergeMode) {
        try {
          final real = await _resolveMergePlayUrl(i);
          if (real == null) {
            skipped++;
            onProgress?.call(k + 1, episodeIdxs.length);
            continue;
          }
          playUrl = real.url;
          playFlag = real.flag;
        } catch (_) {
          skipped++;
          onProgress?.call(k + 1, episodeIdxs.length);
          continue;
        }
      }
      try {
        // 批量导链：本地引擎源跟「本地源限速」档位（无限制档不截断，
        // 用户取消按钮是唯一出口）；HTTP 源保持 8s 快失败——整批几十集，
        // 单集慢拖住全部没有意义
        final result = await LocalSourceLimits.runForSite(
          site,
          resolver.resolve(
            playUrl: playUrl,
            flag: playFlag,
            panEpisodeIndex: i,
            panEpisodeName: eps[i].name,
          ),
          'play',
          httpFallback: const Duration(seconds: 8),
        );
        var url = result.url;
        if (result.qualities.isNotEmpty) url = result.qualities.first.url;
        if (result.type == PlayType.direct && url.startsWith('http')) {
          // 下载链路仅 applyProxy 不套 applyFixAd（FIXAD-M3U8-DESIGN）：
          // IDM+ 对清单的消费行为不可控，下载场景保持代理模板口径
          final proxied = PlayResolver.applyProxy(
            T4PlayResult(
              type: PlayType.direct,
              url: url,
              headers: result.headers,
            ),
            site.api,
          );
          urls.add(proxied.url);
          names.add(IdmDownloader.buildFilename(
                vodName: vod.vodName,
                epName: eps[i].name,
                url: proxied.url,
              ) ??
              '第${i + 1}集');
        } else {
          skipped++;
        }
      } catch (_) {
        skipped++;
      }
      onProgress?.call(k + 1, episodeIdxs.length);
    }
    return (urls: urls, names: names, skipped: skipped);
  }

  /// 换片/换源共用重置链（_playNextVod/_applySwitchedSite 近逐行重复上提，
  /// P2-2）：停播 + 清预取 + 终止音乐接管 + 清播放/merge/弹幕匹配上下文 +
  /// 重置收藏/列表态并重新拉详情。差异项（freshStart/toast/入口 id/history
  /// revive）由调用方各自补。
  void _resetForReloading(T4Vod newVod) {
    player?.pause();
    // 旧片的网关段缓存清空（PERF B0-5）：解密产物对新片无意义，立即释内存
    clearDrpy3SegCache();
    _prefetched = null;
    _prefetchKey = null;
    // 音乐接管态随片/源失效：audioTakeover 卡 true 时播放区永远显示封面
    // 不渲染内核（「没法播」的视觉根因）；接管中的旧队列属旧 vod，即行
    // 终止（新片/源为音乐源时会在接管时重建队列）
    if (audioTakeover.value) {
      audioTakeover.value = false;
      _musicTakeoverDone = false;
      if (Get.isRegistered<MusicController>()) {
        unawaited(MusicController.to.stopAndClear());
      }
    }
    // 清阅读/播放状态：防旧 currentPlayResult 残留渲染旧内容
    currentPlayResult.value = null;
    _resultGen = -1;
    // merge 上下文随片/源失效（防旧 tid 打到新源的 category 接口上）
    _mergeLoadGen++;
    _mergeMode = false;
    _mergeTid = null;
    _mergeCategoryName = null;
    _clearMergeRuntime();
    vod = newVod;
    isFavorite.value = FavoriteService.to.isFav(site.key, vod.vodId);
    lines.value = [];
    loading.value = true;
    error.value = '';
    _fetchDetail();
  }

  /// 降级预算耗尽/不可降级：落 error 态呈 ErrorRetry（现状 UI），附诊断指引
  void _surfaceDegradeFailure(PlayerKernel kernel, String hint) {
    _degradeExhausted = true;
    SmartDialog.showToast('$hint，可到关于页生成诊断报告');
    kernel.dataStatus.value = DataStatus.error;
  }

  /// 降级记忆消费（§5.2-2）：该源曾证实须软解/须换内核 → 起播前直接应用，
  /// 不再踩一遍 12s 超时等待。无记忆零开销（一次 LRU 查表）；前置条件
  /// 天然防重复应用（D1 后 hwRender 已关、D2 后内核已是 mpv）
  Future<void> _applyDegradeMemo(String url) async {
    final memo = PlayDiag.memoFor(PlayDiag.sanitizeUrl(url));
    final kernelId = KernelId.parseOrNull(PlayDiag.current?.kernel);
    final k = player;
    if (k == null) return;
    final wasFullScreen = k.isFullScreen.value;
    final wasVertical = k.isVertical.value;
    // D6 设备级短路（HARMONY-EXO-COMPAT-DESIGN §5）：会话内 ≥2 个不同源
    // Exo 解码失败并完成降级后，后续 Exo 起播前直接快路径换 MPV——同病
    // 相怜的源不再逐个重踩完整降级链（切内核黑帧 + toast）。等价用户手选
    // MPV 但**不写 Pref.playerKernel**（会话级记忆不持久化，冷启动即失效；
    // 手动切内核已在 switchKernel 清零）。快路径换面失败则留在 Exo 走正常
    // watchdog 降级链兜底。autoSwitchKernel 关：连 memo 快路径一并禁止，
    // 让 Exo 失败原样暴露（用户要求）
    if (PlayDiag.deviceMemoHot &&
        kernelId == KernelId.exo &&
        Pref.autoSwitchKernel) {
      PlayDiag.preset('degrade.memo', 'hit=device exo→mpv 快路径');
      final err = await KernelPluginManager.ensureMpvLoaded();
      if (err != null) return;
      await k.pause(notify: false);
      k.releasePlayCount();
      try {
        final fresh = await KernelFactory.createByKernel(KernelId.mpv);
        _restoreKernelViewState(fresh,
            wasFullScreen: wasFullScreen, wasVertical: wasVertical);
        player = fresh;
      } catch (e) {
        PlayDiag.preset('degrade.memo', 'hit=device 重建失败回 Exo: $e');
        // D6 分支前置条件 kernelId==exo（桌面恒 MPV 不可达），回退必为 Android Exo
        player = await KernelFactory.createByKernel(KernelId.exo);
      }
      return;
    }
    if (memo == null) return;
    if (memo == 'soft' && kernelId == KernelId.mpv && Pref.hwRender) {
      PlayDiag.preset('degrade.memo', 'hit=soft 起播前重建软解');
      await k.pause(notify: false);
      k.releasePlayCount();
      final fresh = await KernelFactory.rebuildSoftDecode();
      _restoreKernelViewState(fresh,
          wasFullScreen: wasFullScreen, wasVertical: wasVertical);
      player = fresh;
    } else if (memo == 'mpv' &&
        kernelId == KernelId.exo &&
        Pref.autoSwitchKernel) {
      final err = await KernelPluginManager.ensureMpvLoaded();
      if (err != null) return;
      PlayDiag.preset('degrade.memo', 'hit=mpv 起播前直切');
      await KernelSwitcher.switchKernel(
        current: k,
        target: KernelId.mpv,
        currentKey: KernelId.exo,
        persistPref: false, // 会话级记忆快路径：同 D2 不写默认内核
        resume: _kernelSwapResume(wasFullScreen, wasVertical),
      );
    }
  }

  /// jx=1 编排（docs/t4/PARSE-MANAGE-DESIGN.md §3.2）：官源判定 = jx url（响应
  /// url）命中平台域名（2026-09-08 优化，对齐 DrPlayer 正版规则）——正版走
  /// 解析器编排禁嗅探兜底；非官源解析池轮询后回落现状嗅探兜底（零回归）
  Future<void> _playJxResult(
    T4PlayResult result, {
    required int seq,
    required String? manualParserId,
    required bool keepPosition,
    required int seekSeconds,
  }) async {
    final parseUrl = result.parseUrl!;
    resolveStage.value = ResolveStage.jx;
    isJxEpisode.value = true; // 本集属解析类：失败也保持解析按钮可重试
    currentParseUrl.value = parseUrl; // 弹窗「解析链接」数据源（解析中即显示）
    tryingParse.value = null; // 新一轮轮询从零开始
    final flag = OfficialPlatforms.matchFlag(parseUrl);
    final outcome = await ParserPoller.poll(
      parseUrl: parseUrl,
      pool: ParseManager.to.resolvePool(),
      platformFlag: flag,
      manualId: manualParserId,
      sniff: _parseSniffer,
      // 过期即停（PERF B1-3）：旧轮询不再逐个开 WebView 空烧
      isStale: () => seq != _playSeq,
      // 弹窗诊断态：每个解析器开试前记录「谁 + 完整解析请求串」
      // （seq 过期守卫：解析中切集/换解析器，旧轮回调不得写入新轮状态）
      onTrying: (p, requestUrl) {
        if (seq != _playSeq) return;
        tryingParse.value = ActiveParse(
          name: p.name,
          parserUrl: p.url,
          isJson: p.isJson,
        );
      },
    );
    // 解析期间用户切换解析器/切集 → 本轮编排已过期，结果作废
    if (seq != _playSeq) return;
    switch (outcome) {
      case ParserPollHit(:final parser, :final direct):
        await _playParserDirect(
          parser: parser,
          directUrl: direct.url,
          directHeaders: direct.headers,
          sourceResult: result,
          seq: seq,
          keepPosition: keepPosition,
          seekSeconds: seekSeconds,
        );
      case ParserPollNeedConfig():
        // 防污染自愈（2026-09-12）：官源常规池失败后用停用中的解析器
        // 再搏一轮——一键探活在弱网设备会把全部解析器误杀并永久落库，
        // 此路径是自愈出口（命中即自动复活该解析器）
        if (await _parserDisabledPoolFallback(
          parseUrl: parseUrl,
          sourceResult: result,
          seq: seq,
          keepPosition: keepPosition,
          seekSeconds: seekSeconds,
        )) {
          return;
        }
        resolving.value = false;
        SmartDialog.showToast('该平台需要专用解析接口，请到 设置-播放-解析管理 配置');
      case ParserPollAllFailed():
        if (await _parserDisabledPoolFallback(
          parseUrl: parseUrl,
          sourceResult: result,
          seq: seq,
          keepPosition: keepPosition,
          seekSeconds: seekSeconds,
        )) {
          return;
        }
        resolving.value = false;
        SmartDialog.showToast('该平台的解析接口均失败，可换线路或更换解析接口');
      case ParserPollSingleFailed():
        resolving.value = false;
        SmartDialog.showToast('该解析接口未获取到视频地址，可尝试其他解析接口或换线路');
      case ParserPollStale():
        // 轮询过期中断（PERF B1-3）：用户已切集/换解析器，静默让位——
        // resolving 归新一轮编排管理，此处不动
        return;
      case ParserPollExhausted():
        // 现状兜底零回归：直接嗅探解析页（webSniff 内部含一次自动重载重试）
        final sniffed = await SniffRunner.webSniff(
          parseUrl,
          timeoutMs: Pref.snifferTimeoutMs,
          siteKey: site.key,
        );
        // 嗅探期间用户切换解析器/切集 → 过期结果作废（resolving 归新轮次管）
        if (seq != _playSeq) return;
        if (sniffed?.isHit == true) {
          final plPlayer = await ensureLiveKernel();
          // 兜底直连也算解析（2026-09-13 用户裁决）：解析池全败后嗅探原页
          // 命中同样置解析态——否则「本该有解析按钮的视频按钮消失」，且
          // 用户无从切换解析器重试
          playedViaParser.value = true;
          activeParse.value = const ActiveParse(name: '兜底直连');
          await _startPlay(
            sniffed!.url!,
            mergeSniffHeaders(result.headers, sniffed.headers),
            seekSeconds: keepPosition ? plPlayer.position.value : seekSeconds,
          );
          Audit.log('play.start',
              target:
                  '${site.name}·${vod.vodName} ${lines[lineIndex.value].episodes[episodeIndex.value].name}',
              after: {'via': 'jx-sniff'});
          unawaited(_prefetchNext());
        } else if (sniffed?.switchLine == true) {
          resolving.value = false;
          _switchToNextLineOrToast();
        } else {
          resolving.value = false;
          SmartDialog.showToast('该集需要网页解析，暂未获取到视频地址，可尝试换线路');
        }
    }
  }

  /// jx 解析命中后的开播（Hit 分支与停用池兜底轮共用，2026-09-12 抽取）
  Future<void> _playParserDirect({
    required T4Parser parser,
    required String directUrl,
    required Map<String, String> directHeaders,
    required T4PlayResult sourceResult,
    required int seq,
    required bool keepPosition,
    required int seekSeconds,
  }) async {
    // web 型命中补 Referer（2026-09-13 适配）：嗅探到的直链常带跨域防盗链，
    // 缺 Referer 会 403/403 样式卡住；解析站 origin 兜底，json 型响应 header
    // 已按 D7 透传不在此列（显式声明优先，不覆盖）
    final mergedDirect = Map.of(directHeaders);
    if (!parser.isJson &&
        !mergedDirect.keys.any((k) => k.toLowerCase() == 'referer')) {
      final u = Uri.tryParse(parser.url);
      if (u != null && u.host.isNotEmpty) {
        mergedDirect['Referer'] = '${u.scheme}://${u.host}';
      }
    }
    // TVBox header 透传（D7）：解析响应 header 并入播放请求头
    final directResult = PlayResolver.applyPlayRewrites(
      T4PlayResult(
        type: PlayType.direct,
        url: directUrl,
        headers: {...sourceResult.headers, ...mergedDirect},
        danmakuUrl: sourceResult.danmakuUrl,
        danmakuSpec: sourceResult.danmakuSpec,
        // 同嗅探重建：jx 解析只换 url，源侧 subs 照常携带
        subs: sourceResult.subs,
      ),
      site.api,
    );
    final plPlayer = await ensureLiveKernel();
    if (seq != _playSeq) return; // 解析窗口内已换集/换轮：本轮作废防抢内核
    qualityIndex.value = 0;
    currentPlayResult.value = directResult;
    _resultGen = seq;
    playedViaParser.value = true; // 本集经 jx 解析播放（按钮门控依据）
    activeParse.value =
        ActiveParse(name: parser.name, parserUrl: parser.url, isJson: parser.isJson);
    SmartDialog.showToast('解析成功：${parser.name}');
    await _startPlay(
      directResult.url,
      directResult.headers,
      seekSeconds: keepPosition ? plPlayer.position.value : seekSeconds,
    );
    Audit.log('play.start',
        target:
            '${site.name}·${vod.vodName} ${lines[lineIndex.value].episodes[episodeIndex.value].name}',
        after: {'via': 'jx:${parser.name}'});
    unawaited(_prefetchNext());
  }

  /// 解析兜底轮（2026-09-12 防污染自愈）：官源常规池失败后，用**停用中**
  /// 的解析器再搏一轮——一键探活在弱网/DNS 分流设备会把全部解析器误杀并
  /// 永久落库，此路径是自愈出口；命中即自动复活该解析器。
  /// 返回 true = 已处理（开播成功或已过期），调用方不再落失败提示
  Future<bool> _parserDisabledPoolFallback({
    required String parseUrl,
    required T4PlayResult sourceResult,
    required int seq,
    required bool keepPosition,
    required int seekSeconds,
  }) async {
    final pool = ParseManager.to.disabledPool();
    if (pool.isEmpty) return false;
    SmartDialog.showToast('正在尝试已停用的解析接口…');
    final outcome = await ParserPoller.poll(
      parseUrl: parseUrl,
      pool: pool,
      sniff: _parseSniffer,
      isStale: () => seq != _playSeq,
    );
    if (seq != _playSeq) return true; // 过期：新轮次已接管
    if (outcome is! ParserPollHit) return false;
    ParseManager.to.revive(outcome.parser);
    SmartDialog.showToast('解析接口「${outcome.parser.name}」已自动恢复');
    await _playParserDirect(
      parser: outcome.parser,
      directUrl: outcome.direct.url,
      directHeaders: outcome.direct.headers,
      sourceResult: sourceResult,
      seq: seq,
      keepPosition: keepPosition,
      seekSeconds: seekSeconds,
    );
    return true;
  }

  /// 嗅探能力注入适配（SniffOutcome → String? 收口，parse_manager 不依赖
  /// pages/）；headers 透传解析器 p.header 给嗅探页（UA/Referer 注入）
  Future<String?> _parseSniffer(
    String url, {
    Duration? timeout,
    Map<String, String> headers = const {},
  }) async {
    final outcome = await SniffRunner.webSniff(
      url,
      timeoutMs: timeout?.inMilliseconds ?? Pref.snifferTimeoutMs,
      siteKey: site.key,
      headers: headers,
    );
    return outcome?.isHit == true ? outcome!.url : null;
  }

  /// 控制栏「解析」按钮可见性（§3.3）：当前结果 jx 待解析 或 解析池非空
  bool get showParserButton {
    // 仅 jx 解析类显示解析入口（2026-09-12 播放器机制优化）：直链/嗅探等
    // 非解析播放一律不显示——「全局解析池非空即显示」会让非解析源误挂
    // 解析组件。判定依据：
    // · 本集经 jx 解析播放（playedViaParser）——解析成功后 currentPlayResult
    //   已被直链结果覆盖，不能以 type==parse 判定播放中的集
    // · 本集属 jx 解析类（isJxEpisode）——解析失败（手选嗅探型未命中等）
    //   也保持按钮可见，用户可换解析器重试（2026-09-13 W1 实锤）
    // · 正在 jx 解析轮询中（结果未出，用户可中途换解析器）
    return playedViaParser.value ||
        isJxEpisode.value ||
        (resolving.value && resolveStage.value == ResolveStage.jx);
  }

  /// 控制栏手选解析器（D6）：记忆手选 → 仅用该解析器重解析当前集
  /// （失败不轮询，明确指定语义）；解析中画面不断，_startPlay 续播原进度
  Future<void> switchParser(String id) async {
    ParseManager.to.select(id);
    _manualParserId = id;
    await playEpisode(lineIndex.value, episodeIndex.value, keepPosition: true);
  }

  /// 解析器切换 bottom sheet（宿主 context，exo/mpv 控制栏共用入口）
  Future<void> switchParserPrompt(BuildContext context) async {
    await showParserSheet(context, this);
  }

  /// 控制栏内核切换（docs/player/CONTROL-BAR-UNIFY-DESIGN.md §4.2）：
  /// 快照（进度/倍速/播放态）→ 停旧 → 写回 Pref → 创建新内核 → 同 DataSource
  /// 续播；失败由 KernelSwitcher 自动回退原内核原位续播。
  ///
  /// 2026-10-17 用户诉求「视频没加载出来不应阻止切内核」：移除原解析态
  /// 拒绝与「非直链暂不支持」拒绝——起播中/失败后/解析编排中均可切，
  /// resume 按 [currentPlayResult] 归属分流：
  /// · result 属当前轮（_resultGen == _playSeq）且直链 → 同源续播快路径；
  /// · else（解析/嗅探/换集编排进行中，result 还是上一集的产物）→ 重走
  ///   当前集完整编排（playEpisode：含重新解析/嗅探）——语义 = 切内核即
  ///   播放管线整体重来，慢一点但绝不播错集。编排窗口内用户换集的（代际
  ///   已变）同样落此分支：新内核 + 用户的新集，两个操作都生效
  Future<void> switchKernel(KernelId target) async {
    final seq = _playSeq;
    var kernel = player;
    if (kernel != null && kernel.isClosed) {
      // 死实例（切内核 release 窗口）：清字段防 KernelSwitcher 操作已
      // 销毁实例（Rx 写已销毁对象抛异常），按无会话返回——真正的播放
      // 链会在下次换集/换源时经 ensureLiveKernel 重建
      player = null;
      kernel = null;
    }
    if (kernel == null) return;
    // 快照先行：换面过程中控制层/手势会异步读这些状态
    final positionMs = kernel.positionInMilliseconds;
    // 长按临时加压中切内核：带加压前的基准速度（带 3x 过去 = 新内核
    // 永久 3x，且旧内核的手势已断无人复位）
    final speed = kernel.basePlaybackSpeed;
    final wasPlaying = kernel.playerStatus.value.isPlaying;
    final wasFullScreen = kernel.isFullScreen.value;
    // 播放方向一并快照：新内核的 isVertical 由视频尺寸事件异步判定，
    // 换面时不写回会先闪一次错误方向的画面
    final wasVertical = kernel.isVertical.value;
    // D6 边界（HARMONY-EXO-COMPAT-DESIGN §5）：手动切内核 = 用户显式否决
    // 设备级快路径，会话级记忆清零（防单一坏源把整台设备的 Exo 打入冷宫）
    PlayDiag.deviceMemoReset();

    resolving.value = true;
    try {
      // §4.2 全屏中切换 = **原位换面**：全屏路由页（KernelFullscreenPage）
      // Obx 监听 rxKernel，下面 resume 里 `player = fresh` 一赋值全屏视图
      // 即随新内核原位重建——不 pop 路由、不重置方向/系统栏（D1 状态无缝：
      // 仅一次换面黑帧）。旧实现「退全屏→换→重进全屏」会横屏→竖屏→横屏
      // 闪现，已废弃
      await KernelSwitcher.switchKernel(
        current: kernel,
        target: target,
        currentKey: Pref.playerKernel,
        resume: (fresh) async {
          _restoreKernelViewState(fresh,
              wasFullScreen: wasFullScreen, wasVertical: wasVertical);
          player = fresh;
          final r = currentPlayResult.value;
          if (_resultGen == _playSeq &&
              r != null &&
              r.type == PlayType.direct &&
              r.url.isNotEmpty) {
            // 快路径：结果属当前轮 → 同源换面续播（不重新解析）
            await _startPlay(
              qualityUrlOf(r),
              r.headers,
              seekSeconds: positionMs ~/ 1000,
              speed: speed,
              autoplay: wasPlaying,
              silent: true,
            );
          } else {
            // 解析/嗅探/换集编排进行中：result 不属当前轮 → 重走当前集
            // 完整编排（新内核上重新解析/嗅探；代际更迭令在飞旧链整体
            // 让位，防旧集起播覆盖）。进度不传：编排中本未起播，换集
            // 语义为从新集头部开始
            await playEpisode(lineIndex.value, episodeIndex.value);
          }
        },
      );
    } catch (e) {
      SmartDialog.showToast('切换失败：$e');
    } finally {
      // 走 playEpisode 分支时它已递增代际（自管 resolving），勿误清
      if (seq == _playSeq) resolving.value = false;
    }
  }

  /// 解码方式切换（docs/player/EXO-DECODER-MODE-DESIGN.md §4）：仅 Exo 内核；写
  /// Pref + 通道下发 + 当前集进度续播——native 偏好在 controller 创建时
  /// 读取，不重播不生效（对齐 switchQuality 编排）。强制语义 = 尽力并回退
  /// （hw 失败仍回退软解，toast/菜单明示），见设计文档 §3 语义矩阵。
  Future<void> switchDecoderMode(String mode) async {
    // 模拟器无视频硬解（转译环境硬解初始化有 native crash 风险），hw 拦截
    final normalized = ExoKernel.normalizeMode(mode);
    if (normalized != mode) {
      SmartDialog.showToast('模拟器无硬件解码，已保持自动');
      mode = normalized;
    }
    if (Pref.exoDecoderMode == mode) return;
    final kernel = player;
    final result = currentPlayResult.value;
    // 2026-10-17 口径对齐 switchKernel：解析态拒绝改精确代际判断——
    // result 属当前轮（起播中/失败后）即可切；换集/解析编排中 result
    // 还是上一集的产物，续播会播错集
    if (resolving.value && _resultGen != _playSeq) {
      SmartDialog.showToast('正在解析播放地址，请稍后再试');
      return;
    }
    if (kernel is! ExoKernel ||
        result == null ||
        result.type != PlayType.direct ||
        result.url.isEmpty) {
      SmartDialog.showToast('当前内容不支持切换解码方式');
      return;
    }
    Pref.exoDecoderMode = mode;
    final positionMs = kernel.positionInMilliseconds;
    // 长按加压中切解码方式：带基准速度，别把临时 3x 固化
    final speed = kernel.basePlaybackSpeed;
    await _startPlay(
      result.url,
      result.headers,
      seekSeconds: positionMs ~/ 1000,
      speed: speed,
      silent: true,
    );
  }

  void _switchToNextLineOrToast() {
    if (lineIndex.value + 1 < lines.length) {      playEpisode(lineIndex.value + 1, 0);
    } else {
      SmartDialog.showToast('已是最后一条线路');
    }
  }

  /// 音乐接管兜底标记（每轮 playEpisode 重置；_startPlay 的 isAudioTrack
  /// 延迟检查与直链分流共用，防二次接管）
  bool _musicTakeoverDone = false;

  /// 弹幕接口匹配（todo4#11）：当前集候选列表与挂载防竞态标记
  final danmakuCandidates = <DanmakuCandidate>[];
  DanmakuCandidate? _danmakuPicked;

  /// 当前选中的匹配候选（弹幕列表面板高亮用）
  DanmakuCandidate? get danmakuPicked => _danmakuPicked;

  /// 源未回弹幕时异步匹配（搜索→择优→拉取→注入），全程静默：
  /// 开关关直接跳过；接口不可达/零候选无感。挂载前校验集未切换，
  /// 防慢接口回包错挂到别的集。
  /// 零候选提示去重（danmu-search）：每部片只提示一次手动搜索，防连播刷屏
  String? _danmakuHintFor;

  /// 手动匹配记忆键（danmu-search）：源+片+集粒度，跨线路稳定（不用播放
  /// url——换线路/换画质会变）
  String danmakuManualKey(int epIdx) => '${site.key}:${vod.vodId}|$epIdx';

  /// 弹幕装载入口（仅直链/解析两类视频产物调用，音乐接管态到不了这里）：
  /// 源显式给 danmaku 描述符时按种类分流（2026-12 实时弹幕/随集推送）：
  /// - `none` → 本集显式无弹幕，**不再按片名自动匹配**（源明确声明优先）；
  /// - `live` → 订阅式实时上屏（直播无时间轴场景，连接状态 toast 提示）；
  /// - `inline` → 内联条目直接注入（可带普通地址一并下载）；
  /// - `url`/存量 `danmakuUrl` → 下载解析；
  /// 未提供 → 走接口自动匹配（todo4#11，异步挂载不阻塞起播）。
  void _startDanmakuLoad(T4PlayResult result) {
    stopLiveDanmaku();
    final spec = result.danmakuSpec;
    if (spec != null) {
      switch (spec.kind) {
        case DanmakuSpecKind.none:
          danmaku.clear();
          danmakuHasItems.value = false;
          return;
        case DanmakuSpecKind.live:
          _startLiveDanmaku(spec);
          return;
        case DanmakuSpecKind.inline:
        case DanmakuSpecKind.url:
          break; // 落到下方「内联 + 地址」合并装载链
      }
    }
    final inline = spec?.inline ?? const <DanmakuItem>[];
    final url = spec != null ? spec.url : result.danmakuUrl;
    // 内联条目优先即时上屏（不等网络）；带地址时回包后合并（不覆盖内联）
    if (inline.isNotEmpty) {
      danmaku.setItems(inline);
      danmakuHasItems.value = danmaku.hasDanmaku;
      if (url.isEmpty) return;
      DanmakuService.load(url).then((items) {
        if (items.isEmpty) return;
        danmaku.setItems([...inline, ...items]);
        danmakuHasItems.value = danmaku.hasDanmaku;
      });
      return;
    }
    if (url.isNotEmpty) {
      danmaku.load(url).then((_) {
        danmakuHasItems.value = danmaku.hasDanmaku;
      });
    } else {
      _matchDanmakuAsync();
    }
  }

  /// 启动实时弹幕订阅（直播类无时间轴内容）：层常显（[danmakuHasItems]
  /// 置 true，内容随连接到达即时上屏）；连接态经 toast + [danmakuLiveStatus]
  /// 提示，失败即停（不无限重连刷屏）
  void _startLiveDanmaku(DanmakuSpec spec) {
    danmaku.clear();
    danmakuHasItems.value = true;
    danmakuLiveStatus.value = '弹幕连接中…';
    SmartDialog.showToast('实时弹幕连接中…');
    final svc = DanmakuLiveService(
      onItem: danmaku.pushLive,
      onStatus: (status, message) {
        debugPrint('[DanmakuLive] $status · $message');
        danmakuLiveStatus.value =
            status == DanmakuLiveStatus.connected ? '' : message;
        switch (status) {
          case DanmakuLiveStatus.connected:
            SmartDialog.showToast('实时弹幕已连接');
          case DanmakuLiveStatus.failed:
            SmartDialog.showToast(message);
          default:
            break;
        }
      },
    );
    _liveDanmaku = svc;
    unawaited(svc.start(spec.url, headers: spec.headers));
  }

  /// 停止实时弹幕（幂等；换集/换源/退出播放/音乐接管均调用）
  void stopLiveDanmaku() {
    final svc = _liveDanmaku;
    _liveDanmaku = null;
    danmakuLiveStatus.value = '';
    if (svc != null) unawaited(svc.stop(notify: false));
  }

  /// 自动匹配时长门槛（2026-09-22）：等内核报出视频时长（起播后 duration
  /// 才非 0），低于 [Pref.danmakuMinDurationMin] 分钟即放弃——短剧/短内容
  /// 不发无谓的接口请求。返回 true = 通过。最多等 15s 拿不到时长（极慢
  /// 起播/坏流）按不通过处理，保守方向是宁可不匹配。
  Future<bool> _waitDanmakuDurationGate(String vodId, int epIdx) async {
    final minMin = Pref.danmakuMinDurationMin;
    if (minMin <= 0) return true; // 门槛关闭
    for (var i = 0; i < 30; i++) {
      final dur = player?.duration.value ?? 0;
      if (dur > 0) return DanmakuMatchService.passDurationGate(dur, minMin);
      await Future<void>.delayed(const Duration(milliseconds: 500));
      // 等待期间切集/换源/音乐接管 → 中止（口径同回包校验）
      if (episodeIndex.value != epIdx ||
          currentPlayResult.value == null ||
          audioTakeover.value) {
        return false;
      }
    }
    debugPrint('[DanmakuMatch] duration not ready in 15s, skip auto match');
    return false;
  }

  Future<void> _matchDanmakuAsync() async {
    if (!Pref.danmakuAutoMatch || audioTakeover.value) return;
    final vodId = vod.vodId;
    final epIdx = episodeIndex.value;
    String epName = '';
    try {
      epName = lines[lineIndex.value].episodes[epIdx].name;
    } catch (_) {}
    // 手动匹配记忆优先（danmu-search）：用户搜过并选中的映射直接用，
    // 不再自动搜索（用户明确选过的候选权威性高于择优算法）
    final manual = DanmakuCandidate.fromJsonOrNull(
        Pref.danmakuManualMap[danmakuManualKey(epIdx)] ?? '');
    if (manual != null) {
      _danmakuPicked = manual;
      final items = await DanmakuMatchService.loadByCandidate(manual);
      // 回包时可能已切集/换源/音乐接管：状态变了就丢弃
      if (vod.vodId != vodId ||
          episodeIndex.value != epIdx ||
          currentPlayResult.value == null ||
          audioTakeover.value) {
        return;
      }
      if (items.isNotEmpty) {
        danmaku.setItems(items);
        danmakuHasItems.value = true;
      }
      return;
    }
    try {
      // 时长门槛（手动记忆不设——用户明确配置过的映射权威高于启发式）
      if (!await _waitDanmakuDurationGate(vodId, epIdx)) return;
      // 标题回退链（清洗版 → 原始版）：源侧标题常带【更新至xx集】等后缀，
      // 直接搜必空（2026-09-21 依 danmu_api 文档 §4.2 补齐）
      final candidates = await DanmakuMatchService.searchWithFallback(
        vod.vodName,
        episodeHint: epName,
      );
      danmakuCandidates
        ..clear()
        ..addAll(candidates);
      if (candidates.isEmpty) {
        // 零候选引导（danmu-search）：每部片只提示一次，防连播刷屏
        if (_danmakuHintFor != vodId) {
          _danmakuHintFor = vodId;
          SmartDialog.showToast('未匹配到弹幕，可在弹幕列表面板手动搜索');
        }
        return;
      }
      final picked = DanmakuMatchService.pickEpisode(
          candidates, vod.vodName, epName);
      if (picked == null) return;
      _danmakuPicked = picked;
      // 一步式候选带 directUrl，两跳式带 episodeId —— loadByCandidate 分流
      final items = await DanmakuMatchService.loadByCandidate(picked);
      // 回包时可能已切集/换源/音乐接管：状态变了就丢弃
      if (vod.vodId != vodId ||
          episodeIndex.value != epIdx ||
          currentPlayResult.value == null ||
          audioTakeover.value) {
        return;
      }
      if (items.isNotEmpty) {
        danmaku.setItems(items);
        danmakuHasItems.value = true;
      }
    } catch (e) {
      debugPrint('[DanmakuMatch] auto match failed: $e');
    }
  }

  /// 弹幕列表面板切换匹配候选（同名不同类型的解法）：切换后注入该集弹幕
  Future<void> switchDanmakuCandidate(DanmakuCandidate c) async {
    _danmakuPicked = c;
    final items = await DanmakuMatchService.loadByCandidate(c);
    if (items.isEmpty) {
      SmartDialog.showToast('该候选暂无弹幕');
      return;
    }
    danmaku.setItems(items);
    danmakuHasItems.value = true;
    Pref.saveDanmakuManual(
        danmakuManualKey(episodeIndex.value), JsonUtils.encode(c.toJson()));
    SmartDialog.showToast('已切换：${c.label}');
  }

  /// 弹幕手动搜索（danmu-search）：关键词由用户输入，不走标题回退链
  Future<List<DanmakuCandidate>> searchDanmaku(String keyword) =>
      DanmakuMatchService.search(keyword);

  /// 应用手动搜索选中的候选：注入 + 按「源+片+集」记忆（下次播放同集直接
  /// 用，优先于自动匹配）。返回结果 toast 文案。
  Future<String> applyManualDanmaku(DanmakuCandidate c) async {
    _danmakuPicked = c;
    final items = await DanmakuMatchService.loadByCandidate(c);
    if (items.isEmpty) return '该候选暂无弹幕，换个候选试试';
    danmaku.setItems(items);
    danmakuHasItems.value = true;
    try {
      Pref.saveDanmakuManual(
          danmakuManualKey(episodeIndex.value), JsonUtils.encode(c.toJson()));
    } catch (_) {}
    return '已加载 ${items.length} 条弹幕（已记住匹配）';
  }

  /// 清除当前集的手动映射并重新自动匹配（danmu-search）
  Future<void> resetDanmakuToAuto() async {
    Pref.removeDanmakuManual(danmakuManualKey(episodeIndex.value));
    danmaku.setItems(const []);
    danmakuHasItems.value = false;
    _danmakuPicked = null;
    SmartDialog.showToast('已清除手动匹配，正在重新自动匹配');
    unawaited(_matchDanmakuAsync());
  }

  /// 音乐接管态（播放区 UI 分叉用）：true = 本集已交音乐播放器起播，
  /// 内核视图不再渲染（黑屏+加载中难看），播放区原位显示封面图
  final audioTakeover = false.obs;

  /// 投屏接管态（DLNA-CAST §6，播放区 UI 分叉用）：true = 本片正投在
  /// 电视上且本地无内核实例（重进同片接管 / 接管态切集换投），播放区
  /// 原位显示「投屏中」占位而非空态转圈；断投后随 CastService.active
  /// 变 false 自动回落
  final castTakeover = false.obs;

  /// 音乐接管态选集联动（todo8#2）：挂件/播放页/通知栏切歌时
  /// MusicController.index 变化 → 同步选集选中态（episodeIndex），否则
  /// 选集板高亮停在接管时的那一集。接管发生时注册（页面销毁随 worker
  /// 释放），仅同部影片（vodKey 匹配）回写，跨详情页的队列不联动
  Worker? _musicIndexWorker;

  void _ensureMusicIndexWorker() {
    if (_musicIndexWorker != null) return;
    if (!Get.isRegistered<MusicController>()) return;
    _musicIndexWorker = ever<int>(MusicController.to.index, (_) {
      if (!audioTakeover.value) return;
      final t = MusicController.to.current;
      final epIdx = t?.episodeIndex;
      if (t == null || epIdx == null) return;
      if (t.vodKey != '${site.key}:${vod.vodId}') return;
      final line = lines[lineIndex.value.clamp(0, lines.length - 1)];
      if (epIdx < line.episodes.length) {
        episodeIndex.value = epIdx;
      }
    });
  }

  /// 音乐源判定（drpyS `类型` 字段 + 源名 [听] 标签，DS音乐[听] 实锤）：
  /// 音乐源的 direct 产物语义上就是音频——php 中转/无后缀直链常态存在
  /// （kg.php?type=mp3 302→mp3），后缀白名单会整类漏掉，故音乐源免后缀
  /// 门禁直接接管（非音乐源仍严格走白名单，防普通影视误分流）
  bool _isMusicSite() =>
      isMusicSiteForAudio(category: site.category, name: site.name);

  /// 音乐分流判定 + 接管（docs/music/MUSIC-PLAYER-DESIGN.md §四，单点收口）：
  /// 开关关 / 产物非音频直链返回 false（照旧视频）。判定链 §六：
  /// type=direct（到达此分支已是）+ 后缀白名单（主 url，其次画质列表）；
  /// 音乐源产物免后缀门禁（见 _isMusicSite）；`music://` 前缀剥离产物
  /// （musicHint）为源显式音频声明，同样免门禁。命中即把整季选集交
  /// MusicController 懒解析入队并起播本集。
  Future<bool> _tryMusicTakeover(T4PlayResult result) async {
    if (!Pref.musicPlayerEnabled || _musicTakeoverDone) return false;
    var url = result.url;
    var ext = musicAudioExtOf(url);
    if (ext == null && result.qualities.isNotEmpty) {
      // 多画质：逐个找首个音频后缀命中项
      for (final q in result.qualities) {
        final e = musicAudioExtOf(q.url);
        if (e != null) {
          url = q.url;
          ext = e;
          break;
        }
      }
    }
    final isMusicSite = _isMusicSite();
    if (ext == null && !isMusicSite && !result.musicHint) return false;
    _musicTakeoverDone = true;
    audioTakeover.value = true;
    _ensureMusicIndexWorker();
    resolving.value = false;
    playing.value = false;
    Audit.log('play.start',
        target: '${site.name}·${vod.vodName} ${lines[lineIndex.value].episodes[episodeIndex.value].name}',
        after: {
          'via': 'music',
          'ext': ext ?? (result.musicHint ? 'music://' : 'site'),
        });
    await MusicController.to.openFromDetail(
      site: site,
      vod: vod,
      episodes: lines[lineIndex.value].episodes,
      startIndex: episodeIndex.value,
      lineName: lines[lineIndex.value].name,
      // 产物原样透传：音乐源 lazy 附带的 lrc/pic 随直链入轨（歌词/单曲封面）
      resolvedStart: result,
      mergeMode: _mergeMode,
    );
    return true;
  }

  /// 产物 URL 尾部带明确视频容器后缀（含 `#.mp4` fragment 形态）→ 视频意图
  /// 明确，P1 兜底不接管。MPV 对代理流常先起 rawaudio demux（音频轨先就绪、
  /// 视频轨迟到），isAudioTrack 的 2s 窗口在此误判——红果果短剧实锤（视频
  /// 起播变音乐，2026-09-22）。只豁免确定性视频容器；ts/m3u8/mpd 等流形态
  /// 不豁免（纯音频 HLS 场景仍靠接管）
  static bool _videoExtHintOf(String url) {
    return RegExp(
      r'\.(mp4|mkv|avi|mov|webm|flv)([?#].*)?$',
      caseSensitive: false,
    ).hasMatch(url.trim());
  }

  /// P1 兜底接管（设计 §四分流判定 2）：产物为嗅探/HLS/无后缀类（未命中
  /// 后缀白名单），内核起播 2s 后 `isAudioTrack` 判真（纯音频流）→ 交
  /// MusicController 接管（可播但非直链不可收藏，audioExt='' 置灰）。
  /// 视频暂停让渡，音乐页路由由接管方打开。
  Future<void> _audioFallbackCheck() async {
    if (!Pref.musicPlayerEnabled || _musicTakeoverDone) return;
    await Future<void>.delayed(const Duration(seconds: 2));
    if (_musicTakeoverDone) return;
    final p = player;
    final result = currentPlayResult.value;
    if (p == null ||
        result == null ||
        result.type != PlayType.direct ||
        result.url.isEmpty ||
        _videoExtHintOf(result.url) ||
        !p.isAudioTrack.value) {
      return;
    }
    // 页面已退出：起播后 2s 的迟到检查不得再触发音乐接管
    if (_closed) return;
    _musicTakeoverDone = true;
    // 视频先让渡（abts 实锤 2026-09-22）：接管方起播/解析可能耗时甚至
    // 跳歌链长跑，pause/封面态切换若排在 await 之后，跳歌期间视频音乐
    // 并存播放。先停视频、切封面态、清弹幕，再交音乐核心起播
    await p.pause(); // 让渡音频焦点
    audioTakeover.value = true;
    // 音频流不留弹幕（2026-09-22）：直链装载的弹幕（含自动匹配）可能已
    // 在 2s 窗口内注入，接管即弃——播放区已换封面态，弹幕无意义
    stopLiveDanmaku();
    danmaku.clear();
    danmakuHasItems.value = false;
    _ensureMusicIndexWorker();
    await MusicController.to.takeoverFromVideo(
      site: site,
      vod: vod,
      episodes: lines[lineIndex.value].episodes,
      startIndex: episodeIndex.value,
      lineName: lines[lineIndex.value].name,
      url: result.url,
      headers: result.headers,
      mergeMode: _mergeMode,
    );
    resolving.value = false;
    playing.value = false;
  }

  Future<void> _startPlay(
    String url,
    Map<String, String> headers, {
    int seekSeconds = 0,
    double? speed,
    bool autoplay = true,
    bool silent = false,
    bool bypassFastPlay = false,
  }) async {
    // 页面已退出：direct/jx/降级 rebuild/switchQuality 全部启动汇聚于此，
    // 一处守卫挡住全部「onClose 后迟到起播」的幽灵播放复活
    if (_closed) return;
    // 请求代际：换画质/回退连续触发时，旧调用在任意 await 后过期即弃
    final startSeq = ++_startPlaySeq;
    // 投屏会话联动（DLNA-CAST §6，启动汇聚点一处收口全链）：
    // - 会话属本页（owner==this）：切集/换线路/换源/换画质 = 换投，本地
    //   不起播（设备从头播，进度清零）；换投失败=设备已死，断投降级本地
    // - 会话属其它页（新片起播）：自动断投防双播分裂，本地正常起播
    if (CastService.to.active) {
      if (identical(CastService.to.owner, this)) {
        resolving.value = false;
        final switched = await CastService.to.switchTo(
          url: url,
          headers: headers,
          displayTitle: castDisplayTitle,
        );
        if (switched) {
          // 本地无内核（投屏接管态进入）→ 播放区显示投屏占位而非空态
          if (player == null) castTakeover.value = true;
          return;
        }
      }
      await CastService.to.disconnect();
    }
    if (startSeq != _startPlaySeq || _closed) return;
    // 降级记忆命中则先换内核再起播（§5.2-2，无记忆零开销）
    await _applyDegradeMemo(url);
    if (startSeq != _startPlaySeq || _closed) return;
    // 极速播放（2026-12-24 内置代理）：投屏分支之后收口——投给设备的
    // 是直连原址（电视够不到本机回环代理）；url 变量保持原址，
    // _lastPlayUrl/记录/存档全不受影响。代理失败/断流回退一次直连。
    FastPlayResolution? fastRes;
    if (!bypassFastPlay && !_proxyFallbackDone) {
      fastRes = await FastPlayService.resolveForPlay(
        url,
        headers,
        upstream: currentPlayResult.value?.rawUrl,
        enabledOverride: fastPlayMode.enabled,
        backendOverride: fastPlayMode.backend,
        threadOverride: fastPlayThread,
        chunkMbOverride: fastPlayChunkMb,
      );
      if (startSeq != _startPlaySeq || _closed) return;
    }
    final fastPlayUrl = fastRes?.playUrl ?? url;
    if (fastRes?.proxied == true) {
      _fastPlayFallback = (url: url, headers: Map<String, String>.of(headers));
    } else {
      _fastPlayFallback = null;
    }
    if (startSeq != _startPlaySeq || _closed) return;
    final plPlayer = player!;
    // 视频互斥（docs/music/MUSIC-PLAYER-DESIGN.md §三）：视频起播让渡音频焦点，
    // 返回不自动恢复
    if (Get.isRegistered<MusicController>()) {
      unawaited(MusicController.to.pauseForVideo());
    }
    // ignore: cascade_invocations
    plPlayer
      ..removeStatusLister(_onStatusChanged)
      ..removePositionListener(_onPositionChanged)
      ..addStatusLister(_onStatusChanged)
      ..addPositionListener(_onPositionChanged)
      // D5 内嵌字幕 cue 直通（Exo 通道 → live cue 模式；非 Exo 内核无 sink
      // 恒 null 零开销；幂等重绑随内核实例换绑）
      ..embeddedCueSink = subtitle.pushEmbeddedCue;
    // dataStatus 错误监听随内核实例换绑（切内核后旧实例 worker 失效）
    _dsWorker?.dispose();
    _dsWorker = ever(plPlayer.dataStatus, _onDataStatusChanged);

    PlayerKernel.setPlayCallBack(plPlayer.play);
    _userWantsPlaying = autoplay;
    if (startSeq != _startPlaySeq || _closed) return;
    // ignore: cascade_invocations
    await plPlayer.setDataSource(
      NetworkSource(videoSource: fastPlayUrl),
      autoplay: autoplay,
      // 带上当前倍速：换集重建 controller 后不回落 1x（UI 显示与实际一致）；
      // 内核切换传快照倍速（speed 参数）。**取 basePlaybackSpeed**：长按
      // 临时加压中切内核/换集时，临时的 3x 不能当成用户设置带进新会话
      //（否则新会话永久 3x，且手势事件已断无人复位——实测通道）
      speed: speed ?? plPlayer.basePlaybackSpeed,
      seekTo: seekSeconds > 0 ? Duration(seconds: seekSeconds) : null,
      // isVertical 不传：内核按实际分辨率自动判定（短剧竖屏全屏适配）
      onInit: () {
        resolving.value = false;
        if (!silent && seekSeconds > 5) {
          SmartDialog.showToast(
            '已恢复到上次进度 ${Duration(seconds: seekSeconds).inMinutes}分${seekSeconds % 60}秒',
          );
        }
        // 源侧协议字幕自动挂载（SUBTITLE-DESIGN.md §八 P2，开关默认开）
        unawaited(autoLoadProtocolSubs());
      },
      httpHeaders: resolvePlayHeaders(headers, url: url),
    );
    // 换画质/回退/切集可能在本轮 setDataSource await 期间已发起新代际：
    // 旧请求落地后只清掉自身状态，不覆盖新一轮的播放记录/兜底/回调
    if (startSeq != _startPlaySeq || _closed) return;
    // 切集即落库：5 秒位置节流的 _lastRecordPos 跨集残留旧值（上一集播到
    // 25s 则新集要到 30s 才 record），短视频/儿歌类整集播完都不触发，
    // 杀进程后历史回退上一集——mergeList 合并儿歌源真机实锤
    _lastRecordPos = 0;
    _record(seekSeconds);
    // P1 兜底：非音频直链产物（HLS/无后缀）起播 2s 后按 isAudioTrack 判定
    // 是否纯音频 → 音乐接管（判定内部自检开关，视频流无感知）
    unawaited(_audioFallbackCheck());
    // 首帧 watchdog（§5.1）：捕获当轮代际，12s 无首帧触发降级状态机
    _lastPlayUrl = url;
    _lastPlayHeaders = headers;
    _armFirstFrameWatch();
  }

  /// 多画质切换：换 URL 重播并保持进度
  Future<void> switchQuality(int index) async {
    final result = currentPlayResult.value;
    if (result == null || index >= result.qualities.length) return;
    qualityIndex.value = index;
    final plPlayer = player;
    if (plPlayer == null) return;
    // 换画质是新一次代理尝试：回退额度与直连目标重新计算；_startPlay 的
    // 请求代际守卫会丢弃此前尚未落地的旧画质请求
    _proxyFallbackDone = false;
    _fastPlayFallback = null;
    await _startPlay(
      result.qualities[index].url,
      result.headers,
      seekSeconds: plPlayer.position.value,
    );
  }

  /// 智能去广告开关切换（FIXAD-M3U8-DESIGN）：写全局 Pref；当前正在播
  /// m3u8 时保进度重载（重走 playEpisode 收口，按新开关值改写 URL），
  /// 否则仅写状态，下次起播生效
  Future<void> setM3u8FixAd(bool on) async {
    GStorage.setting.put(SettingBoxKey.m3u8FixAd, on);
    final result = currentPlayResult.value;
    if (player == null || result == null) return;
    // 是否 m3u8 在播：优先按改写前原始直链判定（口径单点在 FixAdService.isM3u8Url）
    if (!FixAdService.isM3u8Url(result.rawUrl ?? result.url)) return;
    SmartDialog.showToast(on ? '智能去广告已开启，正在重载' : '智能去广告已关闭，正在重载');
    await playEpisode(
      lineIndex.value,
      episodeIndex.value,
      keepPosition: true,
    );
  }

  /// 极速播放开关切换（兼容旧入口）：等价于面板切到普通/全局后端档，
  /// 只对本次播放生效，不再写全局 Pref（全局开关在设置页维护）
  Future<void> setFastPlay(bool on) => setFastPlayMode(
        on
            ? FastPlayMode.fromGlobal(
                enabled: true, backend: Pref.fastPlayBackend)
            : FastPlayMode.normal,
      );

  /// 面板三档切换（对齐 1.4.1）：只对本次播放生效、不改全局 Pref；
  /// 正在播 http 直链时保进度重载（重走 playEpisode 收口按新档包装
  /// 代理地址），否则仅记会话态、下次起播生效。切到极速档顺手预热探活。
  Future<void> setFastPlayMode(FastPlayMode mode) async {
    if (mode == fastPlayMode) return;
    fastPlaySessionMode.value = mode;
    _proxyFallbackDone = false;
    if (mode.enabled) unawaited(FastPlayService.refresh());
    final result = currentPlayResult.value;
    if (player == null || result == null) return;
    if (!(result.rawUrl ?? result.url).startsWith('http')) return;
    SmartDialog.showToast('${mode.label}，正在重载');
    await playEpisode(
      lineIndex.value,
      episodeIndex.value,
      keepPosition: true,
    );
  }

  /// 面板就地调整并发/分块（对齐 1.4.1）：只对本次播放生效、不改全局
  /// 默认；极速档在播时保进度重载让新参数进代理 URL。外部 Go 档分块
  /// 无协议参数，只调并发并明示分块不生效，不假装。
  Future<void> setFastPlayParams({
    int? thread,
    int? chunkMb,
    bool forceReload = false,
  }) async {
    var changed = forceReload;
    if (thread != null && thread.clamp(1, 16) != fastPlayThread) {
      fastPlaySessionThread.value = thread.clamp(1, 16);
      changed = true;
    }
    if (chunkMb != null && chunkMb.clamp(1, 64) != fastPlayChunkMb) {
      fastPlaySessionChunkMb.value = chunkMb.clamp(1, 64);
      changed = true;
    }
    if (!changed) return;
    if (fastPlayMode == FastPlayMode.external && chunkMb != null) {
      SmartDialog.showToast('外部 Go 不支持分块大小调整，仅并发已生效');
    }
    final result = currentPlayResult.value;
    if (player == null || result == null || !fastPlayMode.enabled) return;
    if (!(result.rawUrl ?? result.url).startsWith('http')) return;
    _proxyFallbackDone = false;
    SmartDialog.showToast(
        '并发 $fastPlayThread · 分块 ${fastPlayChunkMb}MB，正在重载');
    await playEpisode(
      lineIndex.value,
      episodeIndex.value,
      keepPosition: true,
    );
  }

  void _onStatusChanged(PlayerStatus status) {
    // 投屏防双播（DLNA-CAST §6）：会话属本页时本地内核被手动恢复播放
    // 立即压回暂停——「回本地看」走面板断开（P1 断开回迁续播），不允许
    // 双端同播分裂
    if (status == PlayerStatus.playing &&
        CastService.to.active &&
        identical(CastService.to.owner, this)) {
      unawaited(player?.pause());
      SmartDialog.showToast('正在投屏中，已停止本地播放');
      return;
    }
    // 弹幕暂停冻结/恢复
    if (status == PlayerStatus.playing) {
      danmaku.resume();
    } else {
      danmaku.pause();
    }
    // 播放意图（代理失败回退直连时保留）：切集编排中的中间态不覆盖
    if (!_switching) {
      if (status == PlayerStatus.playing) {
        _userWantsPlaying = true;
      } else if (status == PlayerStatus.paused ||
          status == PlayerStatus.completed) {
        _userWantsPlaying = false;
      }
    }
    // 连播断链诊断留痕（2026-09-23）：completed 到达时两道闸门的状态——
    // 有这行没 episodeEnd = completed 被本函数丢弃；没这行 = 内核没发
    if (status == PlayerStatus.completed) {
      debugPrint('[DSDEBUG] host completed: switching=$_switching '
          'autoNext=$_autoNextCounting');
    }
    // 切集编排中：旧内核迟到的 completed 不驱动连播状态机（隔集跳过根因，
    // 详见 _switching 注释）。典型重入路径：跳片尾已触发 playEpisode(下一集)
    // 并重置 _autoNextCounting，旧视频解析窗口内播完 → completed 再触发一次
    if (_switching) return;
    // 单集播完：按循环模式决定后续（停止/连播/回环/重播）
    if (status == PlayerStatus.completed && !_autoNextCounting) {
      _autoNextCounting = true;
      _record();
      _onEpisodeEnd();
    }
  }

  /// 代理失败/断流回退直连一次：优先极速播放代理记录的原始直连目标，
  /// 其次源代理改写前的 rawUrl。保留当前位置、倍速与播放/暂停意图，
  /// 不重置播放状态机（走 silent 起播）。返回是否触发了回退。
  bool _fallbackToDirectOnce() {
    if (_proxyFallbackDone) return false;
    final kernel = player;
    if (kernel == null) return false;
    final fp = _fastPlayFallback;
    final result = currentPlayResult.value;
    String? target;
    Map<String, String> headers = const {};
    if (fp != null) {
      target = fp.url;
      headers = fp.headers;
    } else {
      final raw = result?.rawUrl;
      if (raw != null && raw.isNotEmpty) {
        target = raw;
        headers = result?.rawHeaders ?? const {};
      }
    }
    if (target == null) return false;
    _proxyFallbackDone = true;
    _fastPlayFallback = null;
    final pos = kernel.positionInMilliseconds ~/ 1000;
    final speed = kernel.basePlaybackSpeed;
    final wasPlaying = kernel.playerStatus.value.isPlaying ||
        _userWantsPlaying;
    SmartDialog.showToast('代理播放失败，已回退直连重试');
    unawaited(_startPlay(
      target,
      headers,
      seekSeconds: pos,
      speed: speed,
      autoplay: wasPlaying,
      silent: true,
      bypassFastPlay: true,
    ));
    return true;
  }

  /// 代理播放防污染自愈（2026-09-12）：内核报 dataStatus=error 且本集
  /// 携带改写前的原始直链/极速播放代理目标时，直连重试一次——代理端点
  /// 失效不再扩散成「全部视频无法播」。resolving=true 说明是新一轮编排，
  /// 忽略旧错误。rawUrl 由 applyProxy/applyFixAd 改写时携带（非改写结果
  /// 恒 null）；极速播放走内置/外部代理时由 _fastPlayFallback 记录。
  void _onDataStatusChanged(DataStatus ds) {
    if (ds != DataStatus.error || resolving.value) {
      return;
    }
    if (_fallbackToDirectOnce()) return;
    // 显式 init.error 也走降级状态机（§5.1 watchdog「或 init.error」分支；
    // 代际校验在 _handlePlayStall 内置，已耗尽态幂等短路）
    unawaited(_handlePlayStall(_playSeq, 'init.error'));
  }

  /// 当前线路按播放顺序排列的集数索引（倒序时整条序列翻转）
  List<int> playSequence() {
    if (lines.isEmpty) return const [];
    final seq = List<int>.generate(
        lines[lineIndex.value].episodes.length, (i) => i);
    return orderReversed.value ? seq.reversed.toList() : seq;
  }

  /// 播放序列中当前集的相邻集；越界返回 null
  int? _seqNeighbor(int delta) {
    final seq = playSequence();
    if (seq.isEmpty) return null;
    final pos = seq.indexOf(episodeIndex.value);
    if (pos < 0) return null;
    final next = pos + delta;
    return (next >= 0 && next < seq.length) ? seq[next] : null;
  }

  /// 单集播完/跳片尾到点：循环模式状态机
  void _onEpisodeEnd() {
    // 定时关闭「等待播完」拦截（§4.1）：到点时正在播，播完事件先走定时
    // 服务（暂停/退出APP），不进循环状态机
    if (sleepTimerService.isWaiting) {
      _autoNextCounting = false;
      sleepTimerService.handleWaiting();
      return;
    }
    debugPrint('[DSDEBUG] episodeEnd mode=${repeatMode.value} '
        'line=${lineIndex.value} ep=${episodeIndex.value}');
    switch (repeatMode.value) {
      case PlayRepeatMode.stop:
        _autoNextCounting = false; // 播完停止
        _musicVideoStopped();
        _maybeAutoNextVod();
      case PlayRepeatMode.oneLoop:
        SmartDialog.showToast('单集循环');
        playEpisode(lineIndex.value, episodeIndex.value); // 重播当前集
      case PlayRepeatMode.sequence || PlayRepeatMode.listLoop:
        final next = _seqNeighbor(1);
        if (next != null) {
          SmartDialog.showToast('已自动连播下一集');
          playEpisode(lineIndex.value, next);
        } else if (_mergeMode &&
            !mergeFailed.value &&
            (_mergeHasMore || mergeLoading.value)) {
          // 合并播放跨批续播：当前条目已播完但后续页还在路上，等新条目
          // 到达后自动接着播，不误报「播放完毕」
          _mergeAutoNextWaiting = true;
          SmartDialog.showToast('正在加载后续条目…');
        } else if (repeatMode.value == PlayRepeatMode.listLoop &&
            playSequence().isNotEmpty) {
          SmartDialog.showToast('列表循环，从头播放');
          playEpisode(lineIndex.value, playSequence().first);
        } else {
          _autoNextCounting = false;
          SmartDialog.showToast('播放完毕');
          _musicVideoStopped();
          _maybeAutoNextVod();
        }
    }
  }

  /// 整部播完结点（todo9#3，2026-09-22）：续播开关开 → 原地换片为来源
  /// 列表的下一部。入参兜底：开关关/无快照/入口不经注册列表静默，已到
  /// 列表尾提示后停住。
  /// 曾加「60s 连跳熔断」防无限跳，2026-09-23 用户拍板删除：无限跳根因
  /// （freshStart 重置顺序回归）已根修，熔断窗口与用户快进验证节奏（每部
  /// 5-10 秒拉最后一集）无法区分，纯误伤。循环若再现靠诊断日志定位
  void _maybeAutoNextVod() {
    if (!Pref.autoPlayNextVod || _sourceQueue.isEmpty) return;
    // 入口 id 优先查表：detail 响应可能把 vod.vodId 覆盖成源侧另一形态，
    // 注册列表存的是入口卡片 id（红果果查不到实锤 2026-09-22）
    final lookupId = _entryVodId ?? vod.vodId;
    var idx = DetailSourceQueue.indexOf(_sourceQueue, lookupId);
    if (idx < 0 && lookupId != vod.vodId) {
      idx = DetailSourceQueue.indexOf(_sourceQueue, vod.vodId);
    }
    if (idx < 0) return;
    final next = DetailSourceQueue.itemAt(_sourceQueue, idx + 1);
    if (next == null) {
      SmartDialog.showToast('已是来源列表最后一部');
      return;
    }
    _playNextVod(next);
  }

  /// 续播原地换片（对齐 _applySwitchedSite 重置口径）。**不走路由替换**：
  /// 同名路由 pushReplacement 在 GetX 下 binding 与旧路由销毁存在竞态
  /// （Get.put 覆盖旧实例不 onClose、旧 route dispose 又会 delete 新实例，
  /// 实锤返回卡顿与显示旧详情，2026-09-22）——详情页常驻单例换数据，
  /// 内核单例 setDataSource 换流，无路由/内核重建开销
  void _playNextVod(T4Vod next) {
    // 全新开始：无视下一部的历史集数/进度，恒第 1 集 0 秒（用户拍板）
    _freshStart = true;
    debugPrint('[DSDEBUG] vod-hop: freshStart=true next=${next.vodId} '
        'name=${next.vodName}');
    _entryVodId = next.vodId; // 入口 id 随片更新（下一跳查表用）
    // 清弹幕状态：防旧片残留渲染
    _danmakuPicked = null;
    stopLiveDanmaku();
    danmaku.clear();
    danmakuHasItems.value = false;
    danmakuCandidates.clear();
    HistoryService.to.revive(site.key, next.vodId);
    _resetForReloading(next);
  }

  /// 续播开关（海报下按钮行，todo9#3）：翻转并持久化。来源列表快照为空
  /// （不经注册列表的入口）时开启无意义，提示不开
  void toggleAutoPlayNextVod() {
    final next = !Pref.autoPlayNextVod;
    if (next && _sourceQueue.isEmpty) {
      SmartDialog.showToast('当前入口无来源列表，续播不可用');
      return;
    }
    Pref.autoPlayNextVod = next;
    SmartDialog.showToast(
        next ? '已开启续播：播完自动播放来源列表下一部' : '已关闭续播');
  }

  /// 视频播放终止（播完停止/整列表播完）：音乐挂件回前台（融合篇 §三）
  void _musicVideoStopped() {
    if (Get.isRegistered<MusicController>()) MusicController.to.videoStopped();
  }

  /// 控制栏循环按钮：循环切换模式并持久化（显式选择后不再由旧开关推导）
  void cycleRepeatMode() {
    repeatMode.value = repeatMode.value.next;
    Pref.setPlayRepeatMode(repeatMode.value.index);
    SmartDialog.showToast('播放模式：${repeatMode.value.title}');
  }

  /// 面板选播放顺序（§7.1）：设值 + 持久化 + toast（与 cycleRepeatMode 同收口）
  void selectRepeatMode(PlayRepeatMode mode) {
    repeatMode.value = mode;
    Pref.setPlayRepeatMode(mode.index);
    SmartDialog.showToast('播放模式：${mode.title}');
  }

  /// 选集面板正/倒序切换（翻播放序列，播放方向同步）
  void toggleOrder() {
    orderReversed.value = !orderReversed.value;
    SmartDialog.showToast(orderReversed.value ? '已切为倒序播放' : '已切为正序播放');
  }

  /// 抖音式上下滑切集（竖屏全屏手势，规则按模式分派）：
  /// 单集循环 → 上下滑都重播当前集（重走解析/嗅探链路）；
  /// 其余模式 → 上滑=下一集、下滑=上一集（按播放序列，尊重倒序）
  void swipeSwitchEpisode({required bool up}) {
    if (repeatMode.value == PlayRepeatMode.oneLoop) {
      SmartDialog.showToast('单集循环，重新播放本集');
      playEpisode(lineIndex.value, episodeIndex.value);
    } else {
      up ? playNext() : playPrev();
    }
  }

  /// 跳过片尾/播完是否自动续播（stop 模式一律不自动动）
  bool get _shouldAutoNext => repeatMode.value != PlayRepeatMode.stop;

  void _onPositionChanged(Duration position) {
    // 切集编排中：旧内核迟到 position 一律丢弃——5s 进度节流会把旧集画面
    // 进度写进新集历史（串集污染），跳片尾条件也会对旧集重入（同
    // _onStatusChanged 的隔集跳过根因）
    if (_switching) return;
    // 降级后真实出画（position 在走）：恢复连续降级预算（§5.2-1 连续语义）
    if (_degradeCount > 0 && (player?.firstFrameAt != null)) {
      _degradeCount = 0;
    }
    // 每 5 秒记录一次进度
    final seconds = position.inSeconds;
    danmaku.onPosition(seconds);
    // 外挂字幕 cue 驱动（自绘管线；弹幕同款广播链）
    subtitle.onPosition(position);
    if (seconds - _lastRecordPos >= 5) {
      _lastRecordPos = seconds;
      _record(seconds);
    }
    // 跳过片尾：到达 duration - tailSkip 自动续播（防重入同款标志）
    if (_tailSkip > 0 && !_autoNextCounting && _shouldAutoNext) {
      final duration = player?.duration.value ?? 0;
      if (duration > 60 && seconds >= duration - _tailSkip) {
        _autoNextCounting = true;
        _record();
        _onEpisodeEnd();
      }
    }
  }

  /// merge 模式下当前播放条目的 vodId（历史恢复稳定锚点，docs/t4/MERGE-LIST-DESIGN.md）；
  /// 非 merge / 越界返回 null
  String? get _currentMergeVodId {
    if (!_mergeMode || lines.isEmpty) return null;
    final li = lineIndex.value;
    if (li < 0 || li >= lines.length) return null;
    final eps = lines[li].episodes;
    if (episodeIndex.value < 0 || episodeIndex.value >= eps.length) return null;
    return eps[episodeIndex.value].url;
  }

  bool _vpmPlaybackStarted = false;

  /// VPM 站源播放会话上报（CrawlerEngine.playback）：首帧进度 START、
  /// 节流进度 PROGRESS、退出 STOP。失败静默，不打扰播放。
  void _reportVpmPlayback(String event, int seconds) {
    if (!site.isVpm) return;
    unawaited(
      VpmSpiderClient(site).reportPlayback(
        itemId: vod.vodId,
        reference: site.key,
        event: event,
        positionMs: seconds * 1000,
        paused: !playing.value,
      ),
    );
  }

  void _record([int? seconds]) {
    final plPlayer = player;
    final posSeconds = seconds ?? plPlayer?.position.value ?? 0;
    if (site.isVpm && posSeconds > 0) {
      _reportVpmPlayback(
        _vpmPlaybackStarted ? 'PROGRESS' : 'START',
        posSeconds,
      );
      _vpmPlaybackStarted = true;
    }
    HistoryService.to.record(
      tuple: SiteTuple(key: site.key, api: site.api, ext: site.ext, sourceType: site.sourceType),
      vod: vod,
      lineIndex: lineIndex.value,
      episodeIndex: episodeIndex.value,
      positionSeconds: seconds ?? plPlayer?.position.value ?? 0,
      durationSeconds: plPlayer?.duration.value,
      headSkip: _headSkip,
      tailSkip: _tailSkip,
      mergeVodId: _currentMergeVodId,
      mergeTid: _mergeMode ? _mergeTid : null,
      mergeCategoryName: _mergeMode ? _mergeCategoryName : null,
      // merge 历史 key 用入口条目 id：部分源 detail 回显的 vod_id 与列表
      // 不一致（贝乐虎尾缀 f_png 差异实锤），回显 id 做 key 会导致恢复查
      // 不到历史；入口 id 恢复时天然在手
      historyKey: _mergeMode ? _entryVodId : null,
    );
  }

  // ===== 外挂字幕（docs/player/SUBTITLE-DESIGN.md §四）=====

  /// 轨道面板统一入口：内嵌轨/外挂轨/关闭三分支，互斥语义在此收口——
  /// 选外挂 → 内核挂载（mpv sid 切到外挂轨；Exo 顺发 select(-1) 回禁选态）；
  /// 选内嵌 → 先清外挂状态再切内核轨（Exo 内嵌 cue 走 live 模式直写
  /// currentCue，activate 后 Overlay 渲染条件成立）；关闭 → mpv 内嵌轨回
  /// auto / Exo 禁选
  Future<void> selectSubtitle(SubEntry? entry) async {
    final kernel = player;
    if (entry == null) {
      subtitle.activate(null);
      await kernel?.loadExternalSubtitle(null);
      return;
    }
    if (entry.origin == SubOrigin.embedded) {
      // activate(embedded 条目) = live cue 模式：_cues 空表使 onPosition
      // 短路，currentCue 只由内核 cue 直写；Overlay 的 hasActiveSub 随之成立
      subtitle.activate(entry);
      await kernel?.loadExternalSubtitle(null);
      await kernel?.selectEmbeddedSubtitle(entry);
      return;
    }
    subtitle.activate(entry);
    await kernel?.loadExternalSubtitle(entry);
  }

  /// 加载本地字幕（轨道面板入口）：PathPicker（SAF）选 srt/ass/vtt →
  /// Loader 装载归一 → 激活
  Future<void> loadLocalSubtitle() async {
    final path = await PathPicker.pickFile();
    if (path == null || path.isEmpty) return;
    await loadSubtitleFromPath(path);
  }

  /// 按已知路径装载并激活字幕（[loadLocalSubtitle] 的路径直通版）：
  /// TV 盒子无 DocumentsUI（当贝实锤「没有应用可执行此操作」），SAF
  /// 通道不可达，自动化/文件管理器外部分享走此入口
  Future<void> loadSubtitleFromPath(String path) async {
    final name = path.split(RegExp(r'[\\/]')).last;
    try {
      final entry = await subtitle.addExternal(SubEntry(
        id: 'ext${subtitle.entries.length}',
        name: name,
        origin: SubOrigin.external,
        source: path,
        isLocal: true,
      ));
      await selectSubtitle(entry);
      SmartDialog.showToast('已挂载字幕：$name');
    } catch (e) {
      SmartDialog.showToast('字幕加载失败：$e');
    }
  }

  /// 轨道面板打开时刷新内嵌轨列表：mpv 轨道列表 loaded 时机不定（open 后
  /// 异步加载），开面板实时拉取最准，不做定时回填
  void refreshEmbeddedSubs() {
    subtitle.setEmbedded(player?.embeddedSubtitles ?? const []);
  }

  /// 换集/换源/换线路统一清理（§4.5）：外挂表/激活态/cue 全清 + 内核
  /// loadExternalSubtitle(null)（mpv 内嵌轨回 auto；Exo 回禁选态）
  void _clearSubtitleForNewEpisode() {
    subtitle.resetForNewEpisode();
    player?.loadExternalSubtitle(null);
  }

  /// 源侧 subs 协议字幕自动挂载（SUBTITLE-DESIGN.md §八 P2）：起播成功后
  /// 挂第一条（Pref.subtitleAutoLoadProtocol 可关）。装载失败静默——协议
  /// 字幕是增强特性，不干扰起播主链；换集清理代际（resetForNewEpisode）
  /// 已把过期装载作废
  Future<void> autoLoadProtocolSubs() async {
    if (!Pref.subtitleAutoLoadProtocol) return;
    final result = currentPlayResult.value;
    final subs = result?.subs ?? const [];
    if (subs.isEmpty) return;
    try {
      final first = subs.first;
      final loaded = await subtitle.addExternal(
        SubEntry(
          id: 'proto0',
          name: first.name.isEmpty ? '协议字幕' : first.name,
          origin: SubOrigin.external,
          lang: first.lang.isEmpty ? null : first.lang,
          source: first.url,
        ),
        // 字幕与视频同域防防盗链：代理开时用原始头（rawHeaders），否则产物头
        headers: (result?.rawHeaders?.isNotEmpty == true)
            ? result!.rawHeaders!
            : (result?.headers ?? const {}),
      );
      debugPrint('[DSDEBUG] autoLoadProtocolSubs: id=${loaded.id} '
          'cues=${loaded.cueCount} entries=${subtitle.entries.length}');
      await selectSubtitle(loaded);
    } catch (_) {
      // 静默：协议字幕缺失/下载失败不影响播放
    }
  }

  /// 「更多」菜单：跳过片头/片尾设置（滑条 UI 在 widgets/detail_dialogs.dart）。
  /// 写当前片记忆并立即生效（片头即时 seek，片尾等下次到点）。
  Future<void> editSkipPrompt() async {
    final (head, tail) = await showSkipPromptDialog(_headSkip, _tailSkip);
    if (head == null || tail == null) return;
    final oldTail = _tailSkip;
    _headSkip = head;
    _tailSkip = tail;
    _record(); // 立即写回历史记录（含 headSkip/tailSkip 字段）
    SmartDialog.showToast('已保存本片跳过设置');
    // 片头立即生效：当前仍在片头内则 seek 过去
    if (_headSkip > 0 && (player?.position.value ?? 0) < _headSkip + 5) {
      await player?.seekTo(Duration(seconds: _headSkip));
    }
    if (_tailSkip > oldTail) {
      SmartDialog.showToast('片尾将在结束前 $_tailSkip 秒自动跳过');
    }
  }

  /// 倍速记忆收口：菜单变速写回全局默认（长按临时倍速不经过此）。
  void persistSpeed(double v) {
    if (Pref.rememberSpeed) {
      GStorage.video.put(VideoBoxKey.playSpeedDefault, v);
    }
  }

  /// 分享当前集（刷剧 chrome 动作列，docs/ui/BINGE-WATCH-DESIGN.md §4.3）：
  /// 只有拿到 http(s) 直链才拉起系统分享；嗅探/待解析源没有可分享地址，
  /// 明确 toast 而不是分享一段空链接。播放状态机零改动
  Future<void> shareCurrentEpisode() async {
    final result = currentPlayResult.value;
    final url = result == null ? '' : qualityUrlOf(result);
    if (url.isEmpty || !url.startsWith('http')) {
      SmartDialog.showToast('当前集地址不可分享');
      return;
    }
    final line = lines.isEmpty
        ? null
        : lines[lineIndex.value.clamp(0, lines.length - 1)];
    final ep = line == null || line.episodes.isEmpty
        ? null
        : line.episodes[episodeIndex.value.clamp(0, line.episodes.length - 1)];
    final name = stripNameHtml(displayVodName);
    final title = _mergeMode && ep != null
        ? formatOsdEpisodeTitle(name, episodeIndex.value + 1)
        : (ep == null ? name : '$name ${ep.name}');
    final text = '$title\n$url';
    await SharePlus.instance.share(ShareParams(text: text));
  }

  /// 移动端进画中画（顶栏按钮与 autoPiP 统一入口，docs/player/PLAYER-FIX-BATCH4-DESIGN.md
  /// -DESIGN.md §一）：先登记 PiP 小窗视图——纯播放视图 + 切集回调、隐藏
  /// 控制层（不传 sheets/pip/全屏钮，壳子 UI 不进小窗），再触发系统 PiP。
  /// 覆盖路由的推/弹由 PipService 依原生 pipModeChanged 驱动
  Future<void> enterPip() async {
    // 小窗被点叉关闭（PipService 一次性回调）：销毁播放，杜绝后台出声
    PipService.onClosed = _stopForPipClosed;
    final kernel = player;
    if (kernel != null) {
      kernel.showControls.value = false;
      PipService.pipViewBuilder = () => buildKernelView(
            kernel,
            KernelViewConfig(
              title: stripNameHtml(displayVodName),
              osdTitleBuilder: () => osdTitle,
              coverUrl: displayVodPic,
              onPrevEpisode: playPrev,
              onNextEpisode: playNext,
              onSwipeEpisode: (up) => swipeSwitchEpisode(up: up),
              // 纯播放视图：不抢占内核的全屏入口注册表（归内嵌实例所有）
              registerEntries: false,
            ),
          );
    }
    final ok = await PipService.enterPip();
    if (ok && kernel != null && kernel.isVertical.value) {
      // 竖屏剧小窗按 9:16（默认 16:9 两条大黑边）
      await PipService.setAspectRatio(9, 16);
    }
    if (!ok && PlatformUtils.isAndroid) {
      SmartDialog.showToast('当前设备不支持画中画');
    }
  }

  /// PiP 小窗被点叉关闭的收尾（系统只退出 PiP 不停播）：销毁播放器实例，
  /// 先停后释放同 onClose 次序；页面本身保留，回 app 停留在详情页
  void _stopForPipClosed() {
    final k = player;
    if (k == null) return;
    player = null; // 先断视图（播放区切回未播态），再销毁实例
    k
      ..pause()
      ..releasePlayCount();
    BackgroundPlay.stop();
    if (Get.isRegistered<MusicController>()) MusicController.to.videoStopped();
  }

  /// 投上即停本地（DLNA-CAST §6，对齐 FongMi onCasted）：pause 本地内核
  /// （不出声不出帧）+ 摘后台播放。**不销毁内核实例**——顶栏投屏钮高亮/
  /// 「会话 active 直达面板」（§4）都依赖内核视图存活，销毁实例会把顶栏
  /// 一起摘掉（真机实锤：投出后再点投屏钮「未找到控件 player.cast」）。
  /// 详情页保留可继续浏览/切集；切集/换线后续走 _startPlay 入口换投分支。
  /// （PiP 小窗无顶栏，UI 路径天然不可达投屏钮；自动化触发时本方法同样
  /// 安全——pause 不依赖窗口形态）
  void stopLocalForCast() {
    final k = player;
    if (k == null) return;
    if (k.isFullScreen.value) {
      // 全屏中投出（自动化路径）：先退全屏，面板入口回内嵌顶栏
      k.triggerFullScreen(status: false);
    }
    k.pause();
    BackgroundPlay.stop();
    if (Get.isRegistered<MusicController>()) MusicController.to.videoStopped();
  }

  void toggleFavorite() {
    FavoriteService.to.toggle(
      SiteTuple(key: site.key, api: site.api, ext: site.ext, sourceType: site.sourceType),
      vod,
    );
    isFavorite.value = FavoriteService.to.isFav(site.key, vod.vodId);
    // 统一书柜联动（docs/reader/BOOKSHELF-DESIGN.md §3.3）：小说/漫画源收藏时
    // 书架同步生成在线条目（「我的收藏」行为不变）；取消收藏同步摘除，
    // 已下载/本地导入的条目仅摘标记保留
    final kind = resolveSourceKind(site);
    if (kind != SourceKind.video && !vod.isAction) {
      final tuple =
          SiteTuple(key: site.key, api: site.api, ext: site.ext, sourceType: site.sourceType);
      if (isFavorite.value) {
        NovelDownloadService.to.addOnlineEntry(
          tuple: tuple,
          vodId: vod.vodId,
          vodName: vod.vodName,
          vodPic: vod.vodPic,
          author: vod.director,
          sourceKind: kind == SourceKind.comic ? 'comic' : 'novel',
        );
      } else {
        NovelDownloadService.to
            .removeOnlineEntry(tuple: tuple, vodId: vod.vodId);
      }
    }
  }

  /// 换源入口：弹出站源选择 → 搜索同名影片切换
  Future<void> switchSitePrompt(BuildContext context) async {
    // 特化 tab 链（docs/ui/CUSTOM-NAV-TAB-DESIGN.md §三）：换源收敛在该
    // tab 过滤域内、applyCurrent:false 不污染全局 current，选中后写 tab
    // 作用域记忆。tab 已删/停用（反查落空）退化全局行为，天然兜底
    final cfg = _scopeConfig;
    if (cfg != null) {
      final picked = await showSitePicker(
        context,
        filter: (s) => matchCustomTab(cfg, s),
        currentSiteKey: site.key,
        applyCurrent: false,
        scopeLabel: cfg.label,
      );
      if (picked == null || picked.key == site.key) return;
      SiteController.to.setScopedSite(cfg.id, picked);
      await switchSite(picked);
      return;
    }
    final picked = await showSitePicker(context);
    if (picked == null || picked.key == site.key) return;
    await switchSite(picked);
  }

  /// args.tabId 反查当前配置（ShellController 持有；壳未注册/查无 = 已删
  /// 或停用 → null 走全局换源）
  CustomTabConfig? get _scopeConfig {
    if (_tabId == null || !Get.isRegistered<ShellController>()) return null;
    return ShellController.to.customTabById(_tabId!);
  }

  /// 换源：在 [newSite] 中搜索同名影片，精确同名优先；
  /// 多个候选时弹列表让用户选择。整体在 controller 内重置，无路由竞态。
  Future<void> switchSite(T4Site newSite) async {
    if (newSite.key == site.key) return;
    // 换源 = 放弃旧源：清 py 引擎繁忙标记（同 VodController._initFromSite，
    // 2026-10-17 用户实锤切源被「引擎繁忙」拦）
    PyPluginManager.clearBusy();
    final oldSite = site;
    // 剧名可能带源插的 <em> 标签，剥掉再当搜索词
    final keyword = stripNameHtml(vod.vodName);
    // 先切换，失败回滚
    site = newSite;
    client = T4Client(newSite);
    resolver = PlayResolver(client);
    SmartDialog.showLoading(msg: '正在 ${newSite.name} 搜索同名影片…');
    List<T4Vod> candidates;
    try {
      // 换源搜索：本地引擎源按档位（新源冷启动可能 45s+，30s 会误杀并
      // 谎报「未找到」直接回滚旧源）；HTTP 源保持 30s
      final page = await LocalSourceLimits.runForSite(
        newSite,
        client.search(keyword, pg: 1),
        'search',
        httpFallback: const Duration(seconds: 30),
      );
      candidates = page.list;
    } catch (e) {
      candidates = [];
    }
    SmartDialog.dismiss(status: SmartStatus.loading);
    if (candidates.isEmpty) {
      // 回滚
      _rollbackSwitch(oldSite);
      SmartDialog.showToast('该源未找到「$keyword」，已保留原源');
      return;
    }
    final exact = candidates.where((e) => e.vodName == keyword).toList();
    if (exact.length == 1 || candidates.length == 1) {
      _applySwitchedSite(exact.isNotEmpty ? exact.first : candidates.first);
      return;
    }
    // 多候选：弹选择列表
    final chosen = await showSwitchCandidateDialog(newSite.name, candidates);
    if (chosen == null) {
      _rollbackSwitch(oldSite);
      return;
    }
    _applySwitchedSite(chosen);
  }

  void _rollbackSwitch(T4Site oldSite) {
    site = oldSite;
    client = T4Client(oldSite);
    resolver = PlayResolver(client);
  }

  void _applySwitchedSite(T4Vod newVod) {
    _resetForReloading(newVod);
    SmartDialog.showToast('已切换到 ${site.name}');
  }

  void playPrev() {
    final prev = _seqNeighbor(-1);
    if (prev != null) {
      playEpisode(lineIndex.value, prev);
      return;
    }
    // 跨线路回退（仅正序语义；倒序下首集就是序列尾，不再跨线）
    if (!orderReversed.value && lineIndex.value > 0) {
      final prevLine = lineIndex.value - 1;
      if (lines[prevLine].episodes.isNotEmpty) {
        playEpisode(prevLine, lines[prevLine].episodes.length - 1);
        return;
      }
    }
    SmartDialog.showToast(
        orderReversed.value ? '已经是最后一集了' : '已经是第一集了');
  }

  void playNext() {
    final next = _seqNeighbor(1);
    if (next != null) {
      playEpisode(lineIndex.value, next);
      return;
    }
    SmartDialog.showToast(
        orderReversed.value ? '已经是第一集了' : '已经是最后一集了');
  }

  @override
  void onClose() {
    debugPrint('[DSDEBUG] detail onClose: player=${player != null} '
        'kernel=${PlayerKernel.currentKernel != null} '
        'pos=${player?.position.value}');
    // 先置退出代际再停播放：防在飞播放链（解析/嗅探/降级 rebuild）迟到
    // 的 _startPlay 复活播放（见 _closed 注释）
    _closed = true;
    // 合并补页在飞请求作废：防退出后回包刷新 Rx/触发续播
    _mergeLoadGen++;
    _mergeAutoNextWaiting = false;
    mergeLoading.value = false;
    if (_vpmPlaybackStarted) {
      _reportVpmPlayback('STOP', player?.position.value ?? 0);
      _vpmPlaybackStarted = false;
    }
    _record();
    stopLiveDanmaku(); // 实时弹幕订阅随页退出清理（socket/退避计时器）
    _disarmFirstFrameWatch(); // 宿主销毁：在飞 watchdog 一并取消
    _dsWorker?.dispose();
    _musicIndexWorker?.dispose();
    // 字幕会话状态销毁（cue 表释放；position 监听随内核解绑，无独立订阅）
    subtitle.dispose();
    // 阅读进度最后兜底落盘（防抖之外的退出时机，§3.5）
    if (Get.isRegistered<ReaderController>()) {
      Get.find<ReaderController>().recordProgress();
    }
    // 定时关闭回调随页面销毁（服务单例的定时器可跨页存活，回调置空防悬挂）
    sleepTimerService
      ..onPause = null
      ..isPlaying = null
      ..flushProgress = null;
    // 先停播放再释放计数（release 可能销毁内核实例），否则 Exo/MPV 单例
    // 在页面退出后继续后台出声。死实例（切内核 release 窗口内退出页面）
    // 跳过：pause 写已销毁 Rx 抛异常，release 静态计数会误减当前单例
    final exitKernel = player;
    if (exitKernel != null && !exitKernel.isClosed) {
      exitKernel
        ..pause()
        ..removeStatusLister(_onStatusChanged)
        ..removePositionListener(_onPositionChanged)
        ..releasePlayCount();
    }
    if (player?.isFullScreen.value == true) {
      player?.triggerFullScreen(status: false);
    }
    NetSpeedMonitor.stop();
    BackgroundPlay.stop();
    // 页面销毁=视频会话结束：音乐挂件回前台（融合篇 §三）
    if (Get.isRegistered<MusicController>()) MusicController.to.videoStopped();
    super.onClose();
  }
}
