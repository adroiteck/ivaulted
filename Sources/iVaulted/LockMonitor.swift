import AppKit
import CoreGraphics
import VaultKit

/// Watches system idle time, sleep, screen lock and user switching, and asks the model to lock.
@MainActor
final class LockMonitor {
    private let onTrigger: @MainActor (LockTrigger) -> Void
    private var timer: Timer?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    init(onTrigger: @escaping @MainActor (LockTrigger) -> Void) {
        self.onTrigger = onTrigger
    }

    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.onTrigger(.idle) }
        }
        let workspace = NSWorkspace.shared.notificationCenter
        observe(workspace, NSWorkspace.willSleepNotification, .systemSleep)
        observe(workspace, NSWorkspace.screensDidSleepNotification, .screensSleep)
        observe(workspace, NSWorkspace.sessionDidResignActiveNotification, .sessionResigned)
        observe(DistributedNotificationCenter.default(), Notification.Name("com.apple.screenIsLocked"), .screenLocked)
    }

    /// Seconds since the last keyboard/mouse/trackpad input anywhere on the Mac.
    static var systemIdleSeconds: Double {
        guard let anyInput = CGEventType(rawValue: UInt32.max) else { return 0 }
        return CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: anyInput)
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name, _ trigger: LockTrigger) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.onTrigger(trigger) }
        }
        observers.append((center, token))
    }
}
