import AppKit
import Foundation

enum SystemLifecycleEvent {
    case screenLocked
    case screenUnlocked
    case systemWillSleep
    case systemDidWake
    case screenParametersChanged
}

/// Observes screen lock/unlock, sleep/wake, and display topology changes so
/// FlashPill immediately wipes memory on lock and self-heals on wake/monitor switch.
@MainActor
final class LifecycleObserver {
    private let onEvent: (SystemLifecycleEvent) -> Void
    private var workspaceObservers: [NSObjectProtocol] = []
    private var appObservers: [NSObjectProtocol] = []

    init(onEvent: @escaping (SystemLifecycleEvent) -> Void) {
        self.onEvent = onEvent
        registerObservers()
    }

    deinit {
        DistributedNotificationCenter.default().removeObserver(self)
        let wsCenter = NSWorkspace.shared.notificationCenter
        for obs in workspaceObservers {
            wsCenter.removeObserver(obs)
        }
        for obs in appObservers {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    private func registerObservers() {
        let distCenter = DistributedNotificationCenter.default()
        distCenter.addObserver(
            self,
            selector: #selector(handleScreenLocked),
            name: Notification.Name("com.apple.screenIsLocked"),
            object: nil
        )
        distCenter.addObserver(
            self,
            selector: #selector(handleScreenUnlocked),
            name: Notification.Name("com.apple.screenIsUnlocked"),
            object: nil
        )

        let wsCenter = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(
            wsCenter.addObserver(
                forName: NSWorkspace.screensDidSleepNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.onEvent(.systemWillSleep) }
            }
        )
        workspaceObservers.append(
            wsCenter.addObserver(
                forName: NSWorkspace.willSleepNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.onEvent(.systemWillSleep) }
            }
        )
        workspaceObservers.append(
            wsCenter.addObserver(
                forName: NSWorkspace.screensDidWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.onEvent(.systemDidWake) }
            }
        )
        workspaceObservers.append(
            wsCenter.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.onEvent(.systemDidWake) }
            }
        )

        appObservers.append(
            NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.onEvent(.screenParametersChanged) }
            }
        )
    }

    @objc private func handleScreenLocked() {
        onEvent(.screenLocked)
    }

    @objc private func handleScreenUnlocked() {
        onEvent(.screenUnlocked)
    }
}
