import Combine
import Foundation
import ServiceManagement

@MainActor
public final class SettingsStore: ObservableObject {
    public static let bufferDurationChoices: [Double] = [15, 30, 60, 120, 300]
    public static let frameRateChoices: [Int] = [15, 30, 60]

    private let defaults: UserDefaults

    @Published public var recordSystemAudio: Bool {
        didSet { defaults.set(recordSystemAudio, forKey: Keys.recordSystemAudio) }
    }

    @Published public var recordMicrophone: Bool {
        didSet { defaults.set(recordMicrophone, forKey: Keys.recordMicrophone) }
    }

    @Published public var microphoneID: String {
        didSet { defaults.set(microphoneID, forKey: Keys.microphoneID) }
    }

    @Published public var systemGain: Double {
        didSet { defaults.set(systemGain, forKey: Keys.systemGain) }
    }

    @Published public var microphoneGain: Double {
        didSet { defaults.set(microphoneGain, forKey: Keys.microphoneGain) }
    }

    @Published public var bufferDurationSeconds: Double {
        didSet {
            defaults.set(bufferDurationSeconds, forKey: Keys.bufferDurationSeconds)
            if defaultSaveSeconds > bufferDurationSeconds {
                defaultSaveSeconds = bufferDurationSeconds
            }
        }
    }

    @Published public var defaultSaveSeconds: Double {
        didSet {
            defaults.set(defaultSaveSeconds, forKey: Keys.defaultSaveSeconds)
        }
    }

    @Published public var maxMemoryMB: Int {
        didSet {
            defaults.set(maxMemoryMB, forKey: Keys.maxMemoryMB)
        }
    }

    @Published public var frameRate: Int {
        didSet {
            defaults.set(frameRate, forKey: Keys.frameRate)
        }
    }

    @Published public var resolutionCap: ResolutionCap {
        didSet {
            defaults.set(resolutionCap.rawValue, forKey: Keys.resolutionCap)
        }
    }

    @Published public var codec: VideoCodecOption {
        didSet {
            defaults.set(codec.rawValue, forKey: Keys.codec)
        }
    }

    @Published public var bitrateMbps: Double {
        didSet {
            defaults.set(bitrateMbps, forKey: Keys.bitrateMbps)
        }
    }

    @Published public var idleOpacity: Double {
        didSet { defaults.set(idleOpacity, forKey: Keys.idleOpacity) }
    }

    @Published public var showNotchHUD: Bool {
        didSet {
            defaults.set(showNotchHUD, forKey: Keys.showNotchHUD)
        }
    }

    @Published public var autoCopyToClipboard: Bool {
        didSet {
            defaults.set(autoCopyToClipboard, forKey: Keys.autoCopyToClipboard)
        }
    }

    @Published public var playShutterSound: Bool {
        didSet {
            defaults.set(playShutterSound, forKey: Keys.playShutterSound)
        }
    }

    @Published public var saveDirectoryPath: String {
        didSet {
            defaults.set(saveDirectoryPath, forKey: Keys.saveDirectoryPath)
        }
    }

