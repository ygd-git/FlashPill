@preconcurrency import AVFoundation
import CoreGraphics
@preconcurrency import CoreMedia
import Foundation

public struct ClipEditParameters: Equatable, Sendable {
    public var trimStartSeconds: Double
    public var trimEndSeconds: Double
    /// Normalized crop rect in UI top-left coordinates: x, y, width, height in [0, 1].
    public var normalizedCropRect: CGRect
    public var speedRate: Double
    public var codec: VideoCodecOption

    public static let fullFrameRect = CGRect(x: 0, y: 0, width: 1, height: 1)

    public init(
        trimStartSeconds: Double,
        trimEndSeconds: Double,
        normalizedCropRect: CGRect = fullFrameRect,
        speedRate: Double = 1.0,
        codec: VideoCodecOption = .hevc
    ) {
        self.trimStartSeconds = max(0, trimStartSeconds)
        self.trimEndSeconds = max(trimStartSeconds + 0.1, trimEndSeconds)
        self.normalizedCropRect = Self.clampedNormalizedRect(normalizedCropRect)
        self.speedRate = min(4.0, max(0.25, speedRate))
        self.codec = codec
    }

    public var isCropped: Bool {
        abs(normalizedCropRect.origin.x) > 0.002 ||
        abs(normalizedCropRect.origin.y) > 0.002 ||
        abs(normalizedCropRect.width - 1.0) > 0.002 ||
        abs(normalizedCropRect.height - 1.0) > 0.002
    }

    public var trimmedDurationSeconds: Double {
        max(0.1, trimEndSeconds - trimStartSeconds)
    }

    public var outputDurationSeconds: Double {
        max(0.1, trimmedDurationSeconds / speedRate)
    }

    /// Computes even-aligned pixel crop rect in top-left video coordinates.
    public func pixelCropRect(for videoSize: CGSize) -> CGRect {
        let vw = max(2, Int(videoSize.width.rounded()))
        let vh = max(2, Int(videoSize.height.rounded()))

        let norm = Self.clampedNormalizedRect(normalizedCropRect)
        var x = Int((norm.origin.x * CGFloat(vw)).rounded())
        var y = Int((norm.origin.y * CGFloat(vh)).rounded())
        var w = Int((norm.width * CGFloat(vw)).rounded()) & ~1
        var h = Int((norm.height * CGFloat(vh)).rounded()) & ~1

        let minDim = min(64, min(vw, vh) & ~1)
        w = max(minDim, min(w, vw & ~1))
        h = max(minDim, min(h, vh & ~1))

        x = max(0, min(x, vw - w)) & ~1
        y = max(0, min(y, vh - h)) & ~1

        return CGRect(x: x, y: y, width: w, height: h)
    }

    public static func clampedNormalizedRect(_ rect: CGRect) -> CGRect {
        let minSide: CGFloat = 0.08
        let w = min(1.0, max(minSide, rect.width))
        let h = min(1.0, max(minSide, rect.height))
        let x = min(1.0 - w, max(0.0, rect.origin.x))
        let y = min(1.0 - h, max(0.0, rect.origin.y))
        return CGRect(x: x, y: y, width: w, height: h)
    }
}

public enum ClipEditorError: LocalizedError {
    case missingVideoTrack
    case invalidTimeRange
    case exportSessionCreationFailed
    case exportFailed(Error?)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .missingVideoTrack:
            return "该视频不包含有效画面轨道"
        case .invalidTimeRange:
            return "裁剪时间区间无效"
        case .exportSessionCreationFailed:
            return "无法创建硬件导出会话"
        case .exportFailed(let err):
            return "导出失败：\(err?.localizedDescription ?? "未知错误")"
        case .cancelled:
            return "导出已取消"
        }
    }
}

public struct VideoMetadata: Sendable {
    public let durationSeconds: Double
    public let naturalSize: CGSize
    public let nominalFrameRate: Float

    public init(durationSeconds: Double, naturalSize: CGSize, nominalFrameRate: Float) {
        self.durationSeconds = durationSeconds
        self.naturalSize = naturalSize
        self.nominalFrameRate = nominalFrameRate
    }
}

