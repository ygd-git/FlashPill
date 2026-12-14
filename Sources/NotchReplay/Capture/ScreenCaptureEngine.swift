import AppKit
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import FlashPillCore
import ScreenCaptureKit

enum ScreenCaptureEngineError: LocalizedError {
    case permissionDenied
    case noDisplayAvailable

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "未获得屏幕录制权限，请在系统设置中授权 FlashPill"
        case .noDisplayAvailable:
            return "未检测到可录制的显示器"
        }
    }
}

/// Manages ScreenCaptureKit (SCStream) capture tuned for minimal WindowServer impact:
/// - Empty excludingWindows list so SkyLight/WindowServer uses the zero-recomposite direct framebuffer path
/// - Compact queueDepth (3) to reduce wired GPU IOSurface footprint on 16GB Macs
/// - Direct synchronous handoff to VideoToolbox inside autoreleasepool + minimum-interval throttling
final class ScreenCaptureEngine: NSObject, @unchecked Sendable {
    private let sampleQueue = DispatchQueue(label: "com.notchreplay.capture.samples", qos: .utility)
    private let encoder: HardwareEncoder
    private let onStreamError: @Sendable (Error) -> Void

    private let soundQueue = DispatchQueue(label: "com.notchreplay.system-sound", qos: .utility)
    @MainActor private var soundOutput: SystemSoundOutput?
    @MainActor private var generation = 0
    @MainActor private var stream: SCStream?
    @MainActor private(set) var activeDisplayID: CGDirectDisplayID?
    private var minFrameIntervalSec: Double = 1.0 / 15.0
    private var lastSubmittedPTS: CMTime = .invalid

    init(
        encoder: HardwareEncoder,
        onStreamError: @escaping @Sendable (Error) -> Void
    ) {
        self.encoder = encoder
        self.onStreamError = onStreamError
        super.init()
    }

    static func hasPermission() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    @discardableResult
    static func requestPermission() -> Bool {
        CGRequestScreenCaptureAccess()
    }

    @MainActor func start(
        fps: Int,
        resolutionCap: ResolutionCap,
        preferredDisplayID: CGDirectDisplayID? = nil,
        systemAudio: AudioLane? = nil,
        onSoundFailure: @escaping @Sendable () -> Void = {}
    ) async throws {
        generation &+= 1
        let ticket = generation
        await stopCurrent()
        guard ticket == generation else { throw CancellationError() }

        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            if !Self.hasPermission() {
                throw ScreenCaptureEngineError.permissionDenied
            }
            throw error
        }

        guard !content.displays.isEmpty else {
            throw ScreenCaptureEngineError.noDisplayAvailable
        }

        let targetDisplay = Self.selectDisplay(from: content.displays, preferredID: preferredDisplayID)

        // CRITICAL PERFORMANCE OPTIMIZATION:
        // Passing an empty excludingWindows list lets WindowServer tap the display framebuffer directly
        // instead of re-compositing the entire 4K desktop offscreen on every captured frame.
        // Own HUD window hides itself via NSWindow.sharingType = .none.
        let filter = SCContentFilter(display: targetDisplay, excludingWindows: [])

        guard ticket == generation else { throw CancellationError() }
        let scaleFactor = Self.backingScaleFactor(for: targetDisplay.displayID)
        let nativePixelWidth = Int((Double(targetDisplay.width) * scaleFactor).rounded())
        let nativePixelHeight = Int((Double(targetDisplay.height) * scaleFactor).rounded())
        let (targetWidth, targetHeight) = resolutionCap.targetDimensions(
            sourceWidth: nativePixelWidth,
            sourceHeight: nativePixelHeight
        )

        let clampedFPS = max(1, fps)
        let config = SCStreamConfiguration()
        config.width = targetWidth
        config.height = targetHeight
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(clampedFPS))
        config.queueDepth = 3
        config.showsCursor = true
        config.capturesAudio = systemAudio != nil
        if systemAudio != nil {
            config.sampleRate = 48_000
            config.channelCount = 2
            config.excludesCurrentProcessAudio = true
        }
        config.scalesToFit = true

        sampleQueue.sync {
            // Slight 90% tolerance so nominal fps frames aren't accidentally dropped while bursts are capped
            self.minFrameIntervalSec = (1.0 / Double(clampedFPS)) * 0.85
            self.lastSubmittedPTS = .invalid
        }

        let newStream = SCStream(filter: filter, configuration: config, delegate: self)
        try newStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleQueue)
        let output = systemAudio.map { SystemSoundOutput(lane: $0, onFailure: onSoundFailure) }
        if let output { try newStream.addStreamOutput(output, type: .audio, sampleHandlerQueue: soundQueue) }
        self.stream = newStream
        self.soundOutput = output
        do { try await newStream.startCapture() }
        catch {
            if ticket == generation { await stopCurrent() }
            throw error
        }
        guard ticket == generation else {
            try? await newStream.stopCapture()
            throw CancellationError()
        }
        self.activeDisplayID = targetDisplay.displayID
    }

    @MainActor func stop() async {
        generation &+= 1
        await stopCurrent()
    }

    @MainActor private func stopCurrent() async {
        guard let existing = stream else { return }
        stream = nil
        activeDisplayID = nil
        if let soundOutput { try? existing.removeStreamOutput(soundOutput, type: .audio) }
        soundOutput = nil
        try? existing.removeStreamOutput(self, type: .screen)
        try? await existing.stopCapture()
        sampleQueue.sync {
            self.lastSubmittedPTS = .invalid
        }
    }

    private static func selectDisplay(
        from displays: [SCDisplay],
        preferredID: CGDirectDisplayID?
    ) -> SCDisplay {
        if let preferredID,
           let matched = displays.first(where: { $0.displayID == preferredID }) {
            return matched
        }
        let mainID = CGMainDisplayID()
        if let main = displays.first(where: { $0.displayID == mainID }) {
            return main
        }
        return displays[0]
    }

    @MainActor
    private static func backingScaleFactor(for displayID: CGDirectDisplayID) -> Double {
        for screen in NSScreen.screens {
            if let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
               CGDirectDisplayID(num.uint32Value) == displayID {
                return Double(screen.backingScaleFactor)
            }
        }
        return Double(NSScreen.main?.backingScaleFactor ?? 2.0)
    }
}

extension ScreenCaptureEngine: SCStreamOutput {
    func stream(
        _ stream: SCStream,
        didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
        of outputType: SCStreamOutputType
    ) {
        autoreleasepool {
            guard outputType == .screen, sampleBuffer.isValid else { return }

            // Static-screen battery optimization: skip .idle/.blank/.suspended frames
            guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
                  let first = attachments.first,
                  let rawStatus = first[.status] as? Int,
                  let status = SCFrameStatus(rawValue: rawStatus),
                  status == .complete else {
                return
            }

            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            guard pts.isValid && pts.isNumeric else { return }

            if lastSubmittedPTS.isValid {
                let delta = (pts - lastSubmittedPTS).seconds
                if delta > 0 && delta < minFrameIntervalSec {
                    return
                }
            }

            guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
            lastSubmittedPTS = pts

            let duration = CMSampleBufferGetDuration(sampleBuffer)
            // Direct synchronous submission on sampleQueue -> IOSurface returned to WindowServer immediately
            encoder.encode(pixelBuffer: pixelBuffer, presentationTimeStamp: pts, duration: duration)
        }
    }
}

extension ScreenCaptureEngine: SCStreamDelegate {
    func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor [weak self] in
            guard let self, self.stream === stream else { return }
            self.onStreamError(error)
        }
    }
}
