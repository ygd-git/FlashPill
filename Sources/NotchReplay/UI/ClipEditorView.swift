import AppKit
import AVFoundation
import FlashPillCore
import SwiftUI

// MARK: - ViewModel

enum ClipExportFormat: String, CaseIterable, Identifiable {
    case mp4
    case gif

    var id: String { rawValue }
    var label: String {
        switch self {
        case .mp4: return "MP4"
        case .gif: return "GIF"
        }
    }
}

@MainActor
final class ClipEditorViewModel: ObservableObject {
    static let speedPresets: [Double] = [0.5, 0.75, 1.0, 1.5, 2.0, 3.0, 4.0]

    let sourceClip: SavedClip
    let codec: VideoCodecOption
    let autoCopyToClipboard: Bool
    let onExportCompleted: (SavedClip, Bool) -> Void

    private let engine = ClipEditorEngine()
    private let gifEncoder = GIFEncoder()
    let player: AVPlayer
    private var timeObserverToken: Any?

    @Published private(set) var duration: Double = 1.0
    @Published private(set) var naturalSize: CGSize = CGSize(width: 1920, height: 1080)
    @Published private(set) var thumbnails: [CGImage] = []
    @Published private(set) var isLoaded = false

    @Published var trimStart: Double = 0
    @Published var trimEnd: Double = 1.0
    @Published var currentTime: Double = 0
    @Published var isPlaying: Bool = false

    @Published var isCropModeActive: Bool = false
    @Published var cropRect: CGRect = ClipEditParameters.fullFrameRect
    @Published var speedRate: Double = 1.0 {
        didSet {
            if isPlaying {
                player.rate = Float(speedRate)
            }
        }
    }

    @Published var exportFormat: ClipExportFormat = .mp4
    @Published var gifPreset: GIFQualityPreset = .standard
    @Published var gifShowProgressBar: Bool = true

    @Published var isExporting: Bool = false
    @Published var exportProgress: Double = 0
    @Published var exportedClip: SavedClip?
    @Published var errorMessage: String?

    init(
        clip: SavedClip,
        codec: VideoCodecOption,
        autoCopyToClipboard: Bool,
        onExportCompleted: @escaping (SavedClip, Bool) -> Void
    ) {
        self.sourceClip = clip
        self.codec = codec
        self.autoCopyToClipboard = autoCopyToClipboard
        self.onExportCompleted = onExportCompleted
        self.player = AVPlayer(url: clip.url)
        self.player.actionAtItemEnd = .pause

        setupTimeObserver()
        loadAsset()
    }

    func cleanup() {
        player.pause()
        if let token = timeObserverToken {
            player.removeTimeObserver(token)
            timeObserverToken = nil
        }
        player.replaceCurrentItem(with: nil)
    }

    var isCropped: Bool {
        currentParameters.isCropped
    }

    var currentParameters: ClipEditParameters {
        ClipEditParameters(
            trimStartSeconds: trimStart,
            trimEndSeconds: trimEnd,
            normalizedCropRect: cropRect,
            speedRate: speedRate,
            codec: codec
        )
    }

    var croppedPixelSize: CGSize {
        currentParameters.pixelCropRect(for: naturalSize).size
    }

    var trimmedDuration: Double {
        max(0.1, trimEnd - trimStart)
    }

    var outputDuration: Double {
        max(0.1, trimmedDuration / speedRate)
    }

    func togglePlayPause() {
        if isPlaying {
            pause()
        } else {
            play()
        }
    }

    func play() {
        if currentTime < trimStart || currentTime >= trimEnd - 0.05 {
            seek(to: trimStart, precise: true)
        }
        isPlaying = true
        player.rate = Float(speedRate)
    }

    func pause() {
        isPlaying = false
        player.pause()
    }

    func seek(to seconds: Double, precise: Bool = true) {
        let clamped = min(max(0, seconds), duration)
        currentTime = clamped
        let target = CMTime(seconds: clamped, preferredTimescale: 600)
        let tolerance: CMTime = precise ? .zero : CMTime(seconds: 0.1, preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: tolerance, toleranceAfter: tolerance)
    }

    func resetCrop() {
        cropRect = ClipEditParameters.fullFrameRect
    }

