import XCTest
@testable import VaultKit

/// Item model, KV v2 write endpoints, and the item lifecycle against an in-memory KV v2.
final class ItemTests: XCTestCase {
    private let secretMount = KVMount(path: "secret/", version: 2)

    private func client() throws -> VaultClient {
        try VaultClient(addressString: "https://vault.example.test:8200", token: "t", session: StubURLProtocol.session())
    }

    private func service() throws -> ItemService { ItemService(client: try client()) }

    private func body(_ request: URLRequest?) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request?.httpBody)) as? [String: Any])
    }

    private func login(_ title: String, username: String = "me", password: String = "pw", url: String = "") -> ItemDraft {
        var draft = ItemDraft(type: .login, title: title)
        draft.fields = [.init(key: "username", value: username), .init(key: "password", value: password),
                        .init(key: "url", value: url), .init(key: "notes", value: "")]
        return draft
    }

    // MARK: - Endpoint shapes

    func testWriteDataRequestShape() async throws {
        StubURLProtocol.install { _ in .init(body: #"{"data":{"version":3,"created_time":"2026-11-27T10:00:00.123456789Z"}}"#) }
        let version = try await client().writeData(mount: secretMount, path: "logins/a b", data: ["password": .string("x")], cas: 2)
        XCTAssertEqual(version, 3)
        let request = StubURLProtocol.requests.first
        XCTAssertEqual(request?.httpMethod, "POST")
        XCTAssertEqual(request?.url?.path(percentEncoded: true), "/v1/secret/data/logins/a%20b")
        let json = try body(request)
        XCTAssertEqual(json["data"] as? [String: String], ["password": "x"])
        XCTAssertEqual((json["options"] as? [String: Int])?["cas"], 2)
    }

    func testWriteDataWithoutCASOmitsOptions() async throws {
        StubURLProtocol.install { _ in .init(body: #"{"data":{"version":1}}"#) }
        try await client().writeData(mount: secretMount, path: "x", data: ["a": .string("b")], cas: nil)
        XCTAssertNil(try body(StubURLProtocol.requests.first)["options"])
    }

    func testMetadataDecodingPreservesKeysAndParsesNanoseconds() async throws {
        StubURLProtocol.install { _ in
            .init(body: """
            {"data":{"current_version":3,"created_time":"2026-11-01T10:00:00.123456789Z","updated_time":"2026-11-02T10:00:00Z",
             "custom_metadata":{"ivaulted-type":"login","renew_date":"2027-01-01"},
             "versions":{"1":{"created_time":"2026-11-01T10:00:00.1Z","deletion_time":"","destroyed":true},
                         "2":{"created_time":"2026-11-01T11:00:00Z","deletion_time":"2026-11-01T12:00:00.5Z","destroyed":false},
                         "3":{"created_time":"2026-11-02T10:00:00Z","deletion_time":"","destroyed":false}}}}
            """)
        }
        let metadata = try await client().metadata(mount: secretMount, path: "logins/x")
        XCTAssertEqual(StubURLProtocol.requests.first?.url?.path(), "/v1/secret/metadata/logins/x")
        XCTAssertEqual(metadata.currentVersion, 3)
        XCTAssertEqual(metadata.customMetadata, ["ivaulted-type": "login", "renew_date": "2027-01-01"])
        XCTAssertEqual(metadata.versions.map(\.version), [3, 2, 1])
        XCTAssertNotNil(metadata.createdTime)
        XCTAssertTrue(metadata.versions[1].isDeleted)
        XCTAssertTrue(metadata.versions[2].destroyed)
        XCTAssertTrue(metadata.versions[0].isReadable)
        XCTAssertFalse(metadata.versions[1].isReadable)
    }

    func testDeleteUndeleteDestroyAndPurgeShapes() async throws {
        StubURLProtocol.install { _ in .init(status: 204, body: "") }
        let c = try client()
        try await c.deleteLatestVersion(mount: secretMount, path: "logins/x")
        try await c.undelete(mount: secretMount, path: "logins/x", versions: [4])
        try await c.destroy(mount: secretMount, path: "logins/x", versions: [1, 2])
        try await c.deleteAllVersions(mount: secretMount, path: "logins/x")
        try await c.writeCustomMetadata(mount: secretMount, path: "logins/x", ["k": "v"])
        let requests = StubURLProtocol.requests
        XCTAssertEqual(requests.map { "\($0.httpMethod ?? "") \($0.url?.path() ?? "")" }, [
            "DELETE /v1/secret/data/logins/x",
            "POST /v1/secret/undelete/logins/x",
            "POST /v1/secret/destroy/logins/x",
            "DELETE /v1/secret/metadata/logins/x",
            "POST /v1/secret/metadata/logins/x",
        ])
        XCTAssertEqual(try body(requests[1])["versions"] as? [Int], [4])
        XCTAssertEqual(try body(requests[2])["versions"] as? [Int], [1, 2])
        XCTAssertEqual(try body(requests[4])["custom_metadata"] as? [String: String], ["k": "v"])
    }

    func testReadSpecificVersion() async throws {
        StubURLProtocol.install { _ in .init(body: #"{"data":{"data":{"a":"1"},"metadata":{"version":2}}}"#) }
        let secret = try await client().read(mount: secretMount, path: "x", version: 2)
        XCTAssertEqual(StubURLProtocol.requests.first?.url?.query(), "version=2")
        XCTAssertEqual(secret.version, 2)
    }

    func testKV1MountRejectsV2Operations() async throws {
        do {
            _ = try await client().metadata(mount: KVMount(path: "old/", version: 1), path: "x")
            XCTFail("expected error")
        } catch {
            guard case VaultError.http(400, _) = error else { return XCTFail("\(error)") }
        }
    }

    // MARK: - Model

    func testSummaryFromMetadata() {
        let metadata = SecretMetadata(currentVersion: 2, createdTime: nil, updatedTime: nil, customMetadata: [
            ItemMetadataKey.type: "login", ItemMetadataKey.title: "GitHub", ItemMetadataKey.website: "github.com",
            ItemMetadataKey.deletedAt: "",
        ], versions: [SecretVersion(version: 2, createdTime: nil, deletionTime: nil, destroyed: false)])
        let summary = ItemSummary(mount: secretMount, path: "logins/github-abc123", metadata: metadata)
        XCTAssertEqual(summary.type, .login)
        XCTAssertEqual(summary.title, "GitHub")
        XCTAssertEqual(summary.website, "github.com")
        XCTAssertEqual(summary.key, "github-abc123")
        XCTAssertNil(summary.deletedAt)
        XCTAssertFalse(summary.isInRecycleBin)

        let foreign = ItemSummary(mount: secretMount, path: "apps/db", metadata: nil)
        XCTAssertNil(foreign.type)
        XCTAssertEqual(foreign.title, "db")
    }

    func testDraftFromSecretOrdersFieldsAndKeepsNonStringValues() {
        let secret = Secret(mount: secretMount, path: "logins/x", fields: [
            "zeta": .string("z"), "password": .string("pw"), "port": .number(5432), "username": .string("me"),
        ], version: 1, createdTime: nil, isDeleted: false)
        let summary = ItemSummary(mount: secretMount, path: "logins/x", metadata: SecretMetadata(
            currentVersion: 1, createdTime: nil, updatedTime: nil,
            customMetadata: [ItemMetadataKey.type: "login", ItemMetadataKey.title: "X"], versions: []))
        let draft = ItemDraft(secret: secret, summary: summary)
        XCTAssertEqual(draft.fields.map(\.key), ["username", "password", "url", "notes", "port", "zeta"])
        XCTAssertEqual(draft.title, "X")
        let payload = draft.dataPayload()
        XCTAssertEqual(payload["port"], .number(5432), "unedited non-string values keep their JSON type")
        XCTAssertNil(payload["url"], "empty typed fields are not written")
        XCTAssertEqual(payload["username"], .string("me"))

        var edited = draft
        edited.fields[4].value = "6543"
        XCTAssertEqual(edited.dataPayload()["port"], .string("6543"))
    }

    func testDraftValidationWebsiteAndMetadata() {
        var draft = login("", url: "https://www.GitHub.com/login?x=1")
        XCTAssertEqual(draft.validationErrors, ["Enter a title."])
        draft.title = "GitHub"
        XCTAssertTrue(draft.validationErrors.isEmpty)
        XCTAssertEqual(draft.websiteHost, "GitHub.com")
        draft.fields.append(.init(key: "username", value: "dup"))
        XCTAssertTrue(draft.validationErrors.contains("Field names must be unique."))

        let metadata = login("GitHub", url: "github.com").customMetadata(merging: ["team": "ops", ItemMetadataKey.deletedAt: ""])
        XCTAssertEqual(metadata["team"], "ops", "keys set by other tools are preserved")
        XCTAssertEqual(metadata[ItemMetadataKey.type], "login")
        XCTAssertEqual(metadata[ItemMetadataKey.title], "GitHub")
        XCTAssertEqual(metadata[ItemMetadataKey.website], "github.com")
        XCTAssertFalse(metadata.values.contains("pw"), "no secret values in metadata")

        let long = login(String(repeating: "é", count: 400)).customMetadata()
        XCTAssertLessThanOrEqual(long[ItemMetadataKey.title]?.utf8.count ?? 0, 512)
        XCTAssertTrue(ItemDraft(type: nil).customMetadata(merging: ["a": "b"]) == ["a": "b"])
    }

    func testMakeKey() {
        XCTAssertEqual(ItemDraft.makeKey(title: "My GitHub (work)", suffix: "abc123"), "my-github-work-abc123")
        XCTAssertEqual(ItemDraft.makeKey(title: "Café Réseau", suffix: "x"), "cafe-reseau-x")
        XCTAssertEqual(ItemDraft.makeKey(title: "🔑", suffix: "x"), "item-x")
    }

    func testSettingsDefaultsAndForwardCompatibility() throws {
        let settings = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"saveFolder":"/team/pw/"}"#.utf8))
        XCTAssertEqual(settings.normalizedSaveMount, "secret/")
        XCTAssertEqual(settings.normalizedSaveFolder, "team/pw/")
        XCTAssertEqual(settings.recycleBinRetentionDays, 30)
        XCTAssertEqual(settings.autoLockMinutes, 5)
        XCTAssertEqual(settings.clipboardClearSeconds, 60)
        XCTAssertEqual(settings.quickSearchShortcut.displayString, "⌥⌘Space")
    }

    // MARK: - Lifecycle against FakeKV (both custom_metadata semantics)

    func testItemLifecycle() async throws {
        for merges in [false, true] {
            try await runLifecycle(metadataMerges: merges)
        }
    }

    private func runLifecycle(metadataMerges: Bool) async throws {
        let kv = FakeKV(metadataMerges: metadataMerges)
        kv.install()
        kv.seed("logins/legacy", ["token": .string("abc")], custom: ["owner": "ops"])
        let svc = try service()
        let label = "merges=\(metadataMerges)"

        // Create
        let created = try await svc.create(login("GitHub", url: "https://github.com"), mount: secretMount, folder: "logins")
        XCTAssertTrue(created.path.hasPrefix("logins/github-"), label)
        XCTAssertEqual(created.type, .login, label)
        XCTAssertEqual(created.title, "GitHub", label)
        XCTAssertEqual(created.website, "github.com", label)
        XCTAssertEqual(created.currentVersion, 1, label)

        // List: metadata only
        var list = try await svc.summaries(mount: secretMount, folder: "logins/")
        XCTAssertEqual(Set(list.map(\.title)), ["GitHub", "legacy"], label)
        XCTAssertNil(list.first { $0.title == "legacy" }?.type, label)

        // Update with check-and-set
        var edit = ItemDraft(secret: try await svc.read(created), summary: created)
        edit.fields[1].value = "new-password"
        edit.title = "GitHub (work)"
        let updated = try await svc.update(created, with: edit)
        XCTAssertEqual(updated.currentVersion, 2, label)
        XCTAssertEqual(updated.title, "GitHub (work)", label)
        do { let s = try await svc.read(updated); XCTAssertEqual(s.fields["password"], .string("new-password"), label) }

        // A stale version is rejected instead of overwriting
        do {
            try await svc.update(created, with: edit)
            XCTFail("stale update must fail (\(label))")
        } catch {
            guard case VaultError.http(400, let messages) = error, messages.first?.contains("check-and-set") == true else {
                return XCTFail("\(label): \(error)")
            }
        }

        // Versions + restore an old version as a new one
        let versions = try await svc.versions(updated)
        XCTAssertEqual(versions.map(\.version), [2, 1], label)
        let restored = try await svc.restoreVersion(updated, version: 1)
        XCTAssertEqual(restored.currentVersion, 3, label)
        do { let s = try await svc.read(restored); XCTAssertEqual(s.fields["password"], .string("pw"), label) }
        do { let s = try await svc.read(restored, version: 2); XCTAssertEqual(s.fields["password"], .string("new-password"), label) }

        // Recycle Bin
        try await svc.moveToRecycleBin(restored)
        list = try await svc.summaries(mount: secretMount, folder: "logins/")
        let binned = try XCTUnwrap(list.first { $0.path == created.path })
        XCTAssertTrue(binned.isInRecycleBin, label)
        XCTAssertNotNil(binned.deletedAt, label)
        XCTAssertEqual(kv.entry(created.path)?.custom[ItemMetadataKey.deletedVersion], "3", label)
        XCTAssertEqual(binned.title, "GitHub (work)", "\(label): title survives deletion")

        // Restore from the Recycle Bin
        try await svc.restoreFromRecycleBin(binned)
        let back = try await svc.summary(mount: secretMount, path: created.path)
        XCTAssertFalse(back.isInRecycleBin, label)
        XCTAssertNil(back.deletedAt, label)
        do { let s = try await svc.read(back); XCTAssertEqual(s.fields["password"], .string("pw"), label) }

        // Delete permanently
        try await svc.deletePermanently(back)
        XCTAssertNil(kv.entry(created.path), label)
        list = try await svc.summaries(mount: secretMount, folder: "logins/")
        XCTAssertEqual(list.map(\.title), ["legacy"], label)

        // Foreign metadata keys survive
        XCTAssertEqual(kv.entry("logins/legacy")?.custom["owner"], "ops", label)
    }

    func testCreateNeverOverwritesExistingSecret() async throws {
        let kv = FakeKV()
        kv.install()
        kv.seed("logins/github-abc123", ["password": .string("keep")])
        // cas: 0 is sent on create, so a collision fails instead of overwriting.
        do {
            try await client().writeData(mount: secretMount, path: "logins/github-abc123", data: ["password": .string("x")], cas: 0)
            XCTFail("expected check-and-set failure")
        } catch {
            guard case VaultError.http(400, _) = error else { return XCTFail("\(error)") }
        }
        XCTAssertEqual(kv.entry("logins/github-abc123")?.versions[1]?.data["password"], .string("keep"))
    }

    func testPruneOnlyRemovesExpiredItemsDeletedByIVaulted() async throws {
        let kv = FakeKV()
        kv.install()
        let svc = try service()
        let now = Date()
        let old = try await svc.create(login("Old"), mount: secretMount, folder: "logins/")
        let recent = try await svc.create(login("Recent"), mount: secretMount, folder: "logins/")
        let keep = try await svc.create(login("Keep"), mount: secretMount, folder: "logins/")
        try await svc.moveToRecycleBin(old, now: now.addingTimeInterval(-31 * 86_400))
        try await svc.moveToRecycleBin(recent, now: now.addingTimeInterval(-2 * 86_400))
        // Deleted by another client (no iVaulted marker): never pruned.
        kv.seed("logins/foreign", ["a": .string("b")])
        try await client().deleteLatestVersion(mount: secretMount, path: "logins/foreign")

        let pruned = try await svc.pruneRecycleBin(mount: secretMount, folder: "logins/", olderThanDays: 30, now: now)
        XCTAssertEqual(pruned.map(\.title), ["Old"])
        XCTAssertNil(kv.entry(old.path))
        XCTAssertNotNil(kv.entry(recent.path))
        XCTAssertNotNil(kv.entry(keep.path))
        XCTAssertNotNil(kv.entry("logins/foreign"))

        let disabled = try await svc.pruneRecycleBin(mount: secretMount, folder: "logins/", olderThanDays: 0, now: now)
        XCTAssertTrue(disabled.isEmpty)
    }

    func testListingFallsBackToKeyNamesWithoutMetadataAccess() async throws {
        StubURLProtocol.install { request in
            if request.url?.query() == "list=true" { return .init(body: #"{"data":{"keys":["a","sub/"]}}"#) }
            return .init(status: 403, body: #"{"errors":["permission denied"]}"#)
        }
        let list = try await service().summaries(mount: secretMount, folder: "team/")
        XCTAssertEqual(list.map(\.path), ["team/a"])
        XCTAssertEqual(list.first?.title, "a")
        XCTAssertNil(list.first?.type)
    }
}
