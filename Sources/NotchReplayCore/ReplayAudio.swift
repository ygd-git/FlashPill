@preconcurrency import AVFoundation
import os

// Source clock: host time, quantized to the nearest 48 kHz audio frame.
struct PCMBlock: Sendable {
    let start: Int64
    let samples: [Int16]
    let channels: Int
    var end: Int64 { start + Int64(samples.count / channels) }
}

public final class AudioLane: Sendable {
    private struct State {
        var epoch = 0
        var blocks = ArraySlice<PCMBlock>()
        var limit: Int64 = 60 * 48_000
        mutating func evict() {
            guard let last = blocks.last else { return }
            let edge = last.end - limit
            while let first = blocks.first, first.end <= edge { blocks.removeFirst() }
            // ArraySlice holds discarded elements until the backing array is released.
            if blocks.startIndex >= max(128, blocks.count / 10) { blocks = ArraySlice(Array(blocks)) }
        }
    }
    private let state = OSAllocatedUnfairLock(initialState: State())
    let channels: Int
    init(channels: Int) { self.channels = channels }
    // A new producer invalidates outstanding callbacks without losing recent sound on a video restart.
    func begin() -> Int { state.withLock { $0.epoch &+= 1; return $0.epoch } }
    public func clear() { state.withLock { $0.epoch &+= 1; $0.blocks = [] } }
    func limit(_ frames: Int64) { state.withLock { $0.limit = frames; $0.evict() } }
    func append(_ data: [Int16], at start: Int64, token: Int) {
        guard !data.isEmpty, data.count % channels == 0, data.count <= channels * 48_000 else { return }
        state.withLock { s in
            guard token == s.epoch else { return }
            var frame = start
            if let prev = s.blocks.last {
                guard start > prev.start else { return }
                // Reject stale blocks; tiny clock jitter shouldn't create clicks or double audio.
                if data.count >= 64 && abs(start - prev.end) <= 2 { frame = prev.end }
                if frame < prev.end {
                    let skip = Int(prev.end - frame) * channels
                    guard skip < data.count else { return }
                    s.blocks.append(PCMBlock(start: prev.end, samples: Array(data.dropFirst(skip)), channels: channels))
                    s.evict()
                    return
                }
            }
            s.blocks.append(PCMBlock(start: frame, samples: data, channels: channels))
            s.evict()
        }
    }
    fileprivate func capture(gain: Double) -> AudioCursor {
        state.withLock { AudioCursor(blocks: gain > 0 ? $0.blocks : [], gain: Float(min(1,max(0,gain)))) }
    }
}

public final class ReplayAudioBuffer: Sendable {
    public let system = AudioLane(channels: 2)
    public let mic = AudioLane(channels: 1)
    public init() {}
    public func clear() { system.clear(); mic.clear() }
    public func limit(seconds: Double) {
        let frames = Int64(min(300,max(1,seconds)) * 48_000)
        system.limit(frames); mic.limit(frames)
    }
    public func snapshot(systemGain: Double, micGain: Double) -> AudioSnapshot {
        AudioSnapshot(system: system.capture(gain: systemGain), mic: mic.capture(gain: micGain))
    }
}

// Each converter belongs to one capture output on one serial queue. Never retain system sample buffers.
public final class AudioReceiver {
    private let lane: AudioLane
    private let token: Int
    private let format: AVAudioFormat
    private var converter: AVAudioConverter?
    public init(_ lane: AudioLane) {
        self.lane = lane
        token = lane.begin()
        format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000,
                               channels: AVAudioChannelCount(lane.channels), interleaved: true)!
    }
    @discardableResult public func receive(_ sample: CMSampleBuffer, hostTime: CMTime) -> Bool {
        let count = sample.numSamples
        guard hostTime.isNumeric, count > 0, count <= 192_000,
              let desc = sample.formatDescription,
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc),
              asbd.pointee.mFormatID == kAudioFormatLinearPCM,
              let source = AVAudioFormat(streamDescription: asbd), source.sampleRate > 0,
              let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(count)) else { return false }
        input.frameLength = input.frameCapacity
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(count), into: input.mutableAudioBufferList) == noErr else { return false }
        if converter?.inputFormat != source {
            converter = AVAudioConverter(from: source, to: format)
            converter?.primeMethod = .none
        }
        let capacity = ceil(Double(count) * 48_000 / source.sampleRate) + 128
        guard let converter, capacity <= 48_128,
              let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(capacity)) else { return false }
        var sent = false
        let status = converter.convert(to: out, error: nil) { _, flag in
            guard !sent else { flag.pointee = .noDataNow; return nil }
            flag.pointee = .haveData
            sent = true
            return input
        }
        guard status != .error, out.frameLength > 0, let data = out.int16ChannelData else { return false }
        let pcm = Array(UnsafeBufferPointer(start: data[0], count: Int(out.frameLength) * lane.channels))
        lane.append(pcm, at: hostTime.convertScale(48_000, method: .roundHalfAwayFromZero).value, token: token)
        return true
    }
}

