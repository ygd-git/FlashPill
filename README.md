<p align="center"><img src="docs/icon.png" width="104" alt="FlashPill 图标"></p>
<h1 align="center">FlashPill 闪回胶囊</h1>
<p align="center"><strong>先发生，再决定要不要记录。</strong></p>
<p align="center">原生 macOS 14+ · 0.1.3 · 简体中文界面 · <a href="README.en.md">English</a> · <a href="PRIVACY.md">隐私说明</a> · <a href="LICENSE">MIT</a></p>
<p align="center"><a href="https://github.com/ygd-git/FlashPill/releases/download/v0.1.3/FlashPill-0.1.3.dmg"><strong>下载 DMG · Apple Silicon</strong></a> · <a href="https://ygd-git.github.io/FlashPill/">官网</a> · <a href="https://github.com/ygd-git/FlashPill/releases/tag/v0.1.3">版本说明</a> · <a href="https://github.com/ygd-git/FlashPill/releases/download/v0.1.3/FlashPill-0.1.3.dmg.sha256">SHA-256</a></p>

像相机的预录功能一样，FlashPill 在菜单栏运行，持续把最近一段屏幕画面留在内存里。遇到值得留下的瞬间，按 **⌃⌥R（Control + Option + R）**，把刚才的操作保存成 MP4。默认缓冲 60 秒，按一次保存最近 30 秒。

