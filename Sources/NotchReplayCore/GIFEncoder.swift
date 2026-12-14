@preconcurrency import AVFoundation
import CoreGraphics
@preconcurrency import CoreMedia
import CoreVideo
import Foundation

public enum GIFQualityPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case light
    case standard
    case high

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .light: return "轻量 (10fps·800p)"
        case .standard: return "标准 (15fps·1080p)"
        case .high: return "高清 (20fps·1440p)"
        }
    }

    public var shortName: String {
        switch self {
        case .light: return "轻量"
        case .standard: return "标准"
        case .high: return "高清"
        }
    }

    public var fps: Int {
        switch self {
        case .light: return 10
        case .standard: return 15
        case .high: return 20
        }
    }

    public var maxLongEdge: Int {
        switch self {
        case .light: return 800
        case .standard: return 1080
        case .high: return 1440
        }
    }

    public var delayCentiseconds: UInt16 {
        switch self {
        case .light: return 10    // 100ms = 10 fps
        case .standard: return 7  // 70ms  ≈ 14.3 fps
        case .high: return 5      // 50ms  = 20 fps
        }
    }

    /// Noise tolerance (sum of |dR|+|dG|+|dB|) to ignore imperceptible video codec flicker on static UI.
    public var deltaNoiseThreshold: Int {
        switch self {
        case .light: return 18
        case .standard: return 12
        case .high: return 8
        }
    }
}

public struct GIFExportOptions: Equatable, Sendable {
    public var preset: GIFQualityPreset
    public var showProgressBar: Bool
    public var progressBarHeight: Int

    public init(
        preset: GIFQualityPreset = .standard,
        showProgressBar: Bool = true,
        progressBarHeight: Int = 4
    ) {
        self.preset = preset
        self.showProgressBar = showProgressBar
        self.progressBarHeight = max(2, min(10, progressBarHeight))
    }
}

public enum GIFEncoderError: LocalizedError {
    case missingVideoTrack
    case readerSetupFailed(Error?)
    case noFramesDecoded
    case writeFailed(Error)

    public var errorDescription: String? {
        switch self {
        case .missingVideoTrack:
            return "源视频缺少画面轨道"
        case .readerSetupFailed(let err):
            return "无法读取视频帧：\(err?.localizedDescription ?? "未知错误")"
        case .noFramesDecoded:
            return "未能解码出有效画面帧"
        case .writeFailed(let err):
            return "写入 GIF 文件失败：\(err.localizedDescription)"
        }
    }
}

/// Zero-dependency native Swift GIF89a encoder optimized for macOS screen recordings:
/// - Hardware-accelerated sequential Trim + Crop + Speed + Downscale via AVAssetReader
/// - Global 255-color Median-Cut adaptive palette (reserves exact coral-red for progress bar + index 255 for transparency)
/// - Inter-frame delta transparency + tight dirty sub-rect bounding box + static frame delay merging
/// - Optional burned-in bottom progress bar (single-frame safe: never uses 0ms delay frames)
public final class GIFEncoder: Sendable {
    private static let transparentIndex: UInt8 = 255
    private static let progressBarColor: (r: UInt8, g: UInt8, b: UInt8) = (255, 69, 58) // #FF453A
    private static let progressTrackColor: (r: UInt8, g: UInt8, b: UInt8) = (28, 28, 32)

    public init() {}

