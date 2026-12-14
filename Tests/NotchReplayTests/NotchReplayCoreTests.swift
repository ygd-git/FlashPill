import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import FlashPillCore
import XCTest

final class FlashPillCoreTests: XCTestCase {
    func testResolutionCapPreservesAspectRatioAndEvenAlignment() {
        let cap1080 = ResolutionCap.p1080.targetDimensions(sourceWidth: 3456, sourceHeight: 2234)
        XCTAssertEqual(cap1080.width, 1920)
        XCTAssertEqual(cap1080.width % 2, 0)
        XCTAssertEqual(cap1080.height % 2, 0)
        XCTAssertEqual(cap1080.height, 1240, accuracy: 2)

        let cap1440 = ResolutionCap.p1440.targetDimensions(sourceWidth: 1920, sourceHeight: 1080)
        XCTAssertEqual(cap1440.width, 1920)
        XCTAssertEqual(cap1440.height, 1080)
    }

    func testHardwareEncodeRingBufferAndPassthroughExportEndToEnd() async throws {
        let buffer = GOPRingBuffer(maxDurationSeconds: 10, maxBytes: 50 * 1024 * 1024)
        let config = EncoderConfiguration(
            codec: .hevc,
            fps: 30,
            bitrateBps: 2_000_000,
            keyFrameIntervalSeconds: 1.0
        )
        let encoder = HardwareEncoder(configuration: config) { sampleBuffer, generation in
            buffer.append(sampleBuffer: sampleBuffer, formatGeneration: generation)
        }

        // Feed 90 frames (3.0s @ 30fps) of real NV12 pixel buffers
        let width = 640
        let height = 360
        for frameIndex in 0..<90 {
            let pb = try makeNV12PixelBuffer(width: width, height: height, seed: UInt8(frameIndex % 255))
            let pts = CMTime(value: CMTimeValue(frameIndex), timescale: 30)
            let dur = CMTime(value: 1, timescale: 30)
            try encoder.encodeSync(pixelBuffer: pb, presentationTimeStamp: pts, duration: dur)
        }
        encoder.flushSync()

        let stats = buffer.stats()
        XCTAssertGreaterThanOrEqual(stats.frameCount, 85)
        XCTAssertGreaterThanOrEqual(stats.gopCount, 2)
        XCTAssertGreaterThan(stats.memoryBytes, 0)
        XCTAssertGreaterThan(stats.bufferedSeconds, 2.5)

        // Snapshot last 1.5s and verify first sample is a clean IDR keyframe
        guard let snapshot = buffer.snapshot(lastSeconds: 1.5) else {
            XCTFail("Expected valid snapshot")
            return
        }
        XCTAssertFalse(snapshot.samples.isEmpty)
        XCTAssertTrue(GOPRingBuffer.isSyncFrame(snapshot.samples[0]), "Snapshot must start on an IDR keyframe")

        // Export via zero-re-encode passthrough AVAssetWriter
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("FlashPillTest_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let exporter = ClipExporter()
        let clip = try await exporter.export(snapshot: snapshot, toDirectory: tempDir, targetFPS: 30)
        XCTAssertTrue(FileManager.default.fileExists(atPath: clip.url.path))
        XCTAssertGreaterThan(clip.fileSizeBytes, 1024)
        XCTAssertGreaterThan(clip.durationSeconds, 1.0)

        // Validate real playable MP4 track & decodable first frame
        let asset = AVURLAsset(url: clip.url)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        XCTAssertTrue(audioTracks.isEmpty, "Default export must not write a silent audio track")
        let tracks = try await asset.loadTracks(withMediaType: .video)
        XCTAssertEqual(tracks.count, 1)
        let naturalSize = try await tracks[0].load(.naturalSize)
        XCTAssertEqual(Int(naturalSize.width), width)
        XCTAssertEqual(Int(naturalSize.height), height)

        let generator = AVAssetImageGenerator(asset: asset)
        let cgImage = try generator.copyCGImage(at: .zero, actualTime: nil)
        XCTAssertEqual(cgImage.width, width)
        XCTAssertEqual(cgImage.height, height)

        // Verify clear() wipes memory immediately
        buffer.clear()
        XCTAssertEqual(buffer.stats().frameCount, 0)
        XCTAssertEqual(buffer.stats().memoryBytes, 0)

        encoder.invalidateSync()
    }

    func testDynamicResolutionChangeIsolatesLatestFormatGeneration() async throws {
        let buffer = GOPRingBuffer(maxDurationSeconds: 10, maxBytes: 50 * 1024 * 1024)
        let config = EncoderConfiguration(
            codec: .h264,
            fps: 30,
            bitrateBps: 2_000_000,
            keyFrameIntervalSeconds: 1.0
        )
        let encoder = HardwareEncoder(configuration: config) { sampleBuffer, generation in
            buffer.append(sampleBuffer: sampleBuffer, formatGeneration: generation)
        }

        // First 30 frames at 640x360
        for i in 0..<30 {
            let pb = try makeNV12PixelBuffer(width: 640, height: 360, seed: UInt8(i))
            try encoder.encodeSync(pixelBuffer: pb, presentationTimeStamp: CMTime(value: CMTimeValue(i), timescale: 30))
        }
        // Switch resolution to 800x450 for next 30 frames
        for i in 30..<60 {
            let pb = try makeNV12PixelBuffer(width: 800, height: 450, seed: UInt8(i))
            try encoder.encodeSync(pixelBuffer: pb, presentationTimeStamp: CMTime(value: CMTimeValue(i), timescale: 30))
        }
        encoder.flushSync()

        // Requesting 5s across a resolution switch must only export uniform 800x450 generation
        guard let snapshot = buffer.snapshot(lastSeconds: 5.0) else {
            XCTFail("Expected valid snapshot after resolution switch")
            return
        }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("FlashPillResTest_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let clip = try await ClipExporter().export(snapshot: snapshot, toDirectory: tempDir, targetFPS: 30)
        let asset = AVURLAsset(url: clip.url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let size = try await tracks[0].load(.naturalSize)
        XCTAssertEqual(Int(size.width), 800)
        XCTAssertEqual(Int(size.height), 450)

        encoder.invalidateSync()
    }

    func testTimeBasedGOPEvictionKeepsWindowBounded() throws {
        let buffer = GOPRingBuffer(maxDurationSeconds: 5.0, maxBytes: 50 * 1024 * 1024)
        let config = EncoderConfiguration(
            codec: .hevc,
            fps: 10,
            bitrateBps: 1_000_000,
            keyFrameIntervalSeconds: 1.0
        )
        let encoder = HardwareEncoder(configuration: config) { sampleBuffer, generation in
            buffer.append(sampleBuffer: sampleBuffer, formatGeneration: generation)
        }

        // Feed 100 frames (10.0s @ 10fps) into a 5.0s ring buffer
        for i in 0..<100 {
            let pb = try makeNV12PixelBuffer(width: 320, height: 180, seed: UInt8(i % 255))
            try encoder.encodeSync(
                pixelBuffer: pb,
                presentationTimeStamp: CMTime(value: CMTimeValue(i), timescale: 10),
                duration: CMTime(value: 1, timescale: 10)
            )
        }
        encoder.flushSync()

        let stats = buffer.stats()
        // Should retain ~5-6s of GOPs rather than all 10s
        XCTAssertLessThanOrEqual(stats.frameCount, 70)
        XCTAssertGreaterThanOrEqual(stats.frameCount, 45)
        XCTAssertGreaterThanOrEqual(stats.bufferedSeconds, 4.5)
        XCTAssertLessThanOrEqual(stats.bufferedSeconds, 5.1)

        encoder.invalidateSync()
    }

    func testClipEditorTrimCropAndSpeedWithQuadrantPixelVerification() async throws {
        // 1. Generate a 4.0s (120 frames @ 30fps) 640x360 video with 4 distinct color quadrants:
        //    Top-Left: Red, Top-Right: Green, Bottom-Left: Blue, Bottom-Right: Yellow
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("FlashPillEditorTest_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let buffer = GOPRingBuffer(maxDurationSeconds: 10, maxBytes: 50 * 1024 * 1024)
        let encoder = HardwareEncoder(
            configuration: EncoderConfiguration(codec: .hevc, fps: 30, bitrateBps: 3_000_000, keyFrameIntervalSeconds: 1.0)
        ) { sample, gen in
            buffer.append(sampleBuffer: sample, formatGeneration: gen)
        }

        let width = 640
        let height = 360
        for i in 0..<120 {
            let pb = try makeFourQuadrantBGRAPixelBuffer(width: width, height: height)
            try encoder.encodeSync(
                pixelBuffer: pb,
                presentationTimeStamp: CMTime(value: CMTimeValue(i), timescale: 30),
                duration: CMTime(value: 1, timescale: 30)
            )
        }
        encoder.flushSync()
        encoder.invalidateSync()

        guard let snapshot = buffer.snapshot(lastSeconds: 10) else {
            XCTFail("Failed to snapshot test video")
            return
        }
        let sourceClip = try await ClipExporter().export(snapshot: snapshot, toDirectory: tempDir, targetFPS: 30)

        // 2. Trim [1.0s, 3.0s] (2.0s) + Crop Bottom-Right quadrant (Yellow, 320x180) + 2.0x speed => ~1.0s output
        let editor = ClipEditorEngine()
        let params = ClipEditParameters(
            trimStartSeconds: 1.0,
            trimEndSeconds: 3.0,
            normalizedCropRect: CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5),
            speedRate: 2.0,
            codec: .hevc
        )

        let edited = try await editor.exportEditedClip(
            sourceURL: sourceClip.url,
            parameters: params,
            overwriteOriginal: false
        )

        XCTAssertTrue(FileManager.default.fileExists(atPath: edited.url.path))
        XCTAssertNotEqual(edited.url, sourceClip.url)

        let editedAsset = AVURLAsset(url: edited.url)
        let editedDuration = try await editedAsset.load(.duration).seconds
        XCTAssertEqual(editedDuration, 1.0, accuracy: 0.18, "2s trimmed at 2x speed should be ~1.0s")

        let tracks = try await editedAsset.loadTracks(withMediaType: .video)
        XCTAssertEqual(tracks.count, 1)
        let size = try await tracks[0].load(.naturalSize)
        XCTAssertEqual(Int(size.width), 320)
        XCTAssertEqual(Int(size.height), 180)

        // Verify center pixel of cropped output is Yellow (Bottom-Right quadrant, NOT flipped!)
        let gen = AVAssetImageGenerator(asset: editedAsset)
        gen.appliesPreferredTrackTransform = true
        let frame = try gen.copyCGImage(at: CMTime(seconds: 0.3, preferredTimescale: 600), actualTime: nil)
        let (r, g, b) = try sampleCenterRGB(of: frame)
        XCTAssertGreaterThan(r, 175, "Expected high Red in Yellow bottom-right quadrant, got R=\(r) G=\(g) B=\(b)")
        XCTAssertGreaterThan(g, 165, "Expected high Green in Yellow bottom-right quadrant, got R=\(r) G=\(g) B=\(b)")
        XCTAssertLessThan(b, 85, "Expected low Blue in Yellow bottom-right quadrant, got R=\(r) G=\(g) B=\(b)")

        // 3. Test 0.5x slow-motion + overwriteOriginal
        let slowParams = ClipEditParameters(
            trimStartSeconds: 0.0,
            trimEndSeconds: 0.8,
            normalizedCropRect: ClipEditParameters.fullFrameRect,
            speedRate: 0.5,
            codec: .hevc
        )
        let slowed = try await editor.exportEditedClip(
            sourceURL: edited.url,
            parameters: slowParams,
            overwriteOriginal: true
        )
        XCTAssertEqual(slowed.url, edited.url)
        let slowedDuration = try await AVURLAsset(url: slowed.url).load(.duration).seconds
        XCTAssertEqual(slowedDuration, 1.6, accuracy: 0.2, "0.8s at 0.5x speed should be ~1.6s")
    }

    private func makeFourQuadrantBGRAPixelBuffer(width: Int, height: Int) throws -> CVPixelBuffer {
        var pixelBuffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary,
            &pixelBuffer
        )
        guard status == kCVReturnSuccess, let pb = pixelBuffer else {
            throw NSError(domain: "TestBGRA", code: Int(status))
        }

        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }

        guard let base = CVPixelBufferGetBaseAddress(pb) else {
            throw NSError(domain: "TestBGRA", code: -1)
        }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pb)
        let ptr = base.assumingMemoryBound(to: UInt8.self)
        let halfW = width / 2
        let halfH = height / 2

        for y in 0..<height {
            let row = ptr.advanced(by: y * bytesPerRow)
            for x in 0..<width {
                let offset = x * 4
                let (r, g, b): (UInt8, UInt8, UInt8)
                if y < halfH && x < halfW {
                    (r, g, b) = (240, 20, 20)     // Top-Left: Red
                } else if y < halfH && x >= halfW {
                    (r, g, b) = (20, 230, 20)     // Top-Right: Green
                } else if y >= halfH && x < halfW {
                    (r, g, b) = (20, 40, 240)     // Bottom-Left: Blue
                } else {
                    (r, g, b) = (240, 230, 20)    // Bottom-Right: Yellow
                }
                row[offset + 0] = b
                row[offset + 1] = g
                row[offset + 2] = r
                row[offset + 3] = 255
            }
        }
        return pb
    }

