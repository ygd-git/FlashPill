import FlashPillCore
import SwiftUI

struct NotchHUDView: View {
    @ObservedObject var coordinator: AppCoordinator
    @ObservedObject var uiState: NotchUIState
    let wingWidth: CGFloat
    let onOpenSettings: () -> Void
    let onEditClip: (SavedClip) -> Void

    private let accentRed = Color(red: 1.0, green: 0.27, blue: 0.23)

    var body: some View {
        VStack(spacing: 0) {
            if uiState.isExpanded && uiState.opensUp { expandedCard }
            collapsedPill.offset(x: uiState.gripOffset)
            if uiState.isExpanded && !uiState.opensUp { expandedCard }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var pillShape: UnevenRoundedRectangle {
        let top: CGFloat = uiState.floating ? 14 : 0
        return UnevenRoundedRectangle(topLeadingRadius: top, bottomLeadingRadius: 14,
                                      bottomTrailingRadius: 14, topTrailingRadius: top)
    }

    // MARK: - Collapsed Pill

    private var pillOpacity: Double {
        HUDIdle.opacity(uiState.idleOpacity, idle: uiState.isIdle)
    }

    // The live microphone indicator keeps its own dark backing even on a white desktop.
    private var activityIcon: some View {
        Image(systemName: coordinator.audioIcon)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(coordinator.micActive ? Color.orange : statusForeground)
            .background {
                if coordinator.micActive { Circle().fill(Color.black.opacity(0.92)).frame(width: 19, height: 19) }
            }
            .opacity(HUDIdle.opacity(uiState.idleOpacity, idle: uiState.isIdle,
                                     microphoneIndicator: coordinator.micActive))
    }

    private var collapsedPill: some View {
        HStack(spacing: 0) {
            if uiState.hasHardwareNotch {
                // Left wing beside hardware notch
                activityIcon
                    .frame(width: wingWidth, height: uiState.notchHeight)

                Spacer()
                    .frame(width: uiState.notchWidth)

                // Right wing beside hardware notch: buffer progress ring
                progressRing(size: 14).opacity(pillOpacity)
                    .frame(width: wingWidth, height: uiState.notchHeight)
            } else {
                // Floating pill for external / non-notch displays
                HStack(spacing: 7) {
                    activityIcon

                    Text(collapsedLabel)
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.9)).opacity(pillOpacity)

                    progressRing(size: 13).opacity(pillOpacity)
                }
                .frame(width: HUDPlacement.floatingSize.width, height: uiState.notchHeight)
            }
        }
        .background(pillShape.fill(Color(red: 0.05, green: 0.05, blue: 0.06)).opacity(pillOpacity))
        .overlay(pillShape.stroke(uiState.dropTarget ? accentRed : Color.white.opacity(0.15),
                                  lineWidth: uiState.dropTarget ? 3 : 0.75).opacity(pillOpacity))
        .overlay {
            if uiState.dropTarget && !uiState.hasHardwareNotch {
                Text("松开压缩").font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                    .padding(.horizontal, 5).background(Color(white: 0.055))
            }
        }
    }

    // MARK: - Expanded card, attached to the inward-facing edge of the pill

