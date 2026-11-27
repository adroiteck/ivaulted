import Foundation

/// A key-value store that syncs between devices (iCloud key-value storage in the app; a fake in tests).
public protocol SyncKeyValueStore: AnyObject {
    func data(forKey key: String) -> Data?
    func set(_ data: Data?, forKey key: String)
    @discardableResult func synchronize() -> Bool
}

extension NSUbiquitousKeyValueStore: SyncKeyValueStore {
    public func set(_ data: Data?, forKey key: String) {
        if let data { set(data as Any?, forKey: key) } else { removeObject(forKey: key) }
    }
}

/// A synced value with the time it was last changed and the device that changed it.
public struct SyncDocument<Value: Codable & Equatable>: Codable, Equatable {
    public var modified: Date
    public var deviceID: String
    public var value: Value

    public init(modified: Date, deviceID: String, value: Value) {
        self.modified = modified
        self.deviceID = deviceID
        self.value = value
    }
}

/// Server profiles as synced: everything except which server is active on this Mac.
/// `ServerConfig` holds no credentials (tokens are in the Keychain, passwords never stored).
public struct SyncedServers: Codable, Equatable, Sendable {
    public var servers: [ServerConfig]

    public init(servers: [ServerConfig]) {
        self.servers = servers
    }
}

public enum SyncDecision: Equatable {
    /// Local is newer (or remote is missing): upload it.
    case upload
    /// Remote is newer: use it locally.
    case download
    case none
}

/// Last-writer-wins reconciliation of settings and server profiles through a `SyncKeyValueStore`.
/// Only `AppSettings` and `ServerConfig` values are ever written — neither contains secrets.
public final class SettingsSync {
    public static let settingsKey = "sync.settings.v1"
    public static let serversKey = "sync.servers.v1"

    private let store: SyncKeyValueStore
    public let deviceID: String
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    public init(store: SyncKeyValueStore, deviceID: String) {
        self.store = store
        self.deviceID = deviceID
    }

    public static func decide<V>(local: SyncDocument<V>?, remote: SyncDocument<V>?) -> SyncDecision {
        switch (local, remote) {
        case (nil, nil): return .none
        case (.some, nil): return .upload
        case (nil, .some): return .download
        case let (local?, remote?):
            if local.value == remote.value { return .none }
            // ISO 8601 storage keeps whole seconds; ties go to the remote copy so devices converge.
            return local.modified > remote.modified ? .upload : .download
        }
    }

    public func remote<V: Codable & Equatable>(_ key: String, as type: V.Type = V.self) -> SyncDocument<V>? {
        store.data(forKey: key).flatMap { try? decoder.decode(SyncDocument<V>.self, from: $0) }
    }

    public func upload<V: Codable & Equatable>(_ value: V, key: String, modified: Date) {
        let document = SyncDocument(modified: modified, deviceID: deviceID, value: value)
        guard let data = try? encoder.encode(document) else { return }
        store.set(data, forKey: key)
        store.synchronize()
    }

    /// Reconciles one document. Returns the remote value when it should replace the local one.
    public func reconcile<V: Codable & Equatable>(_ key: String, local: SyncDocument<V>?) -> SyncDocument<V>? {
        let remote: SyncDocument<V>? = self.remote(key)
        switch Self.decide(local: local, remote: remote) {
        case .upload:
            if let local { upload(local.value, key: key, modified: local.modified) }
            return nil
        case .download:
            return remote
        case .none:
            return nil
        }
    }
}

/// Whether this build can use iCloud key-value storage, and why not.
public enum SyncAvailability: Equatable, Sendable {
    case available
    /// The app is not signed with the iCloud key-value storage entitlement (needs a Team ID).
    case notEntitled
    /// No iCloud account is signed in on this Mac.
    case noAccount

    public var message: String {
        switch self {
        case .available:
            return "Settings and server profiles sync through iCloud. Tokens and secrets never leave this Mac."
        case .notEntitled:
            return "This build isn’t signed for iCloud. Sync needs the app to be signed with an Apple Developer Team and the iCloud key-value storage capability."
        case .noAccount:
            return "Sign in to iCloud in System Settings to sync."
        }
    }
}
