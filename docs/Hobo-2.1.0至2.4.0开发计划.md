# Hobo 2.1.0 至 2.4.0 开发计划

> 定稿日期：2026-12-26  
> 当前代码基线：`2.0.6+45`（`pubspec.yaml` 已为 `2.0.6+45`；`test/version_code_test.dart` 当前 `highestShippedBuildNumber = 44`，工作区含未提交的 MD Glass 2.x 样式改动 `packages/prism_ui/lib/m3_glass.dart` 等）  
> 承接文档：[`docs/Hobo-2.0.2与2.1.0开发计划.md`](Hobo-2.0.2与2.1.0开发计划.md)（原 2.0.2 的 24 项已于 v2.0.5 / v2.0.6 全部落地，本计划承接其 §3 的 5 项并合入 2026-12-26 新确认的 16 项需求）  
> 说明：本文档当前仅落盘规划，确认各版本范围与 §6 待拍板细节后再按批次开工。

---

## 1. 版本范围总览

| 版本 | 目标构建号 | 主题 | 项数 |
| --- | --- | --- | --- |
| **2.1.0** | `build 46` | 工作区收口 + 超话/分组/黑名单/赞过/关系闭环 + 评论标识与转发链 + YAWF 进阶过滤与卡片补齐 + iOS 播放器/流式下载对齐 | **Batch 0 + 11 项** |
| **2.2.0** | `build 47` | 高级搜索筛选 + 微博/评论一键翻译 + 扫码登录 + 微博内容离线归档导出（Markdown / HTML） | **4 项** |
| **2.3.0** | `build 48` | 应用内悬浮小窗 + 后台音频播放 + 视频画面比例/截帧 + 超长图分块解码引擎 | **3 项** |
| **2.4.0** | `build 49` | 重度创作（POI / 评论权限 / 编辑微博 / 投票 / 定时 / 发视频与实况图）+ 私信进阶能力 | **4 项** |
| **长期计划** | — | 桌面端扩展（Windows 适配 + 键盘快捷键） | **1 项** |
| **明确暂不做** | — | 本轮未选 4 项 + 原 2.0.2 计划 §4 排除 7 项（见 §7） | **11 项** |

---

## 2. Hobo 2.1.0（build 46）— 社交管理闭环、净化增强与 iOS 补齐

> 定位：优先完成原 2.1.0 遗留项，并集中补齐「接口稳定或纯本地、投入产出比最高」的账户与浏览闭环。

### Batch 0：工作区基线收口（前置）

| # | 任务 | 范围与要点 |
| --- | --- | --- |
| 0 | 收口当前未提交的 MD Glass 2.x 改动 | 审阅工作区未提交的 `lib/app.dart`、`lib/data/settings.dart`、`lib/ui/pages/{settings_page,ui_style_settings_page}.dart`、`lib/ui/{shell,theme}.dart`、`lib/ui/widgets/{common,frosted_half_sheet}.dart` 及 `packages/prism_ui/lib/m3_glass.dart` 等改动；跑通 `test/md_glass_style_test.dart`、`packages/prism_ui/test/widgets/m3_glass_test.dart` 与全量 `flutter test`；确认 `2.0.6+45` 已发布后同步 `test/version_code_test.dart` 的 `highestShippedBuildNumber = 45`，单独 commit 固定基线。 |

---

### Batch 1：超话、分组、黑名单、赞过与关系闭环（5 项）

