import AVFoundation
import XCTest
import os
@testable import FlashPillCore

final class VideoCompressionTests: XCTestCase {
    func testPortraitMOVPreservesVariableTimingRotationAndFirstAudioTrack() async throws {
        let dir = try temporaryDirectory()
        let url = try await makeClip(in: dir, portraitMOV: true)
        let source = try await VideoCompressor.inspect(url)
        XCTAssertEqual(source.width, 2048)
        XCTAssertEqual(source.height, 1536)
        XCTAssertEqual(source.duration, 1, accuracy: 0.02)
        XCTAssertGreaterThan(source.fps, 0)
        XCTAssertEqual(source.bytes, Int64(try Data(contentsOf: url).count))
        XCTAssertTrue(source.hasAudio)

        // The stored frame is 4:3, so the short edge is the binding constraint.
        let high = try VideoCompressor.plan(for: source, preset: .high)
        let balanced = try VideoCompressor.plan(for: source, preset: .balanced)
        let small = try VideoCompressor.plan(for: source, preset: .small)
        XCTAssertEqual([high.width, high.height], [2048, 1536])
        XCTAssertEqual([balanced.width, balanced.height], [1440, 1080])
        XCTAssertEqual([small.width, small.height], [960, 720])
        XCTAssertGreaterThan(small.audioBitrate, 0)
        XCTAssertNil(small.limitBytes)

        let result = try await VideoCompressor.compress(source, plan: small, directory: dir)
        XCTAssertEqual(result.pathExtension.lowercased(), "mp4")
        let asset = AVURLAsset(url: result)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        let video = try XCTUnwrap(videoTracks.first)
        let formats = try await video.load(.formatDescriptions)
        XCTAssertEqual(formats.first?.mediaSubType, .init(rawValue: kCMVideoCodecType_HEVC))
        let size = try await video.load(.naturalSize)
        XCTAssertEqual(size, CGSize(width: 960, height: 720))
        let transform = try await video.load(.preferredTransform)
        XCTAssertEqual(transform.b, 1, accuracy: 0.001)
        XCTAssertEqual(transform.c, -1, accuracy: 0.001)
        XCTAssertEqual(transform.tx, 720, accuracy: 0.001)
        XCTAssertEqual(transform.ty, 0, accuracy: 0.001)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        let image = try await generator.image(at: .zero).image
        XCTAssertEqual([image.width, image.height], [720, 960])

        let input = AVURLAsset(url: url)
        let inputTracks = try await input.loadTracks(withMediaType: .video)
        let expected = try presentationTimes(input, track: XCTUnwrap(inputTracks.first))
        let actual = try presentationTimes(asset, track: video)
        XCTAssertEqual(expected.count, frameTimes.count)
        XCTAssertEqual(actual.count, expected.count)
        for (before, after) in zip(expected, actual) {
            XCTAssertEqual(after, before, accuracy: 0.002)
        }

        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        XCTAssertEqual(audioTracks.count, 1)
        let audio = try XCTUnwrap(audioTracks.first)
        let audioFormats = try await audio.load(.formatDescriptions)
        XCTAssertEqual(audioFormats.first?.mediaSubType, .init(rawValue: kAudioFormatMPEG4AAC))
        let duration = try await audio.load(.timeRange).duration.seconds
        XCTAssertEqual(duration, 1, accuracy: 0.06)
        // Only the first input track has a tone. A silent AAC track is not enough.
        XCTAssertGreaterThan(try decodedPeak(asset, track: audio), 2_000)

        // Budget for both streams and the container, well below the PCM source size.
        XCTAssertThrowsError(try VideoCompressor.plan(for: source, preset: .custom, targetMB: 0.01))
        let limited = try VideoCompressor.plan(for: source, preset: .custom, targetMB: 0.05)
        XCTAssertGreaterThan(source.bytes, 50_000)
        let boundedURL = try await VideoCompressor.compress(source, plan: limited, directory: dir)
        let bounded = try await VideoCompressor.inspect(boundedURL)
        XCTAssertTrue(bounded.hasAudio)
        XCTAssertLessThanOrEqual(bounded.bytes, 50_000)
    }

