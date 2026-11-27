import CryptoKit
import CryptoTokenKit
import Foundation
import Security

// YubiKey unlock via PIV (smart card) ECDH.
//
// Enrolment: a random 32-byte wrapping key is encrypted to the card's P-256 public key with ECIES
// (ephemeral P-256 key, ECDH, HKDF-SHA256, AES-GCM). Only the wrapped blob, the card public key and a
// verifier are stored (in the Keychain). Unlock: the card performs ECDH with the stored ephemeral public
// key — with `--touch-policy always` the YubiKey blinks and waits for a touch — then the wrapping key
// is decrypted and compared with the verifier. Without the card the wrapping key cannot be recovered.

/// How the lock screen may be opened. Device-local (never synced: enrolment lives in this Mac's Keychain).
public enum UnlockMethod: String, Codable, Sendable, CaseIterable, Identifiable {
    case touchID
    case yubiKey
    /// Touch ID or YubiKey; either one unlocks.
    case either

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .touchID: return "Touch ID"
        case .yubiKey: return "YubiKey"
        case .either: return "Touch ID or YubiKey"
        }
    }

    public var allowsTouchID: Bool { self != .yubiKey }
    public var allowsYubiKey: Bool { self != .touchID }
}

/// Which factors the lock screen offers. Fails closed: a YubiKey-only method without enrolment offers nothing.
public enum UnlockPolicy {
    public enum Factor: Equatable, Sendable { case touchID, yubiKey }

    public static func factors(for method: UnlockMethod, yubiKeyEnrolled: Bool) -> [Factor] {
        var factors: [Factor] = []
        if method.allowsYubiKey && yubiKeyEnrolled { factors.append(.yubiKey) }
        if method.allowsTouchID { factors.append(.touchID) }
        return factors
    }

    /// The factor to try automatically when the lock screen appears.
    public static func automaticFactor(for method: UnlockMethod, yubiKeyEnrolled: Bool, enrolledCardPresent: Bool) -> Factor? {
        let available = factors(for: method, yubiKeyEnrolled: yubiKeyEnrolled)
        if available.contains(.yubiKey) && (enrolledCardPresent || !available.contains(.touchID)) { return .yubiKey }
        return available.contains(.touchID) ? .touchID : nil
    }
}

public enum YubiKeyError: Error, Equatable, LocalizedError {
    case noKeyInserted
    case wrongKey
    case noSuitableKey
    case multipleKeys(Int)
    case pinRequired
    case touchNotDetected
    case notEnrolled
    case corrupted
    case cardError(String)

    public var errorDescription: String? {
        switch self {
        case .noKeyInserted: return "Insert your YubiKey and try again."
        case .wrongKey: return "This YubiKey isn’t the one enrolled for iVaulted."
        case .noSuitableKey:
            return "No usable key found on the YubiKey. Slot 9d needs a P-256 key and a certificate (see the README for the ykman commands)."
        case .multipleKeys(let count):
            return "Found \(count) usable smart card keys. Insert only the YubiKey you want to use."
        case .pinRequired:
            return "The YubiKey asked for its PIN. iVaulted expects slot 9d with “--pin-policy never”; regenerate it as described in the README."
        case .touchNotDetected: return "The YubiKey wasn’t touched in time. Touch it when it blinks."
        case .notEnrolled: return "No YubiKey is enrolled. Enrol one in Settings ▸ Security."
        case .corrupted: return "The saved YubiKey enrolment is damaged. Remove it in Settings ▸ Security and enrol again."
        case .cardError(let message): return "The YubiKey reported an error: \(message)"
        }
    }