| # | 功能 | 来源 | 主要落点 | 要点 |
| --- | --- | --- | --- | --- |
| 1 | 超话内发帖 + 关注 / 取关超话 | 原 2.1.0 | `lib/data/repo.dart`、`lib/ui/pages/super_topic_page.dart`、`lib/ui/pages/compose_page.dart` | 超话页头部补齐「关注 / 已关注」按钮与状态同步（兼容风控验证）；新增「在超话发帖」入口，跳转 `ComposePage` 时携带超话 `containerid` 与 `#超话[超话]#` 标签并走超话发布参数。 |
| 2 | 关注分组管理 + 本人微博修改可见范围与置顶 | 原 2.1.0 | `lib/data/repo.dart`、`lib/ui/pages/settings_page.dart` / 新增分组管理页、`lib/ui/routes.dart`、`lib/ui/pages/profile_page.dart` | 支持关注分组的新建、重命名与删除，操作后刷新 `followGroups` 缓存并同步首页栏目列表；本人微博 `showStatusActions` 补充「修改可见范围」（公开/好友圈/粉丝/仅自己）与「置顶 / 取消置顶」。 |
| 3 | 微博线上黑名单管理页 | 新确认 | `lib/data/repo.dart`、`lib/ui/pages/settings_block_page.dart` 或新增 `blacklist_page.dart` | 补齐与 `setUserBlock` 配对的「查看已拉黑用户」闭环：对接网页版黑名单列表分页接口，展示头像/昵称/拉黑操作，支持一键移出黑名单并刷新本地缓存。 |
| 4 | 「赞过的微博」列表 | 新确认 | `lib/data/repo.dart`、`lib/ui/widgets/profile_tabs.dart`、`lib/ui/pages/profile_page.dart` | 对接 `weibo.com/ajax/statuses/likelist`（及移动端回退容器），在个人主页分类胶囊补充「赞过」Tab（或本机「我的」快捷入口）；支持分页与取消点赞同步移出，他人未公开点赞时友好显示空态/私密提示。 |
| 5 | 互相关注 / 共同关注标识 + 关注/粉丝页内搜索 | 新确认 | `lib/data/models.dart`、`lib/data/repo.dart`、`lib/ui/pages/profile_page.dart`、`lib/ui/pages/relations_page.dart`、`lib/ui/widgets/user_list.dart` | `User` 模型补解析 `follow_me`（`mutual = following && followMe`）；主页关注按钮与用户列表区分展示「已关注 / 互相关注」；他人主页资料区补「共同关注」摘要与跳转列表；`RelationsPage` 增加顶部搜索框（支持本地实时过滤与远端接口检索）。 |

**验收**：模型解析单测（`follow_me`、黑名单、赞过列表）、关系搜索与超话发帖参数单测；写接口遇风控或权限限制时错误透传不静默失败。

---

### Batch 2：评论标识、转发链展开、YAWF 过滤与卡片补齐（4 项）

| # | 功能 | 来源 | 主要落点 | 要点 |
| --- | --- | --- | --- | --- |
| 6 | 评论区「博主赞过 / 置顶」标识 + 多层转发链按层展开 | 新确认 | `lib/data/models.dart`、`lib/ui/widgets/comment_tile.dart`、`lib/ui/widgets/status_card.dart`、`lib/ui/routes.dart` | `Comment` 解析 `isLikedByAuthor` / `top` 字段，在卡片与融合两种评论样式里渲染轻量化「博主赞过」「置顶」徽标；对含多层 `//@用户: ...` 的转发微博，在详情/更多菜单提供「按层查看转发链」弹层，逐层拆分作者与转评语，支持点人进主页或复制单层文本。 |
| 7 | YAWF 进阶过滤（单用户不看转发 / 空转发 / 来源小尾巴 / 折叠或高亮） | 新确认 | `lib/data/block_rules.dart`、`lib/data/settings.dart`、`lib/ui/pages/settings_block_page.dart`、`lib/ui/widgets/feed_list.dart`、`lib/ui/widgets/status_card.dart`、`lib/ui/routes.dart` | 扩展 `BlockRuleType` 与规则动作：① 新增「屏蔽来源（客户端小尾巴）」「屏蔽某用户的转发（保留其原创）」「屏蔽原博已删除/不可见的空转发」；② 黑名单规则动作可选「彻底隐藏 / 折叠为单行提示条（点按临时展开）」，并新增「关键词高亮」标记规则；③ 卡片/主页「更多」新增「不看 TA 的转发」快捷入口；④ JSON 规则导入导出与本地备份 `schema` 向后兼容。 |
| 8 | 缺失卡片补齐（直播间 / 音乐播客 / V+ 标识）+ 快转识别与一键快转 | 新确认 | `lib/data/models.dart`、`lib/data/repo.dart`、`lib/ui/widgets/status_card.dart`、`lib/ui/widgets/reply_sheet.dart` | 扩展 `page_info` 解析：识别直播间卡（封面、开播/回放徽标、观看人数、点击进内置页/外链）、音乐/音频播客卡（封面、歌名/作者、卡内跳转或试听）与 V+ 付费/专属标识；解析快转标识（`repost_type` / 快转头），在卡片顶部清晰标注「某某快转」，操作栏/长按转发支持「一键快转」，屏蔽设置同步增加「屏蔽快转」开关。 |
| 9 | 本地关注列表变动对比提醒 | 新确认 | `lib/data/followed_search.dart`、`lib/data/store.dart`、`lib/data/repo.dart`、`lib/ui/pages/relations_page.dart` | 复用现有已关注用户本地缓存，按账号保存上次全量关注快照（`uid + name + avatar`）；手动刷新关注列表或主动点击「检查关注变动」时做本地集合 diff，展示「新增关注 / 不再在关注列表中（可能被取关或销号）」，完全纯本地计算、不额外增加后台轮询开销。 |