    func testSilentMP4CustomLimitNoUpscalingAndNoOverwrite() async throws {
        let dir = try temporaryDirectory()
        let url = try await makeClip(in: dir)
        let original = try Data(contentsOf: url)
        let source = try await VideoCompressor.inspect(url)
        XCTAssertFalse(source.hasAudio)
        for preset in [CompressionPreset.high, .balanced, .small] {
            let plan = try VideoCompressor.plan(for: source, preset: preset)
            XCTAssertEqual([plan.width, plan.height], [320, 180])
        }
        XCTAssertThrowsError(try VideoCompressor.plan(for: source, preset: .custom, targetMB: 0.000001))
        let plan = try VideoCompressor.plan(for: source, preset: .custom, targetMB: 1.25, codec: .h264)
        XCTAssertEqual(plan.limitBytes, 1_250_000)
        XCTAssertGreaterThan(plan.videoBitrate, 0)
        XCTAssertEqual(plan.audioBitrate, 0)
        XCTAssertGreaterThan(plan.estimatedBytes, 0)
        XCTAssertLessThanOrEqual(plan.estimatedBytes, 1_250_000)

        let first = try await VideoCompressor.compress(source, plan: plan, directory: dir)
        let saved = try Data(contentsOf: first)
        XCTAssertGreaterThan(saved.count, 0)
        XCTAssertLessThanOrEqual(saved.count, 1_250_000)
        let second = try await VideoCompressor.compress(source, plan: plan, directory: dir)
        XCTAssertNotEqual(first.lastPathComponent, second.lastPathComponent)
        XCTAssertNotEqual(first.lastPathComponent, url.lastPathComponent)
        XCTAssertNotEqual(second.lastPathComponent, url.lastPathComponent)
        XCTAssertEqual(try Data(contentsOf: url), original)
        XCTAssertEqual(try Data(contentsOf: first), saved)
        let output = try await VideoCompressor.inspect(second)
        XCTAssertLessThanOrEqual(output.bytes, 1_250_000)
        XCTAssertFalse(output.hasAudio)
        XCTAssertEqual([output.width, output.height], [320, 180])
        let tracks = try await AVURLAsset(url: second).loadTracks(withMediaType: .video)
        let formats = try await XCTUnwrap(tracks.first).load(.formatDescriptions)
        XCTAssertEqual(formats.first?.mediaSubType, .init(rawValue: kCMVideoCodecType_H264))
    }

    func testProResCameraMOVToHEVC() async throws {
        let dir = try temporaryDirectory()
        let input = try await makeClip(in: dir, portraitMOV: true, proRes: true)
        let source = try await VideoCompressor.inspect(input)
        let plan = try VideoCompressor.plan(for: source, preset: .balanced)
        let url = try await VideoCompressor.compress(source, plan: plan, directory: dir)
        let saved = try await VideoCompressor.inspect(url)
        XCTAssertEqual([saved.width, saved.height], [1440, 1080])
        XCTAssertTrue(saved.rotated && saved.hasAudio)
        XCTAssertEqual(saved.duration, source.duration, accuracy: 0.04)
        XCTAssertLessThan(saved.bytes, source.bytes)
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let times = try presentationTimes(asset, track: XCTUnwrap(tracks.first))
        XCTAssertEqual(times.count, frameTimes.count)
        print("ProRes MOV → HEVC MP4 (bytes):", source.bytes, saved.bytes)
    }

    func testInvalidMOVIsRejected() async throws {
        let dir = try temporaryDirectory()
        let url = dir.appendingPathComponent("broken.mov")
        try Data("not a movie".utf8).write(to: url)
        do {
            _ = try await VideoCompressor.inspect(url)
            XCTFail("Invalid MOV was accepted")
        } catch {
            XCTAssertFalse(error is CancellationError)
        }
    }

