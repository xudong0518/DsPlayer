# 合并分类（mergeList）设计

> 状态：部分实施（真机验收待做） ｜ 最后更新：2026-12-24 ｜ 关联代码：lib/models/t4/merge_play_list.dart、lib/pages/detail/detail_controller.dart
> 标杆源：贝乐虎[儿]（`drpyS_贝乐虎[儿]`）。源配置样例：
> ```json
> { "key": "drpyS_贝乐虎[儿]", "mergeList": 1, "more": { "mergeList": 1 }, ... }
> ```

## 一、背景与需求

TVBox 常规源的语义是「列表条目 = 一部影片，详情页 = 线路 + 多集选集」。
儿歌/短视频/音乐类源（贝乐虎等）相反：**一个分类列表条目 = 一集/一首**，
点开详情只返回单集，逐个点回列表体验极差。

需求：源配置声明 `mergeList: 1` 时，点击该源分类条目打开的详情页，
把**同分类的条目合成一条「合并播放」线路**的选集里；被点击的条目先播，
其余条目边播边补。选集/上下集/倒序/跳片尾/循环/进度记忆全部复用现有详情机制，
从历史进入按上次位置恢复，收藏与历史记录语义不受影响。

## 二、协议规格

| 项 | 规格 |
|---|---|
| 判定 | 源配置 `mergeList` 非 0（**顶层与 `more.mergeList` 双写法**；任一命中即生效） |
| 合并上下文 | 生效需知分类 tid——点播分类页点击时透传当前 tid；搜索/收藏等无 tid 入口走普通详情 |
| 合并线路 | 单线路 `name = '合并播放'`；每集 = 分类列表一个条目，name = 条目 vodName（缺失沿用兜底名），url 存条目 **vodId**（唯一键，同时用于播放解析与去重/定位） |
| 先播后补 | 进入详情只拉入口条目 `detail(vodId)` 立即起播；分类列表由后台逐页补齐（`ac=list`，上限 **20 页 / 500 条**） |
| 锚点源顺序 | 入口/历史恢复条目先作为锚点播种并置为当前集；分类页到达时，锚点之前的条目按源顺序插到锚点前，锚点命中后恢复尾部追加（跨页保持一致） |
| 播放链 | 选播合并条目 → `detail(vodId)` → `mergedPlayTarget` 取真实播放 url 与线路名 flag → 进入现有 PlayResolver 状态机（直链/嗅探/解析/推送全复用）；结果按 vodId 缓存 |
| 动态展示 | 详情标题、海报、播放区封面、背景、投屏、PiP、屏显（`片名 · 第 N 集`）跟随当前播放条目，名称与图片直接取分类列表元数据，不多发请求 |
| 音乐接管 | 音乐类合并详情自动生成队列；后续批次只追加当前曲之后的待播轨道，不重播当前曲、不重排已排好的随机顺序 |

## 三、实现方案（按层）

| 层 | 文件 | 改动 |
|---|---|---|
| 模型 | `lib/models/t4/t4.dart` | `T4Site.mergeList` 双写法解析与持久化；`buildMergedLine` 兼容保留 |
| 合并列表模型 | `lib/models/t4/merge_play_list.dart` | 纯数据结构 `MergePlayList`：`seed` 锚点播种、`markAnchor`、`appendItems` 去重/上限/源顺序插前/尾追加/名称与元数据刷新、`indexOfId` 索引重定位、`displayNameOfId` / `displayPicOfId`、`clear`；`maxEpisodes` 默认 500 |
| 入口与路由 | `lib/pages/common/vod_entry.dart` / `detail_controller.dart` | `openVod(categoryTid:)` → `DetailArgs.categoryTid`；仅点播分类页传入 tid |
| 控制器 | `lib/pages/detail/detail_controller.dart` | ① `_fetchDetail` 判 `site.mergeList && _mergeTid != null` 走合并分支：仅 await 入口 `detail`，用入口/历史恢复条目 `seed` + `markAnchor` 后立即置 `lines` 并起播，不等分类页全量；② `_startMergeLoad` / `_pumpMergePages` 后台逐页补齐，带加载代际与关闭守卫，旧回包丢弃；③ 补齐中若插入锚点前条目，按当前条目 vodId 重定位 `episodeIndex`、清预取；④ `mergeLoading` / `mergeFailed` 驱动选集区状态与 `retryMergeLoad()`；⑤ 跨批到达在末集等待并经 `_resumeMergeAutoNext` 自动续播；⑥ `displayVodName` / `displayVodPic` / `osdTitle` / `castDisplayTitle` 动态取当前条目；⑦ `_resolveMergePlayUrl` 按 vodId 缓存并复用预取 |
| 音乐 | `lib/services/music/music_queue.dart` / `music_controller.dart` | `MusicQueue.appendTracks` 只把新下标接随机序尾部；`MusicController.openFromDetail/takeoverFromVideo(mergeMode:)`；`appendMergedEpisodes` 校验队首 vodKey、按 id 去重、只追加当前索引之后的连续区间 |
| 历史 | `lib/services/history_service.dart` / `lib/pages/history/history_page.dart` | `record()` 支持 `mergeVodId` / `mergeTid` / `mergeCategoryName` / `historyKey`；历史 map 落 `entryVodId`，历史页重建 `T4Vod` 时优先用 `entryVodId`，使重进合并详情能命中入口上下文与上次集 |
| 选集 UI | `lib/pages/detail/episode_panel.dart` / `detail_page.dart` | `EpisodeGrid` / `EpisodeBoard` 增 `mergeLoading` / `mergeFailed` / `onRetryMerge`，顶部渲染补页状态/失败「重试」条；注册 UiActions `episode_grid.merge_retry` / `episode_board.merge_retry`；`didUpdateWidget` 仅在当前集变化时翻页，不打断用户浏览分页；标题/封面改用动态 getter |
| 屏显 | `lib/plugin/player_kernel/widgets/kernel_osd_corner.dart` 等 | `formatOsdEpisodeTitle` 输出 `'$name · 第 N 集'`，`osdTitleBuilder` 全链路透传；`SafeArea` + 统一 `StrutStyle(forceStrutHeight: true)` + 单行省略对齐 iOS |

