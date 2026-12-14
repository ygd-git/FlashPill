import CoreMedia
import Foundation
import os

/// Thread-safe, zero-disk-write compressed GOP ring buffer.
/// Stores hardware-encoded CMSampleBuffers grouped by IDR keyframes so
/// snapshots can be taken in <1ms and remuxed without re-encoding.
public final class GOPRingBuffer: @unchecked Sendable {
    private struct EncodedFrame {
        let sampleBuffer: CMSampleBuffer
        let pts: CMTime
        let isKeyFrame: Bool
        let byteSize: Int
    }

    private struct GOPChunk {
        let formatGeneration: Int
        let formatDescription: CMFormatDescription
        let startPTS: CMTime
        var endPTS: CMTime
        var frames: [EncodedFrame]
        var totalBytes: Int
    }

    private struct State {
        var maxDurationSeconds: Double
        var maxBytes: Int
        var gops: [GOPChunk] = []
        var totalBytes: Int = 0
        var totalFrames: Int = 0
    }

    private let lock: OSAllocatedUnfairLock<State>

    public init(maxDurationSeconds: Double = 60, maxBytes: Int = 180 * 1024 * 1024) {
        self.lock = OSAllocatedUnfairLock(
            initialState: State(
                maxDurationSeconds: max(5, maxDurationSeconds),
                maxBytes: max(8 * 1024 * 1024, maxBytes)
            )
        )
    }

    public func updateLimits(maxDurationSeconds: Double, maxBytes: Int) {
        lock.withLock { state in
            state.maxDurationSeconds = max(5, maxDurationSeconds)
            state.maxBytes = max(8 * 1024 * 1024, maxBytes)
            Self.evictIfNeeded(&state)
        }
    }

    /// Appends one encoded sample buffer from VideoToolbox.
    /// Drops non-keyframes until an IDR keyframe arrives so the buffer always begins cleanly.
    public func append(sampleBuffer: CMSampleBuffer, formatGeneration: Int) {
        guard CMSampleBufferDataIsReady(sampleBuffer),
              let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer) else {
            return
        }

        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard pts.isValid && pts.isNumeric else { return }

        let byteSize = max(0, CMSampleBufferGetTotalSampleSize(sampleBuffer))
        guard byteSize > 0 else { return }

        let isKey = Self.isSyncFrame(sampleBuffer)
        let frame = EncodedFrame(
            sampleBuffer: sampleBuffer,
            pts: pts,
            isKeyFrame: isKey,
            byteSize: byteSize
        )