    func testCancellationDuringEncodingRemovesPartialFiles() async throws {
        let dir = try temporaryDirectory()
        let url = try await makeClip(in: dir)
        let original = try Data(contentsOf: url)
        let source = try await VideoCompressor.inspect(url)
        let plan = try VideoCompressor.plan(for: source, preset: .balanced, codec: .h264)
        // Publish the handle before the first callback can use it, even on a fast encoder.
        let handle = OSAllocatedUnfairLock(initialState: Optional<Task<URL, Error>>.none)
        let task = handle.withLock { slot in
            let job = Task {
                try await VideoCompressor.compress(source, plan: plan, directory: dir) { progress in
                    if progress > 0 && progress < 1 { handle.withLock { $0 }?.cancel() }
                }
            }
            slot = job
            return job
        }
        do {
            _ = try await task.value
            XCTFail("Cancelled compression returned an output")
        } catch is CancellationError {
            XCTAssertTrue(task.isCancelled)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), [url.lastPathComponent])
        XCTAssertEqual(try Data(contentsOf: url), original)
    }

    private func temporaryDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: dir) }
        return dir
    }

    // Alternating 50/150 ms intervals expose accidental conversion to a constant frame rate.
    private let frameTimes: [Int64] = [0, 30, 120, 150, 240, 270, 360, 390, 480, 540]

    private func makeClip(in dir: URL, portraitMOV: Bool = false, proRes: Bool = false) async throws -> URL {
        let url = dir.appendingPathComponent(portraitMOV ? "camera.mov" : "camera.mp4")
        let writer = try AVAssetWriter(outputURL: url, fileType: portraitMOV ? .mov : .mp4)
        let (width, height) = portraitMOV ? (2048, 1536) : (320, 180)
        var options: [String: Any] = [AVVideoCodecKey: proRes ? AVVideoCodecType.proRes422 : .h264,
            AVVideoWidthKey: width, AVVideoHeightKey: height]
        if !proRes { options[AVVideoCompressionPropertiesKey] = [AVVideoAllowFrameReorderingKey: false] }
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: options)
        if portraitMOV {
            video.transform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: CGFloat(height), ty: 0)
        }
        let pixels = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height
        ])
        writer.add(video)
        let audio = (0..<(portraitMOV ? 2 : 0)).map { _ in
            AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: AudioRender.format.formatDescription)
        }
        for input in audio { writer.add(input) }
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        for (index, input) in audio.enumerated() {
            let radians = Double.pi * 880.0 / 48000.0
            let samples: [Int16] = (0..<48000).flatMap { frame -> [Int16] in
                let value: Int16 = index == 0 ? Int16(12000.0 * sin(radians * Double(frame))) : 0
                return [value, value]
            }
            guard input.append(try AudioRender.sample(samples, frame: 0)) else {
                throw writer.error ?? CocoaError(.fileWriteUnknown)
            }
            input.markAsFinished()
        }
        let pool = try XCTUnwrap(pixels.pixelBufferPool)
        let deadline = ContinuousClock.now + .seconds(10)
        for (index, time) in frameTimes.enumerated() {
            while !video.isReadyForMoreMediaData {
                guard writer.status == .writing, ContinuousClock.now < deadline else {
                    throw writer.error ?? CocoaError(.fileWriteUnknown)
                }
                try await Task.sleep(for: .milliseconds(2))
            }
            var buffer: CVPixelBuffer?
            XCTAssertEqual(CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer), kCVReturnSuccess)
            let frame = try XCTUnwrap(buffer)
            do {
                XCTAssertEqual(CVPixelBufferLockBaseAddress(frame, []), kCVReturnSuccess)
                defer { CVPixelBufferUnlockBaseAddress(frame, []) }
                let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(frame))
                let stride = CVPixelBufferGetBytesPerRow(frame)
                memset(base, Int32(20 + index * 20), stride * height)
                if proRes {
                    for row in 0..<height {
                        let left = (row / 4 + index * 42) % (width - 256)
                        memset(base.advanced(by: row * stride + left * 4), Int32((row / 36 * 27) % 255), 256 * 4)
                    }
                }
            }
            guard pixels.append(frame, withPresentationTime: CMTime(value: time, timescale: 600)) else {
                throw writer.error ?? CocoaError(.fileWriteUnknown)
            }
        }
        video.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: 1, timescale: 1))
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        return url
    }

    private func presentationTimes(_ asset: AVAsset, track: AVAssetTrack) throws -> [Double] {
        let reader = try AVAssetReader(asset: asset)
        // Decode presentation frames; a passthrough reader also returns empty edit markers.
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        ])
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        var times: [Double] = []
        while let sample = output.copyNextSampleBuffer() {
            if sample.imageBuffer != nil { times.append(sample.presentationTimeStamp.seconds) }
        }
        XCTAssertEqual(reader.status, .completed)
        return times.sorted() // Encoded samples may arrive in decode order.
    }

    private func decodedPeak(_ asset: AVAsset, track: AVAssetTrack) throws -> Int {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false, AVLinearPCMIsNonInterleaved: false
        ])
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        var peak = 0
        while let sample = output.copyNextSampleBuffer() {
            let data = try XCTUnwrap(sample.dataBuffer)
            var values = [Int16](repeating: 0, count: data.dataLength / 2)
            let status = values.withUnsafeMutableBytes {
                CMBlockBufferCopyDataBytes(data, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!)
            }
            XCTAssertEqual(status, noErr)
            peak = max(peak, Int(values.max() ?? 0))
        }
        XCTAssertEqual(reader.status, .completed)
        return peak
    }
}