    func toggleCropMode() {
        if !isCropModeActive && !isCropped {
            // Start with an immediately visible 80% centered frame so user sees handles right away
            cropRect = CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8)
            isCropModeActive = true
        } else {
            isCropModeActive.toggle()
        }
    }

    func export(overwriteOriginal: Bool) {
        guard !isExporting else { return }
        pause()
        isExporting = true
        exportProgress = 0
        errorMessage = nil
        exportedClip = nil

        let params = currentParameters
        let sourceURL = sourceClip.url
        let format = exportFormat
        let gifOptions = GIFExportOptions(preset: gifPreset, showProgressBar: gifShowProgressBar)

        Task {
            do {
                let result: SavedClip
                switch format {
                case .mp4:
                    result = try await engine.exportEditedClip(
                        sourceURL: sourceURL,
                        parameters: params,
                        overwriteOriginal: overwriteOriginal
                    ) { [weak self] progress in
                        Task { @MainActor [weak self] in
                            self?.exportProgress = progress
                        }
                    }
                case .gif:
                    result = try await gifEncoder.exportGIF(
                        sourceURL: sourceURL,
                        parameters: params,
                        options: gifOptions
                    ) { [weak self] progress in
                        Task { @MainActor [weak self] in
                            self?.exportProgress = progress
                        }
                    }
                }
                isExporting = false
                exportProgress = 1.0
                exportedClip = result
                onExportCompleted(result, format == .mp4 && overwriteOriginal)

                if format == .mp4 && overwriteOriginal {
                    // Reload player with updated file
                    player.replaceCurrentItem(with: AVPlayerItem(url: result.url))
                    loadAsset()
                }
            } catch {
                isExporting = false
                errorMessage = error.localizedDescription
            }
        }
    }

    var playbackTrimProgress: Double {
        let span = max(0.05, trimEnd - trimStart)
        let rel = (currentTime - trimStart) / span
        return min(1.0, max(0.03, rel))
    }

    private func loadAsset() {
        let url = sourceClip.url
        Task {
            do {
                let meta = try await engine.loadMetadata(for: url)
                self.duration = meta.durationSeconds
                self.naturalSize = meta.naturalSize
                self.trimStart = 0
                self.trimEnd = meta.durationSeconds
                self.currentTime = 0
                self.isLoaded = true
                self.cropRect = ClipEditParameters.fullFrameRect
                self.isCropModeActive = false
                self.speedRate = 1.0

                let thumbs = await engine.generateThumbnails(for: url, count: 12, maxHeight: 88)
                self.thumbnails = thumbs
            } catch {
                self.errorMessage = error.localizedDescription
            }
        }
    }

    private func setupTimeObserver() {
        let interval = CMTime(value: 1, timescale: 30)
        timeObserverToken = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let sec = time.seconds
                guard sec.isFinite else { return }
                self.currentTime = sec

                if self.isPlaying && sec >= self.trimEnd - 0.03 {
                    self.seek(to: self.trimStart, precise: true)
                    self.player.rate = Float(self.speedRate)
                }
            }
        }
    }

    static func formatTimePrecise(_ seconds: Double) -> String {
        let clamped = max(0, seconds)
        let mins = Int(clamped) / 60
        let secs = clamped.truncatingRemainder(dividingBy: 60)
        return String(format: "%d:%04.1f", mins, secs)
    }
}

// MARK: - Main Editor View

struct ClipEditorView: View {
    @ObservedObject var vm: ClipEditorViewModel

    private let accentRed = Color(red: 1.0, green: 0.27, blue: 0.23)

    var body: some View {
        VStack(spacing: 0) {
            // Top Stage: Video Preview + Interactive Crop Box
            videoStage
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(red: 0.05, green: 0.05, blue: 0.06))

            Divider().overlay(Color.white.opacity(0.08))

            // Bottom Deck: Timeline + Controls + Export
            VStack(spacing: 12) {
                timelineSection
                controlsRow
                if vm.exportFormat == .gif {
                    gifOptionsRow
                }
                exportFooterRow
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            .background(Color(red: 0.09, green: 0.09, blue: 0.11))
        }
        .frame(minWidth: 780, minHeight: 590)
        .preferredColorScheme(.dark)
        .background(
            Button("") { vm.togglePlayPause() }
                .keyboardShortcut(.space, modifiers: [])
                .opacity(0)
                .allowsHitTesting(false)
        )
    }