**验收**：新增 YAWF 规则（来源/单用户去转发/空转发/折叠/高亮/备份兼容）、多层转发链拆分、直播/音频/快转卡片解析与关注快照 diff 单测。

---

### Batch 3：iOS 原生播放器与大视频流式落盘补齐（2 项，原 2.1.0）

| # | 功能 | 来源 | 主要落点 | 要点 |
| --- | --- | --- | --- | --- |
| 10 | iOS 端补齐 `HoboPlayer.swift` | 原 2.1.0 | `ios/Runner/HoboPlayer.swift`（新）、`ios/Runner/AppDelegate.swift`、`ios/Runner.xcodeproj/project.pbxproj`、`lib/data/video_device_control.dart` | 对齐 Android `hobo/player` 契约：实现 `setKeepScreenOn`（`UIApplication.shared.isIdleTimerDisabled`）与 `getBrightness` / `setBrightness`（`UIScreen.main.brightness`，退出播放页自动恢复系统原始亮度）。 |
| 11 | iOS 端大视频保存改用 `URLSessionDownloadTask` 流式落盘 | 原 2.1.0 | `ios/Runner/HoboNativeHttp.swift`、`lib/data/native_http.dart`、`lib/data/api.dart` | 在 `hobo/http` 通道新增 `downloadToFile` 方法走 `URLSession.downloadTask` 直接落盘至临时路径并回报下载进度，替代当前整包经 MethodChannel 传 `Uint8List` 的路径，消除 iOS 保存大视频时的 jetsam OOM 风险（对应 `docs/iOS适配说明.md` §7.1）。 |

**验收**：`test/ios_native_http_test.dart` 补流式下载协议测试；推送分支后通过 GitHub Actions `macos-15` 编译验证新增 Swift 文件与 Xcode project 引用无误。

---

## 3. Hobo 2.2.0（build 47）— 深度检索、跨语言阅读、扫码登录与离线归档

> 定位：打造「比官方更好搜、比轻享版更自由、比浏览器脚本更好存」的差异化核心体验。

### Batch 1：高级搜索与一键翻译（2 项）

| # | 功能 | 主要落点 | 要点 |
| --- | --- | --- | --- |
| 12 | 高级搜索条件筛选 | `lib/data/repo.dart`、`lib/ui/pages/search_page.dart` | 在搜索结果页「综合」排序行右侧新增「筛选」胶囊，弹半屏条件面板：支持**时间区间**（不限 / 24 小时 / 7 天 / 30 天 / 自定义起止日期）、**内容类型**（全部 / 仅原创 / 含图片 / 含视频）、**用户范围**（全部 / 认证用户 / 仅我关注的人）；切换筛选自动重置分页游标并展示已激活筛选角标与一键重置。 |
| 13 | 微博与评论一键翻译 | `lib/data/translator.dart`（新）、`lib/data/settings.dart`、`lib/ui/pages/settings_page.dart`、`lib/ui/widgets/status_card.dart`、`lib/ui/widgets/comment_tile.dart`、`lib/ui/routes.dart` | 卡片「更多」与评论长按菜单新增「翻译 / 隐藏译文」，译文以紧凑折叠区嵌在原文下方（保留原 `@` / `#话题#` 不破坏链接）。引擎分层：优先尝试微博自带翻译接口（若当前网页接口可用）；并支持用户在设置中配置**无中转可选引擎**（系统翻译外呼，或自填 OpenAI 兼容 / DeepL API 端点与目标语言），附按正文 hash 的内存缓存避免重复请求。 |

---

### Batch 2：扫码登录与离线内容归档（2 项）

