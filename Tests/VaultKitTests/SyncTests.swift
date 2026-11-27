import XCTest
@testable import VaultKit

/// In-memory stand-in for iCloud key-value storage, shared by several "devices".
final class MemoryKVS: SyncKeyValueStore {
    var values: [String: Data] = [:]
    var synchronizeCount = 0
    func data(forKey key: String) -> Data? { values[key] }
    func set(_ data: Data?, forKey key: String) { values[key] = data }
    func synchronize() -> Bool { synchronizeCount += 1; return true }
}

final class SyncTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func testDecide() {
        let older = SyncDocument(modified: t0, deviceID: "a", value: 1)
        let newer = SyncDocument(modified: t0.addingTimeInterval(60), deviceID: "b", value: 2)
        XCTAssertEqual(SettingsSync.decide(local: Optional<SyncDocument<Int>>.none, remote: nil), .none)
        XCTAssertEqual(SettingsSync.decide(local: older, remote: nil), .upload)
        XCTAssertEqual(SettingsSync.decide(local: nil, remote: older), .download)
        XCTAssertEqual(SettingsSync.decide(local: newer, remote: older), .upload)
        XCTAssertEqual(SettingsSync.decide(local: older, remote: newer), .download)
        XCTAssertEqual(SettingsSync.decide(local: older, remote: SyncDocument(modified: t0, deviceID: "b", value: 3)), .download,
                       "ties go to the remote copy so devices converge")
        XCTAssertEqual(SettingsSync.decide(local: newer, remote: SyncDocument(modified: t0, deviceID: "a", value: 2)), .none,
                       "same value: nothing to do")
    }

    func testTwoMacsConvergeOnTheNewestSettings() {
        let cloud = MemoryKVS()
        let macA = SettingsSync(store: cloud, deviceID: "A")
        let macB = SettingsSync(store: cloud, deviceID: "B")

        var settingsA = AppSettings()
        settingsA.autoLockMinutes = 10
        // Mac A has a change and nothing is in iCloud yet: it uploads.
        XCTAssertNil(macA.reconcile(SettingsSync.settingsKey, local: SyncDocument(modified: t0, deviceID: "A", value: settingsA)))
        XCTAssertNotNil(cloud.values[SettingsSync.settingsKey])
        XCTAssertGreaterThan(cloud.synchronizeCount, 0)

        // Mac B never changed anything locally: it downloads A's settings.
        let pulled = macB.reconcile(SettingsSync.settingsKey,
                                    local: SyncDocument(modified: .distantPast, deviceID: "B", value: AppSettings()))
        XCTAssertEqual(pulled?.value.autoLockMinutes, 10)
        XCTAssertEqual(pulled?.deviceID, "A")

        // B then changes something later: A picks it up.
        var settingsB = pulled!.value
        settingsB.clipboardClearSeconds = 30
        macB.upload(settingsB, key: SettingsSync.settingsKey, modified: t0.addingTimeInterval(120))
        let toA = macA.reconcile(SettingsSync.settingsKey, local: SyncDocument(modified: t0, deviceID: "A", value: settingsA))
        XCTAssertEqual(toA?.value.clipboardClearSeconds, 30)
        XCTAssertEqual(toA?.value.autoLockMinutes, 10)
    }

    func testServersRoundTripWithoutActiveSelection() throws {
        let cloud = MemoryKVS()
        let sync = SettingsSync(store: cloud, deviceID: "A")
        let server = ServerConfig(address: "https://vault.example.test", authMethod: .oidc,
                                  authMounts: ["oidc": "sso"], usernames: ["ldap": "me"], oidcRole: "admin",
                                  caCertificatePEM: StorageTests.testCAPEM)
        sync.upload(SyncedServers(servers: [server]), key: SettingsSync.serversKey, modified: t0)
        let remote: SyncDocument<SyncedServers>? = sync.remote(SettingsSync.serversKey)
        XCTAssertEqual(remote?.value.servers, [server])
    }

    /// Only known, non-secret fields may ever be written to iCloud.
    func testSyncedPayloadsContainOnlyAllowedFields() throws {
        let cloud = MemoryKVS()
        let sync = SettingsSync(store: cloud, deviceID: "A")
        sync.upload(AppSettings(), key: SettingsSync.settingsKey, modified: t0)
        sync.upload(SyncedServers(servers: [ServerConfig(address: "https://v.test", usernames: ["userpass": "u"])]),
                    key: SettingsSync.serversKey, modified: t0)

        let serverJSON = try JSONSerialization.jsonObject(with: XCTUnwrap(cloud.values[SettingsSync.serversKey])) as? [String: Any]
        let value = try XCTUnwrap(serverJSON?["value"] as? [String: Any])
        let first = try XCTUnwrap((value["servers"] as? [[String: Any]])?.first)
        XCTAssertEqual(Set(first.keys), ["id", "name", "address", "authMethod", "authMounts", "usernames", "oidcRole"],
                       "a new ServerConfig field must be reviewed before it is synced")
        XCTAssertEqual(Set(cloud.values.keys), [SettingsSync.settingsKey, SettingsSync.serversKey])
        let settingsJSON = try JSONSerialization.jsonObject(with: XCTUnwrap(cloud.values[SettingsSync.settingsKey])) as? [String: Any]
        let settingsKeys = Set(try XCTUnwrap(settingsJSON?["value"] as? [String: Any]).keys)
        XCTAssertEqual(settingsKeys, ["saveMount", "saveFolder", "recycleBinRetentionDays", "autoLockMinutes", "lockOnSleep",
                                      "requireUnlock", "clipboardClearSeconds", "quickSearchEnabled", "quickSearchShortcut",
                                      "showMenuBarIcon", "generator"],
                       "a new setting must be reviewed before it is synced")
        for data in cloud.values.values {
            let text = String(decoding: data, as: UTF8.self).lowercased()
            for marker in ["\"token\":", "\"client_token\"", "\"secret\":", "\"password\":", "hvs."] {
                XCTAssertFalse(text.contains(marker), "synced payload contains \(marker)")
            }
        }
    }

    /// The iCloud entitlements file must keep the same sandbox permissions as the default one.
    func testICloudEntitlementsMatchDefaultPlusKVS() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        func load(_ name: String) throws -> [String: Any] {
            let data = try Data(contentsOf: root.appending(path: "Sources/iVaulted/\(name)"))
            return try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        }
        let base = try load("iVaulted.entitlements")
        var cloud = try load("iVaulted-iCloud.entitlements")
        XCTAssertEqual(cloud.removeValue(forKey: "com.apple.developer.ubiquity-kvstore-identifier") as? String,
                       "$(TeamIdentifierPrefix)$(CFBundleIdentifier)")
        XCTAssertEqual(NSDictionary(dictionary: cloud), NSDictionary(dictionary: base))
        XCTAssertNil(base["com.apple.developer.ubiquity-kvstore-identifier"], "ad-hoc builds must not claim iCloud")
    }

    func testAvailabilityMessages() {
        XCTAssertTrue(SyncAvailability.notEntitled.message.contains("Team"))
        XCTAssertTrue(SyncAvailability.available.message.contains("never leave this Mac"))
    }
}