    // MARK: - Video Stage & Crop Overlay

    private var videoStage: some View {
        GeometryReader { geo in
            let videoRect = fittedVideoRect(containerSize: geo.size, videoSize: vm.naturalSize)

            ZStack(alignment: .topLeading) {
                PlayerLayerView(player: vm.player)
                    .frame(width: videoRect.width, height: videoRect.height)
                    .position(x: videoRect.midX, y: videoRect.midY)

                if vm.isCropModeActive || vm.isCropped {
                    CropOverlayView(
                        cropRect: $vm.cropRect,
                        pixelSize: vm.croppedPixelSize,
                        accentColor: accentRed
                    )
                    .frame(width: videoRect.width, height: videoRect.height)
                    .position(x: videoRect.midX, y: videoRect.midY)
                }

                // Live preview of burned-in GIF bottom progress bar
                if vm.exportFormat == .gif && vm.gifShowProgressBar {
                    let activeBox = (vm.isCropModeActive || vm.isCropped)
                        ? CGRect(
                            x: videoRect.minX + vm.cropRect.origin.x * videoRect.width,
                            y: videoRect.minY + vm.cropRect.origin.y * videoRect.height,
                            width: vm.cropRect.width * videoRect.width,
                            height: vm.cropRect.height * videoRect.height
                        )
                        : videoRect

                    ZStack(alignment: .leading) {
                        Rectangle()
                            .fill(Color(red: 0.11, green: 0.11, blue: 0.13))
                        Rectangle()
                            .fill(accentRed)
                            .frame(width: activeBox.width * vm.playbackTrimProgress)
                    }
                    .frame(width: activeBox.width, height: 4)
                    .position(x: activeBox.midX, y: activeBox.maxY - 2)
                    .allowsHitTesting(false)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(16)
    }

    private func fittedVideoRect(containerSize: CGSize, videoSize: CGSize) -> CGRect {
        guard containerSize.width > 0, containerSize.height > 0,
              videoSize.width > 0, videoSize.height > 0 else {
            return CGRect(origin: .zero, size: containerSize)
        }
        let scale = min(containerSize.width / videoSize.width, containerSize.height / videoSize.height)
        let w = videoSize.width * scale
        let h = videoSize.height * scale
        let x = (containerSize.width - w) / 2
        let y = (containerSize.height - h) / 2
        return CGRect(x: x, y: y, width: w, height: h)
    }

    // MARK: - Timeline Section

    private var timelineSection: some View {
        VStack(spacing: 6) {
            HStack {
                Text("头尾裁剪")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.8))

                Text("\(ClipEditorViewModel.formatTimePrecise(vm.trimStart)) – \(ClipEditorViewModel.formatTimePrecise(vm.trimEnd))")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.55))

                Spacer()

                Text("裁剪 \(ClipEditorViewModel.formatTimePrecise(vm.trimmedDuration)) · \(formatSpeed(vm.speedRate)) → 输出 \(ClipEditorViewModel.formatTimePrecise(vm.outputDuration))")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(accentRed.opacity(0.95))
            }

            TrimTimelineView(
                thumbnails: vm.thumbnails,
                duration: vm.duration,
                trimStart: $vm.trimStart,
                trimEnd: $vm.trimEnd,
                currentTime: $vm.currentTime,
                accentColor: accentRed,
                onScrub: { sec in
                    vm.pause()
                    vm.seek(to: sec, precise: true)
                }
            )
            .frame(height: 52)
        }
    }

    // MARK: - Controls Row (Play + Speed + Crop)

    private var controlsRow: some View {
        HStack(spacing: 12) {
            // Play / Pause
            Button {
                vm.togglePlayPause()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: vm.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 11, weight: .bold))
                    Text(vm.isPlaying ? "暂停" : "播放")
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Capsule().fill(Color.white.opacity(0.12)))
            }
            .buttonStyle(.plain)

            Divider().frame(height: 20).overlay(Color.white.opacity(0.12))

            // Speed presets
            HStack(spacing: 4) {
                Text("倍速")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.65))
                    .padding(.trailing, 4)

                ForEach(ClipEditorViewModel.speedPresets, id: \.self) { rate in
                    let selected = abs(vm.speedRate - rate) < 0.01
                    Button {
                        vm.speedRate = rate
                    } label: {
                        Text(formatSpeed(rate))
                            .font(.system(size: 11, weight: selected ? .semibold : .medium, design: .monospaced))
                            .foregroundStyle(selected ? .white : .white.opacity(0.65))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(
                                Capsule().fill(selected ? accentRed : Color.white.opacity(0.08))
                            )
                    }
                    .buttonStyle(.plain)
                }
            }

            Spacer()

            // Crop controls
            HStack(spacing: 6) {
                Button {
                    vm.toggleCropMode()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "crop")
                            .font(.system(size: 11.5, weight: .semibold))
                        Text(vm.isCropModeActive || vm.isCropped ? "框选中 \(Int(vm.croppedPixelSize.width))×\(Int(vm.croppedPixelSize.height))" : "框选画面")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .foregroundStyle(vm.isCropModeActive || vm.isCropped ? .white : .white.opacity(0.82))
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(
                        Capsule().fill((vm.isCropModeActive || vm.isCropped) ? Color.blue.opacity(0.75) : Color.white.opacity(0.10))
                    )
                }
                .buttonStyle(.plain)

                if vm.isCropped {
                    Button {
                        vm.resetCrop()
                        vm.isCropModeActive = false
                    } label: {
                        Text("重置全屏")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.75))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(Color.white.opacity(0.08)))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - GIF Options Row

    private var gifOptionsRow: some View {
        HStack(spacing: 12) {
            HStack(spacing: 5) {
                Text("GIF 压缩档位")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.65))
                    .padding(.trailing, 2)

                ForEach(GIFQualityPreset.allCases) { preset in
                    let selected = vm.gifPreset == preset
                    Button {
                        vm.gifPreset = preset
                    } label: {
                        Text(preset.displayName)
                            .font(.system(size: 11, weight: selected ? .semibold : .medium))
                            .foregroundStyle(selected ? .white : .white.opacity(0.68))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(
                                Capsule().fill(selected ? Color.white.opacity(0.20) : Color.white.opacity(0.07))
                            )
                    }
                    .buttonStyle(.plain)
                }
            }

            Spacer()

            Toggle(isOn: $vm.gifShowProgressBar) {
                Text("底部进度条")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.85))
            }
            .toggleStyle(.checkbox)
            .tint(accentRed)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.04)))
    }

    // MARK: - Export Footer

    private var exportFooterRow: some View {
        HStack(spacing: 10) {
            if vm.isExporting {
                ProgressView(value: vm.exportProgress)
                    .progressViewStyle(.linear)
                    .tint(accentRed)
                    .frame(width: 150)
                Text(vm.exportFormat == .gif
                     ? "正在编码 GIF \(Int(vm.exportProgress * 100))%..."
                     : "正在硬件导出 \(Int(vm.exportProgress * 100))%...")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.75))
            } else if let error = vm.errorMessage {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(error)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.orange)
                    .lineLimit(1)
            } else if let exported = vm.exportedClip {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Text("已保存 \(exported.url.pathExtension.uppercased()) · \(exported.formattedFileSize)\(vm.autoCopyToClipboard ? "（已复制）" : "")")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.9))

                Button("在访达显示") {
                    NSWorkspace.shared.activateFileViewerSelecting([exported.url])
                }
                .buttonStyle(.link)
                .font(.system(size: 11.5))

                Button("播放") {
                    NSWorkspace.shared.open(exported.url)
                }
                .buttonStyle(.link)
                .font(.system(size: 11.5))
            } else {
                Text(vm.sourceClip.url.lastPathComponent)
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.45))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer()

            // MP4 / GIF Format Switcher
            HStack(spacing: 2) {
                ForEach(ClipExportFormat.allCases) { fmt in
                    let selected = vm.exportFormat == fmt
                    Button {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            vm.exportFormat = fmt
                        }
                    } label: {
                        Text(fmt.label)
                            .font(.system(size: 11, weight: selected ? .bold : .medium, design: .monospaced))
                            .foregroundStyle(selected ? .white : .white.opacity(0.6))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(
                                Capsule().fill(selected ? Color.white.opacity(0.20) : Color.clear)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(2)
            .background(Capsule().fill(Color.white.opacity(0.08)))

            if vm.exportFormat == .mp4 {
                Button {
                    vm.export(overwriteOriginal: true)
                } label: {
                    Text("覆盖原视频")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.85))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(Color.white.opacity(0.10)))
                }
                .buttonStyle(.plain)
                .disabled(vm.isExporting || !vm.isLoaded)
            }

            Button {
                vm.export(overwriteOriginal: false)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "square.and.arrow.down")
                        .font(.system(size: 11.5, weight: .semibold))
                    Text(primaryExportTitle)
                        .font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(Capsule().fill(accentRed))
            }
            .buttonStyle(.plain)
            .disabled(vm.isExporting || !vm.isLoaded)
        }
    }

    private var primaryExportTitle: String {
        switch (vm.exportFormat, vm.autoCopyToClipboard) {
        case (.mp4, true): return "导出 MP4 并复制"
        case (.mp4, false): return "导出新 MP4"
        case (.gif, true): return "导出 GIF 并复制"
        case (.gif, false): return "导出 GIF"
        }
    }

    private func formatSpeed(_ rate: Double) -> String {
        if rate == floor(rate) {
            return "\(Int(rate))x"
        }
        return String(format: "%gx", rate)
    }
}

