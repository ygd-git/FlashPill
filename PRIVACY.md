# FlashPill 闪回胶囊 · 隐私说明

适用于 0.1.5 · [返回 README](README.md) · [English](#english)

**按 ⌃⌥R 的时候，画面已经在缓冲了。** 获得屏幕录制权限后，FlashPill 启动时会自动开始采集。处理密码、客户资料或私人消息前，请从菜单栏选择「暂停」，确认显示「已暂停」。隐藏悬浮条不会暂停录制。

## 会采集什么？

| 权限或功能 | 范围与控制方式 |
| --- | --- |
| 屏幕录制 | 通过 ScreenCaptureKit 采集一块显示器的画面和鼠标指针，不限于前台窗口。通知和敏感信息可能入镜。移动悬浮条不会切换录制目标。 |
| 系统声音 | 默认关闭。开启后采集其他应用的播放声音，排除 FlashPill 自身的进程音频。通知声或通话中的他人声音也可能被录入。 |
| 麦克风 | 默认关闭，首次主动开启时才请求麦克风权限。可选系统默认输入或指定设备。麦克风工作时，悬浮条上有橙色麦克风图标。 |
| 全局快捷键 | 注册 Control + Option + R 来保存回放，无需辅助功能权限。 |

声音开关会保存在本机。**音量调到 0% 只影响混音，不停止采集。** 关闭某一路会清空该路尚未保存的声音；更换麦克风也会清空麦克风缓冲。录制他人的声音或屏幕内容前，请先征得同意。

## 什么会留下来？

- **未保存的回放。** 压缩视频与可选的 PCM 音频在内存中滚动保留，不持续写入录屏文件。默认缓冲 60 秒，可选 15 至 300 秒。暂停、锁屏、睡眠或退出时会清空回放缓冲。如果是系统锁屏或睡眠导致中断，解锁或唤醒后应用会尝试恢复；手动暂停后需手动恢复。清空缓冲不等于取消已开始的导出，也不代表对系统内存进行安全擦除。
- **保存和导出的文件。** 保存 MP4 或导出剪辑、GIF 时会在输出目录使用临时文件。已保存文件不会随缓冲清空。原有自定义目录优先；否则沿用已存在的 `~/Movies/NotchReplay`，新装默认 `~/Movies/FlashPill`。启动时，应用读取保存目录中 MP4 和 GIF 的文件名、大小与创建时间，用来显示最近片段；这里也可能出现其他应用存入的文件。
- **偏好设置。** 本机保存缓冲和画质选项、保存路径、音频开关与音量、所选麦克风标识和悬浮条位置等。更名后仍使用 `com.notchreplay.app`，部分偏好键保留旧名。若启用登录启动，macOS 可在登录时启动应用。
- **剪贴板。** 默认将保存或剪辑导出的文件引用写入系统剪贴板，替换原有内容。可在「设置 → 界面与行为」关闭自动复制。关闭不会撤回已经复制的内容，剪贴板管理器也可能留存记录。

从 0.1.5 源码版起，压缩功能只读取你选择或拖入的视频，在目标目录写入临时文件并另存 MP4，不覆盖原片。正常取消或失败会清理临时文件。压缩结果不会自动复制到剪贴板。保存在回放目录中的成片会出现在最近保存列表中。

## 文件会发到哪里？

FlashPill 在本机处理回放，不主动上传音画或发送使用分析数据。如果选用云同步目录、共享目录或网络卷，文件可能由其他服务同步或供他人访问。粘贴、上传或分享后，接收方如何保留文件取决于相应应用和服务。

## 什么时候会联网？

录制、剪辑和导出无需联网。从 0.1.5 起，以下更新与反馈功能涉及网络访问。

- **检查更新。** 只有你手动检查，或明确同意开启自动检查后，应用才会向 GitHub 查询 FlashPill 最新稳定版和更新说明。自动检查默认关闭，开启后每 24 小时最多自动检查一次。可以跳过此版本，或选择 24 小时后提醒。「稍后提醒」不会开启自动检查。自动检查偏好、检查时间和跳过或稍后提醒的选择保存在本机。
- **下载与安装。** 检查不会自动下载或安装。只有你点击「下载并校验」后，应用才会从 GitHub 及其下载服务获取 DMG 和校验文件。SHA-256 校验通过后，按提示手动安装。退出会清空缓冲，请先保存回放，等导出完成再退出。切换签名后，macOS 可能要求重新授予屏幕录制和麦克风权限。
- **公开反馈。** 选择问题、建议或录制与导出兼容性表单时，浏览器会打开 [GitHub Issues](https://github.com/ygd-git/FlashPill/issues)，可能需要登录。应用不会自动上传任何数据。请自行填写并检查后再提交，内容会公开。请只用虚构示例，不要附上录屏、截图、声音、文件路径、完整日志或其他隐私信息。

GitHub 及其下载服务可收到 IP 地址、请求资源和请求头等常规网络信息。应用不会将回放、音频、文件名、保存路径或日志附在更新请求中。

## 如何停止和清理？

先暂停或退出。在「系统设置 → 隐私与安全性」可撤销屏幕录制或麦克风权限。使用访达删除不需要的原片和导出副本，必要时清理废纸篓、同步副本和剪贴板历史。分享前检查画面、声音、文件名和路径；裁剪画面不会去掉 MP4 的声音，也不会清理另存前的原片。

---

## English

**FlashPill privacy notice · 0.1.5** · [Back to README](README.en.md)

**By the time you press ⌃⌥R, capture is already running.** With Screen Recording permission, FlashPill starts buffering at launch. Before handling passwords, client data or private messages, select **暂停** (Pause) in the menu bar and check for **已暂停** (Paused). Hiding the pill does not pause capture.

### What is captured?

| Permission or feature | Scope and controls |
| --- | --- |
| Screen Recording | ScreenCaptureKit captures one display and its pointer, not just the active window. Sensitive content and notifications may appear. Moving the pill doesn’t change the recording target. |
| System audio | Off by default. When enabled, it captures playback from other apps, excluding FlashPill’s own process audio. This can include alerts or other people’s voices on calls. |
| Microphone | Off by default. FlashPill requests access only when you explicitly enable it for the first time. Choose the system default input or a specific device. An orange microphone icon appears on the pill while the mic is active. |
| Global shortcut | FlashPill registers Control + Option + R to save replays. It doesn’t require Accessibility access. |

Audio switches persist locally. **A level of 0% affects the mix, not capture.** Turning a source off clears its unsaved audio. Changing microphones also clears the microphone buffer. Ask for consent before recording other people’s voices or screen content.

### What is retained?

- **Unsaved replay.** Compressed video and optional PCM audio roll through memory without continuously writing a recording file. The default window is 60 seconds, with options from 15 to 300 seconds. Pausing, locking, sleeping or quitting clears the replay buffer. After a lock or sleep interruption, FlashPill attempts to resume on unlock or wake. A manual pause requires a manual resume. Clearing the buffer doesn’t cancel exports already underway or securely erase system memory.
- **Saved files.** MP4 saves, edits and GIF exports use temporary files in the output folder. Clearing the buffer doesn’t delete saved files. A custom folder takes precedence. Otherwise, FlashPill reuses `~/Movies/NotchReplay` if it exists and defaults to `~/Movies/FlashPill` on a fresh setup. At launch, it reads MP4 and GIF filenames, sizes and creation dates in the save folder to show recent clips. This list may include files placed there by other apps.
- **Preferences.** Local settings include buffer and quality options, the output path, audio switches and levels, the selected microphone identifier and the pill’s position. The bundle ID remains `com.notchreplay.app`, and some preference keys retain the old name. If you enable launch at login, macOS can start the app when you sign in.
- **Clipboard.** By default, saving or exporting an edit replaces the system clipboard contents with a file reference. Disable automatic copying in **设置 → 界面与行为**. This won’t remove previous clipboard contents or history retained by clipboard managers.

Starting with the 0.1.5 source build, compression reads the video you select or drop and writes a temporary file and a separate MP4 in the destination folder. Originals are not overwritten. Normal cancellation or failure removes temporary output. Compression does not automatically copy files to the clipboard. Outputs saved in the replay folder appear in recent clips.

### Where do files go?

FlashPill processes replays locally. It doesn’t upload recordings or send usage analytics. A synced folder, shared directory or network volume may make files available to other services or people. Once you paste, upload or share a clip, the receiving app or service controls its retention.

### When does FlashPill go online?

Capture, editing and export work offline. Starting with 0.1.5, updates and feedback use the network as described below.

- **Update checks.** FlashPill asks GitHub for the latest stable release and its release notes only when you check manually or explicitly opt into automatic checks. Automatic checks are off by default and run at most once every 24 hours when enabled. You can skip a version or ask for a reminder in 24 hours. Setting a reminder does not enable automatic checks. FlashPill keeps your preference, check time and skip or reminder choices locally.
- **Download and installation.** Checking does not download or install an update. Only when you click Download & Verify does FlashPill fetch the DMG and checksum file from GitHub and its download services. After SHA-256 verification succeeds, follow the steps to install manually. Quitting clears the buffer, so save your replays and wait for exports to finish before quitting. A signing change may cause macOS to request Screen Recording and Microphone access again.
- **Public feedback.** Choosing a bug, feature or recording and export compatibility form opens [GitHub Issues](https://github.com/ygd-git/FlashPill/issues) in your browser. You may need to sign in. FlashPill uploads nothing automatically. Review your text before submitting it: submissions are public. Use fictional examples and omit recordings, screenshots, audio, file paths, full logs and other private information.

GitHub and its download services can receive standard network information such as your IP address, the requested resource and request headers. FlashPill does not attach replays, audio, filenames, save paths or logs to update requests.

### How do I stop capture and clean up?

Pause or quit first. Revoke Screen Recording or Microphone access in **System Settings → Privacy & Security**. Remove unwanted originals and exports in Finder. Check the Trash, synced copies and clipboard history as needed. Review the picture, sound, filename and path before sharing. Cropping the image does not remove MP4 audio, and saving a copy leaves the original intact.
