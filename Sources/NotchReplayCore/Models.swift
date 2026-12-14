import CoreMedia
import Foundation
import VideoToolbox

public enum VideoCodecOption: String, CaseIterable, Identifiable, Codable, Sendable {
    case hevc
    case h264

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .hevc: return "HEVC (H.265 · 省内存推荐)"
        case .h264: return "H.264 (最大兼容性)"
        }
    }

    public var cmCodecType: CMVideoCodecType {
        switch self {
        case .hevc: return kCMVideoCodecType_HEVC
        case .h264: return kCMVideoCodecType_H264
        }
    }
}

public enum ResolutionCap: String, CaseIterable, Identifiable, Codable {
    case p1080
    case p1440
    case native

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .p1080: return "1080p (省电)"
        case .p1440: return "1440p (推荐)"
        case .native: return "原生 Retina"
        }
    }

    public var maxLongEdge: Int? {
        switch self {
        case .p1080: return 1920
        case .p1440: return 2560
        case .native: return nil
        }
    }

    /// Computes even-aligned target capture dimensions preserving aspect ratio.
    public func targetDimensions(sourceWidth: Int, sourceHeight: Int) -> (width: Int, height: Int) {
        let safeW = max(2, sourceWidth)
        let safeH = max(2, sourceHeight)

        guard let cap = maxLongEdge else {
            return (Self.makeEven(safeW), Self.makeEven(safeH))
        }

        let longEdge = max(safeW, safeH)
        if longEdge <= cap {
            return (Self.makeEven(safeW), Self.makeEven(safeH))
        }

        let scale = Double(cap) / Double(longEdge)
        let scaledW = Self.makeEven(Int((Double(safeW) * scale).rounded()))
        let scaledH = Self.makeEven(Int((Double(safeH) * scale).rounded()))
        return (max(2, scaledW), max(2, scaledH))
    }

    private static func makeEven(_ value: Int) -> Int {
        value & ~1
    }
}

public enum RecorderState: Equatable {
    case idle
    case recording
    case paused
    case saving
    case permissionRequired
    case error(String)

    public var isRecording: Bool {
        if case .recording = self { return true }
        return false
    }

    public var isSaving: Bool {
        if case .saving = self { return true }
        return false
    }
}

public struct BufferStats: Equatable {
    public let bufferedSeconds: Double
    public let maxSeconds: Double
    public let memoryBytes: Int
    public let frameCount: Int
    public let gopCount: Int
    public let oldestPTS: CMTime?
    public let latestPTS: CMTime?

    public init(
        bufferedSeconds: Double,
        maxSeconds: Double,
        memoryBytes: Int,
        frameCount: Int,
        gopCount: Int,
        oldestPTS: CMTime?,
        latestPTS: CMTime?
    ) {
        self.bufferedSeconds = bufferedSeconds
        self.maxSeconds = maxSeconds
        self.memoryBytes = memoryBytes
        self.frameCount = frameCount
        self.gopCount = gopCount
        self.oldestPTS = oldestPTS
        self.latestPTS = latestPTS
    }

    public static let empty = BufferStats(
        bufferedSeconds: 0,
        maxSeconds: 60,
        memoryBytes: 0,
        frameCount: 0,
        gopCount: 0,
        oldestPTS: nil,
        latestPTS: nil
    )

    public var fillRatio: Double {
        guard maxSeconds > 0 else { return 0 }
        return min(1.0, max(0.0, bufferedSeconds / maxSeconds))
    }

    public var formattedMemory: String {
        let mb = Double(memoryBytes) / (1024.0 * 1024.0)
        return String(format: "%.1f MB", mb)
    }

    public static func formatDuration(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let mins = total / 60
        let secs = total % 60
        return String(format: "%d:%02d", mins, secs)
    }
}

public struct SavedClip: Identifiable, Equatable {
    public let id: UUID
    public let url: URL
    public let createdAt: Date
    public let durationSeconds: Double
    public let fileSizeBytes: Int64

    public init(
        id: UUID = UUID(),
        url: URL,
        createdAt: Date = Date(),
        durationSeconds: Double,
        fileSizeBytes: Int64
    ) {
        self.id = id
        self.url = url
        self.createdAt = createdAt
        self.durationSeconds = durationSeconds
        self.fileSizeBytes = fileSizeBytes
    }

    public var formattedFileSize: String {
        ByteCountFormatter.string(fromByteCount: fileSizeBytes, countStyle: .file)
    }

    public var formattedDuration: String {
        BufferStats.formatDuration(durationSeconds)
    }
}

public struct BufferSnapshot {
    public let samples: [CMSampleBuffer]
    public let formatDescription: CMFormatDescription
    public let durationSeconds: Double
    public let firstPTS: CMTime
    public let lastPTS: CMTime

    public init(
        samples: [CMSampleBuffer],
        formatDescription: CMFormatDescription,
        durationSeconds: Double,
        firstPTS: CMTime,
        lastPTS: CMTime
    ) {
        self.samples = samples
        self.formatDescription = formatDescription
        self.durationSeconds = durationSeconds
        self.firstPTS = firstPTS
        self.lastPTS = lastPTS
    }
}
