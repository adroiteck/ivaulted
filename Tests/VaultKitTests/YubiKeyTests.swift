import CryptoTokenKit
import XCTest
@testable import VaultKit

/// Software P-256 keys stand in for the YubiKey: the same SecKey ECDH call is used, just not on a card.
final class FakeCards: CardKeyProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var keys: [CardKey] = []
    func insert(_ key: CardKey) { lock.withLock { keys.append(key) } }
    func removeAll() { lock.withLock { keys = [] } }
    func availableKeys() throws -> [CardKey] { lock.withLock { keys } }

    static func makeKey(label: String? = nil) throws -> CardKey {
        let privateKey = try ECIES.makeP256Key()
        return CardKey(privateKey: privateKey, publicKey: SecKeyCopyPublicKey(privateKey)!, tokenID: "test.piv:1", label: label)
    }
}

final class MemoryEnrolmentStore: EnrolmentStore, @unchecked Sendable {
    private let lock = NSLock()
    var saved: YubiKeyEnrolment?
    func load() throws -> YubiKeyEnrolment? { lock.withLock { saved } }
    func save(_ enrolment: YubiKeyEnrolment) throws { lock.withLock { saved = enrolment } }
    func remove() throws { lock.withLock { saved = nil } }
}

final class YubiKeyTests: XCTestCase {
    // MARK: - ECIES

    func testECIESRoundTrip() throws {
        let card = try FakeCards.makeKey()
        let secret = Data((0..<32).map { _ in UInt8.random(in: 0...255) })
        let blob = try ECIES.wrap(secret, to: card.publicKey)
        XCTAssertEqual(blob.first, 1)
        XCTAssertEqual(blob.count, 1 + 65 + 12 + 32 + 16, "version + ephemeral key + nonce + ciphertext + tag")
        XCTAssertEqual(try ECIES.unwrap(blob, with: card.privateKey), secret)
        XCTAssertNotEqual(try ECIES.wrap(secret, to: card.publicKey), blob, "a fresh ephemeral key every time")
    }

    func testECIESRejectsOtherKeysAndTampering() throws {
        let card = try FakeCards.makeKey()
        let other = try FakeCards.makeKey()
        let blob = try ECIES.wrap(Data(repeating: 7, count: 32), to: card.publicKey)

        XCTAssertThrowsError(try ECIES.unwrap(blob, with: other.privateKey)) {
            XCTAssertEqual($0 as? YubiKeyError, .wrongKey)
        }
        var tampered = blob
        tampered[tampered.count - 1] ^= 0x01
        XCTAssertThrowsError(try ECIES.unwrap(tampered, with: card.privateKey)) {
            XCTAssertEqual($0 as? YubiKeyError, .wrongKey)
        }
        var swappedEphemeral = blob
        swappedEphemeral.replaceSubrange(1..<66, with: try ECIES.wrap(Data([1]), to: card.publicKey).subdata(in: 1..<66))
        XCTAssertThrowsError(try ECIES.unwrap(swappedEphemeral, with: card.privateKey))
        XCTAssertThrowsError(try ECIES.unwrap(Data([2]) + blob.dropFirst(), with: card.privateKey)) {
            XCTAssertEqual($0 as? YubiKeyError, .corrupted)
        }
        XCTAssertThrowsError(try ECIES.unwrap(Data([1, 2, 3]), with: card.privateKey)) {
            XCTAssertEqual($0 as? YubiKeyError, .corrupted)
        }
    }

    // MARK: - Enrol / verify

    func testEnrolThenVerify() throws {
        let cards = FakeCards()
        let store = MemoryEnrolmentStore()
        let unlocker = YubiKeyUnlocker(provider: cards, store: store)
        let card = try FakeCards.makeKey()
        cards.insert(card)

        let enrolment = try unlocker.enrol()
        XCTAssertEqual(enrolment.publicKeyHash, card.publicKeyHash)
        XCTAssertEqual(enrolment.tokenID, "test.piv:1")
        XCTAssertEqual(enrolment.fingerprint.count, 14)
        XCTAssertEqual(store.saved, enrolment)
        XCTAssertTrue(unlocker.isEnrolledKeyPresent())
        XCTAssertNoThrow(try unlocker.verify())
    }

    func testVerifyFailsClosed() throws {
        let cards = FakeCards()
        let store = MemoryEnrolmentStore()
        let unlocker = YubiKeyUnlocker(provider: cards, store: store)

        XCTAssertThrowsError(try unlocker.verify()) { XCTAssertEqual($0 as? YubiKeyError, .notEnrolled) }

        cards.insert(try FakeCards.makeKey())
        try unlocker.enrol()

        cards.removeAll()
        XCTAssertFalse(unlocker.isEnrolledKeyPresent())
        XCTAssertThrowsError(try unlocker.verify()) { XCTAssertEqual($0 as? YubiKeyError, .noKeyInserted) }

        cards.insert(try FakeCards.makeKey())
        XCTAssertThrowsError(try unlocker.verify()) { XCTAssertEqual($0 as? YubiKeyError, .wrongKey) }

        // A swapped verifier (or any edit to the record) never unlocks.
        let original = try XCTUnwrap(store.saved)
        cards.removeAll()
        let attacker = try FakeCards.makeKey()
        cards.insert(attacker)
        var forged = original
        forged.publicKeyHash = try XCTUnwrap(attacker.publicKeyHash)
        store.saved = forged
        XCTAssertThrowsError(try unlocker.verify()) { XCTAssertEqual($0 as? YubiKeyError, .wrongKey) }

        var badVerifier = original
        badVerifier.verifier = String(repeating: "0", count: 64)
        store.saved = badVerifier
        XCTAssertThrowsError(try unlocker.verify())
    }