    private var expandedCard: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                if let clip = coordinator.toastClip {
                    savedToastBody(clip: clip)
                } else if let msg = coordinator.toastMessage {
                    messageToastBody(message: msg)
                } else {
                    controlCardBody
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(width: HUDLayout.cardSize.width)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color(red: 0.06, green: 0.06, blue: 0.075))
                    .shadow(color: .black.opacity(0.45), radius: 16, y: 8)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(Color.white.opacity(0.13), lineWidth: 0.8)
            )
        }
        .frame(height: HUDLayout.cardSize.height, alignment: uiState.opensUp ? .bottom : .top)
    }

    private var controlCardBody: some View {
        VStack(alignment: .leading, spacing: 11) {
            // Header row
            HStack(spacing: 7) {
                Circle()
                    .fill(statusDotColor)
                    .frame(width: 7, height: 7)

                Text(headerTitle)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)

                Spacer()

                if coordinator.state.isRecording {
                    Text("\(BufferStats.formatDuration(coordinator.stats.bufferedSeconds)) / \(BufferStats.formatDuration(coordinator.stats.maxSeconds))")
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.65))
                }

                Button {
                    coordinator.togglePauseResume()
                } label: {
                    Image(systemName: coordinator.state.isRecording ? "pause.fill" : "play.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.85))
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(Color.white.opacity(0.10)))
                }
                .buttonStyle(.plain)
                .help(coordinator.state.isRecording ? "暂停并清空缓冲" : "恢复后台缓冲")

                if let latestClip = coordinator.recentClips.first(where: { $0.url.pathExtension.lowercased() != "gif" }) {
                    Button {
                        onEditClip(latestClip)
                    } label: {
                        Image(systemName: "scissors")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.85))
                            .frame(width: 24, height: 24)
                            .background(Circle().fill(Color.white.opacity(0.10)))
                    }
                    .buttonStyle(.plain)
                    .help("剪辑最近一次回放")
                }

                Button {
                    coordinator.openSaveFolder()
                } label: {
                    Image(systemName: "folder.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.82))
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(Color.white.opacity(0.10)))
                }
                .buttonStyle(.plain)
                .help("打开保存目录")

                Button {
                    onOpenSettings()
                } label: {
                    Image(systemName: "gearshape.fill")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.88))
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(Color.white.opacity(0.12)))
                }
                .buttonStyle(.plain)
                .help("打开设置")
            }

            if coordinator.state == .permissionRequired {
                HStack {
                    Text("需要“屏幕录制”权限以开启回放缓冲")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.75))
                    Spacer()
                    Button("前往授权") {
                        coordinator.requestScreenRecordingPermission()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(accentRed))
                }
            } else {
                // Duration presets + Save CTA row
                HStack(spacing: 6) {
                    HStack(spacing: 4) {
                        ForEach(coordinator.settings.availableQuickDurations, id: \.self) { sec in
                            let isSelected = abs(coordinator.selectedClipDuration - sec) < 0.5
                            Button {
                                coordinator.selectedClipDuration = sec
                            } label: {
                                Text(shortDurationText(sec))
                                    .font(.system(size: 11, weight: isSelected ? .semibold : .medium, design: .monospaced))
                                    .foregroundStyle(isSelected ? .white : .white.opacity(0.62))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 5)
                                    .background(
                                        Capsule()
                                            .fill(isSelected ? Color.white.opacity(0.18) : Color.white.opacity(0.06))
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    Spacer()

                    Button {
                        coordinator.saveReplay(seconds: coordinator.selectedClipDuration)
                    } label: {
                        HStack(spacing: 5) {
                            Text("保存 \(shortDurationText(coordinator.selectedClipDuration))")
                                .font(.system(size: 12, weight: .semibold))
                            Text("⌃⌥R")
                                .font(.system(size: 10, weight: .medium, design: .monospaced))
                                .opacity(0.8)
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(accentRed))
                    }
                    .buttonStyle(.plain)
                    .disabled(!coordinator.state.isRecording || coordinator.stats.frameCount == 0)
                    .opacity(coordinator.state.isRecording && coordinator.stats.frameCount > 0 ? 1.0 : 0.45)
                }

                // Memory & framerate subtle footer
                HStack(spacing: 8) {
                    Text("视频缓冲 \(coordinator.stats.formattedMemory)")
                    Text("·")
                    Text("\(coordinator.settings.frameRate) fps")
                    Text("·")
                    Text(coordinator.settings.codec == .hevc ? "HEVC" : "H.264")
                    Spacer()
                    Text("本地预录")
                }
                .font(.system(size: 10, weight: .regular))
                .foregroundStyle(.white.opacity(0.42))
            }
        }
    }

    private func savedToastBody(clip: SavedClip) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(Color.green)

                VStack(alignment: .leading, spacing: 1) {
                    Text("回放已保存 · \(clip.formattedDuration)")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.white)
                    Text("\(clip.formattedFileSize) · \(coordinator.settings.autoCopyToClipboard ? "已复制到剪贴板，可直接 ⌘V" : clip.url.lastPathComponent)")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(0.6))
                        .lineLimit(1)
                }

                Spacer()

                Button {
                    coordinator.dismissToast()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.5))
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 6) {
                toastActionButton(icon: "scissors", title: "剪辑", highlighted: true) {
                    onEditClip(clip)
                }
                toastActionButton(icon: "doc.on.doc", title: "复制") {
                    coordinator.copyClipToClipboard(clip)
                }
                toastActionButton(icon: "play.fill", title: "播放") {
                    coordinator.openClip(clip)
                }
                toastActionButton(icon: "folder", title: "访达") {
                    coordinator.revealClipInFinder(clip)
                }
                Spacer()
            }
        }
    }

    private func messageToastBody(message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "info.circle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.9))
                .lineLimit(2)
            Spacer()
        }
        .padding(.vertical, 6)
    }

    private func toastActionButton(
        icon: String,
        title: String,
        highlighted: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .semibold))
                Text(title)
                    .font(.system(size: 11, weight: highlighted ? .semibold : .medium))
            }
            .foregroundStyle(.white.opacity(highlighted ? 1.0 : 0.92))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Capsule().fill(highlighted ? accentRed : Color.white.opacity(0.12)))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Visual Subcomponents

    private func progressRing(size: CGFloat) -> some View {
        ZStack {
            Circle()
                .stroke(Color.white.opacity(0.18), lineWidth: 2)

            if coordinator.state.isRecording {
                Circle()
                    .trim(from: 0, to: max(0.06, coordinator.collapsedFillRatio))
                    .stroke(accentRed, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))

                Circle()
                    .fill(accentRed)
                    .frame(width: size * 0.34, height: size * 0.34)
            } else {
                Circle()
                    .fill(statusDotColor.opacity(0.8))
                    .frame(width: size * 0.34, height: size * 0.34)
            }
        }
        .frame(width: size, height: size)
    }

    private var collapsedLabel: String {
        switch coordinator.state {
        case .recording:
            return coordinator.collapsedFillRatio >= 1.0 ? "READY" : "REC"
        case .paused:
            return "PAUSED"
        case .permissionRequired:
            return "AUTH"
        case .saving:
            return "SAVING"
        default:
            return "IDLE"
        }
    }

    private var headerTitle: String {
        switch coordinator.state {
        case .recording: return (coordinator.micActive || coordinator.systemActive) ? coordinator.audioLabel : "实时回放缓冲中"
        case .paused: return "已暂停（缓冲已清空）"
        case .saving: return "正在保存..."
        case .permissionRequired: return "等待屏幕录制权限"
        case .error(let msg): return msg
        case .idle: return "准备就绪"
        }
    }

    private var statusDotColor: Color {
        switch coordinator.state {
        case .recording: return accentRed
        case .paused: return .gray
        case .permissionRequired, .error: return .orange
        default: return .secondary
        }
    }

    private var statusForeground: Color {
        coordinator.state.isRecording ? .white.opacity(0.92) : .white.opacity(0.45)
    }

    private func shortDurationText(_ seconds: Double) -> String {
        let s = Int(seconds)
        if s >= 60 && s % 60 == 0 {
            return "\(s / 60)m"
        }
        return "\(s)s"
    }
}
