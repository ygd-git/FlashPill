import CoreMedia
import CoreVideo
import Foundation
import os
import VideoToolbox

public struct EncoderConfiguration: Equatable, Sendable {
    public let codec: VideoCodecOption
    public let fps: Int
    public let bitrateBps: Int
    public let keyFrameIntervalSeconds: Double

    public init(
        codec: VideoCodecOption = .hevc,
        fps: Int = 15,
        bitrateBps: Int = 2_500_000,
        keyFrameIntervalSeconds: Double = 2.0
    ) {
        self.codec = codec
        self.fps = max(1, fps)
        self.bitrateBps = max(500_000, bitrateBps)
        self.keyFrameIntervalSeconds = max(0.5, keyFrameIntervalSeconds)
    }
}

public enum HardwareEncoderError: LocalizedError {
    case sessionCreationFailed(OSStatus)
    case encodeFailed(OSStatus)

    public var errorDescription: String? {
        switch self {
        case .sessionCreationFailed(let status):
            return "创建硬件视频编码器失败 (OSStatus: \(status))"
        case .encodeFailed(let status):
            return "视频帧编码失败 (OSStatus: \(status))"
        }
    }
}

/// Low-overhead hardware-accelerated VideoToolbox encoder (Apple Silicon Media Engine).
/// Submits frames directly on the capture sample queue (zero cross-queue CVPixelBuffer retention)
/// with MaximizePowerEfficiency + PrioritizeEncodingSpeedOverQuality enabled so background
/// recording never stalls WindowServer or foreground UI responsiveness.
public final class HardwareEncoder: @unchecked Sendable {
    private final class CallbackBox {
        let generation: Int
        let onEncoded: (CMSampleBuffer, Int) -> Void

        init(generation: Int, onEncoded: @escaping (CMSampleBuffer, Int) -> Void) {
            self.generation = generation
            self.onEncoded = onEncoded
        }
    }

    private let lock = NSRecursiveLock()
    private let onEncoded: (CMSampleBuffer, Int) -> Void

    private var configuration: EncoderConfiguration
    private var session: VTCompressionSession?
    private var callbackBoxPtr: UnsafeMutableRawPointer?
    private var currentWidth: Int = 0
    private var currentHeight: Int = 0
    private var formatGeneration: Int = 0
    private var needsForceKeyFrame: Bool = true

    public init(
        configuration: EncoderConfiguration = EncoderConfiguration(),
        onEncoded: @escaping (CMSampleBuffer, Int) -> Void
    ) {
        self.configuration = configuration
        self.onEncoded = onEncoded
    }

    deinit {
        invalidateSync()
    }

    public func updateConfiguration(_ newConfig: EncoderConfiguration) {
        lock.lock()
        defer { lock.unlock() }
        guard configuration != newConfig else { return }
        configuration = newConfig
        teardownSessionLocked(flush: false)
    }

    /// Directly submits a CVPixelBuffer to VideoToolbox hardware on the caller's serial queue.
    /// Drops the frame gracefully if the encoder is momentarily reconfiguring instead of queuing IOSurfaces.
    public func encode(
        pixelBuffer: CVPixelBuffer,
        presentationTimeStamp: CMTime,
        duration: CMTime = .invalid
    ) {
        guard lock.try() else {
            // Reconfiguration/teardown in progress; drop frame to avoid holding WindowServer IOSurface
            return
        }
        defer { lock.unlock() }
        try? encodeLockedThrowing(
            pixelBuffer: pixelBuffer,
            presentationTimeStamp: presentationTimeStamp,
            duration: duration
        )
    }

    /// Synchronous throwing encode helper for deterministic unit tests.
    public func encodeSync(
        pixelBuffer: CVPixelBuffer,
        presentationTimeStamp: CMTime,
        duration: CMTime = .invalid
    ) throws {
        lock.lock()
        defer { lock.unlock() }
        try encodeLockedThrowing(
            pixelBuffer: pixelBuffer,
            presentationTimeStamp: presentationTimeStamp,
            duration: duration
        )
    }

    /// Flushes all pending frames currently in the hardware pipeline.
    public func flushSync() {
        lock.lock()
        let activeSession = session
        lock.unlock()
        if let activeSession {
            VTCompressionSessionCompleteFrames(activeSession, untilPresentationTimeStamp: .invalid)
        }
    }

    /// Tears down the compression session and releases callback context safely.
    public func invalidate() {
        invalidateSync()
    }

    public func invalidateSync() {
        lock.lock()
        defer { lock.unlock() }
        teardownSessionLocked(flush: false)
    }