**[▶ 观看 38 秒宣传片](https://ygd-git.github.io/FlashPill/#video)**　竖屏 · 中文 · MP4 · 4.9 MiB

![FlashPill 从屏幕回放到保存片段的操作示意](docs/demo.gif)

*演示 GIF 由真实的原生应用界面与合成素材制作，并非桌面实录。*

## 什么时候用？

- **偶发 Bug 只出现了一次。** 点了「保存」，列表却突然跳回顶部。先按快捷键留下前几步，再把出问题的几秒剪出来附到工单，不必为了录屏再碰一次运气。
- **需求很难用一句话讲清。** 把「切换筛选条件后，应该停在这里」做成只保留列表区域的 GIF，配一句预期行为，让对方直接看到现状和差异。
- **操作已经做完，才想起要演示。** 留下刚才的步骤，剪掉等待时间；如果事先开启了麦克风，讲解也能一起保留。

**已有安装包？** 社区版适用于 macOS 14+ 的 Apple Silicon Mac。核对来源与 SHA-256 后，打开 DMG，将 `FlashPill.app` 拖入「应用程序」。社区版为临时签名，未经 Apple 公证，系统可能阻止打开；也可审阅源码后自行构建。

## 更新与反馈

**应用内更新和反馈入口将从 0.1.4 起提供。** 上方下载的是 0.1.3，升级时请先从 [GitHub Releases](https://github.com/ygd-git/FlashPill/releases) 查看已发布的版本。

- **检查更新。** 在菜单栏选择「检查更新」，查看 GitHub 最新稳定版和更新说明。可以跳过此版本，或选择「稍后提醒」（24 小时后，届时未运行则在下次启动时提醒）。手动检查仍会显示跳过的版本。自动检查默认关闭，只有在你明确同意后才会开启，运行期间每 24 小时最多自动检查一次。可在「设置 → 关于与反馈」更改此选项。
- **手动安装。** 检查不会自动下载安装包。点击「下载并校验」后，应用从 GitHub 获取 DMG 和校验文件。SHA-256 校验通过后，按提示手动安装。**先保存要保留的回放，等导出完成再退出旧版**，否则未保存的缓冲会丢失。切换签名（例如从本机签名版换到社区版）后，macOS 可能要求重新授予屏幕录制和麦克风权限。
- **公开反馈。** 在「关于与反馈」或下方选择表单，由浏览器打开 GitHub，可能需要登录。应用不会自动上传任何数据。你自行填写并提交的内容会公开，请只用虚构示例，不要附上录屏、截图、音频、文件路径、完整日志或其他隐私信息。

[报告问题](https://github.com/ygd-git/FlashPill/issues/new?template=bug_report.yml) · [功能建议](https://github.com/ygd-git/FlashPill/issues/new?template=feature_request.yml) · [录制与导出兼容性](https://github.com/ygd-git/FlashPill/issues/new?template=compatibility.yml) · [表单不可用？查看 Issues](https://github.com/ygd-git/FlashPill/issues)

## 从源码开始

需要 macOS 14 或更高版本，以及带 macOS SDK 和 Swift 5.10 或更新版本的 Xcode 工具链。项目使用 Apple 框架，无第三方 Swift 包依赖。

> **从 NotchReplay 升级？** 先保存需要的片段，等导出完成，退出旧版，再构建并启动 FlashPill。两者沿用同一 Bundle ID `com.notchreplay.app`，不要同时运行。原有自定义保存目录优先；未指定目录时，若 `~/Movies/NotchReplay` 已存在则继续使用，否则默认保存到 `~/Movies/FlashPill`。

在含 `Package.swift` 的源码根目录执行：

```bash
FLASHPILL_SIGNING=adhoc ./Scripts/build_app.sh
open dist/FlashPill.app
```

1. 点击菜单栏图标，选择「授予屏幕录制权限」，按 macOS 提示授权，必要时重新打开应用。
2. 打开菜单，确认「闪回胶囊」下方显示「已缓冲」及当前时长。滚动网页几秒，再按 **⌃⌥R**。刚启动时只能保存已经缓冲的画面，启动前或暂停期间的操作无法找回。
3. 在「最近保存」中点文件名播放，或点「打开文件夹」。默认会把文件引用复制到系统剪贴板，可在支持粘贴文件的应用里按 **⌘V**。

## 选片、录音与剪辑

| 操作 | 方法 |
| --- | --- |
| 换个回放时长 | 菜单栏可直接按时长保存；也可悬停展开胶囊，选好时长再保存。「设置 → 缓冲与时长」可分别调整缓冲上限和快捷键默认时长，缓冲可选 15、30、60、120 或 300 秒。 |
| 移动胶囊 | 拖到刘海或屏幕顶部中央松手即可吸附，也可跨屏拖动。开始采集时优先选择鼠标所在的显示器，一次只录一块屏幕。移动胶囊不会切换录制目标。 |
| 录下声音 | 「设置 → 声音录制」中分别开启系统声音和麦克风，两者默认关闭。可选系统默认麦克风或指定设备；指定设备断开时不会自动换用其他麦克风。两路同时开启时建议戴耳机，避免重复收音。 |
| 剪辑 MP4 | 点「最近保存」中视频旁的剪刀，拖动时间轴两端，框选画面，选择 0.5× 至 4× 的七档速度。MP4 可保留声音，另存或覆盖原视频。 |
| 导出 GIF | 选择轻量、标准或高清，可加底部进度条。GIF 不含声音，先截短、再裁小画面有助于控制体积和导出内存。 |

保存时，FlashPill 按当时的音量设置把可用声音混为**一条 48 kHz 立体声 AAC 音轨**，之后不能分轨调节。音量滑块不改变扬声器音量。**调到 0% 不会停止采集**；要停止录音，请关闭对应开关，这也会清空该路未保存的声音。

<details>
<summary>查看设置窗口</summary>

![FlashPill 简体中文设置窗口](docs/settings.png)

</details>

## 隐私与性能

- **快捷键触发保存，不是开始录制。** 已授权时，应用启动后会自动缓冲屏幕和鼠标指针，通知、聊天及其他敏感窗口都可能入镜。处理敏感信息前，请在菜单栏暂停。暂停、锁屏、睡眠和退出会清空未保存的回放，不会删除已存文件。
- **本机处理。** 回放缓冲不持续写入录屏文件，应用不主动上传片段。同步目录和剪贴板管理器可能保留副本。可在「设置 → 界面与行为」关闭自动复制。[了解权限、存储和清理方式](PRIVACY.md)。
- **联网例外。** 录制、剪辑和导出均无需联网。应用仅在手动检查、经你同意的自动检查或你主动下载更新时访问 GitHub 及其下载服务，不发送录屏、声音或使用分析数据。打开反馈链接后，浏览器另行访问 GitHub。
- **先试默认画质。** 「应用流畅预设」使用 15 fps、1080p 上限、HEVC、2.5 Mbps 和 128 MB 视频缓冲预算。也可选 30/60 fps 或 H.264。直接保存会复用已编码的视频帧；实际片长受缓冲积累时间、码率、内存预算和关键帧位置影响。
- **128 MB 不是进程内存上限。** 音频缓冲、采集、剪辑和导出还会占用内存。系统声和麦克风都开启时，原始 PCM 数据每分钟约 17 MB（不含额外开销）。

在「设置 → 界面与行为」可以调整闲置不透明度（10%–100%）。鼠标离开 3 秒后默认淡至 35%，设为 100% 可关闭淡化。麦克风使用标识保持醒目。

## 测试与打包

打包目标是 `dist/FlashPill-<版本号>.dmg`，版本号取自 `Resources/Info.plist`。打包会重新构建并替换 `dist/FlashPill.app`。如果正在运行这个版本，请先保存片段并退出应用。

```bash
swift test -j 2
FLASHPILL_SIGNING=adhoc ./Scripts/package_dmg.sh
```

- **公开包：** `FLASHPILL_SIGNING=adhoc` 对应用使用临时签名，不是 Developer ID 签名或 Apple 公证。无需维护者的证书。
- **维护者本机：** `FLASHPILL_SIGNING=local` 在未指定 `CODESIGN_IDENTITY` 时要求原有的 `NotchReplay Local` 证书，不会回退到临时签名。

重编或切换签名后，macOS 可能要求重新授权；请检查「系统设置 → 隐私与安全性」中的屏幕录制和麦克风权限。

SwiftPM 模块已更名，源码目录保留旧名：[FlashPill](Sources/NotchReplay) 负责界面、快捷键与采集；[FlashPillCore](Sources/NotchReplayCore) 负责视频编码、滚动缓冲、混音、封装和剪辑；[FlashPillTests](Tests/NotchReplayTests) 包含核心功能与布局测试。构建与打包脚本见 [Scripts](Scripts)。

[发布前检查](RELEASING.md) · [交互官网源码](docs/index.html) · [MIT 许可证](LICENSE)
