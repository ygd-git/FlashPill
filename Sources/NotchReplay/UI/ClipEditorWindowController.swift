import AppKit
import FlashPillCore
import SwiftUI

@MainActor
final class ClipEditorWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private var viewModel: ClipEditorViewModel?

    func open(
        clip: SavedClip,
        codec: VideoCodecOption,
        autoCopyToClipboard: Bool,
        onExportCompleted: @escaping (SavedClip, Bool) -> Void
    ) {
        closeCurrent()

        let vm = ClipEditorViewModel(
            clip: clip,
            codec: codec,
            autoCopyToClipboard: autoCopyToClipboard,
            onExportCompleted: onExportCompleted
        )
        self.viewModel = vm

        let hosting = NSHostingController(rootView: ClipEditorView(vm: vm))
        let win = NSWindow(contentViewController: hosting)
        win.title = "剪辑回放 · \(clip.url.lastPathComponent)"
        win.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        win.setContentSize(NSSize(width: 860, height: 600))
        win.minSize = NSSize(width: 780, height: 560)
        win.appearance = NSAppearance(named: .darkAqua)
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.center()

        self.window = win
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func closeCurrent() {
        viewModel?.cleanup()
        viewModel = nil
        window?.close()
        window = nil
    }

    func windowWillClose(_ notification: Notification) {
        viewModel?.cleanup()
        viewModel = nil
    }
}
