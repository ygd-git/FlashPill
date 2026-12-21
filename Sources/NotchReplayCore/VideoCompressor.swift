@preconcurrency import AVFoundation
import Darwin
import VideoToolbox

public enum MovieSelection {
    public static func single(_ urls: [URL]) -> URL? {
        guard urls.count == 1, let url = urls.first, url.isFileURL,
              (url.host ?? "").isEmpty || url.host?.lowercased() == "localhost",
              ["mp4", "mov", "m4v"].contains(url.pathExtension.lowercased()) else { return nil }
        return url
    }
}

public enum CompressionPreset: String, CaseIterable, Sendable {
    case high = "高清", balanced = "均衡", small = "小体积", custom = "指定大小"
}

public struct CompressionSource: Sendable {
    public let url: URL
    public let duration: Double
    public let width, height: Int
    public let fps: Double
    public let bytes: Int64
    public let hasAudio, rotated, hdr: Bool
    fileprivate let modified: Date?
}

public struct CompressionPlan: Sendable {
    public let width, height, videoBitrate, audioBitrate: Int
    public let estimatedBytes: Int64
    public let limitBytes: Int64?
    public let codec: VideoCodecOption
    fileprivate let original: URL
}

private enum CompressionError: String, LocalizedError {
    case invalid = "无法读取视频。请选择系统支持的本地 MP4、MOV 或 M4V 文件。"
    case changed = "原文件已发生变化，请重新选择。"
    case size = "目标太小或超出范围，请调大目标体积（单位 MB）。"
    case budget = "在当前画质下无法压到指定大小，未保留超限文件。请调大目标体积。"
    case hdr = "此视频为 HDR，请使用 HEVC 以保留 10 位色彩。"
    case unsupported = "系统不支持此视频的编码参数，请尝试均衡档或其他编码。"
    case audio = "无法转换原片音轨，已停止以免丢失声音。"
    case incomplete = "导出文件不完整，已清理。请检查素材或换用其他编码。"
    case destination = "无法写入保存目录，请检查权限和可用空间，或更改目录。"
    var errorDescription: String? { rawValue }
}

