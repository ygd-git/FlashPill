<p align="center"><img src="docs/icon.png" width="104" alt="FlashPill icon"></p>
<h1 align="center">FlashPill 闪回胶囊</h1>
<p align="center"><strong>Let it happen. Then decide what to keep.</strong></p>
<p align="center">Native macOS 14+ · 0.1.5 · Simplified Chinese UI · <a href="README.md">简体中文</a> · <a href="PRIVACY.md#english">Privacy</a> · <a href="LICENSE">MIT</a></p>
<p align="center"><a href="https://github.com/ygd-git/FlashPill/releases/download/v0.1.5/FlashPill-0.1.5.dmg"><strong>Download DMG · Apple Silicon</strong></a> · <a href="https://ygd-git.github.io/FlashPill/">Website</a> · <a href="https://github.com/ygd-git/FlashPill/releases/tag/v0.1.5">Release notes</a> · <a href="https://github.com/ygd-git/FlashPill/releases/download/v0.1.5/FlashPill-0.1.5.dmg.sha256">SHA-256</a></p>

Think of a camera’s pre-record mode, but for your Mac. FlashPill runs in the menu bar and keeps a rolling window of recent screen activity in memory. When something worth keeping happens, press **⌃⌥R (Control + Option + R)** to save it as an MP4. By default, FlashPill buffers 60 seconds and saves the last 30.