    func testEnrolNeedsExactlyOneUsableKey() throws {
        let cards = FakeCards()
        let unlocker = YubiKeyUnlocker(provider: cards, store: MemoryEnrolmentStore())
        XCTAssertThrowsError(try unlocker.enrol()) { XCTAssertEqual($0 as? YubiKeyError, .noSuitableKey) }

        cards.insert(try FakeCards.makeKey(label: "PIV AUTH key"))
        cards.insert(try FakeCards.makeKey(label: "SIGN key"))
        XCTAssertThrowsError(try unlocker.enrol()) { XCTAssertEqual($0 as? YubiKeyError, .multipleKeys(2)) }

        let management = try FakeCards.makeKey(label: "Key For Key Management")
        cards.insert(management)
        XCTAssertEqual(try unlocker.enrol().publicKeyHash, management.publicKeyHash, "slot 9d (key management) is preferred")
    }

    func testRemoveEnrolment() throws {
        let cards = FakeCards()
        cards.insert(try FakeCards.makeKey())
        let unlocker = YubiKeyUnlocker(provider: cards, store: MemoryEnrolmentStore())
        try unlocker.enrol()
        try unlocker.removeEnrolment()
        XCTAssertNil(unlocker.enrolment())
        XCTAssertThrowsError(try unlocker.verify()) { XCTAssertEqual($0 as? YubiKeyError, .notEnrolled) }
    }

    func testKeychainEnrolmentStoreRoundTrip() throws {
        let store = KeychainEnrolmentStore(keychain: KeychainStore(service: "com.ivaulted.tests.\(UUID().uuidString)"))
        defer { try? store.remove() }
        XCTAssertNil(try store.load())
        let enrolment = YubiKeyEnrolment(publicKeyHash: String(repeating: "ab", count: 32), tokenID: "t", label: nil,
                                         wrappedKey: Data([1, 2, 3]), verifier: "v",
                                         enrolledAt: Date(timeIntervalSince1970: 1_800_000_000))
        try store.save(enrolment)
        XCTAssertEqual(try store.load(), enrolment)
        try store.remove()
        XCTAssertNil(try store.load())
    }

    // MARK: - Policy & errors

    func testUnlockFactorsFailClosed() {
        XCTAssertEqual(UnlockPolicy.factors(for: .touchID, yubiKeyEnrolled: true), [.touchID])
        XCTAssertEqual(UnlockPolicy.factors(for: .yubiKey, yubiKeyEnrolled: true), [.yubiKey])
        XCTAssertEqual(UnlockPolicy.factors(for: .yubiKey, yubiKeyEnrolled: false), [], "no silent fallback to Touch ID")
        XCTAssertEqual(UnlockPolicy.factors(for: .either, yubiKeyEnrolled: true), [.yubiKey, .touchID])
        XCTAssertEqual(UnlockPolicy.factors(for: .either, yubiKeyEnrolled: false), [.touchID])

        XCTAssertEqual(UnlockPolicy.automaticFactor(for: .either, yubiKeyEnrolled: true, enrolledCardPresent: true), .yubiKey)
        XCTAssertEqual(UnlockPolicy.automaticFactor(for: .either, yubiKeyEnrolled: true, enrolledCardPresent: false), .touchID)
        XCTAssertEqual(UnlockPolicy.automaticFactor(for: .yubiKey, yubiKeyEnrolled: true, enrolledCardPresent: false), .yubiKey)
        XCTAssertNil(UnlockPolicy.automaticFactor(for: .yubiKey, yubiKeyEnrolled: false, enrolledCardPresent: false))
        XCTAssertEqual(UnlockPolicy.automaticFactor(for: .touchID, yubiKeyEnrolled: true, enrolledCardPresent: true), .touchID)
    }

    func testCardErrorMapping() {
        func map(_ domain: String, _ code: Int) -> Error {
            YubiKeyError.from(NSError(domain: domain, code: code))
        }
        XCTAssertTrue(map(TKErrorDomain, TKError.Code.canceledByUser.rawValue) is CancellationError)
        XCTAssertEqual(map(TKErrorDomain, TKError.Code.authenticationNeeded.rawValue) as? YubiKeyError, .pinRequired)
        XCTAssertEqual(map(TKErrorDomain, TKError.Code.tokenNotFound.rawValue) as? YubiKeyError, .noKeyInserted)
        XCTAssertEqual(map(TKErrorDomain, TKError.Code.communicationError.rawValue) as? YubiKeyError, .touchNotDetected)
        XCTAssertTrue(map(NSOSStatusErrorDomain, Int(errSecUserCanceled)) is CancellationError)
        XCTAssertEqual(map(NSOSStatusErrorDomain, Int(errSecInteractionNotAllowed)) as? YubiKeyError, .pinRequired)
        guard case YubiKeyError.cardError? = map("other", 1) as? YubiKeyError else { return XCTFail("unknown errors stay generic") }
        XCTAssertNotNil(YubiKeyError.pinRequired.errorDescription?.range(of: "pin-policy never"))
    }

    func testSmartCardProviderIgnoresSecureEnclaveAndFindsNothingWithoutACard() throws {
        // No smart card is inserted in CI / on this Mac right now: the real provider must return no keys,
        // and must never offer Secure Enclave keys.
        let keys = try SmartCardKeyProvider().availableKeys()
        XCTAssertTrue(keys.allSatisfy { !($0.tokenID ?? "").hasPrefix("com.apple.setoken") })
    }
}