public enum VideoCompressor {
    public static func inspect(_ url: URL) async throws -> CompressionSource {
        try Task.checkCancellation()
        guard MovieSelection.single([url]) != nil else {
            throw CompressionError.invalid
        }
        let file = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .contentModificationDateKey])
        guard file.isRegularFile == true, let size = file.fileSize, size > 0 else { throw CompressionError.invalid }
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first,
              try await track.load(.isDecodable) else { throw CompressionError.invalid }
        let duration = try await asset.load(.duration).seconds
        let (pixels, transform, rate) = try await track.load(.naturalSize, .preferredTransform, .nominalFrameRate)
        let hdr = try await track.load(.mediaCharacteristics).contains(.containsHDRVideo)
        guard duration.isFinite, duration > 0, duration < 86_400 * 365,
              (2...65536).contains(pixels.width), (2...65536).contains(pixels.height) else { throw CompressionError.invalid }
        let audio = try await asset.loadTracks(withMediaType: .audio).first
        return CompressionSource(url: url, duration: duration, width: Int(pixels.width), height: Int(pixels.height),
            fps: rate.isFinite && rate > 0 ? Double(rate) : 30, bytes: Int64(size), hasAudio: audio != nil,
            rotated: abs(transform.b) > abs(transform.a), hdr: hdr, modified: file.contentModificationDate)
    }

    public static func plan(for source: CompressionSource, preset: CompressionPreset, targetMB: Double = 50,
                            codec: VideoCodecOption = .hevc) throws -> CompressionPlan {
        guard !source.hdr || codec == .hevc else { throw CompressionError.hdr }
        let seconds = source.duration
        let audio = source.hasAudio ? (preset == .small ? 96_000 : 128_000) : 0
        let rateFactor = pow(min(240, max(12, source.fps)) / 30, 0.65) * (codec == .hevc ? 1.0 : 1.45)
        let sourceRate = Double(source.bytes) * 8 / seconds
        var budget: Int64?
        var ceiling = max(120_000, sourceRate * (preset == .high ? 0.92 : preset == .small ? 0.5 : 0.8) - Double(audio))
        var edge: Double
        switch preset {
        case .high: edge = .infinity
        case .balanced: edge = 1920
        case .small: edge = 1280
        case .custom:
            guard targetMB.isFinite, (0.001...1_000_000).contains(targetMB) else { throw CompressionError.size }
            let bytes = Int64((targetMB * 1_000_000).rounded(.down))
            budget = bytes
            // Allow space for the MP4 index, codec headers and variable-rate encoding.
            let available = (Double(bytes) * 0.94 - 8192) * 8 / seconds - Double(audio)
            guard available >= 100_000 else { throw CompressionError.size }
            ceiling = min(available, ceiling)
            // A generous upper bound must not downscale an already compact source.
            edge = bytes >= source.bytes || available >= 12e6 * rateFactor ? .infinity :
                available >= 3e6 * rateFactor ? 1920 : available >= 1.2e6 * rateFactor ? 1280 :
                available >= 450_000 * rateFactor ? 854 : 640
        }
        let w = Double(source.width), h = Double(source.height)
        let scale = min(1, edge / max(w, h), edge * 9 / 16 / min(w, h))
        let width = max(2, Int(w * scale / 2) * 2), height = max(2, Int(h * scale / 2) * 2)
        let quality = preset == .high ? 0.13 : preset == .small ? 0.052 : preset == .balanced ? 0.075 : 0.15
        let desired = Double(width * height) * 30 * quality * rateFactor
        let video = Int(min(ceiling, 150_000_000, max(200_000, desired)))
        let estimate = Int64(Double(video + audio) * seconds / 8 * 1.01 + 8192)
        return CompressionPlan(width: width, height: height, videoBitrate: video, audioBitrate: audio,
            estimatedBytes: min(estimate, budget ?? Int64.max), limitBytes: budget, codec: codec, original: source.url)
    }

    public static func compress(_ source: CompressionSource, plan: CompressionPlan, directory: URL,
                                progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> URL {
        try Task.checkCancellation()
        guard plan.original == source.url, directory.isFileURL else { throw CompressionError.invalid }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let basename = source.url.deletingPathExtension().lastPathComponent.drop(while: { $0 == "." })
        let stem = (basename.isEmpty ? "Video" : String(basename.prefix(48))) + "_compressed"
        var bitrate = plan.videoBitrate
        var reported = 0.0
        progress(0)
        for attempt in 0..<3 {
            try Task.checkCancellation()
            let current = try source.url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            guard Int64(current.fileSize ?? -1) == source.bytes, current.contentModificationDate == source.modified else {
                throw CompressionError.changed
            }
            // AVAssetWriter may also create a sibling .sb-* file during fast-start packaging.
            let staging = directory.appendingPathComponent(".flashpill-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: staging) }
            let tmp = staging.appendingPathComponent("video.mp4")
            try await transcode(source, plan, bitrate, tmp) { fraction in
                let next = attempt == 0 ? fraction * 0.94 : 0.94 + (Double(attempt - 1) + fraction) * 0.025
                if next > reported { reported = next; progress(next) }
            }
            try Task.checkCancellation()
            let result = try await inspect(tmp)
            guard result.hasAudio == source.hasAudio, result.width == plan.width, result.height == plan.height,
                  result.rotated == source.rotated, !source.hdr || result.hdr,
                  abs(result.duration - source.duration) <= max(0.25, 2 / source.fps) else { throw CompressionError.incomplete }
            if let limit = plan.limitBytes, result.bytes > limit {
                let excess = Double(result.bytes - limit) * 8 / source.duration
                bitrate = Int(min(Double(bitrate) * 0.80, Double(bitrate) - excess * 1.18))
                guard bitrate >= 80_000 else { throw CompressionError.budget }
                continue
            }
            // The temporary file is on the output volume; publish atomically without replacing any file.
            for index in 1...1000 {
                try Task.checkCancellation()
                let name = index == 1 ? stem : "\(stem)_\(index)"
                let target = directory.appendingPathComponent(name + ".mp4")
                if renamex_np(tmp.path, target.path, UInt32(RENAME_EXCL)) == 0 {
                    progress(1)
                    return target
                }
                guard errno == EEXIST else { throw CompressionError.destination }
            }
            throw CompressionError.destination
        }
        throw CompressionError.budget
    }

    private static func transcode(_ source: CompressionSource, _ plan: CompressionPlan, _ bitrate: Int,
                                  _ output: URL, progress: (Double) -> Void) async throws {
        let asset = AVURLAsset(url: source.url)
        guard let video = try await asset.loadTracks(withMediaType: .video).first else { throw CompressionError.invalid }
        let transform = try await video.load(.preferredTransform)
        let audio = try await asset.loadTracks(withMediaType: .audio).first
        let reader = try AVAssetReader(asset: asset)
        let writer = try AVAssetWriter(outputURL: output, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        let pixel = source.hdr ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        let frames = AVAssetReaderTrackOutput(track: video, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: pixel])
        var compression: [String: Any] = [AVVideoAverageBitRateKey: bitrate,
            AVVideoExpectedSourceFrameRateKey: min(240, max(1, source.fps)), AVVideoMaxKeyFrameIntervalDurationKey: 2]
        if source.hdr { compression[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main10_AutoLevel }
        var settings: [String: Any] = [AVVideoCodecKey: plan.codec == .hevc ? AVVideoCodecType.hevc : AVVideoCodecType.h264,
            AVVideoWidthKey: plan.width, AVVideoHeightKey: plan.height, AVVideoScalingModeKey: AVVideoScalingModeResizeAspect,
            AVVideoEncoderSpecificationKey: [kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder as String: true],
            AVVideoCompressionPropertiesKey: compression]
        if source.hdr, let format = try await video.load(.formatDescriptions).first {
            let transfer = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String
            settings[AVVideoColorPropertiesKey] = [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
                AVVideoTransferFunctionKey: transfer ?? AVVideoTransferFunction_ITU_R_2100_HLG,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020]
        }
        guard writer.canApply(outputSettings: settings, forMediaType: .video) else { throw CompressionError.unsupported }
        let encoded = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        // Keep the camera's rotation/mirroring matrix, normalizing its translation to the scaled raster.
        let bounds = CGRect(x: 0, y: 0, width: plan.width, height: plan.height).applying(transform)
        var orientation = transform
        orientation.tx -= bounds.minX
        orientation.ty -= bounds.minY
        encoded.transform = orientation
        var lanes: [(AVAssetReaderOutput, AVAssetWriterInput)] = [(frames, encoded)]
        if let audio {
            let pcm = AVAssetReaderAudioMixOutput(audioTracks: [audio], audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsNonInterleaved: false,
                AVLinearPCMIsBigEndianKey: false])
            let aac = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: plan.audioBitrate])
            lanes.append((pcm, aac))
        }
        for (input, sink) in lanes {
            input.alwaysCopiesSampleData = false
            sink.expectsMediaDataInRealTime = false
            guard reader.canAdd(input), writer.canAdd(sink) else { throw CompressionError.unsupported }
            reader.add(input); writer.add(sink)
        }
        defer {
            if reader.status == .reading { reader.cancelReading() }
            if writer.status == .writing { writer.cancelWriting() }
        }
        guard reader.startReading() else { throw reader.error ?? CompressionError.invalid }
        guard writer.startWriting() else { throw writer.error ?? CompressionError.unsupported }
        writer.startSession(atSourceTime: .zero)
        // Drain both tracks in bounded chunks. Never queue decoded frames behind a slow encoder.
        var lastReport = -1.0
        var lastWrite = ProcessInfo.processInfo.systemUptime
        while !lanes.isEmpty {
            try Task.checkCancellation()
            guard writer.status == .writing, reader.status != .failed else { throw writer.error ?? reader.error ?? CompressionError.incomplete }
            var moved = false
            for i in lanes.indices.reversed() {
                let (input, sink) = lanes[i]
                guard sink.isReadyForMoreMediaData else { continue }
                moved = true
                try autoreleasepool {
                    guard let sample = input.copyNextSampleBuffer() else {
                        guard reader.status != .failed else { throw reader.error ?? CompressionError.incomplete }
                        sink.markAsFinished(); lanes.remove(at: i); return
                    }
                    guard sink.append(sample) else { throw writer.error ?? CompressionError.incomplete }
                    if sink === encoded {
                        let f = sample.presentationTimeStamp.seconds / source.duration
                        if f.isFinite && f - lastReport >= 0.005 { progress(min(1, max(0, f))); lastReport = f }
                    }
                }
            }
            if moved { lastWrite = ProcessInfo.processInfo.systemUptime }
            else {
                guard ProcessInfo.processInfo.systemUptime - lastWrite < 60 else { throw CompressionError.incomplete }
                try await Task.sleep(nanoseconds: 4_000_000)
            }
        }
        try Task.checkCancellation()
        guard reader.status == .completed else { throw reader.error ?? CompressionError.incomplete }
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CompressionError.incomplete }
    }
}
