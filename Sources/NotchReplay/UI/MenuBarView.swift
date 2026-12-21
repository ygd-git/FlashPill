import FlashPillCore
import SwiftUI

struct MenuBarView: View {
    @ObservedObject var coordinator: AppCoordinator
    let openSettings: () -> Void
    let compress: (URL?) -> Void
    let checkUpdates: () -> Void
    let onEditClip: (SavedClip) -> Void
    let quitApp: () -> Void

    private let accentRed = Color(red: 1.0, green: 0.27, blue: 0.23)

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Status Header
            HStack(spacing: 8) {
                Circle()
                    .fill(coordinator.state.isRecording ? accentRed : .orange)
                    .frame(width: 8, height: 8)

                VStack(alignment: .leading, spacing: 2) {
                    Text(statusTitle)
                        .font(.system(size: 13, weight: .semibold))
                    Text(statusSubtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button {
                    coordinator.togglePauseResume()
                } label: {
                    Text(coordinator.state.isRecording ? "暂停" : "恢复")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .controlSize(.small)
            }

            if coordinator.state == .permissionRequired {
                VStack(alignment: .leading, spacing: 8) {
                    Text("录屏需要屏幕录制权限。只有开启麦克风时才申请麦克风权限。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Button("授予屏幕录制权限") {
                        coordinator.requestScreenRecordingPermission()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(accentRed)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.12)))
            } else {
                // Quick Save Row
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("立即保存回放")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("全局快捷键 ⌃⌥R")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.tertiary)
                    }

                    HStack(spacing: 6) {
                        ForEach(coordinator.settings.availableQuickDurations, id: \.self) { sec in
                            Button {
                                coordinator.saveReplay(seconds: sec)
                            } label: {
                                Text(formatPreset(sec))
                                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                                    .frame(maxWidth: .infinity)
                            }
                            .controlSize(.regular)
                            .disabled(!coordinator.state.isRecording || coordinator.stats.frameCount == 0)
                        }
                    }
                }
            }

            Divider()

            Button { compress(nil) } label: {
                HStack {
                    Label("压缩视频…", systemImage: "arrow.down.right.and.arrow.up.left").font(.system(size: 12, weight: .medium))
                    Spacer()
                    Text("也可拖到胶囊").font(.caption).foregroundStyle(.secondary)
                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)

            Divider()

            // Recent Clips
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("最近保存")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("打开文件夹") {
                        coordinator.openSaveFolder()
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 11))
                }

                if coordinator.recentClips.isEmpty {
                    Text("暂无回放片段，随时按 ⌃⌥R 保存刚刚发生的画面")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.tertiary)
                        .padding(.vertical, 6)
                } else {
                    ForEach(coordinator.recentClips.prefix(5)) { clip in
                        HStack(spacing: 8) {
                            Button {
                                coordinator.openClip(clip)
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: clip.url.pathExtension.lowercased() == "gif" ? "photo.on.rectangle" : "film")
                                        .foregroundStyle(.secondary)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(clip.url.lastPathComponent)
                                            .font(.system(size: 11.5, weight: .medium))
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Text("\(clip.formattedFileSize) · \(clip.createdAt.formatted(date: .omitted, time: .shortened))")
                                            .font(.system(size: 10))
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            Spacer()

                            if clip.url.pathExtension.lowercased() != "gif" {
                                Button { compress(clip.url) } label: {
                                    Image(systemName: "arrow.down.right.and.arrow.up.left").font(.system(size: 11))
                                }.buttonStyle(.borderless).help("压缩此视频")
                                Button {
                                    onEditClip(clip)
                                } label: {
                                    Image(systemName: "scissors")
                                        .font(.system(size: 11))
                                }
                                .buttonStyle(.borderless)
                                .help("剪辑此视频")
                            }

                            Button {
                                coordinator.copyClipToClipboard(clip)
                            } label: {
                                Image(systemName: "doc.on.doc")
                                    .font(.system(size: 11))
                            }
                            .buttonStyle(.borderless)
                            .help("复制视频文件到剪贴板")

                            Button {
                                coordinator.revealClipInFinder(clip)
                            } label: {
                                Image(systemName: "folder")
                                    .font(.system(size: 11))
                            }
                            .buttonStyle(.borderless)
                            .help("在访达中显示")
                        }
                        .padding(.vertical, 2)
                    }
                }
            }

            Divider()

            // Footer Actions
            HStack {
                Button("设置...") {
                    openSettings()
                }
                .buttonStyle(.plain)
                .font(.system(size: 12))

                Button("检查更新…", action: checkUpdates)
                    .buttonStyle(.plain)
                    .font(.system(size: 12))
                    .help("从 GitHub 查询最新正式版")

                Spacer()

                Button("退出 FlashPill") {
                    quitApp()
                }
                .buttonStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(width: 310)
    }

    private var statusTitle: String {
        switch coordinator.state {
        case .recording: return "闪回胶囊 · \(coordinator.audioLabel)"
        case .paused: return "已暂停（内存已清空）"
        case .permissionRequired: return "需要屏幕录制权限"
        case .saving: return "正在导出片段..."
        case .error: return "录屏中断"
        case .idle: return "初始化中"
        }
    }

    private var statusSubtitle: String {
        switch coordinator.state {
        case .recording:
            let cur = BufferStats.formatDuration(coordinator.stats.bufferedSeconds)
            let maxD = BufferStats.formatDuration(coordinator.stats.maxSeconds)
            return "已缓冲 \(cur) / \(maxD) · 视频 \(coordinator.stats.formattedMemory)"
        case .error(let msg):
            return msg
        default:
            return "锁屏或暂停时自动清除缓冲"
        }
    }

    private func formatPreset(_ sec: Double) -> String {
        let s = Int(sec)
        return s >= 60 && s % 60 == 0 ? "\(s / 60)m" : "\(s)s"
    }
}
