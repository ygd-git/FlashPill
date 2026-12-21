@preconcurrency import AVFoundation
import AppKit
import Combine
import CoreMedia
import Foundation
import FlashPillCore

@MainActor
final class AppCoordinator: ObservableObject {
    let settings: SettingsStore
    private let ringBuffer: GOPRingBuffer
    private let audio = ReplayAudioBuffer()
    private let microphone = MicrophoneCapture()
    private var recordingRevision = 0
    private var micRevision = 0
    private var starting = false
    private var screenLocked = false
    private var asleep = false
    @Published private(set) var systemActive = false
    @Published private(set) var micActive = false
    @Published private(set) var micPending = false
    @Published private(set) var micWarning: String?
    @Published private(set) var systemWarning: String?
    @Published private(set) var microphones: [MicChoice] = []
    @Published private(set) var micPermission = AVCaptureDevice.authorizationStatus(for: .audio)

    var audioLabel: String {
        if micActive { return systemActive ? "系统声 + 麦克风" : "麦克风" }
        return systemActive ? "系统声音" : "仅画面"
    }
    var audioIcon: String {
        if micActive { return "mic.fill" }
        return systemActive ? "speaker.wave.2.fill" : "arrow.counterclockwise"
    }
    private let encoder: HardwareEncoder
    private lazy var captureEngine = ScreenCaptureEngine(encoder: encoder) { [weak self] error in
        Task { @MainActor [weak self] in
            self?.handleStreamError(error)
        }
    }
    private let exporter = ClipExporter()
    private let hotKeyManager = GlobalHotKeyManager()
    private var lifecycleObserver: LifecycleObserver?

    @Published private(set) var state: RecorderState = .idle
    @Published private(set) var stats: BufferStats = .empty
    @Published private(set) var collapsedFillRatio: Double = 0
    @Published var selectedClipDuration: Double = 30
    @Published private(set) var recentClips: [SavedClip] = []
    @Published var toastClip: SavedClip?
    @Published var toastMessage: String?

    var onScreenTopologyChanged: (() -> Void)?
    var onShowNotchHUDChanged: ((Bool) -> Void)?

    private var statsTimer: Timer?
    private var toastDismissTask: Task<Void, Never>?
    private var restartDebounceTask: Task<Void, Never>?
    private var cancellables: Set<AnyCancellable> = []

    private var userPaused = false
    private var pausedBySystem = false
    private var consecutiveErrorCount = 0
    private var isNotchExpanded = false
    private var isMenuBarOpen = false

    private var isInteractiveUIVisible: Bool {
        isNotchExpanded || isMenuBarOpen || toastClip != nil
    }

    init(settings: SettingsStore) {
        self.settings = settings
        self.selectedClipDuration = settings.defaultSaveSeconds

        let buffer = GOPRingBuffer(
            maxDurationSeconds: settings.bufferDurationSeconds,
            maxBytes: settings.maxMemoryBytes
        )
        self.ringBuffer = buffer

        let encoderConfig = EncoderConfiguration(
            codec: settings.codec,
            fps: settings.frameRate,
            bitrateBps: settings.bitrateBps,
            keyFrameIntervalSeconds: 2.0
        )
        self.encoder = HardwareEncoder(configuration: encoderConfig) { sampleBuffer, generation in
            buffer.append(sampleBuffer: sampleBuffer, formatGeneration: generation)
        }

        audio.limit(seconds: settings.bufferDurationSeconds)
        bindSettings()
        loadRecentClips()
    }

    func startApp() {
        registerHotKey()
        watchAudioDevices()

        lifecycleObserver = LifecycleObserver { [weak self] event in
            self?.handleLifecycleEvent(event)
        }

        startStatsTimer()

        if ScreenCaptureEngine.hasPermission() {
            Task { await startRecording() }
        } else {
            state = .permissionRequired
        }
    }

    func shutdown() {
        statsTimer?.invalidate()
        statsTimer = nil
        hotKeyManager.unregister()
        restartDebounceTask?.cancel()
        stopAudio()
        ringBuffer.clear()
        encoder.invalidateSync()
        Task {
            await captureEngine.stop()
        }
    }

    // MARK: - Recording Control

