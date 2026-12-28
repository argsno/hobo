# Hobo v2.1.0（build 48）更新日志

> 本版相对 2.0.9 的界面变化：看图切换的模糊缩略图遮罩已删除；同时包含 2.0.9 重建版的全部修复（关注流按时间刷全、登录态 ALC 静默续期等）。

## 问题修复

- **看图切换移除模糊遮罩**：删除缩略图模糊层与 1.06 倍放大补边；切换图片时不再出现任何模糊层、进度条、百分比或菊花，高清加载完成前只留深色底，就绪后淡入。
- **关注流按时间刷全**：修正续看快照 / 续页游标 / 空页判定，并优先走网页版严格按时间的 `weibo.com/ajax/feed/friendstimeline`（失败回退移动端 `/feed/friends`）。
- **登录态过几天就掉**：补全 `passport.weibo.com` / `login.sina.com.cn` / `.sina.com.cn` 的 Cookie 采集（ALC / ALF / SUBP），新增基于 ALC 的 `visitor → genvisitor2 → sso/v2/login?source=visitor_restore` 静默续期；单域 `SUB=deleted` 不再整号登出，续期失败只退避、不删会话。
- **旧登录态需重新登录一次**：旧版本建立的登录态没有采集 ALC，升级后需重新登录一次才会启用自动续期；旧登录态在过期前仍可正常使用。

> 2.0.9 的其它改动（超长图流式导出、发现页双胶囊、搜索历史折叠、Prism 弹窗按压修复）也已包含在本版。

## 安装包与校验

- **Android ARM64 精简包**：`hobo-2.1.0-arm64.apk`（`arm64-v8a`，`build 48`，`23.1 MB` / `24,171,223 bytes`）
  - SHA-256：`ad676045cd95d32e847f7ceeb6c078d607b4893eba091d14f4512e4ef2deb431`
- **Android 通用包**：`hobo-2.1.0-universal.apk`（`arm64-v8a` / `armeabi-v7a` / `x86_64`，`build 48`，`64.0 MB` / `67,100,009 bytes`）
  - SHA-256：`a2144e52f5c1c8b508795ed0b075777a62c2b2ad0098ce95aec356de50c49ba7`
- **iOS / iPadOS 未签名包**：`Hobo-2.1.0-48-unsigned.ipa`（由 GitHub Actions `macos-15` 自动构建并挂接至本 Release，校验值见 `.sha256` 附件）

> Android 两个安装包使用相同的 `versionCode = 48`，均为 debug 签名仅供测试与自装；可覆盖 v2.0.9 直接升级，登录态与设置保留。

## 兼容性与验证

- `flutter analyze`：0 error / 0 warning（19 条既有 info）；`flutter test`：528 通过，1 条既有失败 `comment_pics_render_test` 依赖未随仓库分发的 `build/hotflow-*.json` 样本。
- **模拟器实测（2.1.0 build 48，`emulator-5554`，Android 14，2560×1440 @320dpi）**：看图打开 1/6 → 2/6，切换过程中没有模糊遮罩、进度条或百分比；高清加载完成前为深色底，随后淡入。2.0.9 重建版的关注流 `friendstimeline` 与登录态验证已通过。
