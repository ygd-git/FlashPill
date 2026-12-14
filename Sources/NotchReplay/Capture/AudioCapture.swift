@preconcurrency import AVFoundation
import FlashPillCore
import ScreenCaptureKit

/// A separate receiver per stream prevents a late sample from a stopped stream entering a new ring.
final class SystemSoundOutput: NSObject, SCStreamOutput {
    private let receiver: AudioReceiver
    private let onFailure: @Sendable () -> Void
    private var failures = 0
    init(lane: AudioLane, onFailure: @escaping @Sendable () -> Void) {
        receiver = AudioReceiver(lane)
        self.onFailure = onFailure
    }
    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sample.isValid else { return }
        guard sample.numSamples > 0 else { return }
        if autoreleasepool(invoking: { receiver.receive(sample, hostTime: sample.presentationTimeStamp) }) {
            failures = 0
        } else {
            failures += 1
            if failures == 5 { onFailure() }
        }
    }
}

struct MicChoice: Identifiable, Equatable {
    let id: String
    let name: String
    static func available() -> [MicChoice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified)
            .devices.filter { $0.hasMediaType(.audio) && $0.isConnected }.map { MicChoice(id: $0.uniqueID, name: $0.localizedName) }
    }
}

// A dedicated session works on macOS 14 as well as 15+, without restarting screen capture
// when the user changes microphones. Configuration and delegates share a serial, off-main queue.
final class MicrophoneCapture: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.notchreplay.mic", qos: .utility)
    private var session: AVCaptureSession?
    private var receiver: AudioReceiver?
    private var errorObserver: NSObjectProtocol?
    private var output: AVCaptureAudioDataOutput?
    private var report: (@Sendable (String?) -> Void)?
    private var failures = 0

    func stop() { queue.async { self.tearDown() } }
    private func tearDown() {
        if let errorObserver { NotificationCenter.default.removeObserver(errorObserver) }
        errorObserver = nil
        output?.setSampleBufferDelegate(nil, queue: nil)
        output = nil
        session?.stopRunning()
        session = nil
        receiver = nil
        report = nil
        failures = 0
    }

    func start(deviceID: String, lane: AudioLane, report: @escaping @Sendable (String?) -> Void) {
        let receiver = AudioReceiver(lane)
        queue.async {
            self.tearDown()
            guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
                report("麦克风未授权，其他录制不受影响")
                return
            }
            let selected = deviceID.isEmpty ? AVCaptureDevice.default(for: .audio) : AVCaptureDevice(uniqueID: deviceID)
            guard let mic = selected, mic.isConnected, mic.hasMediaType(.audio) else {
                report("所选麦克风不可用，请重新选择输入设备")
                return
            }
            do {
                let session = AVCaptureSession()
                let input = try AVCaptureDeviceInput(device: mic)
                let out = AVCaptureAudioDataOutput()
                guard session.canAddInput(input) else { report("无法打开所选麦克风"); return }
                session.addInput(input)
                guard session.canAddOutput(out) else { report("无法建立麦克风音轨"); return }
                session.addOutput(out)
                out.setSampleBufferDelegate(self, queue: self.queue)
                self.output = out
                self.receiver = receiver
                self.report = report
                self.session = session
                self.errorObserver = NotificationCenter.default.addObserver(forName: AVCaptureSession.runtimeErrorNotification,
                    object: session, queue: nil) { [weak self, weak session] _ in
                    guard let self, let session else { return }
                    self.queue.async {
                        guard self.session === session else { return }
                        self.tearDown()
                        report("麦克风录制中断，请检查设备后重新开启")
                    }
                }
                session.startRunning()
                if session.isRunning { report(nil) }
                else { self.tearDown(); report("麦克风启动失败，请检查输入设备") }
            } catch { report("无法使用麦克风：\(error.localizedDescription)") }
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard self.output === output, let receiver, sample.isValid, sample.numSamples > 0 else { return }
        if let clock = session?.synchronizationClock {
            let host = CMSyncConvertTime(sample.presentationTimeStamp, from: clock, to: CMClockGetHostTimeClock())
            if receiver.receive(sample, hostTime: host) { failures = 0; return }
        }
        failures += 1
        if failures == 5 { report?("无法转换麦克风音频，请更换输入设备") }
    }
}