    func startRecording(keepDisplay: Bool = false) async {
        guard !screenLocked, !asleep, !Task.isCancelled else { return }
        userPaused = false
        pausedBySystem = false
        recordingRevision &+= 1
        let ticket = recordingRevision
        starting = true
        defer { if ticket == recordingRevision { starting = false } }
        guard ScreenCaptureEngine.hasPermission() else {
            stopAudio()
            ringBuffer.clear()
            state = .permissionRequired
            await captureEngine.stop()
            return
        }

        let config = EncoderConfiguration(
            codec: settings.codec,
            fps: settings.frameRate,
            bitrateBps: settings.bitrateBps,
            keyFrameIntervalSeconds: 2.0
        )
        encoder.updateConfiguration(config)
        ringBuffer.updateLimits(
            maxDurationSeconds: settings.bufferDurationSeconds,
            maxBytes: settings.maxMemoryBytes
        )

        do {
            let preferredDisplay = keepDisplay ? (captureEngine.activeDisplayID ?? currentCursorDisplayID()) : currentCursorDisplayID()
            let systemRequested = settings.recordSystemAudio
            systemActive = false
            systemWarning = nil
            do {
                try await captureEngine.start(fps: settings.frameRate, resolutionCap: settings.resolutionCap,
                    preferredDisplayID: preferredDisplay, systemAudio: systemRequested ? audio.system : nil) { [weak self] in
                    Task { @MainActor [weak self] in
                        guard let self, ticket == self.recordingRevision else { return }
                        self.systemWarning = "系统声音格式不可用，请关闭后重试"
                        self.systemActive = false
                        self.showTemporaryMessage("系统声音转换失败，请检查声音录制设置")
                    }
                }
                guard ticket == recordingRevision else { return }
                systemActive = systemRequested && systemWarning == nil
            } catch {
                guard ticket == recordingRevision else { return }
                guard systemRequested, ScreenCaptureEngine.hasPermission() else { throw error }
                audio.system.clear()
                systemWarning = "系统声音不可用，已回退到无系统声录制"
                try await captureEngine.start(fps: settings.frameRate, resolutionCap: settings.resolutionCap,
                    preferredDisplayID: preferredDisplay)
                guard ticket == recordingRevision else { return }
                showTemporaryMessage(systemWarning ?? "系统声音不可用")
            }
            consecutiveErrorCount = 0
            state = .recording
            if settings.recordMicrophone && !micActive { configureMic() }
            collapsedFillRatio = 0
            refreshStats(forceUI: true)
        } catch {
            guard ticket == recordingRevision else { return }
            stopAudio()
            state = ScreenCaptureEngine.hasPermission() ? .error(error.localizedDescription) : .permissionRequired
        }
    }

    func pauseRecording() async {
        userPaused = true
        pausedBySystem = false
        restartDebounceTask?.cancel()
        stopAudio()
        encoder.invalidate()
        ringBuffer.clear()
        state = .paused
        collapsedFillRatio = 0
        stats = BufferStats(
            bufferedSeconds: 0,
            maxSeconds: settings.bufferDurationSeconds,
            memoryBytes: 0,
            frameCount: 0,
            gopCount: 0,
            oldestPTS: nil,
            latestPTS: nil
        )
        await captureEngine.stop()
        if userPaused { ringBuffer.clear() }
    }

    func togglePauseResume() {
        Task {
            if state.isRecording {
                await pauseRecording()
            } else {
                await startRecording()
            }
        }
    }

    func requestScreenRecordingPermission() {
        let granted = ScreenCaptureEngine.requestPermission()
        if granted {
            Task { await startRecording() }
        } else {
            openScreenRecordingSettings()
        }
    }

    func openScreenRecordingSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Audio. Only an explicit action in Settings may prompt for microphone access.

    func setSystemAudio(_ enabled: Bool) {
        guard settings.recordSystemAudio != enabled else { return }
        settings.recordSystemAudio = enabled
        systemWarning = nil
        if !enabled { audio.system.clear(); systemActive = false }
        guard state.isRecording || starting else { return }
        recordingRevision &+= 1
        Task { [weak self] in
            guard let self, !self.userPaused, !self.pausedBySystem else { return }
            await self.startRecording(keepDisplay: true)
        }
    }

