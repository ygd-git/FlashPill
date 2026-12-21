# FlashPill 闪回胶囊 · 发布手册

**推送版本标签只会创建 GitHub Release 草稿。公开仓库、启用 Pages 和发布正式版本是三个独立操作，均须事先确认。**

## 1. 本地预检

在 Apple Silicon Mac 上使用 Xcode 16+ 运行全套测试（包含 Swift Testing）。核对 `Resources/Info.plist` 的 `CFBundleShortVersionString`（本版 `0.1.5`）与 `CFBundleVersion`（构建号，更新时递增）。保留兼容标识 `com.notchreplay.app`。

```bash
swift test -j 2
FLASHPILL_SIGNING=adhoc ./Scripts/package_dmg.sh
hdiutil verify dist/FlashPill-0.1.5.dmg
codesign --verify --deep --strict dist/FlashPill.app
codesign -dv --verbose=4 dist/FlashPill.app 2>&1 | grep -Fx 'Signature=adhoc'
codesign -d --entitlements - --xml dist/FlashPill.app
```

- **签名**：本机开发使用 `NotchReplay Local` 以尽量延续授权。公开包强制 ad hoc，仅保留 `com.apple.security.device.audio-input = true`，不使用个人证书、私钥或描述文件。临时签名不等同于 Developer ID 签名或 Apple 公证；Gatekeeper 可能阻止启动，升级后可能需要重新授权。不要引导用户关闭系统安全机制。
- **验收**：用隔离的测试账户检查 DMG 安装、首次授权、快捷键保存、声音开关、暂停和剪辑导出。新装默认保存到 `~/Movies/FlashPill`；升级优先沿用自定义位置，其次兼容已有的 `~/Movies/NotchReplay`。不要用临时签名包覆盖日常使用的本机签名版本。
- **隐私**：公开前检查待发布的 Git 历史、安装包、截图、演示和元数据，排除个人路径、通知、真实录屏、音频、密钥及内部资料。`docs/demo.gif` 使用真实界面与合成素材，不是实录桌面。`docs/FlashPill.mp4` 为 38 秒竖版宣传片，`docs/video-cover.jpg` 为片中画面；发布前核对画面、配乐使用权及网页播放，勿放入其他私人录屏。

## 2. 从标签到草稿

先准备非空的 `.github/release-notes/vX.Y.Z.md`（本版 `v0.1.5.md`），更新说明放在 `## 安装 · macOS` 前。CI 把正文作为文件交给创建草稿的任务，不执行其中内容。

先限制 `v*` 标签的创建、移动和删除权限，只允许受信任的维护者操作。PR 和推送到 `main` 会在 macOS 上运行测试。确认目标提交已经审查、测试通过，且版本标签、草稿和正式版本均未占用后，才为该提交创建并推送单个标签（例如 `v0.1.5`）。不要移动或重用已发布的标签。

[CI](.github/workflows/ci.yml) 要求标签为 `vX.Y.Z` 且与 Info.plist 版本完全一致。只读任务运行测试、打包，挂载 DMG 核验版本、标识、arm64、临时签名和麦克风 entitlement，生成 SHA-256。独立任务仅获 `contents: write`，不检出源码，复核校验值并创建草稿。已有同标签草稿或正式版本时停止；上传中断时先人工检查草稿，不自动覆盖附件。

## 3. 人工发布

从草稿下载 `FlashPill-0.1.5.dmg` 和 `FlashPill-0.1.5.dmg.sha256` 到同一目录，执行 `shasum -a 256 -c FlashPill-0.1.5.dmg.sha256`，确认输出 `OK`。校验值用于检查完整性，不能证明开发者身份。复测下载的安装包，核对自动带入的更新说明、macOS 14+ / Apple Silicon 要求、临时签名与未公证提示。取得发布确认后，在 GitHub Releases 中人工点击 **Publish release**。

## 4. GitHub Pages（单独启用）

确认 `docs/index.html` 和图片使用相对路径，页面不依赖尚未公开的下载链接。获准后在 **Settings → Pages → Deploy from a branch** 选择 `main` 和 `/docs` 并保存。此后合入 `main` 的 `docs/` 内容会随站点更新，不受 Release 草稿保护。上线后检查首页和图片；仅在版本真正公开并核验附件地址后添加下载链接。


## 5. 应用内更新兼容（自 0.1.4 起）

- 仅发布 `vX.Y.Z` 稳定标签。保留 `FlashPill-X.Y.Z.dmg`（不超过 32 MiB）和 `.dmg.sha256`，校验文件为单条同版本 `shasum` 记录。改名或更换发布渠道会让旧客户端无法更新。
- 公开后用隔离的旧版验证 GitHub `/releases/latest`、下载与校验，不覆盖日用 App。确认三类 Issue 表单可访问，替换官网和 README 的旧直链、更新预告与隐私版本说明。0.1.3 需手动升级。