// MARK: - AVPlayerLayer NSViewRepresentable

private struct PlayerLayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> PlayerContainerNSView {
        let view = PlayerContainerNSView()
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspect
        return view
    }

    func updateNSView(_ nsView: PlayerContainerNSView, context: Context) {
        if nsView.playerLayer.player !== player {
            nsView.playerLayer.player = player
        }
    }
}

private final class PlayerContainerNSView: NSView {
    let playerLayer = AVPlayerLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer = playerLayer
        layer?.backgroundColor = NSColor.black.cgColor
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

// MARK: - Interactive Crop Overlay

private struct CropOverlayView: View {
    @Binding var cropRect: CGRect
    let pixelSize: CGSize
    let accentColor: Color

    @State private var dragStartRect: CGRect?

    private let minNormSize: CGFloat = 0.08

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let box = CGRect(
                x: cropRect.origin.x * w,
                y: cropRect.origin.y * h,
                width: cropRect.width * w,
                height: cropRect.height * h
            )

            ZStack(alignment: .topLeading) {
                // Dimmed scrim outside the crop box
                Path { path in
                    path.addRect(CGRect(origin: .zero, size: geo.size))
                    path.addRect(box)
                }
                .fill(Color.black.opacity(0.58), style: FillStyle(eoFill: true))
                .allowsHitTesting(false)

                // Draggable interior (move crop box)
                Rectangle()
                    .fill(Color.white.opacity(0.001))
                    .frame(width: box.width, height: box.height)
                    .position(x: box.midX, y: box.midY)
                    .gesture(
                        DragGesture()
                            .onChanged { value in
                                let base = dragStartRect ?? cropRect
                                if dragStartRect == nil { dragStartRect = base }
                                let dx = value.translation.width / max(1, w)
                                let dy = value.translation.height / max(1, h)
                                let nx = min(1.0 - base.width, max(0, base.origin.x + dx))
                                let ny = min(1.0 - base.height, max(0, base.origin.y + dy))
                                cropRect = CGRect(x: nx, y: ny, width: base.width, height: base.height)
                            }
                            .onEnded { _ in dragStartRect = nil }
                    )

                // Rule-of-thirds grid + border
                ZStack {
                    Path { path in
                        let thirdW = box.width / 3
                        let thirdH = box.height / 3
                        path.move(to: CGPoint(x: thirdW, y: 0))
                        path.addLine(to: CGPoint(x: thirdW, y: box.height))
                        path.move(to: CGPoint(x: thirdW * 2, y: 0))
                        path.addLine(to: CGPoint(x: thirdW * 2, y: box.height))
                        path.move(to: CGPoint(x: 0, y: thirdH))
                        path.addLine(to: CGPoint(x: box.width, y: thirdH))
                        path.move(to: CGPoint(x: 0, y: thirdH * 2))
                        path.addLine(to: CGPoint(x: box.width, y: thirdH * 2))
                    }
                    .stroke(Color.white.opacity(0.25), lineWidth: 0.75)

                    Rectangle()
                        .stroke(Color.white, lineWidth: 1.5)
                }
                .frame(width: box.width, height: box.height)
                .position(x: box.midX, y: box.midY)
                .allowsHitTesting(false)

                // Live pixel size badge
                Text("\(Int(pixelSize.width)) × \(Int(pixelSize.height))")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.black.opacity(0.72)))
                    .offset(x: box.minX + 6, y: max(4, box.minY + 6))
                    .allowsHitTesting(false)