struct AudioCursor: Sendable {
    var blocks: ArraySlice<PCMBlock>
    let gain: Float
    mutating func add(to out: inout [Float], start: Int64, end: Int64) {
        while let b = blocks.first, b.start < end {
            let lo = max(b.start,start), hi = min(b.end,end)
            if lo < hi {
                var src = Int(lo-b.start) * b.channels
                var dst = Int(lo-start) * 2
                for _ in lo..<hi {
                    out[dst] += Float(b.samples[src]) * gain
                    out[dst+1] += Float(b.samples[src+b.channels-1]) * gain
                    dst += 2; src += b.channels
                }
            }
            if b.end > end { break }
            blocks.removeFirst()
        }
    }
}

public struct AudioSnapshot: Sendable {
    let system: AudioCursor
    let mic: AudioCursor
    public var isEmpty: Bool { system.blocks.isEmpty && mic.blocks.isEmpty }
    func mixer(start: Int64) -> AudioMixer { AudioMixer(system: system, mic: mic, position: start) }
}

struct AudioMixer {
    var system: AudioCursor
    var mic: AudioCursor
    var position: Int64
    mutating func read(_ count: Int) -> [Int16] {
        let end = position + Int64(count)
        var out = [Float](repeating: 0, count: count * 2)
        system.add(to: &out, start: position, end: end)
        mic.add(to: &out, start: position, end: end)
        position = end
        return out.map { Int16(clamping: Int($0.rounded())) }
    }
}

// Stream PCM into the writer in small blocks. Memory does not grow with the length of the export.
struct AudioRender {
    static let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000, channels: 2, interleaved: true)!
    private var mix: AudioMixer
    private let frames: Int64
    private var cursor: Int64 = 0
    init(snapshot: AudioSnapshot, firstPTS: CMTime, duration: CMTime) {
        mix = snapshot.mixer(start: firstPTS.convertScale(48_000, method: .roundHalfAwayFromZero).value)
        frames = duration.convertScale(48_000, method: .roundHalfAwayFromZero).value
    }
    mutating func next() throws -> CMSampleBuffer? {
        guard cursor < frames else { return nil }
        let count = Int(min(4096, frames - cursor))
        let pcm = mix.read(count)
        let sample = try Self.sample(pcm, frame: cursor)
        cursor += Int64(count)
        return sample
    }
    static func sample(_ pcm: [Int16], frame: Int64) throws -> CMSampleBuffer {
        let bytes = pcm.count * 2
        var block: CMBlockBuffer?
        var status = CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes,
            blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: bytes, flags: 0, blockBufferOut: &block)
        guard status == noErr, let block else { throw ClipExporterError.audioBuffer(status) }
        status = pcm.withUnsafeBytes { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes) }
        guard status == noErr else { throw ClipExporterError.audioBuffer(status) }
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 48_000),
            presentationTimeStamp: CMTime(value: frame, timescale: 48_000), decodeTimeStamp: .invalid)
        var size = 4
        var sample: CMSampleBuffer?
        status = CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format.formatDescription,
            sampleCount: pcm.count / 2, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample)
        guard status == noErr, let sample else { throw ClipExporterError.audioBuffer(status) }
        return sample
    }
}
