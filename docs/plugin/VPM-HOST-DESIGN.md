# VPM 宿主接入设计（第一期）

> 状态：第一期已真机跑通（多聚短剧 0.1.38 安装/启用/卡片确认，2026-12-28 用户截图）；卡片优化已落地待真机复验 ｜ 最后更新：2026-12-28 ｜ 关联代码：android/app/src/main/java/com/dsplayer/ds_player/vpm、lib/services/vpm_plugin

## 定位

为 DsPlayer 本体接入 VPM（vodplus module）扩展运行环境：用户可安装签名校验的
`.vpm` 模块包，模块以受信任同进程代码运行（非安全沙箱），宿主负责安装信任、
生命周期、页面渲染与任务作用域。协议口径以 vodplus-host-integration 技能包
（SDK 3–12）为准；开发单个模块见 vodplus-module-dev。

## 第一期已实施

- **SDK 类**：`com.fongmi.vodplus.module.*` + legado 共 50 个 Java 文件源码并入
  `android/app/src/main/java/com/fongmi/`（与技能包 sdk/src 逐文件一致）。
  选源码而非 module-sdk.jar：仓内 gradle offline，jar 需提交二进制且不可审计；
  源码可与宿主同 R8 规则保留契约（proguard keep 已加）。
  `CrawlerEngine` 引用的 `com.github.catvod.crawler.Spider` 用宿主已有实现，不重复定义。
- **Material 依赖**：`com.google.android.material:material:1.12.0`
  （ModuleUi 需要；仓内无 Material 传递版本可对齐。offline 构建首次需临时联网拉缓存）。
- **安装事务**：验 manifest 原始字节 SHA256withRSA、signer.pub 指纹 TOFU、
  files 逐文件 SHA-256、路径穿越/重复条目/未签名文件拒绝、512MiB 压缩 +
  1GiB 解包上限、ABI 校验（any/当前进程 ABI）、拒绝降级、换钥须
  publisherTransition 迁移证明、staging 原子切换失败保留旧版、只读目录策略。
  首装必须经 Dart 信任弹窗确认（展示名称/版本/开发者/指纹）后以
  `trusted=true` 安装；文件站快捷安装对 .vpm 返回 409，不绕过信任。
- **运行时**：每模块 DexClassLoader 缓存、串行生命周期
  attach→onInstall/onUpdate→onEnable→onHostReady（冷启动同版本只
  attach+onHostReady）、异常隔离+自动停用+日志环形缓冲（200 行/模块）、
  前后台/trim 派发、退出清算（PluginShutdown，限时 1.5s）。
- **Environment/HostServices**：隔离 Context（files/cache/prefs/数据库按模块）、
  log、request（HttpURLConnection，超时与 16MiB 上限）、registerSource 先落
  注册表（站源业务映射未接，停用/卸载撤销）、showModulePage 限本模块。
- **ModuleTasks**：启用周期作用域，停用/卸载/换版失效旧句柄；共享调度池、
  单模块句柄上限、周期钳制、网络变化订阅共用默认网络回调。
- **页面**：VpmModulePageActivity（独立 taskAffinity，Material3 主题）渲染
  ModulePage；PageHost 实现 message/back/style/openPage/dialog/choose/launch/
  permissions/request/widgets/systemBars 等；openSheet 第一期降级为独立页。
- **桥**：MethodChannel `com.dsplayer/vpm_plugin`
  （listModules/inspectPackage/install/setEnabled/uninstall/openPage/
  moduleLogs/markReady/setPinned/clearData/importConfig/assignConfig/
  getConfig/setSensitiveGrant/createShortcut/openSource，统一信封
  {ok,errorKind,error,...}；
  外部打开经 openedVpm{name,path} 补发）。