                // 4 corner handles + 4 edge handles
                handleView(at: CGPoint(x: box.minX, y: box.minY), isCorner: true) { dx, dy, base in
                    resize(base: base, dLeft: dx, dTop: dy, dRight: 0, dBottom: 0)
                }
                handleView(at: CGPoint(x: box.maxX, y: box.minY), isCorner: true) { dx, dy, base in
                    resize(base: base, dLeft: 0, dTop: dy, dRight: dx, dBottom: 0)
                }
                handleView(at: CGPoint(x: box.minX, y: box.maxY), isCorner: true) { dx, dy, base in
                    resize(base: base, dLeft: dx, dTop: 0, dRight: 0, dBottom: dy)
                }
                handleView(at: CGPoint(x: box.maxX, y: box.maxY), isCorner: true) { dx, dy, base in
                    resize(base: base, dLeft: 0, dTop: 0, dRight: dx, dBottom: dy)
                }

                // Mid-edge handles
                handleView(at: CGPoint(x: box.midX, y: box.minY), isCorner: false) { _, dy, base in
                    resize(base: base, dLeft: 0, dTop: dy, dRight: 0, dBottom: 0)
                }
                handleView(at: CGPoint(x: box.midX, y: box.maxY), isCorner: false) { _, dy, base in
                    resize(base: base, dLeft: 0, dTop: 0, dRight: 0, dBottom: dy)
                }
                handleView(at: CGPoint(x: box.minX, y: box.midY), isCorner: false) { dx, _, base in
                    resize(base: base, dLeft: dx, dTop: 0, dRight: 0, dBottom: 0)
                }
                handleView(at: CGPoint(x: box.maxX, y: box.midY), isCorner: false) { dx, _, base in
                    resize(base: base, dLeft: 0, dTop: 0, dRight: dx, dBottom: 0)
                }
            }
            .coordinateSpace(name: "cropStage")
        }
    }

    private func handleView(
        at point: CGPoint,
        isCorner: Bool,
        onResize: @escaping (CGFloat, CGFloat, CGRect) -> CGRect
    ) -> some View {
        GeometryReader { stageGeo in
            let stageW = max(1, stageGeo.size.width)
            let stageH = max(1, stageGeo.size.height)

            ZStack {
                Circle()
                    .fill(isCorner ? accentColor : Color.white)
                    .frame(width: isCorner ? 11 : 8, height: isCorner ? 11 : 8)
                    .overlay(Circle().stroke(Color.white, lineWidth: 1.5))
            }
            .frame(width: 24, height: 24)
            .contentShape(Rectangle())
            .position(point)
            .gesture(
                DragGesture(coordinateSpace: .named("cropStage"))
                    .onChanged { value in
                        let base = dragStartRect ?? cropRect
                        if dragStartRect == nil { dragStartRect = base }
                        let dx = value.translation.width / stageW
                        let dy = value.translation.height / stageH
                        cropRect = onResize(dx, dy, base)
                    }
                    .onEnded { _ in dragStartRect = nil }
            )
        }
    }

    private func resize(base: CGRect, dLeft: CGFloat, dTop: CGFloat, dRight: CGFloat, dBottom: CGFloat) -> CGRect {
        var left = base.minX + dLeft
        var right = base.maxX + dRight
        var top = base.minY + dTop
        var bottom = base.maxY + dBottom

        left = max(0, min(left, right - minNormSize))
        right = min(1, max(right, left + minNormSize))
        top = max(0, min(top, bottom - minNormSize))
        bottom = min(1, max(bottom, top + minNormSize))

        return CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }
}

