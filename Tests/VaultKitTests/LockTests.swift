import XCTest
@testable import VaultKit

final class LockTests: XCTestCase {
    func testTriggersRespectSettings() {
        var settings = AppSettings()
        XCTAssertTrue(settings.requireUnlock)
        for trigger in [LockTrigger.manual, .launch, .idle, .systemSleep, .screensSleep, .screenLocked, .sessionResigned] {
            XCTAssertTrue(AutoLockPolicy.shouldLock(trigger, settings: settings), "\(trigger)")
        }

        settings.lockOnSleep = false
        XCTAssertFalse(AutoLockPolicy.shouldLock(.systemSleep, settings: settings))
        XCTAssertFalse(AutoLockPolicy.shouldLock(.screenLocked, settings: settings))
        XCTAssertFalse(AutoLockPolicy.shouldLock(.sessionResigned, settings: settings))
        XCTAssertTrue(AutoLockPolicy.shouldLock(.idle, settings: settings))

        settings.autoLockMinutes = 0
        XCTAssertFalse(AutoLockPolicy.shouldLock(.idle, settings: settings))
        XCTAssertTrue(AutoLockPolicy.shouldLock(.manual, settings: settings))

        settings.requireUnlock = false
        for trigger in [LockTrigger.manual, .launch, .idle, .systemSleep] {
            XCTAssertFalse(AutoLockPolicy.shouldLock(trigger, settings: settings), "\(trigger)")
        }
    }

    func testIdleTimeout() {
        var settings = AppSettings()
        settings.autoLockMinutes = 5
        XCTAssertFalse(AutoLockPolicy.isIdleTimeoutReached(idleSeconds: 299, settings: settings))
        XCTAssertTrue(AutoLockPolicy.isIdleTimeoutReached(idleSeconds: 300, settings: settings))
        settings.autoLockMinutes = 0
        XCTAssertFalse(AutoLockPolicy.isIdleTimeoutReached(idleSeconds: 100_000, settings: settings))
        settings.autoLockMinutes = 1
        settings.requireUnlock = false
        XCTAssertFalse(AutoLockPolicy.isIdleTimeoutReached(idleSeconds: 100_000, settings: settings))
    }

    func testKeychainHasTokenDoesNotNeedTheValue() throws {
        let keychain = KeychainStore(service: "com.ivaulted.tests.\(UUID().uuidString)")
        let account = UUID().uuidString
        defer { try? keychain.deleteToken(account: account) }
        XCTAssertFalse(try keychain.hasToken(account: account))
        try keychain.saveToken("value", account: account)
        XCTAssertTrue(try keychain.hasToken(account: account))
        try keychain.deleteToken(account: account)
        XCTAssertFalse(try keychain.hasToken(account: account))
    }

    func testAuthenticatorErrorsAreReadable() {
        XCTAssertEqual(AppLockError.failed.errorDescription, "Could not verify it’s you. Try again.")
        XCTAssertEqual(AppLockError.unavailable("No passcode").errorDescription, "No passcode")
    }
}
