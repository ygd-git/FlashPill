import AVFoundation
import XCTest
@testable import FlashPillCore

final class ReplayAudioTests: XCTestCase {
    @MainActor func testAudioOptInAndPersistence() async throws {
        let name = "FlashPill.tests.\(UUID())"
        let prefs = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { prefs.removePersistentDomain(forName: name) }
        let settings = SettingsStore(defaults: prefs)
        XCTAssertFalse(settings.recordSystemAudio)
        XCTAssertFalse(settings.recordMicrophone)
        XCTAssertEqual(settings.microphoneID, "")
        settings.recordSystemAudio = true
        settings.microphoneGain = 0
        settings.systemGain = 0.75
        settings.microphoneID = "test-input"
        let restored = SettingsStore(defaults: prefs)
        XCTAssertTrue(restored.recordSystemAudio)
        XCTAssertFalse(restored.recordMicrophone)
        XCTAssertEqual(restored.systemGain, 0.75)
        XCTAssertEqual(restored.microphoneGain, 0)
        XCTAssertEqual(restored.microphoneID, "test-input")
    }

    func testMixAlignmentClippingGapsAndGain() {
        let audio = ReplayAudioBuffer()
        let s = audio.system.begin(), m = audio.mic.begin()
        audio.system.append([20,40,200,400,300,500], at: 99, token: s)
        audio.mic.append([100, 200, 30_000], at: 101, token: m)
        audio.system.append([30_000, -30_000], at: 103, token: s)
        var mix = audio.snapshot(systemGain: 0.5, micGain: 0.5).mixer(start: 100)
        XCTAssertEqual(mix.read(2), [100,200,200,300])
        XCTAssertEqual(mix.read(3), [100,100,30_000,0,0,0])
        var full = audio.snapshot(systemGain: 1, micGain: 1).mixer(start: 103)
        XCTAssertEqual(full.read(1), [32767, 0])
        var solo = audio.snapshot(systemGain: 0, micGain: 1).mixer(start: 100)
        XCTAssertEqual(solo.read(2), [0,0,100,100])
    }

    func testClearEvictionAndLateCallbacks() {
        let audio = ReplayAudioBuffer()
        audio.limit(seconds: 1)
        let old = audio.mic.begin()
        audio.mic.append([50], at: 0, token: old)
        audio.mic.append([40], at: 48001, token: old)
        var mix = audio.snapshot(systemGain: 1, micGain: 1).mixer(start: 0)
        XCTAssertEqual(mix.read(1), [0,0])
        audio.clear()
        let current = audio.mic.begin()
        audio.mic.append([60], at: 48002, token: old)
        XCTAssertTrue(audio.snapshot(systemGain: 1, micGain: 1).isEmpty)
        audio.mic.append([60], at: 48002, token: current)
        XCTAssertFalse(audio.snapshot(systemGain: 1, micGain: 1).isEmpty)
        audio.mic.clear()
        XCTAssertTrue(audio.snapshot(systemGain: 1, micGain: 1).isEmpty)
    }
}