    private func sampleCenterRGB(of image: CGImage) throws -> (Int, Int, Int) {
        let w = image.width
        let h = image.height
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(
            data: &rgba,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw NSError(domain: "SampleRGB", code: -1)
        }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let idx = ((h / 2) * w + (w / 2)) * 4
        return (Int(rgba[idx]), Int(rgba[idx + 1]), Int(rgba[idx + 2]))
    }

    func testGIFExportWithDeltaCompressionAndBottomProgressBar() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("FlashPillGIFTest_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // Build a 3.0s (90 frames @ 30fps) 800x450 UI-like clip (static dark window + moving highlight block)
        let buffer = GOPRingBuffer(maxDurationSeconds: 10, maxBytes: 50 * 1024 * 1024)
        let encoder = HardwareEncoder(
            configuration: EncoderConfiguration(codec: .hevc, fps: 30, bitrateBps: 2_500_000, keyFrameIntervalSeconds: 1.0)
        ) { sample, gen in
            buffer.append(sampleBuffer: sample, formatGeneration: gen)
        }

        let width = 800
        let height = 450
        for i in 0..<90 {
            let pb = try makeMovingUIStylePixelBuffer(width: width, height: height, frameIndex: i)
            try encoder.encodeSync(
                pixelBuffer: pb,
                presentationTimeStamp: CMTime(value: CMTimeValue(i), timescale: 30),
                duration: CMTime(value: 1, timescale: 30)
            )
        }
        encoder.flushSync()
        encoder.invalidateSync()

        guard let snapshot = buffer.snapshot(lastSeconds: 10) else {
            XCTFail("Expected valid snapshot")
            return
        }
        let sourceMP4 = try await ClipExporter().export(snapshot: snapshot, toDirectory: tempDir, targetFPS: 30)

        // Export 2.0s trimmed + 80% cropped (640x360) GIF with bottom progress bar
        let params = ClipEditParameters(
            trimStartSeconds: 0.5,
            trimEndSeconds: 2.5,
            normalizedCropRect: CGRect(x: 0.0, y: 0.0, width: 0.8, height: 0.8),
            speedRate: 1.0,
            codec: .hevc
        )
        let gifOptions = GIFExportOptions(preset: .standard, showProgressBar: true, progressBarHeight: 4)
        let gifClip = try await GIFEncoder().exportGIF(
            sourceURL: sourceMP4.url,
            parameters: params,
            options: gifOptions
        )

        XCTAssertTrue(FileManager.default.fileExists(atPath: gifClip.url.path))
        XCTAssertEqual(gifClip.url.pathExtension.lowercased(), "gif")

        // Decode with Apple ImageIO to verify 100% GIF89a spec compliance
        guard let source = CGImageSourceCreateWithURL(gifClip.url as CFURL, nil) else {
            XCTFail("CGImageSource failed to open generated GIF")
            return
        }
        XCTAssertEqual(CGImageSourceGetType(source) as String?, "com.compuserve.gif")

        let frameCount = CGImageSourceGetCount(source)
        XCTAssertGreaterThanOrEqual(frameCount, 24, "Expected ~30 frames for 2s @ 15fps")
        XCTAssertLessThanOrEqual(frameCount, 36)

        guard let firstImg = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let lastImg = CGImageSourceCreateImageAtIndex(source, frameCount - 1, nil) else {
            XCTFail("Failed to decode GIF frames via CGImageSource")
            return
        }
        XCTAssertEqual(firstImg.width, 640)
        XCTAssertEqual(firstImg.height, 360)

        // Verify bottom progress bar on final frame (near bottom-right edge should be coral-red #FF453A)
        let (r, g, b) = try samplePixelRGB(of: lastImg, x: lastImg.width - 6, y: lastImg.height - 2)
        XCTAssertGreaterThan(r, 220, "Progress bar should be coral-red, got R=\(r) G=\(g) B=\(b)")
        XCTAssertLessThan(g, 95, "Progress bar should be coral-red, got R=\(r) G=\(g) B=\(b)")
        XCTAssertLessThan(b, 85, "Progress bar should be coral-red, got R=\(r) G=\(g) B=\(b)")

        // Verify delta compression achieves compact UI GIF size
        print("GIF Benchmark => sourceMP4=\(sourceMP4.fileSizeBytes) bytes, deltaGIF=\(gifClip.fileSizeBytes) bytes, frames=\(frameCount)")
        XCTAssertLessThan(gifClip.fileSizeBytes, 180_000, "Delta-compressed 2s UI GIF should be very compact (<180KB)")
    }