    /// Maps Security / CryptoTokenKit errors from a card operation.
    static func from(_ error: Error) -> Error {
        let nsError = error as NSError
        if nsError.domain == TKErrorDomain {
            switch TKError.Code(rawValue: nsError.code) {
            case .canceledByUser: return CancellationError()
            case .authenticationNeeded, .authenticationFailed: return YubiKeyError.pinRequired
            case .tokenNotFound, .objectNotFound: return YubiKeyError.noKeyInserted
            case .communicationError: return YubiKeyError.touchNotDetected
            default: break
            }
        }
        if nsError.domain == NSOSStatusErrorDomain {
            switch OSStatus(nsError.code) {
            case errSecUserCanceled: return CancellationError()
            case errSecAuthFailed, errSecInteractionNotAllowed: return YubiKeyError.pinRequired
            case errSecItemNotFound: return YubiKeyError.noKeyInserted
            default: break
            }
        }
        return YubiKeyError.cardError(nsError.localizedDescription)
    }
}

/// A P-256 private key that can do ECDH: on a smart card, or in software (tests).
public struct CardKey: @unchecked Sendable {
    public let privateKey: SecKey
    public let publicKey: SecKey
    public let tokenID: String?
    public let label: String?

    public init(privateKey: SecKey, publicKey: SecKey, tokenID: String? = nil, label: String? = nil) {
        self.privateKey = privateKey
        self.publicKey = publicKey
        self.tokenID = tokenID
        self.label = label
    }

    /// Uncompressed X9.63 public key bytes (65 bytes for P-256).
    public var publicKeyData: Data? { SecKeyCopyExternalRepresentation(publicKey, nil) as Data? }

    /// SHA-256 of the public key, hex: identifies the enrolled key.
    public var publicKeyHash: String? { publicKeyData.map { ECIES.hashHex($0) } }
}

/// Finds ECDH-capable P-256 keys on inserted smart cards (any PIV token, e.g. a YubiKey).
public protocol CardKeyProvider: Sendable {
    func availableKeys() throws -> [CardKey]
}

public struct SmartCardKeyProvider: CardKeyProvider {
    public init() {}

    public func availableKeys() throws -> [CardKey] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecAttrAccessGroup as String: kSecAttrAccessGroupToken,
            kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecReturnRef as String: true,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let items = result as? [[String: Any]] else {
            throw YubiKeyError.cardError(SecCopyErrorMessageString(status, nil) as String? ?? "OSStatus \(status)")
        }
        return items.compactMap { item -> CardKey? in
            guard let ref = item[kSecValueRef as String] else { return nil }
            let key = ref as! SecKey // swiftlint:disable:this force_cast — kSecReturnRef on kSecClassKey yields SecKey
            guard let tokenID = item[kSecAttrTokenID as String] as? String,
                  tokenID != (kSecAttrTokenIDSecureEnclave as String), !tokenID.hasPrefix("com.apple.setoken"),
                  SecKeyIsAlgorithmSupported(key, .keyExchange, .ecdhKeyExchangeStandard),
                  let publicKey = SecKeyCopyPublicKey(key),
                  (SecKeyCopyAttributes(publicKey) as? [String: Any])?[kSecAttrKeySizeInBits as String] as? Int == 256
            else { return nil }
            return CardKey(privateKey: key, publicKey: publicKey, tokenID: tokenID, label: item[kSecAttrLabel as String] as? String)
        }
    }
}

/// ECIES with P-256: ephemeral key + ECDH + HKDF-SHA256 + AES-GCM.
public enum ECIES {
    static let version: UInt8 = 1
    static let info = Data("iVaulted YubiKey unlock v1".utf8)

    /// Encrypts `plaintext` to `recipient` (public key). Output: version ‖ ephemeral public key (65) ‖ AES-GCM box.
    public static func wrap(_ plaintext: Data, to recipient: SecKey) throws -> Data {
        let ephemeral = try makeP256Key()
        guard let ephemeralPublic = SecKeyCopyPublicKey(ephemeral),
              let ephemeralData = SecKeyCopyExternalRepresentation(ephemeralPublic, nil) as Data?,
              let recipientData = SecKeyCopyExternalRepresentation(recipient, nil) as Data? else {
            throw YubiKeyError.corrupted
        }
        let shared = try ecdh(privateKey: ephemeral, publicKey: recipient)
        let key = deriveKey(shared: shared, ephemeralPublic: ephemeralData, recipientPublic: recipientData)
        let box = try AES.GCM.seal(plaintext, using: key, authenticating: ephemeralData)
        guard let combined = box.combined else { throw YubiKeyError.corrupted }
        return Data([version]) + ephemeralData + combined
    }