// MARK: - Trim Timeline Filmstrip

private struct TrimTimelineView: View {
    let thumbnails: [CGImage]
    let duration: Double
    @Binding var trimStart: Double
    @Binding var trimEnd: Double
    @Binding var currentTime: Double
    let accentColor: Color
    let onScrub: (Double) -> Void

    @State private var dragStartValue: Double?

    private let handleWidth: CGFloat = 14
    private let minGapSeconds: Double = 0.3

    var body: some View {
        GeometryReader { geo in
            let totalWidth = max(40, geo.size.width)
            let usableWidth = max(20, totalWidth - handleWidth * 2)
            let safeDur = max(0.1, duration)

            let startX = handleWidth + CGFloat(trimStart / safeDur) * usableWidth
            let endX = handleWidth + CGFloat(trimEnd / safeDur) * usableWidth
            let playheadX = handleWidth + CGFloat(min(max(0, currentTime), safeDur) / safeDur) * usableWidth

            ZStack(alignment: .leading) {
                // Filmstrip background
                HStack(spacing: 0) {
                    if thumbnails.isEmpty {
                        Rectangle().fill(Color.white.opacity(0.08))
                    } else {
                        ForEach(Array(thumbnails.enumerated()), id: \.offset) { _, img in
                            Image(decorative: img, scale: 1.0)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .clipped()
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .padding(.horizontal, handleWidth)

                // Dimmed excluded start & end regions
                Rectangle()
                    .fill(Color.black.opacity(0.68))
                    .frame(width: max(0, startX - handleWidth))
                    .offset(x: handleWidth)
                    .allowsHitTesting(false)

                Rectangle()
                    .fill(Color.black.opacity(0.68))
                    .frame(width: max(0, (totalWidth - handleWidth) - endX))
                    .offset(x: endX)
                    .allowsHitTesting(false)

                // Scrubbing tap/drag hit target across timeline
                Rectangle()
                    .fill(Color.clear)
                    .contentShape(Rectangle())
                    .padding(.horizontal, handleWidth)
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                let rel = (value.location.x - handleWidth) / usableWidth
                                let sec = min(trimEnd, max(trimStart, Double(rel) * safeDur))
                                onScrub(sec)
                            }
                    )

                // Top & bottom active selection rails
                VStack {
                    Rectangle().fill(accentColor).frame(height: 3)
                    Spacer()
                    Rectangle().fill(accentColor).frame(height: 3)
                }
                .frame(width: max(0, endX - startX))
                .offset(x: startX)
                .allowsHitTesting(false)

                // Playhead indicator
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Color.white)
                    .shadow(color: .black.opacity(0.6), radius: 2)
                    .frame(width: 2.5, height: geo.size.height + 4)
                    .offset(x: playheadX - 1.25)
                    .allowsHitTesting(false)

                // Left Trim Handle
                trimHandle(isLeft: true)
                    .frame(width: handleWidth, height: geo.size.height)
                    .offset(x: startX - handleWidth)
                    .gesture(
                        DragGesture()
                            .onChanged { value in
                                let base = dragStartValue ?? trimStart
                                if dragStartValue == nil { dragStartValue = base }
                                let deltaSec = Double(value.translation.width / usableWidth) * safeDur
                                let next = min(trimEnd - minGapSeconds, max(0, base + deltaSec))
                                trimStart = next
                                onScrub(next)
                            }
                            .onEnded { _ in dragStartValue = nil }
                    )

                // Right Trim Handle
                trimHandle(isLeft: false)
                    .frame(width: handleWidth, height: geo.size.height)
                    .offset(x: endX)
                    .gesture(
                        DragGesture()
                            .onChanged { value in
                                let base = dragStartValue ?? trimEnd
                                if dragStartValue == nil { dragStartValue = base }
                                let deltaSec = Double(value.translation.width / usableWidth) * safeDur
                                let next = max(trimStart + minGapSeconds, min(safeDur, base + deltaSec))
                                trimEnd = next
                                onScrub(next)
                            }
                            .onEnded { _ in dragStartValue = nil }
                    )
            }
        }
    }

    private func trimHandle(isLeft: Bool) -> some View {
        UnevenRoundedRectangle(
            topLeadingRadius: isLeft ? 7 : 0,
            bottomLeadingRadius: isLeft ? 7 : 0,
            bottomTrailingRadius: isLeft ? 0 : 7,
            topTrailingRadius: isLeft ? 0 : 7
        )
        .fill(accentColor)
        .overlay(
            RoundedRectangle(cornerRadius: 1.5)
                .fill(Color.white.opacity(0.92))
                .frame(width: 3, height: 18)
        )
        .contentShape(Rectangle())
    }
}
