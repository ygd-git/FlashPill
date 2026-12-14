@preconcurrency import AVFoundation
@preconcurrency import CoreMedia
import Foundation

private struct SendableSampleList: @unchecked Sendable {
    let items: [CMSampleBuffer]
}

public enum ClipExporterError: LocalizedError {
    case emptySnapshot
    case audioBuffer(OSStatus)
    case writerStartFailed(Error?)
    case retimingFailed(OSStatus)
    case writerFailed(Error?)

    public var errorDescription: String? {
        switch self {
        case .audioBuffer(let code):
            return "准备混音数据失败 (OSStatus: \(code))"
        case .emptySnapshot:
            return "缓冲区暂无可保存的画面"
        case .writerStartFailed(let err):
            return "无法初始化 MP4 写入器：\(err?.localizedDescription ?? "未知错误")"
        case .retimingFailed(let status):
            return "调整视频时间戳失败 (OSStatus: \(status))"
        case .writerFailed(let err):
            return "保存视频失败：\(err?.localizedDescription ?? "未知错误")"
        }
    }
}

/// Remux compressed video without re-encoding; mix optional PCM sources into one AAC track.
public final class ClipExporter: Sendable {
    private static let filenameFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        return formatter
    }()

    public init() {}

    public func export(
        snapshot: BufferSnapshot,
        toDirectory directoryURL: URL,
        targetFPS: Int = 30,
        referenceEndPTS: CMTime? = nil,
        audio: AudioSnapshot? = nil,
        requestedSeconds: Double? = nil
    ) async throws -> SavedClip {
        guard !snapshot.samples.isEmpty else {
            throw ClipExporterError.emptySnapshot
        }

        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)

        let now = Date()
        let baseName = "FlashPill_\(Self.filenameFormatter.string(from: now))"
        let finalURL = Self.uniqueOutputURL(in: directoryURL, baseName: baseName, ext: "mp4")
        let tempURL = directoryURL.appendingPathComponent(".\(baseName)_\(UUID().uuidString.prefix(6)).tmp.mp4")

        do {
            let exportedDuration = try await writePassthroughMP4(
                snapshot: snapshot,
                outputURL: tempURL,
                targetFPS: targetFPS,
                referenceEndPTS: referenceEndPTS,
                audio: audio, requestedSeconds: requestedSeconds
            )

            try FileManager.default.moveItem(at: tempURL, to: finalURL)

            let attrs = try FileManager.default.attributesOfItem(atPath: finalURL.path)
            let fileSize = (attrs[.size] as? NSNumber)?.int64Value ?? 0

            return SavedClip(
                url: finalURL,
                createdAt: now,
                durationSeconds: exportedDuration,
                fileSizeBytes: fileSize
            )
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            throw error
        }
    }

    private func writePassthroughMP4(
        snapshot: BufferSnapshot,
        outputURL: URL,
        targetFPS: Int,
        referenceEndPTS: CMTime?,
        audio: AudioSnapshot?, requestedSeconds: Double?
    ) async throws -> Double {
        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true

        // outputSettings: nil => Passthrough remux, zero re-encoding
        let videoInput = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: nil,
            sourceFormatHint: snapshot.formatDescription
        )
        videoInput.expectsMediaDataInRealTime = false

        guard writer.canAdd(videoInput) else {
            throw ClipExporterError.writerStartFailed(writer.error)
        }
        writer.add(videoInput)

        let sound = audio.flatMap { $0.isEmpty ? nil : $0 }
        var start = snapshot.firstPTS
        // A static desktop may not deliver new frames for minutes. Keep the last GOP for decoding,
        // but collapse its old preroll rather than padding the export with minutes of silence.
        if sound != nil, let end = referenceEndPTS, end.isNumeric {
            let earliest = end - CMTime(seconds: min(300, max(1, requestedSeconds ?? 300)) + 2, preferredTimescale: 600)
            start = max(start, earliest)
        }
        let video = SendableSampleList(items: try retimeSamples(snapshot.samples, firstPTS: start,
            targetFPS: targetFPS, referenceEndPTS: referenceEndPTS, holdForAudio: sound != nil))
        guard let last = video.items.last else { throw ClipExporterError.emptySnapshot }
        let duration = last.presentationTimeStamp + last.duration
        var audioInput: AVAssetWriterInput?
        if sound != nil {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 128_000
            ], sourceFormatHint: AudioRender.format.formatDescription)
            input.expectsMediaDataInRealTime = false
            guard writer.canAdd(input) else { throw ClipExporterError.writerStartFailed(writer.error) }
            writer.add(input)
            audioInput = input
        }
        guard writer.startWriting() else { throw ClipExporterError.writerStartFailed(writer.error) }
        writer.startSession(atSourceTime: .zero)
        let queue = DispatchQueue(label: "com.notchreplay.exporter.write", qos: .utility)
        // Both inputs must be drained independently: waiting for video first can deadlock AVAssetWriter.
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            var remaining = audioInput == nil ? 1 : 2
            func pump(_ input: AVAssetWriterInput, next: @escaping () throws -> CMSampleBuffer?) {
                var done = false
                input.requestMediaDataWhenReady(on: queue) {
                    while remaining > 0 && !done && input.isReadyForMoreMediaData {
                        do {
                            guard let sample = try autoreleasepool(invoking: next) else {
                                done = true
                                input.markAsFinished()
                                remaining -= 1
                                if remaining == 0 { continuation.resume() }
                                return
                            }
                            guard input.append(sample) else { throw ClipExporterError.writerFailed(writer.error) }
                        } catch {
                            remaining = 0
                            writer.cancelWriting()
                            continuation.resume(throwing: error)
                            return
                        }
                    }
                }
            }
            var index = 0
            pump(videoInput) {
                guard index < video.items.count else { return nil }
                defer { index += 1 }
                return video.items[index]
            }
            if let audioInput, let sound {
                var render = AudioRender(snapshot: sound, firstPTS: start, duration: duration)
                pump(audioInput) { try render.next() }
            }
        }
        if sound != nil { writer.endSession(atSourceTime: duration) }
        await writer.finishWriting()
        guard writer.status == .completed else { throw ClipExporterError.writerFailed(writer.error) }
        return max(0.1, duration.seconds)
    }

    /// Shifts all sample timestamps to start cleanly at 0.0s without copying compressed payload bytes.
    private func retimeSamples(
        _ samples: [CMSampleBuffer],
        firstPTS: CMTime,
        targetFPS: Int,
        referenceEndPTS: CMTime?,
        holdForAudio: Bool
    ) throws -> [CMSampleBuffer] {
        let defaultFrameDuration = CMTime(value: 1, timescale: CMTimeScale(max(1, targetFPS)))
        var result: [CMSampleBuffer] = []
        result.reserveCapacity(samples.count)

        var lastEmittedPTS = CMTime(value: -1, timescale: 600)

        for i in 0..<samples.count {
            let sample = samples[i]
            let rawPTS = CMSampleBufferGetPresentationTimeStamp(sample)
            var shiftedPTS = CMTimeSubtract(rawPTS, firstPTS)
            if shiftedPTS < .zero {
                shiftedPTS = .zero
            }
            if shiftedPTS <= lastEmittedPTS {
                shiftedPTS = CMTimeAdd(lastEmittedPTS, CMTime(value: 1, timescale: 600))
            }

            let duration: CMTime
            if i + 1 < samples.count {
                let nextRawPTS = CMSampleBufferGetPresentationTimeStamp(samples[i + 1])
                let delta = CMTimeSubtract(CMTimeSubtract(nextRawPTS, firstPTS), shiftedPTS)
                duration = (delta.isValid && delta > .zero) ? delta : defaultFrameDuration
            } else if let refEnd = referenceEndPTS, refEnd.isValid, refEnd > rawPTS {
                // Keep static pictures visible through the end of the recorded audio.
                let heldSeconds = min(holdForAudio ? 302.0 : 3.0, max(defaultFrameDuration.seconds, (refEnd - firstPTS - shiftedPTS).seconds))
                duration = CMTime(seconds: heldSeconds, preferredTimescale: 600)
            } else {
                let origDuration = CMSampleBufferGetDuration(sample)
                duration = (origDuration.isValid && origDuration.isNumeric && origDuration > .zero)
                    ? origDuration
                    : defaultFrameDuration
            }

            var timing = CMSampleTimingInfo(
                duration: duration,
                presentationTimeStamp: shiftedPTS,
                decodeTimeStamp: .invalid
            )

            var copied: CMSampleBuffer?
            let status = CMSampleBufferCreateCopyWithNewTiming(
                allocator: kCFAllocatorDefault,
                sampleBuffer: sample,
                sampleTimingEntryCount: 1,
                sampleTimingArray: &timing,
                sampleBufferOut: &copied
            )

            guard status == noErr, let copied else {
                throw ClipExporterError.retimingFailed(status)
            }

            lastEmittedPTS = shiftedPTS
            result.append(copied)
        }

        return result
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