    private func makeMovingUIStylePixelBuffer(width: Int, height: Int, frameIndex: Int) throws -> CVPixelBuffer {
        var pixelBuffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary,
            &pixelBuffer
        )
        guard status == kCVReturnSuccess, let pb = pixelBuffer else {
            throw NSError(domain: "TestUI", code: Int(status))
        }

        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }

        guard let base = CVPixelBufferGetBaseAddress(pb) else {
            throw NSError(domain: "TestUI", code: -1)
        }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pb)
        let ptr = base.assumingMemoryBound(to: UInt8.self)

        let boxX = 60 + (frameIndex * 4) % 420
        let boxY = 120
        let boxW = 48
        let boxH = 36

        for y in 0..<height {
            let row = ptr.advanced(by: y * bytesPerRow)
            let isHeader = y < 44
            for x in 0..<width {
                let o = x * 4
                let inMovingBox = (x >= boxX && x < boxX + boxW && y >= boxY && y < boxY + boxH)
                if inMovingBox {
                    row[o] = 245; row[o + 1] = 160; row[o + 2] = 55; row[o + 3] = 255
                } else if isHeader {
                    row[o] = 44; row[o + 1] = 40; row[o + 2] = 38; row[o + 3] = 255
                } else {
                    row[o] = 30; row[o + 1] = 26; row[o + 2] = 24; row[o + 3] = 255
                }
            }
        }
        return pb
    }

    private func samplePixelRGB(of image: CGImage, x: Int, y: Int) throws -> (Int, Int, Int) {
        let w = image.width
        let h = image.height
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(
            data: &rgba,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw NSError(domain: "SampleRGB", code: -1)
        }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let clampedX = min(w - 1, max(0, x))
        let clampedY = min(h - 1, max(0, y))
        let idx = (clampedY * w + clampedX) * 4
        return (Int(rgba[idx]), Int(rgba[idx + 1]), Int(rgba[idx + 2]))
    }

    private func makeNV12PixelBuffer(width: Int, height: Int, seed: UInt8) throws -> CVPixelBuffer {
        var pixelBuffer: CVPixelBuffer?
        let attrs: [CFString: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey: [:]
        ]
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            attrs as CFDictionary,
            &pixelBuffer
        )
        guard status == kCVReturnSuccess, let pb = pixelBuffer else {
            throw NSError(domain: "TestPixelBuffer", code: Int(status))
        }

        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }

        if let yBase = CVPixelBufferGetBaseAddressOfPlane(pb, 0) {
            let yBytesPerRow = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
            let yPtr = yBase.assumingMemoryBound(to: UInt8.self)
            for row in 0..<height {
                let luma = UInt8((Int(seed) * 5 + row) % 200 + 20)
                memset(yPtr.advanced(by: row * yBytesPerRow), Int32(luma), width)
            }
        }
        if let uvBase = CVPixelBufferGetBaseAddressOfPlane(pb, 1) {
            let uvBytesPerRow = CVPixelBufferGetBytesPerRowOfPlane(pb, 1)
            let uvHeight = CVPixelBufferGetHeightOfPlane(pb, 1)
            memset(uvBase, 128, uvBytesPerRow * uvHeight)
        }

        return pb
    }
}
