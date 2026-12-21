import AppKit
import Combine
import FlashPillCore
import SwiftUI

@MainActor
final class NotchUIState: ObservableObject {
    @Published var dropTarget = false
    @Published var isExpanded = false
    @Published var isIdle = false
    @Published var idleOpacity = HUDIdle.defaultOpacity
    @Published var floating = false
    @Published var gripOffset: CGFloat = 0
    @Published var opensUp = false
    @Published var notchWidth: CGFloat = 0
    @Published var notchHeight: CGFloat = 28
    var hasHardwareNotch: Bool { notchWidth > 0 }
}

private final class NotchOverlayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// A stable AppKit target over the pill only. The SwiftUI card can disappear mid-drag
/// without removing the view that owns the mouse sequence or swallowing button clicks.
private final class PillGrip: NSView {
    var onPointer: ((NSEvent.EventType, CGPoint) -> Void)?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    override func mouseDown(with event: NSEvent) { forward(event) }
    override func mouseDragged(with event: NSEvent) { forward(event) }
    override func mouseUp(with event: NSEvent) { forward(event) }

    private func forward(_ event: NSEvent) {
        guard let window else { return }
        onPointer?(event.type, window.convertPoint(toScreen: event.locationInWindow))
    }
}

private final class HoverTrackingView: NSView {
    var onHoverChanged: ((Bool) -> Void)?
    var onDropMovie: ((URL) -> Void)?
    var onTarget: ((Bool) -> Void)?
    private var trackingArea: NSTrackingArea?

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard sender.draggingSourceOperationMask.contains(.copy), MoviePasteboard.single(sender.draggingPasteboard) != nil else { return [] }
        onTarget?(true)
        return .copy
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { onTarget?(false) }
    override func draggingEnded(_ sender: NSDraggingInfo) { onTarget?(false) }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        onTarget?(false)
        guard let url = MoviePasteboard.single(sender.draggingPasteboard) else { return false }
        onDropMovie?(url)
        return true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }
    override func mouseEntered(with event: NSEvent) { onHoverChanged?(true) }
    override func mouseExited(with event: NSEvent) { onHoverChanged?(false) }
}

@MainActor
final class NotchPanelController {
    private static let placementKey = "notchreplay.hudPlacement.v1"
    private let coordinator: AppCoordinator
    private let uiState = NotchUIState()
    private let panel: NotchOverlayPanel
    private let grip = PillGrip()
    private var cancellables: Set<AnyCancellable> = []
    private var hoverWork: DispatchWorkItem?
    private var isPointerInside = false
    private var hasToast = false
    private var idleWork: DispatchWorkItem?
    private var placement: HUDPlacement?
    private var press: (start: CGPoint, grabOffset: CGPoint)?
    private var dragging = false

    init(coordinator: AppCoordinator, onOpenSettings: @escaping () -> Void,
         onDropMovie: @escaping (URL) -> Void,
         onEditClip: @escaping (SavedClip) -> Void) {
        self.coordinator = coordinator
        if let data = UserDefaults.standard.data(forKey: Self.placementKey) {
            placement = try? JSONDecoder().decode(HUDPlacement.self, from: data)
        }
        panel = NotchOverlayPanel(contentRect: CGRect(origin: .zero, size: HUDPlacement.floatingSize),
                                  styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.sharingType = .none
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 1)
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]

        let root = NotchHUDView(coordinator: coordinator, uiState: uiState, wingWidth: HUDDock.wingWidth,
            onOpenSettings: { [weak self] in
                self?.collapse()
                onOpenSettings()
            }, onEditClip: { [weak self] clip in
                self?.coordinator.dismissToast()
                self?.collapse()
                onEditClip(clip)
            })
        let container = HoverTrackingView(frame: NSRect(origin: .zero, size: panel.frame.size))
        container.autoresizingMask = [.width, .height]
        let host = NSHostingView(rootView: root)
        host.sizingOptions = []
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        container.addSubview(host)
        container.registerForDraggedTypes([.fileURL])
        container.onTarget = { [weak self] active in
            guard let self else { return }
            self.uiState.dropTarget = active
            if active { self.hoverWork?.cancel(); self.wake() } else { self.scheduleIdle() }
        }
        container.onDropMovie = { [weak self] url in
            self?.collapse()
            DispatchQueue.main.async { onDropMovie(url) }
        }
        grip.toolTip = "拖入视频压缩 · 按住拖动悬浮条 · 点击展开"
        grip.onPointer = { [weak self] type, point in self?.handlePointer(type, at: point) }
        container.addSubview(grip)
        container.onHoverChanged = { [weak self] inside in self?.hover(inside) }
        panel.contentView = container

