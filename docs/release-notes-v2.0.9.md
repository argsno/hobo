# Hobo v2.0.9（build 47）更新日志

> 本次版本修复超长图导出模糊、看图切换显示文件大小、Prism 弹窗按钮长按拖出后按下态不释放三个问题，并把发现页的热搜与推荐博文改成胶囊分页、搜索历史改为整段可折叠；同步修复 TiebaFrosted / bifu 的 prism_ui 副本。
>
> **本次重建补充**：修复关注流按时间刷不全、登录态过几天就掉、看图切换仍有进度条三个问题——关注流修正续页游标 / 续看快照 / 空页判定并优先走网页版严格按时间的 `friendstimeline`；登录态补全 ALC / ALF 等 Cookie 域并接入基于 ALC 的静默续期；看图切换改为模糊缩略图占位后高清淡入。

## 问题修复

- **关注流无法按时间刷全**：续看快照只存 60 条却带整条列表底部的游标，重启后一续页就跳过中间博文；刷新没有新微博时底部游标又被第一页游标覆盖，续页反复拉已经加载过的页；整页为空（广告 / 被过滤）也会被当成到底。现在 `FeedController` 记录每页起始游标，快照只存切片内部页边界；刷新保留旧列表底部游标，空页但游标继续前进时继续翻。关注流同时优先走网页版严格按时间的 `weibo.com/ajax/feed/friendstimeline`，失败回退 `m.weibo.cn/feed/friends`。
- **登录态过几天就掉**：补全 `passport.weibo.com` / `login.sina.com.cn` / `.sina.com.cn` 的 Cookie 采集（ALC / ALF / SUBP），新增基于 ALC 的 `visitor → genvisitor2 → sso/v2/login?source=visitor_restore` 静默续期；启动 / 回前台 / 每小时检查，距上次续期满 24 小时、SUB 全部消失或登录接口返回 `-100` 时尝试续期，失败只退避、不删会话。单域 `SUB=deleted` 不再被当成整个账号登出；冷启动只补 WebView Cookie 不再清空，扫码登录保留完整域表。
- **旧登录态需重新登录一次**：旧版本建立的登录态没有采集 ALC，且旧版冷启动会清空 WebView，所以升级后自动续期要等一次重新登录采集到 ALC / ALF 后才会生效；旧登录态在过期前仍可正常使用。
- **生成长图超长时变糊**：旧逻辑用「总像素高 ≤ 12000px」兜底，海报一长就整体压低倍率，九图竖排等超长海报的宽度只剩几百像素。现在固定 1080px 宽导出，按 2048px 高的条带从 `RepaintBoundary` 逐块栅格化，并通过新增的 `PngStreamEncoder` 流式编码 PNG；峰值内存只与单条带有关，高度不再影响清晰度。导出期间按钮显示「正在生成 xx%」进度。
- **看图切换出现进度条**：切换图片时不再显示任何进度条 / 百分比 / 菊花；有缩略图时先显示模糊占位，高清就绪后 240ms 交叉淡入，没有独立缩略图时只留深色底。
- **Prism 弹窗按钮按下态卡住**：`PressSurface` 的自定义 `TapGestureRecognizer` 在弹窗等非滚动容器里会被手势竞技场自动接受；长按后拖出超过阈值时 Flutter 只静默停止跟踪，不回调 `rejectGesture`，导致按下态永不释放。现在 `didStopTrackingLastPointer` 时若尚未正常结束 / 取消 tap 会补发一次释放通知，拖出后灰底立即消失，普通点击不受影响；hobo / TiebaFrosted / bifu 三份 prism_ui 副本已同步，并各补了 3 条回归测试。

## 体验改进

- **发现页胶囊双页**：热搜与推荐博文改为「热搜 / 推荐博文」胶囊两页，支持点按与横滑切换；推荐页保留频道胶囊、屏蔽过滤、下拉刷新与分页。
- **搜索历史可折叠**：整段可收起 / 展开，清空后标题一并隐藏。
- **推荐博文页**：改用统一 `StatusList`，保留卡片操作、屏蔽命中统计、下拉刷新与续页。

## 安装包与校验

- **Android ARM64 精简包**：`hobo-2.0.9-arm64.apk`（`arm64-v8a`，`build 47`，`23.1 MB` / `24,171,219 bytes`）
  - SHA-256：`478ff8856ca730d616deccea057c1811b6e80cb434bbdd3164f972902a6a1a02`
- **Android 通用包**：`hobo-2.0.9-universal.apk`（`arm64-v8a` / `armeabi-v7a` / `x86_64`，`build 47`，`64.0 MB` / `67,100,005 bytes`）
  - SHA-256：`b5a7a0547fa343334c3e9125de914f9779d346fe68f5aa309b696f483db4682b`
- **iOS / iPadOS 未签名包**：`Hobo-2.0.9-47-unsigned.ipa`（由 GitHub Actions `macos-15` 自动构建并挂接至本 Release，校验值见 `.sha256` 附件）

> Android 两个安装包使用相同的 `versionCode = 47`，均为 debug 签名仅供测试与自装；可覆盖 v2.0.8 直接升级，登录态与设置保留。

## 兼容性与验证

- **模拟器实测**（`emulator-5554`，Android 14，原生 `2560×1440 @320dpi`）：三端 Prism 弹窗长按拖出后按下态即时释放且不误触发；hobo 发现页双胶囊与搜索历史折叠 / 展开 / 清空；生成长图保存 `1080×3733`（3.1 MB）与 `1080×5315`（4.5 MB，9 图长文）两张 PNG，文字与图片清晰、分条带无缺块；多图查看切换正常。
- `flutter analyze`：0 error / 0 warning（19 条既有 info）；`flutter test`：528 通过，1 条既有失败 `comment_pics_render_test` 依赖未随仓库分发的 `build/hotflow-*.json` 样本（CI 的 iOS 用例集已排除它）。
- **模拟器实测（2.0.9 build 47，`emulator-5554`，Android 14，2560×1440 @320dpi）**：关注流刷新后走网页版 `friendstimeline`，首条与接口返回一致、向下时间严格递减；看图打开先模糊占位后高清淡入，横滑 1/7 → 2/7 → 3/7 无任何进度条；旧登录态因不含 ALC，重新登录一次后才会启用静默续期。
- 超过旧 12000px 高度上限的导出路径由 widget 端到端测试覆盖（140 段正文导出 `1080×17864`）；iOS IPA 由本次 tag 触发的 GitHub Actions 构建并挂载。