    public func exportGIF(
        sourceURL: URL,
        parameters: ClipEditParameters,
        options: GIFExportOptions = GIFExportOptions(),
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> SavedClip {
        // Phase 1 (0% -> 45%): Hardware decode + trim + crop + speed + scale to compact BGRA frames
        let (frames, width, height, outputDuration) = try await decodeFrames(
            sourceURL: sourceURL,
            parameters: parameters,
            options: options,
            onProgress: { p in onProgress?(p * 0.45) }
        )

        guard !frames.isEmpty else {
            throw GIFEncoderError.noFramesDecoded
        }

        // Phase 2 (45% -> 98%): Burn progress bar, build global palette, delta-compress & LZW encode
        let gifData = encodeGIF89a(
            framesBGRA: frames,
            width: width,
            height: height,
            options: options,
            onProgress: { p in onProgress?(0.45 + p * 0.53) }
        )

        // Phase 3: Atomic write to disk
        let directory = sourceURL.deletingLastPathComponent()
        let stem = sourceURL.deletingPathExtension().lastPathComponent
        let finalURL = Self.uniqueOutputURL(in: directory, baseName: stem, ext: "gif")
        let tempURL = directory.appendingPathComponent(".\(stem)_gif_\(UUID().uuidString.prefix(6)).tmp.gif")

        do {
            try gifData.write(to: tempURL, options: .atomic)
            try FileManager.default.moveItem(at: tempURL, to: finalURL)
            onProgress?(1.0)

            let attrs = try FileManager.default.attributesOfItem(atPath: finalURL.path)
            let fileSize = (attrs[.size] as? NSNumber)?.int64Value ?? Int64(gifData.count)

            return SavedClip(
                url: finalURL,
                createdAt: Date(),
                durationSeconds: outputDuration,
                fileSizeBytes: fileSize
            )
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            throw GIFEncoderError.writeFailed(error)
        }
    }

    // MARK: - Phase 1: Hardware Frame Extraction (Trim + Crop + Speed + Downscale)

    private func decodeFrames(
        sourceURL: URL,
        parameters: ClipEditParameters,
        options: GIFExportOptions,
        onProgress: (@Sendable (Double) -> Void)?
    ) async throws -> (frames: [[UInt8]], width: Int, height: Int, duration: Double) {
        let asset = AVURLAsset(url: sourceURL)
        let totalDuration = try await asset.load(.duration)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        guard let sourceVideoTrack = videoTracks.first else {
            throw GIFEncoderError.missingVideoTrack
        }

        let startSec = max(0, min(parameters.trimStartSeconds, totalDuration.seconds - 0.1))
        let endSec = max(startSec + 0.1, min(parameters.trimEndSeconds, totalDuration.seconds))
        let trimStart = CMTime(seconds: startSec, preferredTimescale: 600)
        let trimDuration = CMTime(seconds: endSec - startSec, preferredTimescale: 600)

        let composition = AVMutableComposition()
        guard let compVideoTrack = composition.addMutableTrack(
            withMediaType: .video,
            preferredTrackID: kCMPersistentTrackID_Invalid
        ) else {
            throw GIFEncoderError.readerSetupFailed(nil)
        }

        let sourceRange = CMTimeRange(start: trimStart, duration: trimDuration)
        try compVideoTrack.insertTimeRange(sourceRange, of: sourceVideoTrack, at: .zero)

        let targetDurationSec = max(0.1, trimDuration.seconds / parameters.speedRate)
        let targetDuration = CMTime(seconds: targetDurationSec, preferredTimescale: 600)
        if abs(parameters.speedRate - 1.0) > 0.001 {
            composition.scaleTimeRange(CMTimeRange(start: .zero, duration: trimDuration), toDuration: targetDuration)
        }

        let rawSize = try await sourceVideoTrack.load(.naturalSize)
        let preferredTransform = try await sourceVideoTrack.load(.preferredTransform)
        let transformedBounds = CGRect(origin: .zero, size: rawSize).applying(preferredTransform)
        let orientedSize = CGSize(width: abs(transformedBounds.width), height: abs(transformedBounds.height))

        let pixelCrop = parameters.pixelCropRect(for: orientedSize)

        // Downscale crop box to preset maxLongEdge while keeping even dimensions
        let cropLongEdge = max(pixelCrop.width, pixelCrop.height)
        let downscale = cropLongEdge > CGFloat(options.preset.maxLongEdge)
            ? CGFloat(options.preset.maxLongEdge) / cropLongEdge
            : 1.0

        let outWidth = max(16, Int((pixelCrop.width * downscale).rounded()) & ~1)
        let outHeight = max(16, Int((pixelCrop.height * downscale).rounded()) & ~1)

        let videoComposition = AVMutableVideoComposition()
        videoComposition.renderSize = CGSize(width: outWidth, height: outHeight)
        videoComposition.frameDuration = CMTime(value: 1, timescale: CMTimeScale(options.preset.fps))

        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: composition.duration)

        let layerInstruction = AVMutableVideoCompositionLayerInstruction(assetTrack: compVideoTrack)
        var transform = preferredTransform
        transform = transform.concatenating(
            CGAffineTransform(translationX: -transformedBounds.origin.x, y: -transformedBounds.origin.y)
        )
        transform = transform.concatenating(
            CGAffineTransform(translationX: -pixelCrop.origin.x, y: -pixelCrop.origin.y)
        )
        if downscale < 0.9999 {
            transform = transform.concatenating(CGAffineTransform(scaleX: downscale, y: downscale))
        }
        layerInstruction.setTransform(transform, at: .zero)
        instruction.layerInstructions = [layerInstruction]
        videoComposition.instructions = [instruction]

        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: composition)
        } catch {
            throw GIFEncoderError.readerSetupFailed(error)
        }

        let outputSettings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)
        ]
        let output = AVAssetReaderVideoCompositionOutput(
            videoTracks: [compVideoTrack],
            videoSettings: outputSettings
        )
        output.videoComposition = videoComposition
        output.alwaysCopiesSampleData = false

        guard reader.canAdd(output) else {
            throw GIFEncoderError.readerSetupFailed(reader.error)
        }
        reader.add(output)

        guard reader.startReading() else {
            throw GIFEncoderError.readerSetupFailed(reader.error)
        }

        let expectedFrames = max(1, Int((targetDurationSec * Double(options.preset.fps)).rounded()))
        var frames: [[UInt8]] = []
        frames.reserveCapacity(expectedFrames)

        let rowBytesTarget = outWidth * 4
        let frameByteCount = rowBytesTarget * outHeight

        while reader.status == .reading {
            guard let sampleBuffer = output.copyNextSampleBuffer() else { break }
            guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { continue }

            CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
            let pbWidth = CVPixelBufferGetWidth(pixelBuffer)
            let pbHeight = CVPixelBufferGetHeight(pixelBuffer)
            let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
            if let baseAddr = CVPixelBufferGetBaseAddress(pixelBuffer),
               pbWidth == outWidth, pbHeight == outHeight {
                var tightBuffer = [UInt8](repeating: 0, count: frameByteCount)
                tightBuffer.withUnsafeMutableBytes { dstRaw in
                    guard let dstBase = dstRaw.baseAddress else { return }
                    if bytesPerRow == rowBytesTarget {
                        memcpy(dstBase, baseAddr, frameByteCount)
                    } else {
                        for row in 0..<outHeight {
                            memcpy(
                                dstBase.advanced(by: row * rowBytesTarget),
                                baseAddr.advanced(by: row * bytesPerRow),
                                rowBytesTarget
                            )
                        }
                    }
                }
                frames.append(tightBuffer)
            }
            CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly)

            if expectedFrames > 0 {
                onProgress?(min(1.0, Double(frames.count) / Double(expectedFrames)))
            }
        }

        return (frames, outWidth, outHeight, targetDurationSec)
    }

    // MARK: - Phase 2: Progress Bar + Global Median-Cut Palette + Delta Transparency + LZW

    private struct EncodedFrameBlock {
        let x: Int
        let y: Int
        let width: Int
        let height: Int
        let indices: [UInt8]
        let hasTransparency: Bool
        var delayCentiseconds: UInt16
    }

    private func encodeGIF89a(
        framesBGRA: [[UInt8]],
        width: Int,
        height: Int,
        options: GIFExportOptions,
        onProgress: (@Sendable (Double) -> Void)?
    ) -> Data {
        let totalFrames = framesBGRA.count
        let pixelCount = width * height

        // 1. Build 5-bit RGB histogram across frames for fast global Median-Cut palette
        let (paletteRGB, colorLUT) = buildGlobalPalette(
            framesBGRA: framesBGRA,
            width: width,
            height: height,
            reserveProgressBarColors: options.showProgressBar
        )
        onProgress?(0.15)

        // 2. Quantize & delta-encode each frame against the current canvas
        let baseDelay = options.preset.delayCentiseconds
        let noiseThreshold = options.preset.deltaNoiseThreshold
        let barHeight = options.showProgressBar ? min(options.progressBarHeight, max(2, height / 16)) : 0

        var canvasIndices = [UInt8](repeating: 0, count: pixelCount)
        var canvasRGB = [UInt8](repeating: 0, count: pixelCount * 3)
        var frameBlocks: [EncodedFrameBlock] = []
        frameBlocks.reserveCapacity(totalFrames)

        var currentIndices = [UInt8](repeating: 0, count: pixelCount)

        for frameIdx in 0..<totalFrames {
            var bgra = framesBGRA[frameIdx]

            if options.showProgressBar && barHeight > 0 {
                let progress = Double(frameIdx + 1) / Double(totalFrames)
                burnProgressBar(into: &bgra, width: width, height: height, barHeight: barHeight, progress: progress)
            }

            if frameIdx == 0 {
                // Full keyframe for frame 0
                bgra.withUnsafeBufferPointer { src in
                    for p in 0..<pixelCount {
                        let o = p &* 4
                        let b = src[o]
                        let g = src[o &+ 1]
                        let r = src[o &+ 2]

                        let idx: UInt8
                        if options.showProgressBar && r == Self.progressBarColor.r && g == Self.progressBarColor.g && b == Self.progressBarColor.b {
                            idx = 0
                        } else if options.showProgressBar && r == Self.progressTrackColor.r && g == Self.progressTrackColor.g && b == Self.progressTrackColor.b {
                            idx = 1
                        } else {
                            let lutKey = (Int(r >> 3) << 10) | (Int(g >> 3) << 5) | Int(b >> 3)
                            idx = colorLUT[lutKey]
                        }

                        canvasIndices[p] = idx
                        let ro = p &* 3
                        canvasRGB[ro] = r
                        canvasRGB[ro &+ 1] = g
                        canvasRGB[ro &+ 2] = b
                    }
                }

                frameBlocks.append(
                    EncodedFrameBlock(
                        x: 0,
                        y: 0,
                        width: width,
                        height: height,
                        indices: canvasIndices,
                        hasTransparency: false,
                        delayCentiseconds: baseDelay
                    )
                )
            } else {
                var minX = width
                var minY = height
                var maxX = -1
                var maxY = -1

                bgra.withUnsafeBufferPointer { src in
                    for y in 0..<height {
                        let rowStart = y &* width
                        let isBarRow = options.showProgressBar && y >= (height - barHeight)
                        for x in 0..<width {
                            let p = rowStart &+ x
                            let o = p &* 4
                            let b = src[o]
                            let g = src[o &+ 1]
                            let r = src[o &+ 2]

                            let ro = p &* 3
                            // Apply mild noise gate on content rows (exact match on progress bar rows)
                            if !isBarRow {
                                let diff = abs(Int(r) - Int(canvasRGB[ro]))
                                    &+ abs(Int(g) - Int(canvasRGB[ro &+ 1]))
                                    &+ abs(Int(b) - Int(canvasRGB[ro &+ 2]))
                                if diff <= noiseThreshold {
                                    currentIndices[p] = Self.transparentIndex
                                    continue
                                }
                            }

                            let newIdx: UInt8
                            if isBarRow && r == Self.progressBarColor.r && g == Self.progressBarColor.g && b == Self.progressBarColor.b {
                                newIdx = 0
                            } else if isBarRow && r == Self.progressTrackColor.r && g == Self.progressTrackColor.g && b == Self.progressTrackColor.b {
                                newIdx = 1
                            } else {
                                let lutKey = (Int(r >> 3) << 10) | (Int(g >> 3) << 5) | Int(b >> 3)
                                newIdx = colorLUT[lutKey]
                            }

                            if newIdx == canvasIndices[p] {
                                currentIndices[p] = Self.transparentIndex
                            } else {
                                currentIndices[p] = newIdx
                                canvasIndices[p] = newIdx
                                canvasRGB[ro] = r
                                canvasRGB[ro &+ 1] = g
                                canvasRGB[ro &+ 2] = b

                                if x < minX { minX = x }
                                if x > maxX { maxX = x }
                                if y < minY { minY = y }
                                if y > maxY { maxY = y }
                            }
                        }
                    }
                }

                if maxX < minX || maxY < minY {
                    // Completely static frame: merge delay into previous frame (0 extra bytes!)
                    if !frameBlocks.isEmpty {
                        let lastIdx = frameBlocks.count - 1
                        let merged = min(UInt32(UInt16.max), UInt32(frameBlocks[lastIdx].delayCentiseconds) + UInt32(baseDelay))
                        frameBlocks[lastIdx].delayCentiseconds = UInt16(merged)
                    }
                } else {
                    let subW = maxX - minX + 1
                    let subH = maxY - minY + 1
                    var subIndices = [UInt8](repeating: Self.transparentIndex, count: subW * subH)
                    for row in 0..<subH {
                        let srcRow = (minY + row) * width + minX
                        let dstRow = row * subW
                        for col in 0..<subW {
                            subIndices[dstRow + col] = currentIndices[srcRow + col]
                        }
                    }
                    frameBlocks.append(
                        EncodedFrameBlock(
                            x: minX,
                            y: minY,
                            width: subW,
                            height: subH,
                            indices: subIndices,
                            hasTransparency: true,
                            delayCentiseconds: baseDelay
                        )
                    )
                }
            }

            if frameIdx % 5 == 0 {
                onProgress?(0.15 + 0.45 * (Double(frameIdx + 1) / Double(totalFrames)))
            }
        }

        // 3. Serialize GIF89a binary stream
        var out = Data()
        out.reserveCapacity(max(64 * 1024, frameBlocks.count * 4096))

        // Header: "GIF89a"
        out.append(contentsOf: [0x47, 0x49, 0x46, 0x38, 0x39, 0x61])

        // Logical Screen Descriptor
        appendUInt16LE(&out, UInt16(width))
        appendUInt16LE(&out, UInt16(height))
        // Packed: Global Color Table = 1, Color Res = 7 (8 bits), Sort = 0, Size = 7 (256 entries) => 0xF7
        out.append(0xF7)
        out.append(Self.transparentIndex) // Background color index
        out.append(0x00)                  // Pixel aspect ratio

        // Global Color Table (256 * 3 = 768 bytes)
        out.append(contentsOf: paletteRGB)

        // NETSCAPE2.0 Infinite Loop Application Extension
        out.append(contentsOf: [
            0x21, 0xFF, 0x0B,
            0x4E, 0x45, 0x54, 0x53, 0x43, 0x41, 0x50, 0x45, 0x32, 0x2E, 0x30,
            0x03, 0x01,
            0x00, 0x00, // Loop count = 0 (infinite)
            0x00
        ])

        let lzw = GIFLZWEncoder()
        let blockCount = max(1, frameBlocks.count)

        for (idx, block) in frameBlocks.enumerated() {
            // Graphic Control Extension
            // Disposal = 1 (Do Not Dispose / Keep Previous) => bits 4..2 = 001 => 0x04
            let packedGCE: UInt8 = block.hasTransparency ? 0x05 : 0x04
            out.append(contentsOf: [0x21, 0xF9, 0x04, packedGCE])
            appendUInt16LE(&out, block.delayCentiseconds)
            out.append(block.hasTransparency ? Self.transparentIndex : 0x00)
            out.append(0x00)

            // Image Descriptor
            out.append(0x2C)
            appendUInt16LE(&out, UInt16(block.x))
            appendUInt16LE(&out, UInt16(block.y))
            appendUInt16LE(&out, UInt16(block.width))
            appendUInt16LE(&out, UInt16(block.height))
            out.append(0x00) // No local color table, not interlaced

            // Image Data (LZW min code size = 8 + sub-blocks)
            lzw.encode(indices: block.indices, minCodeSize: 8, into: &out)

            if idx % 5 == 0 {
                onProgress?(0.60 + 0.40 * (Double(idx + 1) / Double(blockCount)))
            }
        }

        // GIF Trailer
        out.append(0x3B)
        return out
    }

    // MARK: - Progress Bar Renderer

    private func burnProgressBar(
        into bgra: inout [UInt8],
        width: Int,
        height: Int,
        barHeight: Int,
        progress: Double
    ) {
        let clamped = min(1.0, max(0.0, progress))
        let fillWidth = Int((Double(width) * clamped).rounded())
        let startY = max(0, height - barHeight)

        bgra.withUnsafeMutableBufferPointer { dst in
            for y in startY..<height {
                let rowOffset = y * width * 4
                for x in 0..<width {
                    let o = rowOffset + x * 4
                    if x < fillWidth {
                        dst[o] = Self.progressBarColor.b
                        dst[o + 1] = Self.progressBarColor.g
                        dst[o + 2] = Self.progressBarColor.r
                        dst[o + 3] = 255
                    } else {
                        dst[o] = Self.progressTrackColor.b
                        dst[o + 1] = Self.progressTrackColor.g
                        dst[o + 2] = Self.progressTrackColor.r
                        dst[o + 3] = 255
                    }
                }
            }
        }
    }

    // MARK: - Fast 5-bit Histogram Median-Cut Global Palette

    private struct ColorBucket {
        let r5: Int
        let g5: Int
        let b5: Int
        let count: Int
    }

    private struct ColorBox {
        var buckets: [ColorBucket]
        var totalCount: Int
        var rMin: Int, rMax: Int
        var gMin: Int, gMax: Int
        var bMin: Int, bMax: Int

        init(buckets: [ColorBucket]) {
            self.buckets = buckets
            var sum = 0
            var r0 = 31, r1 = 0, g0 = 31, g1 = 0, b0 = 31, b1 = 0
            for b in buckets {
                sum += b.count
                if b.r5 < r0 { r0 = b.r5 }
                if b.r5 > r1 { r1 = b.r5 }
                if b.g5 < g0 { g0 = b.g5 }
                if b.g5 > g1 { g1 = b.g5 }
                if b.b5 < b0 { b0 = b.b5 }
                if b.b5 > b1 { b1 = b.b5 }
            }
            self.totalCount = sum
            self.rMin = r0; self.rMax = r1
            self.gMin = g0; self.gMax = g1
            self.bMin = b0; self.bMax = b1
        }

        var longestRange: Int {
            max(rMax - rMin, max(gMax - gMin, bMax - bMin))
        }

        var priority: Int {
            // Balance color range and pixel population
            longestRange * max(1, Int(Double(totalCount).squareRoot()))
        }

        func averageColor() -> (UInt8, UInt8, UInt8) {
            guard totalCount > 0 else { return (0, 0, 0) }
            var rSum = 0, gSum = 0, bSum = 0
            for b in buckets {
                let r8 = (b.r5 << 3) | (b.r5 >> 2)
                let g8 = (b.g5 << 3) | (b.g5 >> 2)
                let b8 = (b.b5 << 3) | (b.b5 >> 2)
                rSum += r8 * b.count
                gSum += g8 * b.count
                bSum += b8 * b.count
            }
            return (
                UInt8(min(255, rSum / totalCount)),
                UInt8(min(255, gSum / totalCount)),
                UInt8(min(255, bSum / totalCount))
            )
        }
    }

    private func buildGlobalPalette(
        framesBGRA: [[UInt8]],
        width: Int,
        height: Int,
        reserveProgressBarColors: Bool
    ) -> (paletteRGB: [UInt8], lut: [UInt8]) {
        var histogram = [Int](repeating: 0, count: 32_768)
        let frameStep = max(1, framesBGRA.count / 24)
        let pixelCount = width * height
        let pixelStep = max(1, pixelCount / 16_000)

        for frameIdx in stride(from: 0, to: framesBGRA.count, by: frameStep) {
            framesBGRA[frameIdx].withUnsafeBufferPointer { src in
                var p = 0
                while p < pixelCount {
                    let o = p &* 4
                    let b5 = Int(src[o] >> 3)
                    let g5 = Int(src[o &+ 1] >> 3)
                    let r5 = Int(src[o &+ 2] >> 3)
                    histogram[(r5 << 10) | (g5 << 5) | b5] += 1
                    p += pixelStep
                }
            }
        }

        var buckets: [ColorBucket] = []
        buckets.reserveCapacity(4096)
        for key in 0..<32_768 {
            let cnt = histogram[key]
            if cnt > 0 {
                buckets.append(
                    ColorBucket(
                        r5: (key >> 10) & 31,
                        g5: (key >> 5) & 31,
                        b5: key & 31,
                        count: cnt
                    )
                )
            }
        }

        let reservedCount = reserveProgressBarColors ? 2 : 0
        let targetAdaptiveColors = 255 - reservedCount // Index 255 is transparency

        var boxes: [ColorBox] = buckets.isEmpty ? [] : [ColorBox(buckets: buckets)]
        while boxes.count < targetAdaptiveColors {
            // Pick box with highest split priority that has >1 bucket
            var bestIdx = -1
            var bestScore = -1
            for i in 0..<boxes.count where boxes[i].buckets.count > 1 && boxes[i].longestRange > 0 {
                let score = boxes[i].priority
                if score > bestScore {
                    bestScore = score
                    bestIdx = i
                }
            }
            guard bestIdx >= 0 else { break }

            let box = boxes.remove(at: bestIdx)
            let rRange = box.rMax - box.rMin
            let gRange = box.gMax - box.gMin
            let bRange = box.bMax - box.bMin

            let sorted: [ColorBucket]
            if gRange >= rRange && gRange >= bRange {
                sorted = box.buckets.sorted { $0.g5 < $1.g5 }
            } else if rRange >= bRange {
                sorted = box.buckets.sorted { $0.r5 < $1.r5 }
            } else {
                sorted = box.buckets.sorted { $0.b5 < $1.b5 }
            }

            let halfWeight = box.totalCount / 2
            var acc = 0
            var splitIdx = 1
            for i in 0..<(sorted.count - 1) {
                acc += sorted[i].count
                splitIdx = i + 1
                if acc >= halfWeight { break }
            }

            let left = Array(sorted[0..<splitIdx])
            let right = Array(sorted[splitIdx..<sorted.count])
            boxes.append(ColorBox(buckets: left))
            boxes.append(ColorBox(buckets: right))
        }

        // Assemble 256-entry RGB palette (768 bytes)
        var paletteRGB = [UInt8](repeating: 0, count: 256 * 3)
        var paletteColors: [(Int, Int, Int)] = []
        paletteColors.reserveCapacity(255)

        if reserveProgressBarColors {
            paletteColors.append((Int(Self.progressBarColor.r), Int(Self.progressBarColor.g), Int(Self.progressBarColor.b)))
            paletteColors.append((Int(Self.progressTrackColor.r), Int(Self.progressTrackColor.g), Int(Self.progressTrackColor.b)))
        }

        for box in boxes {
            let (r, g, b) = box.averageColor()
            paletteColors.append((Int(r), Int(g), Int(b)))
        }

        if paletteColors.isEmpty {
            paletteColors.append((0, 0, 0))
        }

        for (i, c) in paletteColors.enumerated() where i < 255 {
            paletteRGB[i * 3] = UInt8(c.0)
            paletteRGB[i * 3 + 1] = UInt8(c.1)
            paletteRGB[i * 3 + 2] = UInt8(c.2)
        }

        // Build 32x32x32 nearest-color LUT for O(1) per-pixel quantization
        var lut = [UInt8](repeating: 0, count: 32_768)
        let activeCount = min(255, paletteColors.count)
        let pr = paletteColors.prefix(activeCount).map { $0.0 }
        let pg = paletteColors.prefix(activeCount).map { $0.1 }
        let pb = paletteColors.prefix(activeCount).map { $0.2 }

        for r5 in 0..<32 {
            let r8 = (r5 << 3) | (r5 >> 2)
            for g5 in 0..<32 {
                let g8 = (g5 << 3) | (g5 >> 2)
                for b5 in 0..<32 {
                    let b8 = (b5 << 3) | (b5 >> 2)
                    var bestIdx = 0
                    var bestDist = Int.max
                    for i in 0..<activeCount {
                        let dr = r8 - pr[i]
                        let dg = g8 - pg[i]
                        let db = b8 - pb[i]
                        // Perceptual weights (2:4:1 approx) for cleaner UI text/color accuracy
                        let dist = dr &* dr &* 2 &+ dg &* dg &* 4 &+ db &* db
                        if dist < bestDist {
                            bestDist = dist
                            bestIdx = i
                            if dist == 0 { break }
                        }
                    }
                    lut[(r5 << 10) | (g5 << 5) | b5] = UInt8(bestIdx)
                }
            }
        }

        return (paletteRGB, lut)
    }

    private func appendUInt16LE(_ data: inout Data, _ value: UInt16) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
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

