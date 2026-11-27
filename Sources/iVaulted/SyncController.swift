import AppKit
import Security
import VaultKit

/// Connects `AppModel` to iCloud key-value storage when this build is entitled for it.
@MainActor
final class SyncController {
    static let entitlement = "com.apple.developer.ubiquity-kvstore-identifier"
    private static let deviceIDKey = "sync.deviceID"
    private static let settingsModifiedKey = "sync.settings.modified"
    private static let serversModifiedKey = "sync.servers.modified"

    let availability: SyncAvailability
    private let sync: SettingsSync?
    private var observer: NSObjectProtocol?
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let availability = Self.checkAvailability()
        self.availability = availability
        if availability == .available {
            sync = SettingsSync(store: NSUbiquitousKeyValueStore.default, deviceID: Self.deviceID(defaults))
        } else {
            sync = nil
        }
    }

    /// The running binary must carry the entitlement; without it iCloud KVS silently does nothing.
    static func checkAvailability() -> SyncAvailability {
        guard let task = SecTaskCreateFromSelf(nil),
              let value = SecTaskCopyValueForEntitlement(task, entitlement as CFString, nil),
              (value as? String)?.isEmpty == false else {
            return .notEntitled
        }
        return FileManager.default.ubiquityIdentityToken == nil ? .noAccount : .available
    }

    private static func deviceID(_ defaults: UserDefaults) -> String {
        if let id = defaults.string(forKey: deviceIDKey) { return id }
        let id = UUID().uuidString
        defaults.set(id, forKey: deviceIDKey)
        return id
    }

    // MARK: - Local timestamps

    private func modified(_ key: String) -> Date {
        defaults.object(forKey: key) as? Date ?? .distantPast
    }

    func noteLocalSettingsChange(_ settings: AppSettings) {
        let now = Date()
        defaults.set(now, forKey: Self.settingsModifiedKey)
        sync?.upload(settings, key: SettingsSync.settingsKey, modified: now)
    }

    func noteLocalServersChange(_ servers: [ServerConfig]) {
        let now = Date()
        defaults.set(now, forKey: Self.serversModifiedKey)
        sync?.upload(SyncedServers(servers: servers), key: SettingsSync.serversKey, modified: now)
    }

    // MARK: - Reconcile

    /// Starts syncing. `apply` receives newer remote values (settings and/or servers).
    func start(currentSettings: @escaping @MainActor () -> AppSettings,
               currentServers: @escaping @MainActor () -> [ServerConfig],
               apply: @escaping @MainActor (AppSettings?, [ServerConfig]?) -> Void) {
        guard let sync, observer == nil else { return }
        let reconcile: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            let remoteSettings = sync.reconcile(SettingsSync.settingsKey, local: SyncDocument(
                modified: self.modified(Self.settingsModifiedKey), deviceID: sync.deviceID, value: currentSettings()))
            let remoteServers = sync.reconcile(SettingsSync.serversKey, local: SyncDocument(
                modified: self.modified(Self.serversModifiedKey), deviceID: sync.deviceID,
                value: SyncedServers(servers: currentServers())))
            if let remoteSettings { self.defaults.set(remoteSettings.modified, forKey: Self.settingsModifiedKey) }
            if let remoteServers { self.defaults.set(remoteServers.modified, forKey: Self.serversModifiedKey) }
            if remoteSettings != nil || remoteServers != nil {
                apply(remoteSettings?.value, remoteServers?.value.servers)
            }
        }
        observer = NotificationCenter.default.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
            object: NSUbiquitousKeyValueStore.default, queue: .main) { _ in
            MainActor.assumeIsolated { reconcile() }
        }
        NSUbiquitousKeyValueStore.default.synchronize()
        reconcile()
    }
}
