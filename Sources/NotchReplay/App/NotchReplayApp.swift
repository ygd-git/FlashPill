import AppKit
import Combine
import FlashPillCore
import SwiftUI

@main
@MainActor
final class FlashPillAppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private let updates = UpdateCenter()
    private var settingsWindow: NSWindow?
    private let compression = CompressionWindow()
    private var pendingMovie: URL?
    private var editorController = ClipEditorWindowController()
    private var notchController: NotchPanelController?
    private var coordinator: AppCoordinator!
    private var cancellables: Set<AnyCancellable> = []

    static func main() {
        let app = NSApplication.shared
        let delegate = FlashPillAppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let settings = SettingsStore()
        let coordinator = AppCoordinator(settings: settings)
        self.coordinator = coordinator
        NSApp.servicesProvider = self

        let notch = NotchPanelController(
            coordinator: coordinator,
            onOpenSettings: { [weak self] in
                self?.openSettingsWindow()
            },
            onDropMovie: { [weak self] url in self?.openCompression(url) },
            onEditClip: { [weak self] clip in
                self?.openEditorWindow(for: clip)
            }
        )
        self.notchController = notch

        coordinator.onScreenTopologyChanged = { [weak self] in
            self?.notchController?.reposition()
        }

        coordinator.onShowNotchHUDChanged = { [weak self] show in
            if show {
                self?.notchController?.show()
            } else {
                self?.notchController?.hide()
            }
        }

        setupStatusItem()

        if settings.showNotchHUD {
            notch.show()
        }

        coordinator.startApp()
        updates.start()
        if let pendingMovie { self.pendingMovie = nil; openCompression(pendingMovie) }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = MovieSelection.single(urls) else {
            let alert = NSAlert()
            alert.messageText = "一次请选择一个本地视频。"
            alert.runModal()
            return
        }
        if coordinator == nil { pendingMovie = url } else { openCompression(url) }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        compression.shouldTerminate()
    }

    @objc(configureCompression:userData:error:)
    func configureCompression(_ board: NSPasteboard, userData: String?,
                              error: AutoreleasingUnsafeMutablePointer<NSString?>?) {
        handleService(board, mode: .configure, error: error)
    }

    @objc(quickCompress:userData:error:)
    func quickCompress(_ board: NSPasteboard, userData: String?,
                       error: AutoreleasingUnsafeMutablePointer<NSString?>?) {
        handleService(board, mode: .quick, error: error)
    }

    private func handleService(_ board: NSPasteboard, mode: CompressionWindow.Mode,
                               error: AutoreleasingUnsafeMutablePointer<NSString?>?) {
        guard let url = MoviePasteboard.single(board) else {
            error?.pointee = "请在访达中只选择一个 MP4、MOV 或 M4V 视频。"
            return
        }
        guard compression.canReceiveService else {
            error?.pointee = "闪回胶囊正在处理其他视频或选择文件，请稍后重试。"
            return
        }
        // Copy the URL synchronously; Finder owns the service pasteboard until this method returns.
        if mode == .quick {
            // Service delivery can briefly activate an accessory app; drop focus right back.
            for delay in [0.05, 0.3] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    if NSApp.isActive { NSApp.deactivate() }
                }
            }
            compression.compressInBackground(url) { [weak self] clip in
                guard let self else { return }
                coordinator.registerCompressedClip(clip)
                if coordinator.settings.showNotchHUD { coordinator.notifyCompressionFinished(clip) }
                else { openCompression(clip.url, mode: .configure) }
            } failed: { [weak self] message in
                self?.coordinator.notifyCompressionFailed(message)
            }
        } else {
            openCompression(url, mode: mode)
        }
    }

    private func openCompression(_ url: URL?, mode: CompressionWindow.Mode = .standard) {
        popover?.performClose(nil)
        compression.show(url, folder: coordinator.settings.saveDirectoryURL, mode: mode) { [weak self] clip in
            self?.coordinator.registerCompressedClip(clip)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        coordinator?.shutdown()
    }

    // MARK: - Menu Bar

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = "com.notchreplay.statusitem"
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "arrow.counterclockwise.circle", accessibilityDescription: "FlashPill 闪回胶囊")
            button.toolTip = "FlashPill 闪回胶囊 · ⌃⌥R 保存回放"
            button.action = #selector(togglePopover(_:))
            button.target = self
        }
        self.statusItem = item

        let popover = NSPopover()
        popover.behavior = .transient
        popover.delegate = self
        popover.contentViewController = NSHostingController(
            rootView: MenuBarView(
                coordinator: coordinator,
                openSettings: { [weak self] in self?.openSettingsWindow() },
                compress: { [weak self] url in self?.openCompression(url) },
                checkUpdates: { [weak self] in
                    self?.popover?.performClose(nil)
                    self?.updates.check()
                },
                onEditClip: { [weak self] clip in self?.openEditorWindow(for: clip) },
                quitApp: { NSApp.terminate(nil) }
            )
        )
        self.popover = popover

        coordinator.$state
            .sink { [weak self] state in
                self?.updateStatusIcon(for: state)
            }
            .store(in: &cancellables)
    }

    private func updateStatusIcon(for state: RecorderState) {
        guard let button = statusItem?.button else { return }
        let symbolName: String
        switch state {
        case .recording:
            symbolName = "arrow.counterclockwise.circle.fill"
        case .paused:
            symbolName = "pause.circle"
        case .permissionRequired, .error:
            symbolName = "exclamationmark.triangle"
        default:
            symbolName = "arrow.counterclockwise.circle"
        }
        button.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "FlashPill 闪回胶囊")
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        guard let popover, let button = statusItem?.button else { return }
        if popover.isShown {
            popover.performClose(sender)
            coordinator.setMenuBarOpen(false)
        } else {
            coordinator.setMenuBarOpen(true)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    func popoverDidClose(_ notification: Notification) {
        coordinator.setMenuBarOpen(false)
    }

    private func openSettingsWindow() {
        popover?.performClose(nil)

        if let existing = settingsWindow {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let hosting = NSHostingController(
            rootView: SettingsView(settings: coordinator.settings, coordinator: coordinator, updates: updates) { [weak self] in
                self?.notchController?.resetPosition()
            }
        )
        let window = NSWindow(contentViewController: hosting)
        window.title = "FlashPill 闪回胶囊 · 设置"
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.center()
        window.isReleasedWhenClosed = false
        self.settingsWindow = window

        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func openEditorWindow(for clip: SavedClip) {
        popover?.performClose(nil)
        editorController.open(
            clip: clip,
            codec: coordinator.settings.codec,
            autoCopyToClipboard: coordinator.settings.autoCopyToClipboard
        ) { [weak self] editedClip, overwroteOriginal in
            self?.coordinator.registerEditedClip(editedClip, overwroteOriginal: overwroteOriginal)
        }
    }
}