        coordinator.settings.$idleOpacity.removeDuplicates()
            .sink { [weak self] value in self?.uiState.idleOpacity = value }
            .store(in: &cancellables)

        Publishers.CombineLatest(coordinator.$toastClip, coordinator.$toastMessage)
            .sink { [weak self] clip, message in
                guard let self else { return }
                self.hasToast = clip != nil || message != nil
                guard self.press == nil, self.panel.isVisible else { return }
                if self.hasToast { self.wake(); self.setExpanded(true) }
                else if !self.isPointerInside { self.collapse() }
            }.store(in: &cancellables)
    }

    func show() {
        reposition()
        panel.orderFrontRegardless()
        wake()
        if hasToast { setExpanded(true) }
        else { scheduleIdle() }
    }

    func hide() {
        press = nil
        dragging = false
        collapse()
        panel.orderOut(nil)
        wake()
    }

    func resetPosition() {
        UserDefaults.standard.removeObject(forKey: Self.placementKey)
        placement = nil
        wake()
        collapse()
        reposition()
    }

    // No polling: arm a single delayed transition on leave, or when a banner closes.
    private func wake() {
        idleWork?.cancel()
        idleWork = nil
        if uiState.isIdle { uiState.isIdle = false }
    }

    private func scheduleIdle() {
        guard idleWork == nil, panel.isVisible, !hasToast, press == nil, !isPointerInside else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.idleWork = nil
            guard self.panel.isVisible,
                  HUDIdle.canFade(inside: self.isPointerInside, pressed: self.press != nil,
                                  expanded: self.uiState.isExpanded, toast: self.hasToast) else { return }
            withAnimation(.easeOut(duration: 0.2)) { self.uiState.isIdle = true }
        }
        idleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + HUDIdle.delay, execute: work)
    }

    private func collapse() {
        hoverWork?.cancel()
        isPointerInside = false
        setExpanded(false)
        scheduleIdle()
    }

    private func hover(_ inside: Bool) {
        isPointerInside = inside
        if inside { wake() } else { scheduleIdle() }
        hoverWork?.cancel()
        guard press == nil, !uiState.dropTarget else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.press == nil, self.isPointerInside == inside,
                  self.panel.isVisible, inside || !self.hasToast else { return }
            self.setExpanded(inside)
        }
        hoverWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (inside ? 0.20 : 0.25), execute: work)
    }

    private func setExpanded(_ expanded: Bool) {
        guard uiState.isExpanded != expanded else { return }
        uiState.isExpanded = expanded
        coordinator.setNotchExpanded(expanded)
        reposition()
    }

    private func handlePointer(_ type: NSEvent.EventType, at point: CGPoint) {
        switch type {
        case .leftMouseDown:
            wake()
            hoverWork?.cancel()
            let rect = grip.frame.offsetBy(dx: panel.frame.minX, dy: panel.frame.minY)
            let size = HUDPlacement.floatingSize
            // Preserve the grab point when the wide hardware-notch bridge becomes a compact pill.
            let dx = (point.x - rect.midX) * size.width / max(1, rect.width)
            let dy = (point.y - rect.midY) * size.height / max(1, rect.height)
            press = (point, CGPoint(x: dx, y: dy))
            dragging = false
        case .leftMouseDragged, .leftMouseUp:
            guard let press else { return }
            if !dragging && hypot(point.x - press.start.x, point.y - press.start.y) >= 3 {
                dragging = true
                NSCursor.closedHand.set()
            }
            if dragging, let screen = Self.screen(at: point) ?? panel.screen {
                let id = Self.identifier(screen)
                let dock = Self.dock(for: screen)
                let snapping = type == .leftMouseUp && dock.accepts(point)
                let center = CGPoint(x: point.x - press.grabOffset.x, y: point.y - press.grabOffset.y)
                let area = Self.safeArea(screen)
                let location = snapping ? HUDPlacement(dockedTo: id) : HUDPlacement(screenID: id, center: center, in: area)
                placement = location
                if uiState.isExpanded { setExpanded(false) }
                else if snapping { apply(pill: dock.pill, bounds: screen.frame, notchWidth: dock.notchWidth) }
                else { apply(pill: location.pill(in: area), bounds: area, notchWidth: 0) }
            }
            if type == .leftMouseUp {
                self.press = nil
                isPointerInside = panel.frame.contains(point)
                if dragging {
                    dragging = false
                    if isPointerInside { NSCursor.openHand.set() } else { NSCursor.arrow.set() }
                    if let placement, let data = try? JSONEncoder().encode(placement) {
                        UserDefaults.standard.set(data, forKey: Self.placementKey)
                    }
                }
                if hasToast { setExpanded(true) }
                else if isPointerInside { hover(true) }
                else { scheduleIdle() }
            }
        default: break
        }
    }

    private static func identifier(_ screen: NSScreen) -> String {
        guard let n = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let uuid = CGDisplayCreateUUIDFromDisplayID(n.uint32Value)?.takeRetainedValue() else {
            return screen.localizedName
        }
        return CFUUIDCreateString(nil, uuid) as String
    }

    private static func safeArea(_ screen: NSScreen) -> CGRect {
        let safe = screen.visibleFrame.insetBy(dx: 4, dy: 4)
        let top = screen.frame.maxY - screen.safeAreaInsets.top - 4
        return CGRect(x: safe.minX, y: safe.minY, width: safe.width, height: min(safe.maxY, top) - safe.minY)
    }

    private static func screen(at point: CGPoint) -> NSScreen? {
        let screens = NSScreen.screens
        return screens.first { $0.frame.contains(point) } ?? screens.first {
            point.y == $0.frame.maxY && point.x >= $0.frame.minX && point.x < $0.frame.maxX
        }
    }

    private static func dock(for screen: NSScreen) -> HUDDock {
        var notch: CGFloat = 0
        if let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea, screen.safeAreaInsets.top > 0 {
            notch = max(140, screen.frame.width - left.width - right.width)
        }
        return HUDDock(screen: screen.frame, notchWidth: notch, notchHeight: screen.safeAreaInsets.top)
    }

    func reposition() {
        let screens = NSScreen.screens
        guard let primary = screens.first else { return }
        // A temporarily missing display must not overwrite the saved dock or free position.
        let savedScreen = placement.flatMap { saved in screens.first { Self.identifier($0) == saved.screenID } }
        if let placement, !placement.isDocked {
            let area = Self.safeArea(savedScreen ?? primary)
            apply(pill: placement.pill(in: area), bounds: area, notchWidth: 0)
        } else {
            let screen = savedScreen ?? screens.first { Self.dock(for: $0).notchWidth > 0 } ?? primary
            let dock = Self.dock(for: screen)
            apply(pill: dock.pill, bounds: screen.frame, notchWidth: dock.notchWidth)
        }
    }

    private func apply(pill: CGRect, bounds: CGRect, notchWidth: CGFloat) {
        let layout = HUDLayout(pill: pill, bounds: bounds, expanded: uiState.isExpanded)
        let offset = layout.grip.midX - layout.window.width / 2
        if uiState.notchWidth != notchWidth { uiState.notchWidth = notchWidth }
        if uiState.notchHeight != pill.height { uiState.notchHeight = pill.height }
        let floating = placement?.isDocked == false
        if uiState.floating != floating { uiState.floating = floating }
        if uiState.opensUp != layout.opensUp { uiState.opensUp = layout.opensUp }
        if uiState.gripOffset != offset { uiState.gripOffset = offset }
        if panel.frame.size != layout.window.size {
            panel.setFrame(layout.window, display: true, animate: false)
        } else if panel.frame.origin != layout.window.origin {
            panel.setFrameOrigin(layout.window.origin)
        }
        if grip.frame != layout.grip { grip.frame = layout.grip }
    }
}