| # | 功能 | 主要落点 | 要点 |
| --- | --- | --- | --- |
| 14 | 扫码登录（网页端二维码授权） | `lib/data/repo.dart`、`lib/ui/pages/login_page.dart`、`lib/ui/widgets/qr_code_view.dart` | 复用既有 `qr` 依赖与 `QrCodeView`：对接微博网页端二维码登录流程（申请 `qrid` → 生成二维码 → 2s 轮询扫码/确认/过期状态 → 成功后兑换完整网页 Cookie 并经 `loginWithCookie` 写入 `CookieVault`）；支持「保存二维码到相册」便于单机跳官方客户端扫一扫，并兼容多账号添加流程。 |
| 15 | 微博内容离线归档导出（Markdown / HTML） | `lib/data/archiver.dart`（新）、`lib/ui/pages/archive_page.dart`（新）、`lib/ui/routes.dart`、`lib/ui/pages/library_pages.dart`、`lib/ui/pages/profile_page.dart` | 分两级落地，避免复杂度失控：<br>**① 单条微博归档**：详情页与卡片更多菜单新增「导出离线文档」，支持导出 **Markdown**（含配套 `images/`）或 **单文件自包含 HTML**（自动适配深浅色排版），可选包含转发原博与前 N 条热门评论，支持通过系统 Share Sheet 直接分享或存至导出目录。<br>**② 批量归档任务**：在「收藏夹」与「个人主页（本人或公开他人）」提供批量归档入口，支持按时间区间/条数上限/仅原创筛选，内置限流退避（遇 418/频控自动暂停）、进度条与断点续传，落盘为可离线打开的索引 HTML + Markdown/JSON 文件夹。 |

**验收**：高级搜索 URL 拼装与响应解析单测；翻译缓存与占位符保护单测；扫码状态机单测；Markdown/HTML 导出转义、评论嵌套与断点恢复单测。

---

## 4. Hobo 2.3.0（build 48）— 媒体引擎升级：悬浮小窗、后台音频与超长图分块

> 定位：聚焦高频看图与视频体验上限，对标 Cobo 的小窗播控与超长图清晰度。

### Batch 1：应用内悬浮小窗、后台音频与播放器增强（2 项）

| # | 功能 | 主要落点 | 要点 |
| --- | --- | --- | --- |
| 16 | 应用内悬浮小窗播放 + 后台音频播放 | `lib/ui/widgets/mini_video_player.dart`（新）、`lib/ui/shell.dart`、`lib/ui/pages/video_page.dart`、`lib/data/video_device_control.dart`、`android/.../MainActivity.kt`（及轻量化前台媒体服务）、`ios/Runner/HoboPlayer.swift`、`ios/Runner/Info.plist` | **应用内小窗**：抽象独立 `VideoSessionController` 托管 `VideoPlayerController` 生命周期，避免退出 `VideoPage` 时销毁播放器；视频页顶栏新增「小窗」按钮，缩回主壳根 `Overlay` 右下角可拖拽贴边小窗（支持播停、关闭、点击无缝还原全屏，兼顾手机底栏与平板侧栏/双栏安全区）。<br>**后台音频播放**：视频页更多菜单与设置页提供「后台音频播放」开关（默认关闭）；开启后 Android 通过轻量前台媒体通知保活并处理 `AudioFocus` 抢占暂停，iOS 配置 `UIBackgroundModes: audio` 与 `AVAudioSession(.playback)`，实现熄屏/切应用续听播客或长视频。 |
| 17 | 视频画面比例切换与单帧截图 | `lib/ui/pages/video_page.dart`、`lib/data/media_saver.dart`、`lib/data/system_share.dart` | 视频页更多菜单新增**画面填充模式**（适应 / 铺满裁剪 / 16:9 / 4:3，按单次会话或默认记忆）；新增**截取当前画面**按钮（优先 `RepaintBoundary` / 原生帧提取，注意 Android `SurfaceView` 与 `TextureView` 兼容性——必要时由原生 `PixelCopy` 或 `MediaMetadataRetriever` 按当前毫秒抽帧，避免截出黑屏），截完支持一键存相册或系统分享。 |

---

### Batch 2：超长图分块解码引擎（1 项）

| # | 功能 | 主要落点 | 要点 |
| --- | --- | --- | --- |
| 18 | 超长图分块解码（Tiling） | `lib/ui/widgets/tiled_long_image.dart`（新）、`lib/ui/pages/image_viewer_page.dart`、`android/.../MainActivity.kt`、`ios/Runner/HoboImageTiler.swift`（新） | 当原图高度超过安全阈值（例如 `height > 4096px` 或高宽比 `> 3.5`）时，自动切换分块渲染路径：基于磁盘已缓存的原图文件，按视口可见范围异步切片解码（Android 用 `BitmapRegionDecoder`、iOS 用 `CGImageSource` 局部裁剪），只保留可见区及上下各 1 块缓冲并及时释放离屏 `ui.Image`；与现有 Hero 展开、长图自动铺宽、1.6x 滑动、双指缩放及单指下拉关闭保持完全一致。 |