    /// Decrypts with the recipient's private key. On a smart card the ECDH step needs the card (and a touch).
    public static func unwrap(_ blob: Data, with privateKey: SecKey) throws -> Data {
        guard blob.count > 1 + 65 + 28, blob.first == version else { throw YubiKeyError.corrupted }
        let ephemeralData = blob.subdata(in: 1..<66)
        let boxData = blob.subdata(in: 66..<blob.count)
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeyClass as String: kSecAttrKeyClassPublic,
        ]
        guard let ephemeralPublic = SecKeyCreateWithData(ephemeralData as CFData, attributes as CFDictionary, nil),
              let recipientPublic = SecKeyCopyPublicKey(privateKey),
              let recipientData = SecKeyCopyExternalRepresentation(recipientPublic, nil) as Data? else {
            throw YubiKeyError.corrupted
        }
        let shared = try ecdh(privateKey: privateKey, publicKey: ephemeralPublic)
        let key = deriveKey(shared: shared, ephemeralPublic: ephemeralData, recipientPublic: recipientData)
        do {
            return try AES.GCM.open(AES.GCM.SealedBox(combined: boxData), using: key, authenticating: ephemeralData)
        } catch {
            throw YubiKeyError.wrongKey
        }
    }

    static func ecdh(privateKey: SecKey, publicKey: SecKey) throws -> Data {
        var error: Unmanaged<CFError>?
        guard let shared = SecKeyCopyKeyExchangeResult(privateKey, .ecdhKeyExchangeStandard, publicKey,
                                                       [:] as CFDictionary, &error) as Data? else {
            throw YubiKeyError.from(error?.takeRetainedValue() ?? YubiKeyError.cardError("Key exchange failed") as Error)
        }
        return shared
    }

    static func deriveKey(shared: Data, ephemeralPublic: Data, recipientPublic: Data) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: shared), salt: ephemeralPublic,
                               info: info + recipientPublic, outputByteCount: 32)
    }

    static func makeP256Key() throws -> SecKey {
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeySizeInBits as String: 256,
        ]
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, &error) else {
            throw YubiKeyError.cardError((error?.takeRetainedValue() as Error?)?.localizedDescription ?? "Key generation failed")
        }
        return key
    }

    static func hashHex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// What is saved at enrolment (in the Keychain). Contains no usable secret without the card.
public struct YubiKeyEnrolment: Codable, Sendable, Equatable {
    public var version = 1
    public var publicKeyHash: String
    public var tokenID: String?
    public var label: String?
    public var wrappedKey: Data
    /// SHA-256 over a domain prefix and the wrapping key: checked after unwrapping.
    public var verifier: String
    public var enrolledAt: Date

    /// Short fingerprint for display, e.g. `3fa1 c27b 90de`.
    public var fingerprint: String {
        stride(from: 0, to: min(12, publicKeyHash.count), by: 4).map { offset in
            let start = publicKeyHash.index(publicKeyHash.startIndex, offsetBy: offset)
            return String(publicKeyHash[start..<publicKeyHash.index(start, offsetBy: 4)])
        }.joined(separator: " ")
    }
}

/// Persists the enrolment (Keychain in the app; in-memory in tests).
public protocol EnrolmentStore: Sendable {
    func load() throws -> YubiKeyEnrolment?
    func save(_ enrolment: YubiKeyEnrolment) throws
    func remove() throws
}

public struct KeychainEnrolmentStore: EnrolmentStore {
    public static let account = "yubikey-enrolment"
    let keychain: KeychainStore

    public init(keychain: KeychainStore = KeychainStore()) {
        self.keychain = keychain
    }