- **Dart**：lib/services/vpm_plugin（model+manager+incoming 接收端）、
  插件中心第 5 tab「模块」（列表/启停/卸载/打开/打开站源/置顶/日志/
  导入配置/分配配置/清除数据/添加到桌面/敏感能力授权区/导入/信任弹窗，
  UiActions id `plugins.vpm.*`，桌面诚实提示仅 Android）；
  inspectImport 新增 vpmPack 判据（根 manifest.json+signature.sig+signer.pub
  三件套，先于 dexPack 拦截）；_import 与 OpenedZipHandler 分支；
  FilePicker 加 vpm；ImportGateActivity .vpm 路由。
- **supports() 诚实口径**：仅声明 `lifecycle`、`lifecycle.visibility`、
  `tasks`、`network.events`、`page.toolbar`、`page.edgeToEdge`。
  卡片优化新增能力（置顶/配置分配/清除数据/桌面快捷方式/配置接管授权）
  为宿主管理面功能，不新增 supports 声明；桌面快捷方式与站源映射
  为部分实现（见下），不声明完整支持。
- **卡片优化（2026-12-28）**：置顶与配置接管授权持久化在注册表记录
  （更新保留、卸载随记录与已分配配置一并删除、停用不丢）；已分配
  配置存 `vpm/config/<id>/assigned.json`（合法 JSON、5MiB 上限、原子
  替换），清除数据只清 `vpm/data/<id>` 与缓存不删配置；敏感能力授权
  默认关，`VpmHost.normalizeAssignedConfig` 未授权拒绝并记日志、
  已授权才交模块 engine.normalizeConfig（站源业务调用方第二期接入）；
  添加到桌面走 ShortcutManager.requestPinShortcut + exported
  VpmShortcutActivity 转发（校验已装已启用），真机待验；
  打开站源：未注册回 noSource 明确提示，已注册回 mapped=false 与
  站源清单说明业务映射未接，不假装跳转。

## 验收表状态

| 场景 | 状态 | 说明 |
|---|---|---|
| 公共契约 | 未验证 | CheckHost 对技能包 SDK JAR 通过（exit 0）；宿主内 SDK 源码与技能包 diff 无差异；probe 真机未跑 |
| 包完整性 | 部分通过 | JVM stub 环境实测：自签 .vpm 验签通过、篡改 classes.dex 被拒；重复条目/错误架构等单测待补 |
| 版本和信任 | 未验证 | 代码已实现首装询问/拒绝降级/换钥迁移证明，真机未跑 |
| 离线启动 | 未验证 | 仅 lifecycle 模块主动装载已实现 |
| 任务释放 | 未验证 | 作用域失效已实现 |
| 页面布局 | 未验证 | 工具栏/安全区已实现，旋转/键盘待真机 |
| 底板与插槽 | 未接入 | 第二期 |
| 皮肤与播放器 | 未接入 | 第二期 |
| VPN | 未接入 | 第二期 |
| 性能 | 未验证 | 待真机三组对照 |

## 第二期清单（未接入，不声明 supports）

slots（详情插槽/跨模块）、content.handlers/music、vpn（VpnService+恢复）、
proxy、browser、skin.exclusive、fonts、catalog、dialogs（HostDialog 面板）、
settings/config、navigation、home、events、detail.*、player.*、
ui.bundled/ui.themeColors、openDetail/play/openContent 业务映射、
registerSource 站源业务映射（打开站源跳转点播）、openSheet 真面板、bundled 独立运行库资源
Context 挂载、compactSheets 面板高度。桌面快捷方式已实现待真机验。

## 已知风险

- Material 首次拉取需联网；其传递 appcompat/core 以 api 暴露的假设需构建实测。
- legado 用 record + Map.of，API 24/25 设备执行到阅读路径可能
  NoSuchMethodError（模块 minSdk 多为 26+）。
- 框架 Activity + Material3 主题下个别控件（TabLayout/Chip/AlertDialog）
  需真机冒烟。
- DexClassLoader 以 .vpm 为 dexPath 加载 classes2.dex、只读目录 rename/delete
  的 ROM 差异、含 native 模块更新重启路径，均需真机验收。
  建议先用 sample probe 包走 inspect→install→openPage 全链。