// MARK: - Fast Spec-Compliant GIF LZW Encoder (Zero per-pixel heap allocations)

private final class GIFLZWEncoder {
    private static let tableSize = 8192 // Power of 2, > 2x max 4096 codes for fast probing
    private static let tableMask = tableSize - 1

    private var keys = [Int32](repeating: -1, count: tableSize)
    private var values = [Int32](repeating: 0, count: tableSize)
    private var subBlock = [UInt8](repeating: 0, count: 256)

    func encode(indices: [UInt8], minCodeSize: UInt8, into output: inout Data) {
        output.append(minCodeSize)

        let clearCode = Int32(1 << Int(minCodeSize))
        let eoiCode = clearCode + 1
        var nextCode = eoiCode + 1
        var codeSize = Int(minCodeSize) + 1
        var maxCodeForSize = Int32(1 << codeSize)

        var bitBuffer: UInt32 = 0
        var bitCount: Int = 0
        var subBlockLen: Int = 0

        func flushSubBlock() {
            guard subBlockLen > 0 else { return }
            output.append(UInt8(subBlockLen))
            output.append(contentsOf: subBlock[0..<subBlockLen])
            subBlockLen = 0
        }

        func emitCode(_ code: Int32) {
            bitBuffer |= UInt32(code) << bitCount
            bitCount += codeSize
            while bitCount >= 8 {
                subBlock[subBlockLen] = UInt8(bitBuffer & 0xFF)
                subBlockLen += 1
                if subBlockLen == 255 {
                    flushSubBlock()
                }
                bitBuffer >>= 8
                bitCount -= 8
            }
        }

        func resetTable() {
            keys.withUnsafeMutableBufferPointer { buf in
                for i in 0..<Self.tableSize { buf[i] = -1 }
            }
            nextCode = eoiCode + 1
            codeSize = Int(minCodeSize) + 1
            maxCodeForSize = Int32(1 << codeSize)
        }

        resetTable()
        emitCode(clearCode)

        guard !indices.isEmpty else {
            emitCode(eoiCode)
            if bitCount > 0 {
                subBlock[subBlockLen] = UInt8(bitBuffer & 0xFF)
                subBlockLen += 1
            }
            flushSubBlock()
            output.append(0x00)
            return
        }

        var prefix = Int32(indices[0])

        indices.withUnsafeBufferPointer { src in
            for i in 1..<src.count {
                let k = Int32(src[i])
                let combined = (prefix << 8) | k
                var slot = Int((combined ^ (combined >> 12)) & Int32(Self.tableMask))

                var foundCode: Int32 = -1
                while true {
                    let existingKey = keys[slot]
                    if existingKey == combined {
                        foundCode = values[slot]
                        break
                    } else if existingKey == -1 {
                        break
                    }
                    slot = (slot + 1) & Self.tableMask
                }

                if foundCode != -1 {
                    prefix = foundCode
                } else {
                    emitCode(prefix)
                    if nextCode < 4096 {
                        keys[slot] = combined
                        values[slot] = nextCode
                        nextCode += 1
                        if nextCode > maxCodeForSize && codeSize < 12 {
                            codeSize += 1
                            maxCodeForSize = Int32(1 << codeSize)
                        }
                    } else {
                        emitCode(clearCode)
                        resetTable()
                    }
                    prefix = k
                }
            }
        }

        emitCode(prefix)
        emitCode(eoiCode)

        if bitCount > 0 {
            subBlock[subBlockLen] = UInt8(bitBuffer & 0xFF)
            subBlockLen += 1
        }
        flushSubBlock()
        output.append(0x00) // Block terminator
    }
}