**[▶ Watch the 38-second film](https://ygd-git.github.io/FlashPill/#video)**　Vertical · Chinese · MP4 · 4.9 MiB

![Illustration of saving a recent screen replay with FlashPill](docs/demo.gif)

*This demo combines the real native app interface with synthetic footage. It is not a live desktop recording.*

## When is it useful?

- **A bug only happened once.** You clicked Save and the list jumped to the top. Hit the shortcut, trim the replay to the few seconds around the jump, and attach it to the issue without trying to reproduce it for a recording.
- **A requirement is hard to put into words.** Crop a GIF to the list that loses its position when you switch filters. Add one sentence explaining where it should stay. Now the team can see exactly what needs to change.
- **You finished a task before thinking to record a walkthrough.** Save the steps you just took and trim the wait. If the microphone was already on, your commentary can be part of the clip too.

**Already have the DMG?** The community build targets Apple Silicon Macs running macOS 14+. Verify the source and SHA-256 first, then open the image and drag `FlashPill.app` to Applications. It is ad hoc signed, not notarized by Apple. macOS may block it. You can instead review the source and build locally.

## Updates and feedback

**One manual upgrade may be required.** If you’re using 0.1.3 or earlier, install 0.1.5 from the link above. You can then check for future releases in the app.

- **Check for updates.** Choose **检查更新** in the menu bar to see the latest stable GitHub release and its release notes. Skip that version or choose **稍后提醒** for a reminder in 24 hours (at next launch if the app is closed). Manual checks still show skipped versions. Automatic checks are off by default. If you opt in, FlashPill checks at most once every 24 hours while running. Change this in **设置 → 关于与反馈** (Settings → About & Feedback).
- **Install manually.** Checking never downloads an installer. When you click **下载并校验** (Download & Verify), FlashPill fetches the DMG and checksum file from GitHub, verifies SHA-256 and guides you through manual installation if the checksum matches. **Save any replays you want to keep and wait for exports to finish before quitting the old app.** Quitting clears the buffer. Switching signatures, for example from a locally signed build to a community build, may prompt macOS to request Screen Recording and Microphone access again.
- **Give public feedback.** Choose a form under **关于与反馈** (About & Feedback) or below. Your browser opens GitHub, which may require sign-in. FlashPill uploads nothing automatically. What you submit is public. Use fictional examples and omit recordings, screenshots, audio, file paths, full logs and other private information.

[Report a bug](https://github.com/ygd-git/FlashPill/issues/new?template=bug_report.yml) · [Suggest a feature](https://github.com/ygd-git/FlashPill/issues/new?template=feature_request.yml) · [Recording and export compatibility](https://github.com/ygd-git/FlashPill/issues/new?template=compatibility.yml) · [Form unavailable? Browse Issues](https://github.com/ygd-git/FlashPill/issues)

## Run from source

You’ll need macOS 14 or later and an Xcode toolchain with the macOS SDK and Swift 5.10 or later. FlashPill uses Apple frameworks with no third-party Swift packages.

> **Upgrading from NotchReplay?** Save any clips you want to keep, wait for the exports to finish, then quit the old app before building and launching FlashPill. Both use the bundle ID `com.notchreplay.app`. Don’t run them together. A custom save folder takes precedence. Otherwise, FlashPill uses `~/Movies/NotchReplay` if it exists or `~/Movies/FlashPill` on a fresh setup.

From the source directory containing `Package.swift`, run:

```bash
FLASHPILL_SIGNING=adhoc ./Scripts/build_app.sh
open dist/FlashPill.app
```

1. Click the menu bar icon, choose **授予屏幕录制权限** (Grant Screen Recording Access), and follow the macOS prompts. Reopen the app if asked.
2. Open the menu and look for **已缓冲** (buffered time) under **闪回胶囊**. Scroll a page for a few seconds, then press **⌃⌥R**. Only buffered footage is available. FlashPill can’t recover anything from before startup or while paused.
3. Under **最近保存** (Recent Clips), click the filename to play it or **打开文件夹** to open the folder. By default, FlashPill copies a file reference to the clipboard. Press **⌘V** in an app that accepts pasted files.

## Capture, audio and editing

| Task | How |
| --- | --- |
| Choose a duration | Save a preset duration directly from the menu, or hover over the pill, choose a duration and save. In **设置 → 缓冲与时长**, set the buffer limit and default shortcut duration separately. Buffer options are 15, 30, 60, 120 and 300 seconds. |
| Move the pill | Drag it across displays or release it near the notch or top center to snap it into place. FlashPill captures one display at a time, preferring the one under the pointer when capture starts. Moving the pill doesn’t switch the recording target. |
| Include sound | In **设置 → 声音录制**, turn on system audio and the microphone independently. Both are off by default. Choose the system default input or a specific device. If a specific device disconnects, FlashPill won’t silently switch to another one. Headphones help avoid recording playback twice. |
| Edit an MP4 | Click the scissors beside a recent video, drag the timeline handles, crop the frame and choose from seven speeds between 0.5× and 4×. MP4 edits can retain audio. Save a copy or replace the original. |
| Export a GIF | Choose Light, Standard or High quality and optionally add a progress bar along the bottom. GIFs are silent. Trim and crop first to reduce file size and export memory use. |

At save time, FlashPill mixes available audio using the current levels into **one 48 kHz stereo AAC track**. You can’t adjust the sources separately afterward. The sliders don’t change speaker volume. **Setting a level to 0% does not stop capture.** Turn off the corresponding switch to stop recording and clear that source’s unsaved audio.

<details>
<summary>View the settings window</summary>

![FlashPill settings in Simplified Chinese](docs/settings.png)

</details>

## Compress camera videos (0.1.5 source build)

Drop one locally decodable MP4, MOV or M4V onto the pill, choose **压缩视频** from the menu bar or use the compression action on a recent clip.

Finder also offers two Services on a right-click: **闪回胶囊 · 压缩视频…** opens the window, and **闪回胶囊 · 一键压缩** runs the balanced preset in the background without a window or focus change and reports the result through the pill. Both write next to the original file. If the items are missing after installation, log out and back in, or open System Settings → Keyboard → Keyboard Shortcuts → Services once. No screen capture permission is needed for compression. The published 0.1.5 download does not include this feature.

- Keep source dimensions (rounded down to even pixels), fit within 1080p or 720p, or set a decimal MB limit. Custom mode may reduce resolution or retry at a lower bitrate. It never publishes an oversized file. Other sizes are estimates and may exceed the original.
- Output is a local HEVC or H.264 MP4 with the original frame timing and orientation and the first audio track converted to stereo AAC. HDR requires HEVC. Camera-specific dynamic metadata, subtitles and additional tracks may be lost. Keep originals.
- Choose an output folder or use the replay folder. Filename collisions are numbered, never overwritten. Closing during encoding minimizes the window; cancel explicitly to stop. Transcoding uses additional system resources.

## Privacy and performance

- **The shortcut saves footage; it doesn’t start recording.** With permission, FlashPill begins buffering the screen and pointer at launch. Notifications, chats and sensitive windows may be visible. Pause from the menu bar before handling private information. Pausing, locking, sleeping or quitting clears unsaved replays without deleting saved files.
- **Local processing.** FlashPill doesn’t continuously write a recording file or upload your clips. Synced folders and clipboard managers may retain copies. Disable automatic copying in **设置 → 界面与行为**. [Read about permissions, storage and cleanup](PRIVACY.md#english).
- **Network access.** Capture, editing and export work offline. FlashPill contacts GitHub and its download services only for manual checks, automatic checks you opt into or downloads you request. It sends no recordings, audio or usage analytics. Feedback links open GitHub separately in your browser.
- **Start with the defaults.** The **应用流畅预设** preset uses 15 fps, a 1080p cap, HEVC, 2.5 Mbps and a 128 MB video buffer budget. You can also choose 30/60 fps or H.264. Direct saves reuse encoded video frames. Actual clip length depends on the footage available, bitrate, memory budget and keyframe positions.
- **128 MB is not a process memory limit.** Audio buffering, capture, editing and exports use additional memory. With both audio sources on, raw PCM takes about 17 MB per minute, excluding overhead.

Under **设置 → 界面与行为**, choose idle opacity (10%–100%). The pill dims to 35% after three seconds by default. Set it to 100% to disable dimming. The live microphone indicator stays visible.

## Test and package

The packaging target is `dist/FlashPill-<version>.dmg`, using the version in `Resources/Info.plist`. Packaging rebuilds and replaces `dist/FlashPill.app`, so save any needed footage and quit that build first.

```bash
swift test -j 2
FLASHPILL_SIGNING=adhoc ./Scripts/package_dmg.sh
```

- **Public builds:** `FLASHPILL_SIGNING=adhoc` uses an ad hoc app signature, not Developer ID signing or Apple notarization. You don’t need the maintainer’s certificate.
- **Maintainer’s Mac:** `FLASHPILL_SIGNING=local` requires the original `NotchReplay Local` certificate unless `CODESIGN_IDENTITY` is set. It won’t fall back to ad hoc signing.

After a rebuild or a signing change, macOS may ask for permission again. Check Screen Recording and Microphone under **System Settings → Privacy & Security**.

SwiftPM modules have new names, but the source directories retain their original names. [FlashPill](Sources/NotchReplay) handles the UI, shortcut and capture. [FlashPillCore](Sources/NotchReplayCore) handles encoding, buffering, mixing, muxing and editing. [FlashPillTests](Tests/NotchReplayTests) covers core functionality and layout. Build and packaging scripts are in [Scripts](Scripts).

[Release checklist](RELEASING.md) · [Interactive site source](docs/index.html) · [MIT license](LICENSE)