**验收**：小窗边界吸附与状态切换 widget 测试；超长图分片区间计算与 LRU 释放单测；Android 模拟器实测长图缩放不模糊/不黑块、视频小窗切页不断播、截图非黑屏。

---

## 5. Hobo 2.4.0（build 49）— 重度创作能力与私信进阶

> 定位：集中处理强依赖微博网页写接口与风控校验的创作及私信进阶能力，动工前先跑一轮接口实测再逐项合入。

### Batch 1：发博元数据、权限控制、编辑、投票与定时（2 项）

| # | 功能 | 主要落点 | 要点 |
| --- | --- | --- | --- |
| 19 | 发博附带地理位置 POI + 评论权限控制 | `lib/data/repo.dart`、`lib/data/composer_models.dart`、`lib/ui/pages/compose_page.dart`、`lib/ui/routes.dart` | **POI**：发博工具栏新增位置图标，弹半屏 POI 搜索（复用现有附近城市或手动输入地点搜索 `place/nearby/pois`），选中后展示可清除的地点胶囊，发博时附带 `poiid` / 坐标参数。<br>**评论权限**：发博页与本人微博「更多」菜单新增评论权限选项（所有人 / 仅粉丝 / 仅我关注的人 / 仅博主本人，以及关闭/开启评论精选），调用 `comment_manage_info` 相关接口。 |
| 20 | 编辑已发布微博 + 发起投票 / 定时发博 | `lib/data/repo.dart`、`lib/ui/pages/compose_page.dart`、`lib/ui/pages/library_pages.dart`、`lib/ui/routes.dart` | **编辑微博**：本人微博「更多」新增「编辑微博」，以编辑模式打开 `ComposePage` 回填原正文、原图 `pic_ids` 与可见范围，提交 `weibo.com/ajax/statuses/edit`（受会员/时间窗限制时清晰展示服务端提示）。<br>**发起投票**：发博页支持挂载投票卡片（标题、2–20 选项、单/多选、截止时长），先创建投票获取对象 ID 再随微博发布。<br>**定时发博**：发博页支持选择未来 14 天内发布时间（对接网页端定时发布参数），并在草稿箱/发布页提供「待发定时微博」列表查看与取消。 |

---

### Batch 2：富媒体发布（1 项）

| # | 功能 | 主要落点 | 要点 |
| --- | --- | --- | --- |
| 21 | 发视频（分片上传）与发实况图 | `lib/data/video_uploader.dart`（新）、`lib/data/repo.dart`、`lib/ui/pages/compose_page.dart` | **发视频**：选单条本地视频（互斥于 9 图），对接微博网页端分片上传链路（`init` 申请上传会话 → 按块上传并显示实时进度与取消/重试 → `check/commit` 获取 `media_id` → 随正文发博），支持读取时长/大小校验与默认封面预览。<br>**发实况图**：发博选图若识别到实况照片（Android Motion Photo 拆出静态帧 + MP4，iOS 从 PhotoKit 读取配对视频），按网页端实况图关联字段上传；若开工摸底发现网页端实况图上传被官方强绑定 App 签名，则保留本地识别提示并明确降级说明，不做脆弱硬拼。 |

---

### Batch 3：私信进阶（1 项）

| # | 功能 | 主要落点 | 要点 |
| --- | --- | --- | --- |
| 22 | 私信撤回/删除、微博转发到私信、富媒体气泡渲染 | `lib/data/repo.dart`、`lib/data/models.dart`、`lib/ui/pages/chat_page.dart`、`lib/ui/routes.dart` | **消息管理**：长按聊天消息支持「撤回」（自己 2 分钟内发出，调用撤回接口并本地替换为撤回提示）与「删除单条记录」。<br>**微博分享到私信**：微博「更多」菜单新增「发给私信好友」，弹最近会话/关注好友选择器，附带可选留言直接发送微博分享消息。<br>**富媒体气泡**：升级 `ChatMessage` 模型与 `_Bubble`，原生渲染私信内收到的**微博卡片**（点开进 `DetailPage`）、**语音消息**（点击内联播放与时长条）及**短视频消息**（封面预览并拉起 `VideoPage`）。 |