    private func encodeLockedThrowing(
        pixelBuffer: CVPixelBuffer,
        presentationTimeStamp: CMTime,
        duration: CMTime
    ) throws {
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        guard width > 0 && height > 0 else { return }

        if session == nil || width != currentWidth || height != currentHeight {
            try recreateSessionLocked(width: width, height: height)
        }

        guard let session else { return }

        var frameProperties: CFDictionary?
        if needsForceKeyFrame {
            frameProperties = [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary
            needsForceKeyFrame = false
        }

        var flags = VTEncodeInfoFlags()
        let status = VTCompressionSessionEncodeFrame(
            session,
            imageBuffer: pixelBuffer,
            presentationTimeStamp: presentationTimeStamp,
            duration: duration,
            frameProperties: frameProperties,
            sourceFrameRefcon: nil,
            infoFlagsOut: &flags
        )

        if status != noErr {
            teardownSessionLocked(flush: false)
            throw HardwareEncoderError.encodeFailed(status)
        }
    }

    private func recreateSessionLocked(width: Int, height: Int) throws {
        teardownSessionLocked(flush: true)

        formatGeneration += 1
        let gen = formatGeneration

        let box = CallbackBox(generation: gen, onEncoded: onEncoded)
        let boxPtr = Unmanaged.passRetained(box).toOpaque()

        let encoderSpec: [CFString: Any] = [
            kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: true,
            kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: false
        ]

        let outputCallback: VTCompressionOutputCallback = { refCon, _, status, infoFlags, sampleBuffer in
            guard status == noErr,
                  let refCon,
                  let sampleBuffer,
                  !infoFlags.contains(.frameDropped) else {
                return
            }
            let box = Unmanaged<CallbackBox>.fromOpaque(refCon).takeUnretainedValue()
            box.onEncoded(sampleBuffer, box.generation)
        }

        var createdSession: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: Int32(width),
            height: Int32(height),
            codecType: configuration.codec.cmCodecType,
            encoderSpecification: encoderSpec as CFDictionary,
            imageBufferAttributes: nil,
            compressedDataAllocator: nil,
            outputCallback: outputCallback,
            refcon: boxPtr,
            compressionSessionOut: &createdSession
        )

        guard status == noErr, let session = createdSession else {
            Unmanaged<CallbackBox>.fromOpaque(boxPtr).release()
            throw HardwareEncoderError.sessionCreationFailed(status)
        }

        // Low-impact background hardware encoding: never starve foreground UI or WindowServer
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaximizePowerEfficiency, value: kCFBooleanTrue)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality, value: kCFBooleanTrue)

        // CRITICAL: Disable B-frames so PTS == DTS and GOP slicing/remuxing is deterministic
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(
            session,
            key: kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration,
            value: configuration.keyFrameIntervalSeconds as CFNumber
        )
        VTSessionSetProperty(
            session,
            key: kVTCompressionPropertyKey_MaxKeyFrameInterval,
            value: max(1, Int(Double(configuration.fps) * configuration.keyFrameIntervalSeconds)) as CFNumber
        )
        VTSessionSetProperty(
            session,
            key: kVTCompressionPropertyKey_ExpectedFrameRate,
            value: configuration.fps as CFNumber
        )
        VTSessionSetProperty(
            session,
            key: kVTCompressionPropertyKey_AverageBitRate,
            value: configuration.bitrateBps as CFNumber
        )

        let maxBytesPerSec = Int(Double(configuration.bitrateBps / 8) * 1.5)
        let dataRateLimits: [NSNumber] = [NSNumber(value: maxBytesPerSec), NSNumber(value: 1.0)]
        VTSessionSetProperty(
            session,
            key: kVTCompressionPropertyKey_DataRateLimits,
            value: dataRateLimits as CFArray
        )

        switch configuration.codec {
        case .hevc:
            VTSessionSetProperty(
                session,
                key: kVTCompressionPropertyKey_ProfileLevel,
                value: kVTProfileLevel_HEVC_Main_AutoLevel
            )
        case .h264:
            VTSessionSetProperty(
                session,
                key: kVTCompressionPropertyKey_ProfileLevel,
                value: kVTProfileLevel_H264_High_AutoLevel
            )
        }

        VTCompressionSessionPrepareToEncodeFrames(session)

        self.session = session
        self.callbackBoxPtr = boxPtr
        self.currentWidth = width
        self.currentHeight = height
        self.needsForceKeyFrame = true
    }

    private func teardownSessionLocked(flush: Bool) {
        if let session {
            if flush {
                VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
            }
            VTCompressionSessionInvalidate(session)
            self.session = nil
        }
        if let ptr = callbackBoxPtr {
            Unmanaged<CallbackBox>.fromOpaque(ptr).release()
            self.callbackBoxPtr = nil
        }
        currentWidth = 0
        currentHeight = 0
        needsForceKeyFrame = true
    }
}
