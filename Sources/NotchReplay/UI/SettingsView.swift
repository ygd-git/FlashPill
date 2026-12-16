import AppKit
import AVFoundation
import FlashPillCore
import SwiftUI

struct SettingsView: View {
    @ObservedObject var settings: SettingsStore
    @ObservedObject var coordinator: AppCoordinator
    let updates: UpdateCenter
    let resetHUDPosition: () -> Void
    @State private var about = false

    var body: some View {
        VStack(spacing: 0) {
            Picker("设置页面", selection: $about) {
                Text("回放设置").tag(false)
                Text("关于与反馈").tag(true)
            }.labelsHidden().pickerStyle(.segmented).frame(width: 258).padding(.vertical, 12)
            Divider()
            if about {
                AboutPane(center: updates).tint(Color(red: 0.89, green: 0.25, blue: 0.18))
            } else {
                recordingForm
            }
        }
        .frame(width: 560, height: 602)
        .onAppear { coordinator.refreshMicrophones() }
    }

    private var recordingForm: some View {
        Form {
            Section("缓冲与时长") {
                Picker("最大内存缓冲时长", selection: $settings.bufferDurationSeconds) {
                    Text("15 秒").tag(15.0)
                    Text("30 秒").tag(30.0)
                    Text("60 秒（推荐）").tag(60.0)
                    Text("2 分钟").tag(120.0)
                    Text("5 分钟").tag(300.0)
                }

                Picker("快捷键 ⌃⌥R 默认保存", selection: $settings.defaultSaveSeconds) {
                    ForEach(SettingsStore.bufferDurationChoices.filter { $0 <= settings.bufferDurationSeconds }, id: \.self) { sec in
                        Text(durationLabel(sec)).tag(sec)
                    }
                }

                Stepper(value: $settings.maxMemoryMB, in: 64...512, step: 32) {
                    HStack {
                        Text("视频缓冲内存上限")
                        Spacer()
                        Text("\(settings.maxMemoryMB) MB")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
            }

            soundSettings

            Section("录制画质与性能") {
                Picker("帧率", selection: $settings.frameRate) {
                    Text("15 fps（超省电）").tag(15)
                    Text("30 fps（推荐）").tag(30)
                    Text("60 fps（高流畅）").tag(60)
                }

                Picker("分辨率上限", selection: $settings.resolutionCap) {
                    ForEach(ResolutionCap.allCases) { cap in
                        Text(cap.displayName).tag(cap)
                    }
                }

                Picker("硬件编码格式", selection: $settings.codec) {
                    ForEach(VideoCodecOption.allCases) { codec in
                        Text(codec.displayName).tag(codec)
                    }
                }

                HStack {
                    Text("目标码率")
                    Slider(value: $settings.bitrateMbps, in: 1.5...10.0, step: 0.5)
                    Text(String(format: "%.1f Mbps", settings.bitrateMbps))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 68, alignment: .trailing)
                }

                HStack {
                    Text("推荐低占用配置（减少 4K 屏 WindowServer 负载）")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("应用流畅预设") {
                        settings.applyLowImpactPreset()
                    }
                    .controlSize(.small)
                }
            }

            Section("界面与行为") {
                Toggle("显示悬浮条（拖动移位，悬停展开）", isOn: $settings.showNotchHUD)
                HStack {
                    Text("闲置不透明度")
                    Slider(value: $settings.idleOpacity, in: 0.10...1, step: 0.05)
                        .accessibilityLabel("闲置不透明度")
                    Text("\(Int((settings.idleOpacity * 100).rounded()))%")
                        .monospacedDigit().foregroundStyle(.secondary).frame(width: 46, alignment: .trailing)
                }
                .disabled(!settings.showNotchHUD)
                Text("鼠标移开 3 秒后淡化，100% 表示不淡化。拖到刘海或屏幕顶部中央松手可吸附。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                LabeledContent("悬浮条位置") {
                    Button("恢复顶部居中", action: resetHUDPosition)
                        .controlSize(.small)
                }
                Toggle("保存后自动复制视频到剪贴板", isOn: $settings.autoCopyToClipboard)
                Toggle("保存时播放快门提示音", isOn: $settings.playShutterSound)
                Toggle("登录 macOS 时自动启动", isOn: $settings.launchAtLogin)

                HStack {
                    Text("保存目录")
                    Spacer()
                    Text(settings.saveDirectoryPath)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                    Button("更改...") {
                        chooseSaveDirectory()
                    }
                }
            }

            Section("隐私与权限") {
                HStack {
                    Text("屏幕录制权限")
                    Spacer()
                    if ScreenCaptureEngine.hasPermission() {
                        Label("已授权", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    } else {
                        Button("前往系统设置授权") {
                            coordinator.openScreenRecordingSettings()
                        }
                    }
                }
                Text("未保存的音画在内存中滚动保留，锁屏、睡眠或暂停时清空。已保存的文件不会删除。")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                Divider()
                HStack {
                    Text("退出会清空未保存的回放。")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("退出 FlashPill") { NSApp.terminate(nil) }
                }
                .padding(.horizontal, 20).padding(.vertical, 12)
            }.background(.bar)
        }
    }

    private var soundSettings: some View {
        Section {
            Toggle(isOn: Binding(get: { settings.recordSystemAudio }, set: coordinator.setSystemAudio)) {
                Label("录制系统声音", systemImage: "speaker.wave.2.fill")
            }
            if settings.recordSystemAudio {
                gainRow("系统音量", value: $settings.systemGain)
                if let msg = coordinator.systemWarning { Text(msg).font(.caption).foregroundStyle(.orange) }
            }
            Toggle(isOn: Binding(get: { settings.recordMicrophone }, set: coordinator.setMicrophone)) {
                Label("录制麦克风", systemImage: "mic.fill")
            }.disabled(coordinator.micPending)
            if coordinator.micPending { Text("等待麦克风授权…").font(.caption) }
            if settings.recordMicrophone {
                Picker("输入设备", selection: Binding(get: { settings.microphoneID }, set: coordinator.selectMicrophone)) {
                    Text("系统默认麦克风").tag("")
                    ForEach(coordinator.microphones) { device in Text(device.name).tag(device.id) }
                    if !settings.microphoneID.isEmpty && !coordinator.microphones.contains(where: { $0.id == settings.microphoneID }) {
                        Text("已选设备未连接").tag(settings.microphoneID)
                    }
                }
                gainRow("麦克风音量", value: $settings.microphoneGain)
            }
            if let msg = coordinator.micWarning {
                HStack {
                    Text(msg).font(.caption).foregroundStyle(.orange)
                    Spacer()
                    if coordinator.micPermission == .denied || coordinator.micPermission == .restricted {
                        Button("打开隐私设置") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                                NSWorkspace.shared.open(url)
                            }
                        }.controlSize(.small)
                    }
                }
            }
        } header: {
            Text("声音录制")
        } footer: {
            Text("开启后随回放持续采集，关闭某一路会清空该路缓冲。音量用于保存时混音，调至 0% 不会停止采集。GIF 无声。")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func gainRow(_ title: String, value: Binding<Double>) -> some View {
        HStack {
            Text(title)
            Slider(value: value, in: 0...1, step: 0.01).accessibilityLabel(title)
            Text("\(Int((value.wrappedValue * 100).rounded()))%")
                .monospacedDigit().foregroundStyle(.secondary).frame(width: 46, alignment: .trailing)
        }
    }

    private func durationLabel(_ sec: Double) -> String {
        let s = Int(sec)
        if s >= 60 && s % 60 == 0 {
            return "\(s / 60) 分钟"
        }
        return "\(s) 秒"
    }

    private func chooseSaveDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = settings.saveDirectoryURL
        if panel.runModal() == .OK, let url = panel.url {
            settings.saveDirectoryPath = url.path
        }
    }
}
