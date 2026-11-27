import Foundation
import LocalAuthentication

/// System events that can lock the app.
public enum LockTrigger: Sendable, Equatable {
    case manual
    case idle
    case systemSleep
    case screensSleep
    case screenLocked
    case sessionResigned
    case launch
}

/// When iVaulted should lock. Pure logic so it can be tested.
public enum AutoLockPolicy {
    /// Whether `trigger` should lock the app with `settings`.
    public static func shouldLock(_ trigger: LockTrigger, settings: AppSettings) -> Bool {
        guard settings.requireUnlock else { return false }
        switch trigger {
        case .manual, .launch:
            return true
        case .idle:
            return settings.autoLockMinutes > 0
        case .systemSleep, .screensSleep, .screenLocked, .sessionResigned:
            return settings.lockOnSleep
        }
    }

    /// Whether `idleSeconds` of system-wide inactivity reaches the auto-lock timeout.
    public static func isIdleTimeoutReached(idleSeconds: Double, settings: AppSettings) -> Bool {
        guard settings.requireUnlock, settings.autoLockMinutes > 0 else { return false }
        return idleSeconds >= Double(settings.autoLockMinutes) * 60
    }
}

/// Verifies the person at the Mac before unlocking.
public protocol UserAuthenticator: Sendable {
    /// Throws `CancellationError` if the user cancels.
    func authenticate(reason: String) async throws
    /// "Touch ID" or "your Mac password", for UI text.
    var methodName: String { get }
}

/// Touch ID with fallback to the Mac login password (`deviceOwnerAuthentication`).
public struct DeviceOwnerAuthenticator: UserAuthenticator {
    public init() {}

    public var methodName: String {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        return context.biometryType == .touchID ? "Touch ID" : "your Mac password"
    }

    public var isAvailable: Bool {
        var error: NSError?
        return LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: &error)
    }

    public func authenticate(reason: String) async throws {
        let context = LAContext()
        context.localizedCancelTitle = "Cancel"
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            throw AppLockError.unavailable(error?.localizedDescription ?? "Authentication is not available on this Mac.")
        }
        do {
            let ok = try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
            guard ok else { throw AppLockError.failed }
        } catch let laError as LAError {
            switch laError.code {
            case .userCancel, .appCancel, .systemCancel:
                throw CancellationError()
            default:
                throw AppLockError.failed
            }
        }
    }
}

public enum AppLockError: Error, Equatable, LocalizedError {
    case unavailable(String)
    case failed

    public var errorDescription: String? {
        switch self {
        case .unavailable(let message): return message
        case .failed: return "Could not verify it’s you. Try again."
        }
    }
}