    public func load() throws -> YubiKeyEnrolment? {
        guard let data = try keychain.data(account: Self.account) else { return nil }
        guard let enrolment = try? JSONDecoder().decode(YubiKeyEnrolment.self, from: data) else { throw YubiKeyError.corrupted }
        return enrolment
    }

    public func save(_ enrolment: YubiKeyEnrolment) throws {
        try keychain.saveData(JSONEncoder().encode(enrolment), account: Self.account, label: "iVaulted YubiKey enrolment")
    }

    public func remove() throws {
        try keychain.deleteToken(account: Self.account)
    }
}

/// Enrols a YubiKey and verifies it at unlock.
public struct YubiKeyUnlocker: Sendable {
    let provider: CardKeyProvider
    let store: EnrolmentStore

    public init(provider: CardKeyProvider = SmartCardKeyProvider(), store: EnrolmentStore = KeychainEnrolmentStore()) {
        self.provider = provider
        self.store = store
    }

    static func verifier(for key: Data) -> String {
        ECIES.hashHex(Data("iVaulted verifier v1".utf8) + key)
    }

    public func enrolment() -> YubiKeyEnrolment? {
        try? store.load()
    }

    /// The single usable card key, or a clear error.
    public func candidateKey() throws -> CardKey {
        let keys = try provider.availableKeys()
        switch keys.count {
        case 0:
            throw YubiKeyError.noSuitableKey
        case 1:
            return keys[0]
        default:
            // PIV slot 9d is the key-management slot; prefer it if the driver labels it.
            let management = keys.filter { ($0.label ?? "").localizedCaseInsensitiveContains("management") }
            if management.count == 1 { return management[0] }
            throw YubiKeyError.multipleKeys(keys.count)
        }
    }

    /// Enrols the inserted key: wraps a new random key to it, then proves the card can unwrap it
    /// (this needs a touch), and only then saves. Returns the saved enrolment.
    @discardableResult
    public func enrol() throws -> YubiKeyEnrolment {
        let card = try candidateKey()
        guard let hash = card.publicKeyHash else { throw YubiKeyError.noSuitableKey }
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw YubiKeyError.cardError("Could not generate a random key")
        }
        let wrappingKey = Data(bytes)
        let wrapped = try ECIES.wrap(wrappingKey, to: card.publicKey)
        // Round trip through the card before saving, so a broken setup is caught now, not at unlock.
        guard try ECIES.unwrap(wrapped, with: card.privateKey) == wrappingKey else { throw YubiKeyError.wrongKey }
        let enrolment = YubiKeyEnrolment(publicKeyHash: hash, tokenID: card.tokenID, label: card.label,
                                         wrappedKey: wrapped, verifier: Self.verifier(for: wrappingKey), enrolledAt: Date())
        try store.save(enrolment)
        return enrolment
    }

    /// Whether the enrolled key is inserted (no card operation, no touch).
    public func isEnrolledKeyPresent() -> Bool {
        guard let enrolment = enrolment(), let keys = try? provider.availableKeys() else { return false }
        return keys.contains { $0.publicKeyHash == enrolment.publicKeyHash }
    }

    /// Unlock check: ECDH on the card (touch), unwrap, compare. Throws on any mismatch (fails closed).
    public func verify() throws {
        guard let enrolment = try store.load() else { throw YubiKeyError.notEnrolled }
        let keys = try provider.availableKeys()
        guard !keys.isEmpty else { throw YubiKeyError.noKeyInserted }
        guard let card = keys.first(where: { $0.publicKeyHash == enrolment.publicKeyHash }) else {
            throw YubiKeyError.wrongKey
        }
        let key = try ECIES.unwrap(enrolment.wrappedKey, with: card.privateKey)
        guard Self.verifier(for: key) == enrolment.verifier else { throw YubiKeyError.wrongKey }
    }

    public func removeEnrolment() throws {
        try store.remove()
    }
}
