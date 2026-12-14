import Foundation

/// Store a point within the pill's range of travel, not the expanded window's origin.
public struct HUDPlacement: Codable, Equatable {
    public static let floatingSize = CGSize(width: 104, height: 28)
    public let screenID: String
    private let x: CGFloat
    private let y: CGFloat
    // Missing in the original v1 JSON. Old locations must remain freely positioned.
    private let docked: Bool?
    public var isDocked: Bool { docked == true }

    public init(dockedTo screenID: String) {
        self.screenID = screenID
        docked = true
        x = 0.5
        y = 1
    }

    public init(screenID: String, center: CGPoint, in area: CGRect) {
        self.screenID = screenID
        docked = nil
        let size = Self.floatingSize
        x = min(1, max(0, (center.x - area.minX - size.width / 2) / max(1, area.width - size.width)))
        y = min(1, max(0, (center.y - area.minY - size.height / 2) / max(1, area.height - size.height)))
    }

    public func pill(in area: CGRect) -> CGRect {
        let size = Self.floatingSize
        return CGRect(x: area.minX + (min(1, max(0, x)) * max(0, area.width - size.width)).rounded(),
                      y: area.minY + (min(1, max(0, y)) * max(0, area.height - size.height)).rounded(),
                      width: size.width, height: size.height)
    }
}

public struct HUDLayout: Equatable {
    public static let cardSize = CGSize(width: 368, height: 138)
    public let window: CGRect // global AppKit coordinates
    public let grip: CGRect   // local AppKit coordinates, origin at bottom left
    public let opensUp: Bool

    public init(pill: CGRect, bounds: CGRect, expanded: Bool) {
        let card = Self.cardSize
        let below = pill.minY - bounds.minY
        let above = bounds.maxY - pill.maxY
        opensUp = expanded && below < card.height && above > below
        let width = expanded ? max(pill.width, card.width) : pill.width
        let left = min(max((pill.midX - width / 2).rounded(), bounds.minX), bounds.maxX - width)
        let bottom = expanded && !opensUp ? pill.minY - card.height : pill.minY
        window = CGRect(x: left, y: bottom, width: width,
                        height: pill.height + (expanded ? card.height : 0))
        grip = pill.offsetBy(dx: -left, dy: -bottom)
    }
}

/// Screen geometry is in AppKit points. Use the raw release position, not the pill
/// clamped below the menu bar, so a drag can reach both wings of a hardware notch.
public struct HUDDock {
    public static let wingWidth: CGFloat = 26
    public let pill: CGRect
    public let notchWidth: CGFloat

    public init(screen: CGRect, notchWidth: CGFloat, notchHeight: CGFloat) {
        self.notchWidth = notchWidth
        let size = notchWidth > 0
            ? CGSize(width: notchWidth + 2 * Self.wingWidth, height: max(30, notchHeight))
            : HUDPlacement.floatingSize
        pill = CGRect(x: (screen.midX - size.width / 2).rounded(), y: screen.maxY - size.height,
                      width: size.width, height: size.height)
    }

    public func accepts(_ point: CGPoint) -> Bool {
        abs(point.x - pill.midX) <= pill.width / 2 + 18 &&
            point.y >= pill.minY - 24 && point.y <= pill.maxY
    }
}

public enum HUDIdle {
    public static let delay: TimeInterval = 3
    public static let defaultOpacity = 0.35

    public static func canFade(inside: Bool, pressed: Bool, expanded: Bool, toast: Bool) -> Bool {
        !inside && !pressed && !expanded && !toast
    }

    public static func opacity(_ value: Double, idle: Bool, microphoneIndicator: Bool = false) -> Double {
        guard idle, !microphoneIndicator else { return 1 }
        return value.isFinite ? min(1, max(0.1, value)) : defaultOpacity
    }
}
