import Foundation

/// The scheduler may request a network check only after explicit consent.
/// A one-off local reminder is not permission to poll GitHub.
public struct UpdatePolicy: Codable, Sendable {
    public enum Event: Equatable, Sendable {
        case check(Date)
        case reminder(Date, String)
        public var date: Date {
            switch self {
            case .check(let date), .reminder(let date, _): date
            }
        }
    }
    private static let day: TimeInterval = 24 * 60 * 60
    public var consent: Bool?
    public private(set) var lastAttempt: Date?
    public private(set) var skipped: String?
    public private(set) var reminderVersion: String?
    public private(set) var reminderDate: Date?

    public init() {}

    public func nextEvent(at now: Date) -> Event? {
        // A changed system clock should not push an event arbitrarily far into the future.
        let last = lastAttempt.flatMap { $0 <= now ? $0 : nil }
        let check = max(now, last?.addingTimeInterval(Self.day) ?? now)
        if let date = reminderDate, let version = reminderVersion {
            let due = min(max(now, date), now.addingTimeInterval(Self.day))
            if consent == true && check <= due { return .check(due) }
            return .reminder(due, version)
        }
        return consent == true ? .check(check) : nil
    }

    public mutating func recordCheck(at now: Date) { lastAttempt = now }
    public func canPresent(_ version: String, manual: Bool, at now: Date) -> Bool {
        manual || (version != skipped && (version != reminderVersion || (reminderDate ?? .distantPast) <= now))
    }
    public mutating func skip(_ version: String) {
        skipped = version
        clearReminder()
    }
    public mutating func unskip() { skipped = nil }
    public mutating func remindLater(_ version: String, at now: Date) {
        skipped = nil
        reminderVersion = version
        reminderDate = now.addingTimeInterval(Self.day)
    }
    public mutating func clearReminder() {
        reminderVersion = nil
        reminderDate = nil
    }
}