        lock.withLock { state in
            if isKey {
                let chunk = GOPChunk(
                    formatGeneration: formatGeneration,
                    formatDescription: formatDesc,
                    startPTS: pts,
                    endPTS: pts,
                    frames: [frame],
                    totalBytes: byteSize
                )
                state.gops.append(chunk)
                state.totalBytes += byteSize
                state.totalFrames += 1
            } else {
                guard !state.gops.isEmpty else {
                    // Wait for first IDR keyframe
                    return
                }
                let lastIdx = state.gops.count - 1
                guard state.gops[lastIdx].formatGeneration == formatGeneration else {
                    // Format changed; drop delta frames until new IDR keyframe arrives
                    return
                }
                // Guard against non-monotonic timestamps across clock resets
                if pts < state.gops[lastIdx].endPTS {
                    return
                }
                state.gops[lastIdx].frames.append(frame)
                state.gops[lastIdx].endPTS = pts
                state.gops[lastIdx].totalBytes += byteSize
                state.totalBytes += byteSize
                state.totalFrames += 1
            }

            Self.evictIfNeeded(&state)
        }
    }

    /// Immediately wipes all buffered video frames (used on lock, sleep, pause, quit).
    public func clear() {
        lock.withLock { state in
            state.gops.removeAll(keepingCapacity: false)
            state.totalBytes = 0
            state.totalFrames = 0
        }
    }

    /// Lightweight stats snapshot for HUD/menu bar polling (~1Hz).
    public func stats(referenceNowPTS: CMTime? = nil) -> BufferStats {
        lock.withLock { state in
            guard let firstGOP = state.gops.first, let lastGOP = state.gops.last else {
                return BufferStats(
                    bufferedSeconds: 0,
                    maxSeconds: state.maxDurationSeconds,
                    memoryBytes: 0,
                    frameCount: 0,
                    gopCount: 0,
                    oldestPTS: nil,
                    latestPTS: nil
                )
            }

            // Use the contiguous latest formatGeneration span so HUD matches actual saveable span
            let latestGen = lastGOP.formatGeneration
            let oldestSameGen = state.gops.first(where: { $0.formatGeneration == latestGen }) ?? firstGOP
            let endPTS: CMTime
            if let ref = referenceNowPTS, ref.isValid, ref > lastGOP.endPTS {
                endPTS = ref
            } else {
                endPTS = lastGOP.endPTS
            }

            let span = max(0, (endPTS - oldestSameGen.startPTS).seconds)
            let clampedSpan = min(span, state.maxDurationSeconds)

            return BufferStats(
                bufferedSeconds: clampedSpan,
                maxSeconds: state.maxDurationSeconds,
                memoryBytes: state.totalBytes,
                frameCount: state.totalFrames,
                gopCount: state.gops.count,
                oldestPTS: oldestSameGen.startPTS,
                latestPTS: lastGOP.endPTS
            )
        }
    }

    /// Takes a fast (<1ms) shallow snapshot of compressed frames covering the last `requestedSeconds`.
    /// Always starts on an IDR keyframe and keeps a uniform formatGeneration for clean passthrough muxing.
    public func snapshot(lastSeconds requestedSeconds: Double, referenceNowPTS: CMTime? = nil) -> BufferSnapshot? {
        lock.withLock { state in
            guard let lastGOP = state.gops.last else { return nil }

            let targetGeneration = lastGOP.formatGeneration
            let formatDescription = lastGOP.formatDescription

            // Collect contiguous tail GOPs belonging to the latest format generation
            var tailGOPs: [GOPChunk] = []
            for gop in state.gops.reversed() {
                if gop.formatGeneration == targetGeneration {
                    tailGOPs.append(gop)
                } else {
                    break
                }
            }
            tailGOPs.reverse()
            guard !tailGOPs.isEmpty else { return nil }

            let latestPTS = lastGOP.endPTS
            let anchorEndPTS: CMTime
            if let ref = referenceNowPTS, ref.isValid, ref > latestPTS {
                anchorEndPTS = ref
            } else {
                anchorEndPTS = latestPTS
            }

            let clampedRequest = max(1.0, requestedSeconds)
            let desiredStartPTS = anchorEndPTS - CMTime(seconds: clampedRequest, preferredTimescale: 600)

            // Find the latest GOP whose startPTS <= desiredStartPTS so we cover at least requestedSeconds
            var startIndex = 0
            for idx in stride(from: tailGOPs.count - 1, through: 0, by: -1) {
                startIndex = idx
                if tailGOPs[idx].startPTS <= desiredStartPTS {
                    break
                }
            }

            var samples: [CMSampleBuffer] = []
            var estimatedCount = 0
            for idx in startIndex..<tailGOPs.count {
                estimatedCount += tailGOPs[idx].frames.count
            }
            samples.reserveCapacity(estimatedCount)

            for idx in startIndex..<tailGOPs.count {
                for frame in tailGOPs[idx].frames {
                    samples.append(frame.sampleBuffer)
                }
            }

            guard let firstSample = samples.first, let lastSample = samples.last else {
                return nil
            }

            let firstPTS = CMSampleBufferGetPresentationTimeStamp(firstSample)
            let finalPTS = CMSampleBufferGetPresentationTimeStamp(lastSample)
            let duration = max(0.033, (finalPTS - firstPTS).seconds)

            return BufferSnapshot(
                samples: samples,
                formatDescription: formatDescription,
                durationSeconds: duration,
                firstPTS: firstPTS,
                lastPTS: finalPTS
            )
        }
    }

    public static func isSyncFrame(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[CFString: Any]],
              let first = attachments.first else {
            return true
        }
        let notSync = (first[kCMSampleAttachmentKey_NotSync] as? Bool) ?? false
        return !notSync
    }

    private static func evictIfNeeded(_ state: inout State) {
        guard let newestPTS = state.gops.last?.endPTS else { return }

        // Keep at least 1 GOP in memory unless a single GOP exceeds memory cap alone
        while state.gops.count > 1 {
            let secondGOPStart = state.gops[1].startPTS
            let spanIfDropped = (newestPTS - secondGOPStart).seconds
            let exceedsDuration = spanIfDropped >= state.maxDurationSeconds
            let exceedsMemory = state.totalBytes > state.maxBytes

            if exceedsDuration || exceedsMemory {
                let removed = state.gops.removeFirst()
                state.totalBytes -= removed.totalBytes
                state.totalFrames -= removed.frames.count
            } else {
                break
            }
        }
    }
}