/// Hardware-accelerated video editor supporting combined Trim + Crop + Speed export.
public final class ClipEditorEngine: Sendable {
    public init() {}

    public func loadMetadata(for url: URL) async throws -> VideoMetadata {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        guard let track = tracks.first else {
            throw ClipEditorError.missingVideoTrack
        }
        let rawSize = try await track.load(.naturalSize)
        let transform = try await track.load(.preferredTransform)
        let transformed = rawSize.applying(transform)
        let size = CGSize(width: abs(transformed.width), height: abs(transformed.height))
        let fps = try await track.load(.nominalFrameRate)
        return VideoMetadata(
            durationSeconds: max(0.1, duration.seconds),
            naturalSize: size,
            nominalFrameRate: fps > 1 ? fps : 30
        )
    }

    public func generateThumbnails(
        for url: URL,
        count: Int = 10,
        maxHeight: CGFloat = 96
    ) async -> [CGImage] {
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration), duration.seconds > 0 else {
            return []
        }

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxHeight * 3, height: maxHeight)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.25, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.25, preferredTimescale: 600)

        let safeCount = max(2, count)
        var images: [CGImage] = []
        images.reserveCapacity(safeCount)

        for i in 0..<safeCount {
            let ratio = Double(i) / Double(safeCount - 1)
            let sec = min(max(0, duration.seconds * ratio), max(0, duration.seconds - 0.02))
            let time = CMTime(seconds: sec, preferredTimescale: 600)
            if let result = try? await generator.image(at: time) {
                images.append(result.image)
            }
        }
        return images
    }

    public func exportEditedClip(
        sourceURL: URL,
        parameters: ClipEditParameters,
        overwriteOriginal: Bool = false,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> SavedClip {
        let asset = AVURLAsset(url: sourceURL)
        let totalDuration = try await asset.load(.duration)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        guard let sourceVideoTrack = videoTracks.first else {
            throw ClipEditorError.missingVideoTrack
        }

        let startSec = max(0, min(parameters.trimStartSeconds, totalDuration.seconds - 0.1))
        let endSec = max(startSec + 0.1, min(parameters.trimEndSeconds, totalDuration.seconds))
        let trimStart = CMTime(seconds: startSec, preferredTimescale: 600)
        let trimDuration = CMTime(seconds: endSec - startSec, preferredTimescale: 600)
        guard trimDuration > .zero else {
            throw ClipEditorError.invalidTimeRange
        }

        let composition = AVMutableComposition()
        guard let compVideoTrack = composition.addMutableTrack(
            withMediaType: .video,
            preferredTrackID: kCMPersistentTrackID_Invalid
        ) else {
            throw ClipEditorError.exportSessionCreationFailed
        }

        let sourceRange = CMTimeRange(start: trimStart, duration: trimDuration)
        try compVideoTrack.insertTimeRange(sourceRange, of: sourceVideoTrack, at: .zero)

        // A shorter AAC track must not silently disappear when trimming a video boundary.
        if let sourceAudioTrack = try await asset.loadTracks(withMediaType: .audio).first {
            let audioRange = try await sourceAudioTrack.load(.timeRange)
            let overlap = CMTimeRangeGetIntersection(sourceRange, otherRange: audioRange)
            if overlap.isValid && !overlap.isEmpty {
                guard let track = composition.addMutableTrack(withMediaType: .audio,
                    preferredTrackID: kCMPersistentTrackID_Invalid) else {
                    throw ClipEditorError.exportSessionCreationFailed
                }
                try track.insertTimeRange(overlap, of: sourceAudioTrack, at: overlap.start - trimStart)
            }
        }

        // Apply speed scaling cleanly across all inserted composition tracks
        let targetDuration = CMTime(
            seconds: max(0.1, trimDuration.seconds / parameters.speedRate),
            preferredTimescale: 600
        )
        if abs(parameters.speedRate - 1.0) > 0.001 {
            let insertedRange = CMTimeRange(start: .zero, duration: trimDuration)
            composition.scaleTimeRange(insertedRange, toDuration: targetDuration)
        }

        // Compute crop geometry in top-left video coordinates
        let rawSize = try await sourceVideoTrack.load(.naturalSize)
        let preferredTransform = try await sourceVideoTrack.load(.preferredTransform)
        let transformedBounds = CGRect(origin: .zero, size: rawSize).applying(preferredTransform)
        let orientedSize = CGSize(width: abs(transformedBounds.width), height: abs(transformedBounds.height))

        let pixelCrop = parameters.pixelCropRect(for: orientedSize)
        let sourceFPS = try await sourceVideoTrack.load(.nominalFrameRate)
        let baseFPS = sourceFPS > 1 ? Double(sourceFPS) : 30.0
        let outputFPS = Int32(min(60, max(15, Int((baseFPS * max(1.0, min(parameters.speedRate, 2.0))).rounded()))))

        let videoComposition = AVMutableVideoComposition()
        videoComposition.renderSize = pixelCrop.size
        videoComposition.frameDuration = CMTime(value: 1, timescale: outputFPS)

        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: composition.duration)

        let layerInstruction = AVMutableVideoCompositionLayerInstruction(assetTrack: compVideoTrack)
        // Normalize preferredTransform origin to (0,0), then shift so crop top-left sits at (0,0)
        var finalTransform = preferredTransform
        finalTransform = finalTransform.concatenating(
            CGAffineTransform(translationX: -transformedBounds.origin.x, y: -transformedBounds.origin.y)
        )
        finalTransform = finalTransform.concatenating(
            CGAffineTransform(translationX: -pixelCrop.origin.x, y: -pixelCrop.origin.y)
        )
        layerInstruction.setTransform(finalTransform, at: .zero)
        instruction.layerInstructions = [layerInstruction]
        videoComposition.instructions = [instruction]

        let preset = parameters.codec == .hevc
            ? AVAssetExportPresetHEVCHighestQuality
            : AVAssetExportPresetHighestQuality

        guard let exportSession = AVAssetExportSession(asset: composition, presetName: preset) else {
            throw ClipEditorError.exportSessionCreationFailed
        }

        let directory = sourceURL.deletingLastPathComponent()
        let stem = sourceURL.deletingPathExtension().lastPathComponent
        let tempURL = directory.appendingPathComponent(".\(stem)_edit_\(UUID().uuidString.prefix(6)).tmp.mp4")

        exportSession.outputURL = tempURL
        exportSession.outputFileType = .mp4
        exportSession.shouldOptimizeForNetworkUse = true
        exportSession.videoComposition = videoComposition

        let progressTask = Task {
            while !Task.isCancelled {
                let p = Double(exportSession.progress)
                onProgress?(min(0.99, max(0.0, p)))
                try? await Task.sleep(nanoseconds: 80_000_000)
            }
        }

        await exportSession.export()
        progressTask.cancel()

        switch exportSession.status {
        case .completed:
            onProgress?(1.0)
            let finalURL: URL
            if overwriteOriginal {
                let replaced = try FileManager.default.replaceItemAt(
                    sourceURL,
                    withItemAt: tempURL,
                    backupItemName: nil,
                    options: []
                )
                finalURL = replaced ?? sourceURL
            } else {
                let baseEditedName = stem.hasSuffix("_edited") ? stem : "\(stem)_edited"
                finalURL = Self.uniqueOutputURL(in: directory, baseName: baseEditedName, ext: "mp4")
                try FileManager.default.moveItem(at: tempURL, to: finalURL)
            }

            let attrs = try FileManager.default.attributesOfItem(atPath: finalURL.path)
            let fileSize = (attrs[.size] as? NSNumber)?.int64Value ?? 0

            return SavedClip(
                url: finalURL,
                createdAt: Date(),
                durationSeconds: targetDuration.seconds,
                fileSizeBytes: fileSize
            )

        case .cancelled:
            try? FileManager.default.removeItem(at: tempURL)
            throw ClipEditorError.cancelled

        default:
            let err = exportSession.error
            try? FileManager.default.removeItem(at: tempURL)
            throw ClipEditorError.exportFailed(err)
        }
    }

    private static func uniqueOutputURL(in dir: URL, baseName: String, ext: String) -> URL {
        var candidate = dir.appendingPathComponent("\(baseName).\(ext)")
        var suffix = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = dir.appendingPathComponent("\(baseName)_\(suffix).\(ext)")
            suffix += 1
        }
        return candidate
    }
}