---

## 6. 长期计划（保留自原文档）

| # | 功能 | 切入点与说明 |
| --- | --- | --- |
| L1 | 桌面端扩展（Windows 适配 + 键盘快捷键） | 复用现有平板侧栏 + `TwoPaneScaffold` 双栏骨架，补齐 Windows 窗口管理、WebView2 登录或扫码登录、以及高频键盘快捷键（`Ctrl+1..4` 切栏、`Ctrl+R` 刷新、`J/K` 上下条、`Space` 播停、`Esc` 返回/清右栏）。 |

---

## 7. 明确暂不做（排除备查）

### 本轮对比确认未纳入（4 项）
1. 极简「禅模式」展示开关（隐藏 IP 属地 / 认证会员标 / 互动数字）与本地已读灰显
2. iOS 原生系统画中画（PiP）与信息流 Wi-Fi 静音自动播放
3. 桌面小组件（Android AppWidget / iOS WidgetKit）
4. 发博前轻量图片编辑（旋转 / 裁剪 / 涂鸦打码）

### 沿用原 2.0.2 计划 §4 既定排除（7 项）
5. 底栏/侧栏「消息」未读红点 + `@我` 并入通知中心
6. 评论区「只看博主」筛选
7. 看图页图片 90° 手动旋转
8. 看图页长按识别图中二维码
9. WebDAV 云备份
10. 外部应用分享图文到 Hobo 发博（`ACTION_SEND` / `ACTION_SEND_MULTIPLE`）
11. Android 后台系统通知（含超话一键全签进度条）与隐私应用锁 / 多任务模糊遮罩

---

## 8. 动工前需确认的 4 个关键设计点（附建议方案）

1. **一键翻译（#13）的引擎边界**：
   - *建议*：优先探测微博自带翻译接口；同时在设置中提供「调用系统翻译」与「自填 OpenAI 兼容 / DeepL 端点」作为可选后端，确保无自建中转服务器且长期不失效。
2. **离线归档（#15）的默认形态**：
   - *建议*：单条导出提供「Markdown + 图片目录」与「单文件离线 HTML」二选一；批量归档先覆盖「收藏夹」与「指定主页按时间范围」，图片默认可选「原图 / 缩略图 / 仅文字」，遇限流自动暂停并支持断点续传。
3. **2.4.0 重度写接口（#19–#22）的前置验证约定**：
   - *建议*：编辑微博、发起投票、定时发博、视频分片上传、发实况图与私信撤回均强依赖 `weibo.com` 网页写接口及账号风控策略；进入 2.4.0 前先写轻量 `tool/` 探测脚本核实当前接口状态，能稳定跑通的做完整原生，受官方私有签名强限制的（例如实况图网页端上传若被封堵）提前标明边界并优雅降级。
4. **视频截图（#17）与后台音频（#16）的原生通道策略**：
   - *建议*：视频单帧截图在 Android 上通过原生 `MediaMetadataRetriever` / 帧提取通道规避 `SurfaceView` 截出黑屏；后台音频复用现有 `video_player` 引擎，仅在原生层补充最小化的 Android 前台媒体服务通知与 iOS `AVAudioSession(.playback)` 配置，不替换底层播放器。

---

## 9. 统一质量门禁与验证约定

每个 Batch 收尾均须满足：
1. **静态分析**：`flutter analyze --no-pub --no-fatal-infos` 保持 0 error / 0 warning；
2. **自动化测试**：`flutter test --no-pub` 全绿（重点守护 `test/tablet_layout_test.dart`、`test/version_code_test.dart` 与每批新增的解析/状态单测）；
3. **跨平台对齐**：凡新增 Android 原生通道（`hobo/player` 扩展、截图、分块解码、后台音频），同步评估 iOS Swift 实现并在 `ios/Runner.xcodeproj/project.pbxproj` 完整注册，通过 CI `macos-15` 编译验证；
4. **模拟器规范**：雷电模拟器实测严禁 `adb shell wm size` / `wm density` 覆写，仅用模拟器自带旋转，收尾核对 `wm size` / `wm density` 无 override；
5. **实测披露**：未在真实登录账号完成在线写操作实测的远端写接口，须在对应版本的 `docs/release-notes-*.md` 如实注明。
