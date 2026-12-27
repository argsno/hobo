# Hobo v2.0.9（build 47）更新日志

> 本次版本修复超长图导出模糊、看图切换显示文件大小、Prism 弹窗按钮长按拖出后按下态不释放三个问题，并把发现页的热搜与推荐博文改成胶囊分页、搜索历史改为整段可折叠；同步修复 TiebaFrosted / bifu 的 prism_ui 副本。

## 问题修复

- **生成长图超长时变糊**：旧逻辑用「总像素高 ≤ 12000px」兜底，海报一长就整体压低倍率，九图竖排等超长海报的宽度只剩几百像素。现在固定 1080px 宽导出，按 2048px 高的条带从 `RepaintBoundary` 逐块栅格化，并通过新增的 `PngStreamEncoder` 流式编码 PNG；峰值内存只与单条带有关，高度不再影响清晰度。导出期间按钮显示「正在生成 xx%」进度。
- **切换图片时出现文件大小**：看图页加载浮层改为只显示百分比（总长未知时只保留进度条 / 菊花），不再出现 `1.0 MB / 2.0 MB` 文案。
- **Prism 弹窗按钮按下态卡住**：`PressSurface` 的自定义 `TapGestureRecognizer` 在弹窗等非滚动容器里会被手势竞技场自动接受；长按后拖出超过阈值时 Flutter 只静默停止跟踪，不回调 `rejectGesture`，导致按下态永不释放。现在 `didStopTrackingLastPointer` 时若尚未正常结束 / 取消 tap 会补发一次释放通知，拖出后灰底立即消失，普通点击不受影响；hobo / TiebaFrosted / bifu 三份 prism_ui 副本已同步，并各补了 3 条回归测试。

## 体验改进

- **发现页胶囊双页**：热搜与推荐博文改为「热搜 / 推荐博文」胶囊两页，支持点按与横滑切换；推荐页保留频道胶囊、屏蔽过滤、下拉刷新与分页。
- **搜索历史可折叠**：整段可收起 / 展开，清空后标题一并隐藏。
- **推荐博文页**：改用统一 `StatusList`，保留卡片操作、屏蔽命中统计、下拉刷新与续页。

## 安装包与校验

- **Android ARM64 精简包**：`hobo-2.0.9-arm64.apk`（`arm64-v8a`，`build 47`，`23.1 MB` / `24,171,219 bytes`）
  - SHA-256：`5dd3c6feafb6d24a164411db423523c824c33140034a8573dbb06ab84ead8c7a`
- **Android 通用包**：`hobo-2.0.9-universal.apk`（`arm64-v8a` / `armeabi-v7a` / `x86_64`，`build 47`，`64.0 MB` / `67,067,237 bytes`）
  - SHA-256：`654341295b5d49c3b4414acb5f03ef5c7ff2800bcec30cdab276c83594662f26`
- **iOS / iPadOS 未签名包**：`Hobo-2.0.9-47-unsigned.ipa`（由 GitHub Actions `macos-15` 自动构建并挂接至本 Release，校验值见 `.sha256` 附件）

> Android 两个安装包使用相同的 `versionCode = 47`，均为 debug 签名仅供测试与自装；可覆盖 v2.0.8 直接升级，登录态与设置保留。

## 兼容性与验证

- **模拟器实测**（`emulator-5554`，Android 14，原生 `2560×1440 @320dpi`）：三端 Prism 弹窗长按拖出后按下态即时释放且不误触发；hobo 发现页双胶囊与搜索历史折叠 / 展开 / 清空；生成长图保存 `1080×3733`（3.1 MB）与 `1080×5315`（4.5 MB，9 图长文）两张 PNG，文字与图片清晰、分条带无缺块；多图查看切换正常。
- `flutter analyze`：0 error / 0 warning（19 条既有 info）；`flutter test`：522 通过，1 条既有失败 `comment_pics_render_test` 依赖未随仓库分发的 `build/hotflow-*.json` 样本（CI 的 iOS 用例集已排除它）。
- 超过旧 12000px 高度上限的导出路径由 widget 端到端测试覆盖（140 段正文导出 `1080×17864`）；iOS IPA 由本次 tag 触发的 GitHub Actions 构建并挂载。