extension ReplayAudioTests {
    func testConvertAndMixIntoAACWithStaticTailAndEditedAudio() async throws {
        let video = GOPRingBuffer()
        let encoder = HardwareEncoder(configuration: EncoderConfiguration(codec: .h264, fps: 15, bitrateBps: 400_000)) {
            video.append(sampleBuffer: $0, formatGeneration: $1)
        }
        var pixel: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(nil, 320, 180, kCVPixelFormatType_32BGRA, nil, &pixel), noErr)
        for i in 0..<15 {
            try encoder.encodeSync(pixelBuffer: XCTUnwrap(pixel), presentationTimeStamp: CMTime(value: Int64(150+i), timescale: 15))
        }
        encoder.flushSync()
        encoder.invalidateSync()
        let source = try XCTUnwrap(video.snapshot(lastSeconds: 10))
        let buffer = ReplayAudioBuffer()
        let sys = AudioReceiver(buffer.system), mic = AudioReceiver(buffer.mic)
        // Host time 10–15s. Each half contains a different frequency; only audio changes after 11s.
        for i in 0..<50 {
            let hz = i < 25 ? 440.0 : 880.0
            let tone = (0..<4800).flatMap { t -> [Int16] in
                let v = Int16(12_000 * sin(2 * .pi * hz * Double(t) / 48_000))
                return [v,v]
            }
            let packet = try AudioRender.sample(tone, frame: Int64(480_000 + i * 4800))
            XCTAssertTrue((i < 25 ? sys : mic).receive(packet, hostTime: packet.presentationTimeStamp))
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let clip = try await ClipExporter().export(snapshot: source, toDirectory: dir, targetFPS: 15,
            referenceEndPTS: CMTime(value: 15, timescale: 1), audio: buffer.snapshot(systemGain: 0.5, micGain: 1), requestedSeconds: 5)
        let asset = AVURLAsset(url: clip.url)
        let audio = try await asset.loadTracks(withMediaType: .audio)
        let images = try await asset.loadTracks(withMediaType: .video)
        XCTAssertEqual(audio.count, 1)
        let track = try XCTUnwrap(audio.first)
        let formats = try await track.load(.formatDescriptions)
        XCTAssertEqual(formats.first?.mediaSubType, .init(rawValue: kAudioFormatMPEG4AAC))
        for t in [track, try XCTUnwrap(images.first)] {
            let duration = try await t.load(.timeRange).duration.seconds
            XCTAssertEqual(duration, 5, accuracy: 0.05)
        }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [AVFormatIDKey:kAudioFormatLinearPCM, AVLinearPCMBitDepthKey:16, AVLinearPCMIsFloatKey:false, AVLinearPCMIsNonInterleaved:false])
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        var peaks = [0,0]
        while let sample = output.copyNextSampleBuffer() {
            let pts = sample.presentationTimeStamp.seconds
            guard (0.5...2).contains(pts) || (3...4.5).contains(pts) else { continue }
            let data = try XCTUnwrap(sample.dataBuffer)
            var values = [Int16](repeating: 0, count: data.dataLength/2)
            let rc = values.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(data, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!) }
            XCTAssertEqual(rc, noErr)
            peaks[pts < 2.5 ? 0 : 1] = max(peaks[pts < 2.5 ? 0 : 1], Int(values.max() ?? 0))
        }
        XCTAssertEqual(reader.status, .completed)
        XCTAssertGreaterThan(peaks[0], 3500)
        XCTAssertGreaterThan(peaks[1], peaks[0] * 3 / 2)
        let edited = try await ClipEditorEngine().exportEditedClip(sourceURL: clip.url, parameters: ClipEditParameters(trimStartSeconds: 1, trimEndSeconds: 4, normalizedCropRect: ClipEditParameters.fullFrameRect, speedRate: 2, codec: .h264), overwriteOriginal: false)
        let editedTracks = try await AVURLAsset(url: edited.url).loadTracks(withMediaType: .audio)
        let editedDuration = try await XCTUnwrap(editedTracks.first).load(.timeRange).duration.seconds
        XCTAssertEqual(editedDuration, 1.5, accuracy: 0.08)
    }
}

extension ReplayAudioTests {
    // Typical SCK Float32 non-interleaved stereo and a mono USB microphone at 44.1 kHz.
    func testPlanarSystemAndResampledMicrophone() throws {
        let buffer = ReplayAudioBuffer()
        func feed(_ receiver: AudioReceiver, rate: Double, channels: UInt32) throws {
            let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: channels))
            let frames = Int(rate / 100)
            let pcm = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: UInt32(frames)))
            pcm.frameLength = UInt32(frames)
            let samples = try XCTUnwrap(pcm.floatChannelData)
            for c in 0..<Int(channels) {
                for i in 0..<frames { samples[c][i] = c == 0 ? 0.25 : -0.25 }
            }
            for k in 0..<10 {
                var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: Int32(rate)), presentationTimeStamp: CMTime(value: Int64(k), timescale: 100), decodeTimeStamp: .invalid)
                var packet: CMSampleBuffer?
                XCTAssertEqual(CMSampleBufferCreate(allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil, formatDescription: format.formatDescription, sampleCount: frames, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &packet), noErr)
                let sample = try XCTUnwrap(packet)
                XCTAssertEqual(CMSampleBufferSetDataBufferFromAudioBufferList(sample, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, bufferList: pcm.audioBufferList), noErr)
                XCTAssertEqual(CMSampleBufferSetDataReady(sample), noErr)
                XCTAssertTrue(receiver.receive(sample, hostTime: timing.presentationTimeStamp))
            }
        }
        try feed(AudioReceiver(buffer.system), rate: 48000, channels: 2)
        try feed(AudioReceiver(buffer.mic), rate: 44100, channels: 1)
        var mix = buffer.snapshot(systemGain: 1, micGain: 1).mixer(start: 100)
        let data = mix.read(4600)
        for i in stride(from: 0, to: data.count, by: 2) {
            XCTAssertEqual(Int(data[i]), 16384, accuracy: 50)
            XCTAssertEqual(Int(data[i+1]), 0, accuracy: 50)
            if abs(Int(data[i])-16384) > 50 { break }
        }
    }
}