    @Published public var launchAtLogin: Bool {
        didSet {
            applyLaunchAtLogin(launchAtLogin)
        }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.recordSystemAudio = defaults.object(forKey: Keys.recordSystemAudio) as? Bool ?? false
        self.recordMicrophone = defaults.object(forKey: Keys.recordMicrophone) as? Bool ?? false
        self.microphoneID = defaults.object(forKey: Keys.microphoneID) as? String ?? ""
        self.systemGain = defaults.object(forKey: Keys.systemGain) as? Double ?? 0.8
        self.microphoneGain = defaults.object(forKey: Keys.microphoneGain) as? Double ?? 1.0

        let storedBuffer = defaults.double(forKey: Keys.bufferDurationSeconds)
        self.bufferDurationSeconds = storedBuffer > 0 ? storedBuffer : 60

        let storedSave = defaults.double(forKey: Keys.defaultSaveSeconds)
        self.defaultSaveSeconds = storedSave > 0 ? min(storedSave, storedBuffer > 0 ? storedBuffer : 60) : 30

        let storedMemory = defaults.integer(forKey: Keys.maxMemoryMB)
        self.maxMemoryMB = storedMemory > 0 ? storedMemory : 128

        let storedFPS = defaults.integer(forKey: Keys.frameRate)
        self.frameRate = Self.frameRateChoices.contains(storedFPS) ? storedFPS : 15

        if let rawCap = defaults.string(forKey: Keys.resolutionCap),
           let cap = ResolutionCap(rawValue: rawCap) {
            self.resolutionCap = cap
        } else {
            self.resolutionCap = .p1080
        }

        if let rawCodec = defaults.string(forKey: Keys.codec),
           let parsedCodec = VideoCodecOption(rawValue: rawCodec) {
            self.codec = parsedCodec
        } else {
            self.codec = .hevc
        }

        let storedBitrate = defaults.double(forKey: Keys.bitrateMbps)
        self.bitrateMbps = storedBitrate > 0 ? storedBitrate : 2.5

        let opacity = defaults.object(forKey: Keys.idleOpacity) as? Double ?? HUDIdle.defaultOpacity
        self.idleOpacity = HUDIdle.opacity(opacity, idle: true)
        self.showNotchHUD = defaults.object(forKey: Keys.showNotchHUD) as? Bool ?? true
        self.autoCopyToClipboard = defaults.object(forKey: Keys.autoCopyToClipboard) as? Bool ?? true
        self.playShutterSound = defaults.object(forKey: Keys.playShutterSound) as? Bool ?? true

        if let storedDir = defaults.string(forKey: Keys.saveDirectoryPath), !storedDir.isEmpty {
            self.saveDirectoryPath = storedDir
        } else {
            self.saveDirectoryPath = Self.defaultSaveDirectoryURL.path
        }

        self.launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    public static var defaultSaveDirectoryURL: URL {
        let movies = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Movies")
        return defaultFolder(in: movies)
    }

    // Resolve the previous implicit default without renaming or copying any recordings.
    static func defaultFolder(in movies: URL) -> URL {
        let legacy = movies.appendingPathComponent("NotchReplay", isDirectory: true)
        var directory: ObjCBool = false
        if FileManager.default.fileExists(atPath: legacy.path, isDirectory: &directory), directory.boolValue {
            return legacy
        }
        return movies.appendingPathComponent("FlashPill", isDirectory: true)
    }

    public var saveDirectoryURL: URL {
        URL(fileURLWithPath: saveDirectoryPath, isDirectory: true)
    }

    public var maxMemoryBytes: Int {
        max(32, maxMemoryMB) * 1024 * 1024
    }

    public var bitrateBps: Int {
        Int(max(1.0, bitrateMbps) * 1_000_000)
    }

    /// Quick-pick durations shown on the Notch HUD, capped by bufferDurationSeconds.
    public var availableQuickDurations: [Double] {
        let candidates: [Double] = [15, 30, 60, 120, 300]
        let valid = candidates.filter { $0 <= bufferDurationSeconds }
        if valid.isEmpty {
            return [bufferDurationSeconds]
        }
        return Array(valid.prefix(4))
    }

    public func applyLowImpactPreset() {
        frameRate = 15
        resolutionCap = .p1080
        codec = .hevc
        bitrateMbps = 2.5
        maxMemoryMB = 128
    }

    private func applyLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                if SMAppService.mainApp.status != .enabled {
                    try SMAppService.mainApp.register()
                }
            } else {
                if SMAppService.mainApp.status == .enabled {
                    try SMAppService.mainApp.unregister()
                }
            }
        } catch {
            // Keep UI truthful if registration fails (e.g. running outside .app bundle)
            let actual = SMAppService.mainApp.status == .enabled
            if launchAtLogin != actual {
                launchAtLogin = actual
            }
        }
    }

    private enum Keys {
        static let recordSystemAudio = "notchreplay.recordSystemAudio"
        static let recordMicrophone = "notchreplay.recordMicrophone"
        static let microphoneID = "notchreplay.microphoneID"
        static let systemGain = "notchreplay.systemGain"
        static let microphoneGain = "notchreplay.microphoneGain"
        static let bufferDurationSeconds = "notchreplay.bufferDurationSeconds"
        static let defaultSaveSeconds = "notchreplay.defaultSaveSeconds"
        static let maxMemoryMB = "notchreplay.maxMemoryMB"
        static let frameRate = "notchreplay.frameRate"
        static let resolutionCap = "notchreplay.resolutionCap"
        static let codec = "notchreplay.codec"
        static let bitrateMbps = "notchreplay.bitrateMbps"
        static let idleOpacity = "notchreplay.idleOpacity"
        static let showNotchHUD = "notchreplay.showNotchHUD"
        static let autoCopyToClipboard = "notchreplay.autoCopyToClipboard"
        static let playShutterSound = "notchreplay.playShutterSound"
        static let saveDirectoryPath = "notchreplay.saveDirectoryPath"
    }
}
