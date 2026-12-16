import AppKit
import SwiftUI
import FlashPillCore

/// All links are fixed public destinations. No app data or device information is appended.
enum ProjectLinks {
    static let repository = URL(string: "https://github.com/ygd-git/FlashPill")!
    static let website = URL(string: "https://ygd-git.github.io/FlashPill/")!
    static let releases = repository.appending(path: "releases")
    static let privacy = repository.appending(path: "blob/main/PRIVACY.md")
    static func issue(_ template: String) -> URL {
        repository.appending(path: "issues/new").appending(queryItems: [URLQueryItem(name: "template", value: template)])
    }
}

@MainActor
final class UpdateCenter: NSObject, ObservableObject, NSWindowDelegate {
    enum Phase {
        case idle, checking, current(AppVersion), available(ReleaseInfo), failed(String)
        case reminder(String), downloading(ReleaseInfo), verified(URL), downloadFailed(ReleaseInfo, String)
    }
    private static let key = "FlashPill.updatePolicy.v1"
    private let defaults: UserDefaults
    private let client = ReleaseClient()
    let installed: String
    let localBuild: Bool
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var policy: UpdatePolicy {
        didSet { if let data = try? JSONEncoder().encode(policy) { defaults.set(data, forKey: Self.key) } }
    }
    @Published private(set) var lastResult: String?
    private var timer: Task<Void, Never>?
    private var operation: Task<Void, Never>?
    private var backgroundCheck = false
    private var window: NSWindow?

    init(defaults: UserDefaults = .standard, bundle: Bundle = .main) {
        self.defaults = defaults
        localBuild = bundle.object(forInfoDictionaryKey: "FlashPillLocalBuild") as? Bool == true
        installed = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "开发版"
        policy = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(UpdatePolicy.self, from: $0) } ?? UpdatePolicy()
        super.init()
    }

    func start() {
        guard let local = AppVersion(installed) else { return }
        if let version = policy.reminderVersion.flatMap(AppVersion.init), version <= local { policy.clearReminder() }
        if let version = policy.skipped.flatMap(AppVersion.init), version <= local { policy.unskip() }
        schedule()
    }

    func optIn(_ enabled: Bool) {
        policy.consent = enabled
        if !enabled && backgroundCheck { cancelOperation() }
        schedule()
    }

    private func schedule() {
        timer?.cancel()
        guard operation == nil, window?.isVisible != true, let event = policy.nextEvent(at: Date()) else { return }
        timer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(0, event.date.timeIntervalSinceNow))) }
            catch { return }
            guard let self, !Task.isCancelled else { return }
            switch event {
            case .check:
                guard policy.consent == true else { return }
                check(manual: false)
            case .reminder(_, let version):
                policy.clearReminder()
                phase = .reminder(version)
                present(activate: false)
            }
        }
    }

    func check(manual: Bool = true) {
        if operation != nil {
            // A manual request can take over a silent check without sending a second request.
            if manual { backgroundCheck = false; present(activate: true) }
            return
        }
        timer?.cancel()
        guard let local = AppVersion(installed) else {
            if manual { phase = .failed("当前构建没有有效版本号，请使用打包的应用。"); present(activate: true) }
            return
        }
        phase = .checking
        backgroundCheck = !manual
        if manual { present(activate: true) }
        policy.recordCheck(at: Date())
        lastResult = "正在检查…"
        operation = Task { [weak self, client] in
            do {
                let release = try await client.latest()
                guard let self, !Task.isCancelled else { return }
                let version = release.version.description
                let shouldShow = policy.canPresent(version, manual: !backgroundCheck, at: Date())
                if release.version > local {
                    lastResult = "最新正式版 \(version)"
                    if shouldShow {
                        if policy.reminderVersion != version || (policy.reminderDate ?? .distantPast) <= Date() {
                            policy.clearReminder()
                        }
                        phase = .available(release)
                        present(activate: !backgroundCheck)
                    } else { phase = .idle }
                } else {
                    policy.clearReminder()
                    lastResult = release.version == local ? "已是最新版本" : "本机版本高于公开版 \(version)"
                    phase = backgroundCheck ? .idle : .current(release.version)
                }
            } catch {
                guard let self, !Task.isCancelled else { return }
                lastResult = "检查失败，请稍后重试"
                if backgroundCheck, let due = policy.reminderDate, due <= Date(), let version = policy.reminderVersion {
                    policy.clearReminder()
                    phase = .reminder(version)
                    present(activate: false)
                } else { phase = backgroundCheck ? .idle : .failed(error.localizedDescription) }
            }
            self?.finish()
        }
    }

    func download(_ release: ReleaseInfo) {
        guard operation == nil, let current = AppVersion(installed), release.version > current else { return }
        guard let directory = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else {
            phase = .downloadFailed(release, "未找到下载文件夹。请使用 GitHub 发布页。")
            return
        }
        phase = .downloading(release)
        operation = Task { [weak self, client] in
            do {
                let url = try await client.download(release, to: directory)
                guard let self, !Task.isCancelled else { return }
                phase = .verified(url)
                policy.clearReminder()
                if policy.skipped == release.version.description { policy.unskip() }
            } catch {
                guard let self, !Task.isCancelled else { return }
                phase = .downloadFailed(release, error.localizedDescription)
            }
            self?.finish()
        }
    }

    func skip(_ version: String) { policy.skip(version); close() }
    func later(_ version: String) { policy.remindLater(version, at: Date()); close() }
    func restoreReminders() { policy.unskip(); policy.clearReminder(); schedule() }
    func close() { window?.close() }
    private func finish() {
        operation = nil
        backgroundCheck = false
        schedule()
    }
    private func cancelOperation() {
        operation?.cancel()
        if case .checking = phase { lastResult = "检查已取消" }
        operation = nil
        backgroundCheck = false
        phase = .idle
    }
    func windowWillClose(_ notification: Notification) {
        cancelOperation()
        // NSWindow still reports isVisible during windowWillClose.
        Task { [weak self] in self?.schedule() }
    }

    private func present(activate: Bool) {
        if window == nil {
            let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 514, height: 390),
                styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            panel.title = "FlashPill · 软件更新"
            panel.sharingType = .none
            panel.isReleasedWhenClosed = false
            panel.delegate = self
            let host = NSHostingController(rootView: UpdateView(center: self))
            host.sizingOptions = []
            panel.contentViewController = host
            panel.contentMinSize = NSSize(width: 500, height: 395)
            panel.setContentSize(NSSize(width: 536, height: 432))
            panel.center()
            window = panel
        }
        if activate { NSApp.activate(ignoringOtherApps: true); window?.makeKeyAndOrderFront(nil) }
        else { window?.orderFrontRegardless() }
    }
}