### 关键点说明

1. **合并行的 url 语义**：merge 线路 episode.url 存 vodId 而非播放地址，
   由 `_resolveMergePlayUrl` 在 controller 层换真，**不进 resolver、不碰嗅探分支**；
   不给 `T4Episode/T4PlayLine` 加判别字段——模型公共语义不动，污染面收口在 controller。
2. **先播后补与降级**：入口条目 id 为空/详情失败才静默回退普通详情；补页失败保留
   已加载内容，选集区显示「重试」（失败页不推进，也可继续播放已有条目）。
3. **锚点与当前集**：锚点前的条目插入后列表下标会变化，当前集在 controller 层按
   url(vodId) 重定位，播放/缓存/屏显/历史仍指向同一集；音乐回调只接收当前集之后的
   新增索引，避免把已播/当前曲重复入队。
4. **跨批自动续播**：末集播完时若仍在补页或还有后续页，进入等待态并轻提示；
   新批次到达或加载结束后由 `_resumeMergeAutoNext` 收敛为切下一集/卷尾处理。
5. **收藏入口**：收藏记录保留入口 `T4Vod` 语义，不带分类上下文时走普通详情，不受合并影响。

## 四、边界与护栏

- 翻页超上限（20 页 / 500 条）：停止补页；满 500 条时一次性 toast 提示。
- 条目 vodId 为空/重复的跳过或去重；名称缺失按「条目名 > 入口/历史名 > 第N集」兜底。
- merge 源的 action/folder 条目：`openVod` 三态分发在前，不进 merge 分支。
- 搜索页对 merge 源：多数 `searchable: 0` 本就搜不了；能搜的走无 tid 退化路径。
- 补页/关闭/换源用加载代际作废旧回包，避免旧分类结果污染当前详情。
- 播放收口 `_startPlay` 带 `_startPlaySeq` 代际守卫，旧画质/旧请求不得回写当前播放状态。
- 历史页 `vodRemarks` 显示合并条目自身 remarks，不特殊处理。

## 五、测试与验收

**离线测试**（`test/`，均可在无设备环境运行）：
- `test/merge_play_list_test.dart`：基础追加/去重/名称兜底/500 上限/显示名图/clear；
  锚点源顺序（点第 2 条 → A,B,C；跨页恢复 R；锚点缺失；空页/重复页）。
- `test/music_queue_test.dart`：合并渐进追加（顺序追加、空输入、随机态保序不重播当前曲、空队首插）。
- `test/paged_controller_test.dart`：切分类后旧分类在飞的翻页结果/失败回包被代数守卫丢弃，不污染新列表。
- `test/hls_manifest_rewriter_test.dart` / `test/fast_play_exempt_test.dart`：内置代理 HLS 清单改写与后端豁免口径。
- `test/arch3/merge_play_contract_test.dart` / `test/arch3/osd_corner_contract_test.dart`：UI 契约与屏显格式。

**真机验收**（贝乐虎[儿] + dev.ps1 热重载会话；尚未完成）：
1. 点播分类页进该源 → 点任意条目 → 立即起播被点条目，选集区显示「正在加载后续条目…」，
   随后同分类条目按源顺序补齐；点头部条目先播时源顺序位置正确。
2. 上一集/下一集/倒序/跳片尾/循环横跨合并列表；补页中途播到末集能自动等待并续播。
3. 播第 3 条杀 app → 历史重进 → 恢复到第 3 条与合并线路。
4. 音乐类合并详情自动建队，补页追加不重播当前曲、随机顺序不重排。
5. 断网/坏源导致补页失败 → 保留已加载、选集区可点「重试」。
6. 首页推荐/搜索入口点该源条目 → 退化为单集播放，无报错。

## 六、实施清单

- [x] 模型层：`T4Site.mergeList` + `MergePlayList`（锚点播种/去重/上限/源顺序）
- [x] 入口层：`openVod(categoryTid:)` + `DetailArgs.categoryTid`
- [x] 控制器：先播后补 + 后台分页 + 失败重试 + 跨批续播 + 按 vodId 缓存 + 当前集重定位 + 动态展示/屏显
- [x] 音乐：`appendTracks` 保随机序 + `appendMergedEpisodes` 只追加当前之后轨道
- [x] 历史：`mergeVodId`/`mergeTid`/`mergeCategoryName`/`entryVodId` 落档与历史页恢复
- [x] UI：补页状态条 + 失败重试 + UiActions 语义 id + 动态标题/封面
- [x] 分页竞态：`PagedController` reload/loadMore 代数守卫
- [ ] 真机验收六项（§五，dev.ps1 热重载会话 + 贝乐虎[儿]等实际源）