    func setMicrophone(_ enabled: Bool) {
        guard !micPending else { return }
        micWarning = nil
        guard enabled else {
            settings.recordMicrophone = false
            stopMic()
            return
        }
        micPermission = AVCaptureDevice.authorizationStatus(for: .audio)
        if micPermission == .notDetermined {
            micPending = true
            Task { [weak self] in
                let granted = await AVCaptureDevice.requestAccess(for: .audio)
                guard let self else { return }
                self.micPending = false
                self.micPermission = AVCaptureDevice.authorizationStatus(for: .audio)
                if granted { self.setMicrophone(true) }
                else { self.micWarning = "麦克风未授权，其他录制不受影响" }
            }
            return
        }
        guard micPermission == .authorized else {
            micWarning = "请在系统设置中允许使用麦克风"
            return
        }
        settings.recordMicrophone = true
        configureMic()
    }

    func selectMicrophone(_ id: String) {
        guard settings.microphoneID != id else { return }
        settings.microphoneID = id
        configureMic()
    }

    func refreshMicrophones() {
        microphones = MicChoice.available()
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        if status != micPermission {
            micPermission = status
            if settings.recordMicrophone { configureMic() }
        }
    }

    private func watchAudioDevices() {
        let nc = NotificationCenter.default
        nc.publisher(for: AVCaptureDevice.wasDisconnectedNotification)
            .merge(with: nc.publisher(for: AVCaptureDevice.wasConnectedNotification))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] event in
                guard let self, let device = event.object as? AVCaptureDevice, device.hasMediaType(.audio) else { return }
                self.refreshMicrophones()
                let id = self.settings.microphoneID
                if self.settings.recordMicrophone && (id.isEmpty || id == device.uniqueID) { self.configureMic() }
            }.store(in: &cancellables)
        nc.publisher(for: NSApplication.didBecomeActiveNotification).sink { [weak self] _ in
            self?.refreshMicrophones()
        }.store(in: &cancellables)
    }

    private func stopMic() {
        micRevision &+= 1
        audio.mic.clear()
        microphone.stop()
        micActive = false
    }

    private func configureMic() {
        stopMic()
        micWarning = nil
        guard settings.recordMicrophone, state.isRecording, !userPaused, !pausedBySystem else { return }
        micPermission = AVCaptureDevice.authorizationStatus(for: .audio)
        guard micPermission == .authorized else {
            settings.recordMicrophone = false
            micWarning = "麦克风权限不可用，请重新开启"
            return
        }
        let ticket = micRevision
        microphone.start(deviceID: settings.microphoneID, lane: audio.mic) { [weak self] problem in
            Task { @MainActor [weak self] in
                guard let self, ticket == self.micRevision else { return }
                self.micActive = problem == nil
                self.micWarning = problem
                if let problem {
                    self.stopMic()
                    self.showTemporaryMessage(problem)
                }
            }
        }
    }

    private func stopAudio() {
        recordingRevision &+= 1
        starting = false
        stopMic()
        systemActive = false
        audio.system.clear()
    }

    // MARK: - Save & Share

    func saveReplay(seconds: Double? = nil) {
        guard state.isRecording else { showTemporaryMessage("当前未在录制"); return }
        let targetSeconds = seconds ?? selectedClipDuration
        let hostNow = CMClockGetTime(CMClockGetHostTimeClock())

        guard let snapshot = ringBuffer.snapshot(lastSeconds: targetSeconds, referenceNowPTS: hostNow) else {
            showTemporaryMessage("缓冲区暂无可保存画面，请稍候 2 秒")
            return
        }

        if settings.playShutterSound {
            NSSound(named: NSSound.Name("Tink"))?.play()
        }

        let outputDir = settings.saveDirectoryURL
        let fps = settings.frameRate
        let autoCopy = settings.autoCopyToClipboard
        let sound = audio.snapshot(systemGain: settings.recordSystemAudio ? settings.systemGain : 0,
                                   micGain: settings.recordMicrophone ? settings.microphoneGain : 0)

        Task {
            do {
                let clip = try await exporter.export(
                    snapshot: snapshot,
                    toDirectory: outputDir,
                    targetFPS: fps,
                    referenceEndPTS: hostNow,
                    audio: sound, requestedSeconds: targetSeconds
                )
                recentClips.insert(clip, at: 0)
                if recentClips.count > 12 {
                    recentClips = Array(recentClips.prefix(12))
                }
                if autoCopy {
                    copyClipToClipboard(clip)
                }
                showSavedToast(clip)
            } catch {
                showTemporaryMessage("保存失败：\(error.localizedDescription)")
            }
        }
    }

    func copyClipToClipboard(_ clip: SavedClip) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects([clip.url as NSURL])
    }

    func notifyCompressionFinished(_ clip: SavedClip) {
        showSavedToast(clip)
    }

    func notifyCompressionFailed(_ message: String) {
        showTemporaryMessage(message)
    }

    func registerCompressedClip(_ clip: SavedClip) {
        // External files in a user-selected folder stay out of replay history and the clipboard.
        guard clip.url.deletingLastPathComponent().standardizedFileURL == settings.saveDirectoryURL.standardizedFileURL else { return }
        recentClips.insert(clip, at: 0)
        recentClips = Array(recentClips.prefix(12))
    }

    func registerEditedClip(_ clip: SavedClip, overwroteOriginal: Bool) {
        if overwroteOriginal {
            recentClips.removeAll { $0.url == clip.url }
        }
        recentClips.insert(clip, at: 0)
        if recentClips.count > 12 {
            recentClips = Array(recentClips.prefix(12))
        }
        if settings.autoCopyToClipboard {
            copyClipToClipboard(clip)
        }
    }

    func revealClipInFinder(_ clip: SavedClip) {
        NSWorkspace.shared.activateFileViewerSelecting([clip.url])
    }

    func openClip(_ clip: SavedClip) {
        NSWorkspace.shared.open(clip.url)
    }

    func openSaveFolder() {
        let dir = settings.saveDirectoryURL
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(dir)
    }

    func dismissToast() {
        toastDismissTask?.cancel()
        toastClip = nil
        toastMessage = nil
    }

    func setNotchExpanded(_ expanded: Bool) {
        guard isNotchExpanded != expanded else { return }
        isNotchExpanded = expanded
        if expanded {
            refreshStats(forceUI: true)
        }
    }

    func setMenuBarOpen(_ open: Bool) {
        guard isMenuBarOpen != open else { return }
        isMenuBarOpen = open
        if open {
            refreshStats(forceUI: true)
        }
    }

    // MARK: - Private Helpers

    private func registerHotKey() {
        _ = hotKeyManager.register { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.state == .permissionRequired {
                    self.requestScreenRecordingPermission()
                    return
                }
                self.saveReplay(seconds: self.selectedClipDuration)
            }
        }
    }

    private func bindSettings() {
        settings.$bufferDurationSeconds
            .combineLatest(settings.$maxMemoryMB)
            .dropFirst()
            .sink { [weak self] duration, memoryMB in
                guard let self else { return }
                self.audio.limit(seconds: duration)
                self.ringBuffer.updateLimits(
                    maxDurationSeconds: duration,
                    maxBytes: max(32, memoryMB) * 1024 * 1024
                )
                if self.selectedClipDuration > duration {
                    self.selectedClipDuration = duration
                }
                self.refreshStats()
            }
            .store(in: &cancellables)

        settings.$defaultSaveSeconds
            .dropFirst()
            .sink { [weak self] val in
                self?.selectedClipDuration = val
            }
            .store(in: &cancellables)

        settings.$showNotchHUD
            .dropFirst()
            .sink { [weak self] show in
                self?.onShowNotchHUDChanged?(show)
            }
            .store(in: &cancellables)

        // Debounce capture pipeline restarts when quality knobs change
        Publishers.CombineLatest4(
            settings.$frameRate,
            settings.$resolutionCap,
            settings.$codec,
            settings.$bitrateMbps
        )
        .dropFirst()
        .debounce(for: .milliseconds(450), scheduler: RunLoop.main)
        .sink { [weak self] _, _, _, _ in
            guard let self, self.state.isRecording else { return }
            Task { if !self.userPaused && !self.pausedBySystem { await self.startRecording() } }
        }
        .store(in: &cancellables)
    }

    private func startStatsTimer() {
        statsTimer?.invalidate()
        statsTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshStats(forceUI: false)
            }
        }
    }

    private func refreshStats(forceUI: Bool = false) {
        if state.isRecording {
            // Zero idle UI redraws: when collapsed and already 100% full, skip all @Published mutations
            if !forceUI && !isInteractiveUIVisible && collapsedFillRatio >= 1.0 {
                return
            }

            let now = CMClockGetTime(CMClockGetHostTimeClock())
            let latest = ringBuffer.stats(referenceNowPTS: now)

            // Quantize collapsed progress ring to 5% increments (max 20 updates during initial fill, then 0Hz)
            let quantized = (latest.fillRatio * 20.0).rounded(.down) / 20.0
            let nextRatio = latest.fillRatio >= 0.98 ? 1.0 : quantized
            if abs(nextRatio - collapsedFillRatio) >= 0.049 {
                collapsedFillRatio = nextRatio
            }

            if forceUI || isInteractiveUIVisible {
                stats = latest
            }
        } else if state == .permissionRequired && !starting && !userPaused && !pausedBySystem && ScreenCaptureEngine.hasPermission() {
            // Auto-start as soon as user grants permission in System Settings
            Task { await startRecording() }
        }
    }

    private func handleLifecycleEvent(_ event: SystemLifecycleEvent) {
        switch event {
        case .screenLocked: screenLocked = true
        case .systemWillSleep: asleep = true
        case .screenUnlocked: screenLocked = false
        case .systemDidWake: asleep = false
        case .screenParametersChanged: break
        }
        switch event {
        case .screenLocked, .systemWillSleep:
            // Privacy guarantee: immediately stop & wipe memory ring buffer
            if state.isRecording || starting { pausedBySystem = true }
            stopAudio()
            restartDebounceTask?.cancel()
            ringBuffer.clear()
            encoder.invalidate()
            Task {
                await captureEngine.stop()
                if screenLocked || asleep { ringBuffer.clear() }
            }
            if state.isRecording {
                state = .paused
                collapsedFillRatio = 0
                stats = BufferStats(
                    bufferedSeconds: 0,
                    maxSeconds: settings.bufferDurationSeconds,
                    memoryBytes: 0,
                    frameCount: 0,
                    gopCount: 0,
                    oldestPTS: nil,
                    latestPTS: nil
                )
            }

        case .screenUnlocked, .systemDidWake:
            onScreenTopologyChanged?()
            guard pausedBySystem && !screenLocked && !asleep && !userPaused else { return }
            scheduleDebouncedRestart(delaySeconds: 1.2)

        case .screenParametersChanged:
            onScreenTopologyChanged?()
            guard state.isRecording && !userPaused else { return }
            scheduleDebouncedRestart(delaySeconds: 1.0)
        }
    }

    private func handleStreamError(_ error: Error) {
        guard !userPaused && !pausedBySystem else { return }
        stopAudio()
        state = .error("录屏中断，正在重试")

        if !ScreenCaptureEngine.hasPermission() {
            ringBuffer.clear()
            state = .permissionRequired
            return
        }

        consecutiveErrorCount += 1
        if consecutiveErrorCount <= 3 {
            let backoff = Double(consecutiveErrorCount) * 1.2
            scheduleDebouncedRestart(delaySeconds: backoff)
        } else {
            state = .error("录屏流异常中断：\(error.localizedDescription)")
        }
    }

    private func scheduleDebouncedRestart(delaySeconds: Double) {
        restartDebounceTask?.cancel()
        restartDebounceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delaySeconds * 1_000_000_000))
            guard !Task.isCancelled, let self, !self.userPaused, !self.screenLocked, !self.asleep else { return }
            await self.startRecording()
        }
    }

    private func showSavedToast(_ clip: SavedClip) {
        toastDismissTask?.cancel()
        toastMessage = nil
        toastClip = clip
        toastDismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_500_000_000)
            guard !Task.isCancelled else { return }
            self?.toastClip = nil
        }
    }

    private func showTemporaryMessage(_ message: String) {
        toastDismissTask?.cancel()
        toastClip = nil
        toastMessage = message
        toastDismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            self?.toastMessage = nil
        }
    }

    private func loadRecentClips() {
        let dir = settings.saveDirectoryURL
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.creationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        let clips = urls.filter {
            let ext = $0.pathExtension.lowercased()
            return ext == "mp4" || ext == "gif"
        }
        var loaded: [SavedClip] = []
        for url in clips {
            let values = try? url.resourceValues(forKeys: [.creationDateKey, .fileSizeKey])
            let created = values?.creationDate ?? Date.distantPast
            let size = Int64(values?.fileSize ?? 0)
            loaded.append(
                SavedClip(url: url, createdAt: created, durationSeconds: 0, fileSizeBytes: size)
            )
        }
        recentClips = Array(loaded.sorted(by: { $0.createdAt > $1.createdAt }).prefix(10))
    }

    private func currentCursorDisplayID() -> CGDirectDisplayID? {
        let mouseLoc = NSEvent.mouseLocation
        for screen in NSScreen.screens where NSMouseInRect(mouseLoc, screen.frame, false) {
            if let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                return CGDirectDisplayID(num.uint32Value)
            }
        }
        return nil
    }
}
